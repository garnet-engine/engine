require "../garnet-engine"
require "garnet-renderer-metal"
require "./ios_host"
require "./ios_pencil"

module Garnet::App
  # iOS application host: UIKit, a Metal drawable per frame, touch, game
  # controllers, motion and audio-session lifecycle, all feeding the world.
  #
  # ```
  # world = Garnet::World.new
  # world.add_plugin(Garnet::App::IOS.new)
  # world.add_plugin(MyGame.new)
  # world.run # runs UIApplicationMain; never returns while the app lives
  # ```
  #
  # Link `engine/native/ios/host.m`; no per-game Objective-C is needed.
  # Touches arrive in `Input::Devices` in logical units (points, or the
  # virtual resolution), Apple Pencil touches with pen pressure and tilt,
  # controllers as standard gamepads that rumble through `Devices#haptics`
  # (GameController haptics, iOS 14+), and gravity in `Devices#motion` when
  # *motion* is on. UIKit lifecycle and audio-session
  # interruptions become `HostEvent`s dispatched to `Lifecycle` immediately,
  # so `Audio::Plugin` stops and resumes with the app. All callbacks run on
  # UIKit's main thread, which is also the world and Metal submission thread.
  class IOS
    include Garnet::Plugin

    # Whether gravity samples are requested.
    getter? motion : Bool
    # The viewport installed by this plugin.
    getter viewport : Viewport
    # Whether frames are submitted on a render thread.
    getter? pipelined : Bool

    # *pipelined* encodes and presents on a dedicated render thread one frame
    # behind the World (needs `-Dpreview_mt -Dexecution_context`; inline
    # otherwise). Each display-link drawable is retained and travels with its
    # frame; UIKit callbacks stay on the main thread.
    #
    # *gc_policy*, when given, is installed so Boehm collects at the frame
    # boundary; memory warnings then also request a collection that returns
    # pages to the OS. The host caps parallel markers with `GC_MARKERS`
    # (cores - 2) before Crystal starts. See `docs/gc.md`.
    def initialize(*, @motion : Bool = false, render_scale : Float32 = 1_f32,
                   virtual_size : Tuple(Int32, Int32)? = nil, integer_scaling : Bool = false,
                   @clear_color : Color? = nil, @gc_policy : GCPolicy? = nil, @pipelined : Bool = false)
      @viewport = Viewport.new(virtual_size, render_scale, integer_scaling)
    end

    def build(world : World) : Nil
      world.require_plugin(Input::Plugin)
      world.resource(Scene::Screen) { Scene::Screen.new }
      queue = world.resource(Scene::RenderQueue) { Scene::RenderQueue.new }
      @clear_color.try { |color| queue.clear_color = color }
      world.add_resource(@viewport)
      world.resource(FramePolicy) { FramePolicy.new }
      world.resource(Lifecycle) { Lifecycle.new }
      # Cameras, transforms, sprite animation and world extraction.
      world.require_plugin(Scene::Plugin)
      world.require_plugin(Rendering)
      @gc_policy.try { |gc| world.add_plugin(gc) unless world.plugin?(GCPolicy) }
      world.driver = IOSDriver.new(self)
    end
  end

  # Presents frames into the drawable of the current display-link callback.
  class IOSPresenter < Presenter
    getter renderer = Metal::Renderer.new
    @drawable = Pointer(Void).null
    @surface = Pointer(Void).null
    @last : Graphics::Texture?

    # :nodoc:
    def target(drawable : Void*, surface : Void*) : Nil
      @drawable, @surface = drawable, surface
    end

    def submit(frame : Frame) : Nil
      texture = @renderer.render(frame.drawing, Graphics::RenderTarget.new(frame.width, frame.height))
      unless @drawable.null?
        @renderer.present(texture, ::Metal::Drawable.new(@drawable), ::Metal::Texture.new(@surface))
      end
      @renderer.collect
      @last = texture
    end

    def readback : Graphics::Image?
      @last.try { |texture| @renderer.readback(texture) }
    end

    def render_to_image(frame : Frame) : Graphics::Image?
      texture = @renderer.render(frame.drawing, Graphics::RenderTarget.new(frame.width, frame.height))
      image = @renderer.readback(texture)
      @renderer.collect
      image
    end

    def close : Nil
      @last = nil
      @renderer.close
    end

    protected def cache : Graphics::ResidentCache?
      @renderer
    end
  end

  # Plays `Input::Haptics` requests on controllers through the native host.
  class IOSHaptics
    include Input::HapticOutput

    def haptic_features(device : Int32) : Input::HapticFeatures
      Input::HapticFeatures.new(Garnet::IOS.haptic_features(device).to_u8!)
    end

    def rumble(device : Int32, rumble : Input::Rumble) : Nil
      Garnet::IOS.rumble(device, rumble.low, rumble.high, rumble.left_trigger, rumble.right_trigger, rumble.duration.total_seconds)
    end
  end

  # Runs UIKit and advances the world from its display link.
  class IOSDriver
    include Garnet::Driver
    @@current : IOSDriver?
    @world : World?
    @runtime : Runtime?
    {% if flag?(:garnet_profile) %}
      @recorder : Profile::Recorder?
    {% end %}
    @presenter : Presenter?
    @axes = StaticArray(Float32, 6).new(0_f32)
    @pads = [] of Int32
    @haptics = Input::HapticsDriver.new(IOSHaptics.new)

    def initialize(@app : IOS)
    end

    # :nodoc:
    def self.current : IOSDriver
      @@current || raise Error.new("No iOS driver is running")
    end

    def run(world : World) : Nil
      @@current = self
      @world = world
      lifecycle = world.resource(Lifecycle)
      @runtime = Runtime.new(world, max_frame: world.resource(FramePolicy).max_frame,
        on_event: ->(event : HostEvent) { lifecycle.dispatch(event); world.emit(event); nil })
      Garnet::IOS.enable_motion(@app.motion?)
      Garnet::IOS.main(
        ->(event : Int32) { IOSDriver.current.lifecycle(event) },
        ->(width : Int32, height : Int32, drawable : Void*, surface : Void*) { IOSDriver.current.frame(width, height, drawable, surface) },
        ->(id : UInt64, phase : Int32, x : Float32, y : Float32) { IOSDriver.current.touch(id, phase, x, y) },
        ->(id : Int32, connected : Bool, buttons : UInt16, axes : Float32*) { IOSDriver.current.gamepad(id, connected, buttons, axes) },
        ->(x : Float32, y : Float32, z : Float32) { IOSDriver.current.motion(x, y, z) },
        ->(id : UInt64, phase : Int32, x : Float32, y : Float32, force : Float32, altitude : Float32, azimuth : Float32) {
          IOSDriver.current.pen(id, phase, x, y, force, altitude, azimuth)
        })
      shutdown
    end

    # :nodoc:
    def lifecycle(raw : Int32) : Nil
      world, runtime = @world || return, @runtime || return
      event = HostEvent.from_value?(raw) || return
      runtime.handle(event)
      world.resource(Input::Devices).focus(runtime.foreground?) if event.resume? || event.suspend?
      {% if flag?(:garnet_profile) %}
        # The system may end a suspended app without warning, so save the
        # session so far.
        @recorder.try &.write if event.suspend?
      {% end %}
      if event.memory_pressure?
        # Pipelined renderers belong to the render thread; their next
        # present sweeps instead.
        @presenter.try { |presenter| presenter.as?(IOSPresenter).try &.renderer.collect }
        # Collect at the next boundary and hand empty pages back to iOS.
        world.request_collect(unmap: true)
      end
      shutdown if event.close?
    end

    # :nodoc:
    def frame(width : Int32, height : Int32, drawable : Void*, surface : Void*) : Nil
      world, runtime = @world || return, @runtime || return
      started = Time.instant
      presenter = @presenter ||= begin
        if @app.pipelined?
          created = PipelinedPresenter.new(-> { IOSPresenter.new.as(Presenter) },
            release_target: ->(drawable : Void*, surface : Void*) {
              LibMetal.release(drawable) unless drawable.null?
              LibMetal.release(surface) unless surface.null?
              nil
            })
          world.add_resource(created.as(Presenter))
          created
        else
          inline = IOSPresenter.new
          world.add_resource(inline.as(Presenter))
          world.add_resource(inline.renderer)
          inline
        end
      end
      {% if flag?(:garnet_profile) %}
        @recorder ||= RenderProfile.install(world, presenter.as?(IOSPresenter).try(&.renderer),
          directory: File.join(ENV["HOME"]? || ".", "Documents"))
      {% end %}
      scale = Garnet::IOS.display_scale
      viewport = world.resource(Viewport)
      viewport.update(width / scale, height / scale, width, height)
      viewport.apply(world.resource(Scene::Screen))
      if presenter.pipelined?
        # The display link's drawable is autoreleased when this callback
        # returns; keep it alive until the render thread has presented it.
        LibMetal.retain(drawable) unless drawable.null?
        LibMetal.retain(surface) unless surface.null?
      end
      presenter.target(drawable, surface)
      policy = world.resource(FramePolicy)
      advanced = (delta = policy.fixed_delta) ? runtime.step(delta) : runtime.frame
      presenter.target(Pointer(Void).null, Pointer(Void).null)
      @haptics.sync(world.resource(Input::Devices).haptics, @pads, focused: runtime.foreground?)
      if advanced
        world.frame_boundary
        {% if flag?(:garnet_profile) %}
          @recorder.try &.end_frame(world, started)
        {% end %}
      end
      if world.exiting?
        shutdown
        exit 0
      end
    end

    # :nodoc:
    def touch(id : UInt64, phase : Int32, x : Float32, y : Float32) : Nil
      world = @world || return
      lx, ly = world.resource(Viewport).to_logical(x, y)
      world.resource(Input::Devices).touch(id, Input::TouchPhase.new(phase), lx, ly)
    end

    # :nodoc:
    def pen(id : UInt64, phase : Int32, x : Float32, y : Float32, force : Float32, altitude : Float32, azimuth : Float32) : Nil
      world = @world || return
      lx, ly = world.resource(Viewport).to_logical(x, y)
      world.resource(Input::Devices).touch(id, Input::TouchPhase.new(phase), lx, ly, Garnet::IOS.pencil(force, altitude, azimuth))
    end

    # :nodoc:
    def gamepad(id : Int32, connected : Bool, buttons : UInt16, axes : Float32*) : Nil
      devices = @world.try(&.resource(Input::Devices)) || return
      if connected && !axes.null?
        6.times { |index| @axes[index] = axes[index] }
        devices.gamepad(id, Input::GamepadSample.new(buttons, @axes))
        @pads << id unless @pads.includes?(id)
      else
        devices.disconnect_gamepad(id)
        @pads.delete(id)
      end
    end

    # :nodoc:
    def motion(x : Float32, y : Float32, z : Float32) : Nil
      @world.try &.resource(Input::Devices).motion(x, y, z)
    end

    private def shutdown : Nil
      world = @world || return
      @world = nil
      @haptics.stop
      @runtime.try &.handle(:close)
      {% if flag?(:garnet_profile) %}
        @recorder.try &.close(world)
        @recorder = nil
      {% end %}
      world.close
      @presenter.try &.close
      @presenter = nil
    end
  end
end

require "./default_plugins"

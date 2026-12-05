require "../garnet-engine"
require "garnet-renderer-gl"
require "./android_host"

module Garnet::App
  # Android application host: a NativeActivity, an EGL window surface with a
  # GLES 3 context, touch and hardware keys, all feeding the world.
  #
  # ```
  # world = Garnet::World.new
  # world.add_plugins(Garnet::DefaultPlugins.new) # includes App::Android
  # world.add_plugin(MyGame.new)
  # world.run # runs the activity's event loop until it is destroyed
  # ```
  #
  # `garnet build --target android` links `engine/native/android/host.c`
  # into the APK; no per-game Java or C is needed. Touches arrive in
  # `Input::Devices` in logical units (density-independent pixels, or the
  # virtual resolution) and hardware keys (a keyboard, the D-pad) as keys.
  # Activity pause and resume and window loss become `HostEvent`s dispatched
  # to `Lifecycle` immediately. The GL context survives a lost window, so
  # GPU resources live as long as the activity. All callbacks run on the
  # activity's app thread, which is also the world and GL thread.
  class Android
    include Garnet::Plugin

    # The viewport installed by this plugin.
    getter viewport : Viewport
    # Whether the swap waits for vertical blank.
    getter? vsync : Bool
    # Whether the game handles the Back key (as `Input::Key::Escape`)
    # instead of Android finishing the activity.
    getter? handle_back : Bool

    # *gc_policy*, when given, is installed so Boehm collects at the frame
    # boundary; low-memory notices then also request a collection that
    # returns pages to the OS. See `docs/gc.md`.
    def initialize(*, render_scale : Float32 = 1_f32, virtual_size : Tuple(Int32, Int32)? = nil,
                   integer_scaling : Bool = false, @clear_color : Color? = nil, @gc_policy : GCPolicy? = nil,
                   @vsync : Bool = true, @handle_back : Bool = false)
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
      world.require_plugin(Scene::Plugin)
      world.require_plugin(Rendering)
      @gc_policy.try { |policy| world.add_plugin(policy) unless world.plugin?(GCPolicy) }
      world.driver = AndroidDriver.new(self)
    end
  end

  # Renders frames with the GLES renderer into the EGL window surface. The
  # host swaps buffers after each frame callback.
  class AndroidPresenter < Presenter
    getter renderer = OpenGL::Renderer.new
    @last : Graphics::Texture?

    def submit(frame : Frame) : Nil
      @renderer.with_frame_targets do
        texture = @renderer.render(frame.drawing, Graphics::RenderTarget.new(frame.width, frame.height))
        @renderer.present(texture, frame.present_width, frame.present_height)
        @last = texture
      end
      @renderer.collect
    end

    def readback : Graphics::Image?
      @last.try { |texture| @renderer.readback(texture) }
    end

    def render_to_image(drawing : Graphics::Drawing, width : Int32, height : Int32) : Graphics::Image?
      texture = @renderer.render(drawing, Graphics::RenderTarget.new(width, height))
      @renderer.readback(texture)
    end

    def close : Nil
      @last = nil
      @renderer.close
    end

    protected def cache : Graphics::ResidentCache?
      @renderer
    end
  end

  # Runs the NativeActivity event loop and advances the world once per
  # frame while the activity is resumed and has a window.
  class AndroidDriver
    include Garnet::Driver
    @@current : AndroidDriver?
    @world : World?
    @runtime : Runtime?
    {% if flag?(:garnet_profile) %}
      @recorder : Profile::Recorder?
    {% end %}
    @presenter : AndroidPresenter?
    @gamepads = Garnet::Android::GamepadTracker.new

    def initialize(@app : Android)
    end

    # :nodoc:
    def self.current : AndroidDriver
      @@current || raise Error.new("No Android driver is running")
    end

    def run(world : World) : Nil
      @@current = self
      @world = world
      lifecycle = world.resource(Lifecycle)
      @runtime = Runtime.new(world, max_frame: world.resource(FramePolicy).max_frame,
        on_event: ->(event : HostEvent) { lifecycle.dispatch(event); world.emit(event); nil })
      Garnet::Android.vsync = @app.vsync?
      Garnet::Android.main(
        ->(event : Int32) { AndroidDriver.current.lifecycle(event) },
        ->(width : Int32, height : Int32) { AndroidDriver.current.frame(width, height) },
        ->(id : UInt64, phase : Int32, x : Float32, y : Float32, tool : Int32, pressure : Float32, tilt : Float32, orientation : Float32) {
          AndroidDriver.current.touch(id, phase, x, y, tool, pressure, tilt, orientation)
        },
        ->(code : Int32, pressed : Int32, meta : Int32, source : Int32, device_id : Int32) {
          AndroidDriver.current.key(code, pressed != 0, meta, source, device_id)
        },
        ->(device_id : Int32, lx : Float32, ly : Float32, rx : Float32, ry : Float32, lt : Float32, rt : Float32, hx : Float32, hy : Float32) {
          AndroidDriver.current.gamepad_axes(device_id, lx, ly, rx, ry, lt, rt, hx, hy)
        },
        ->(gx : Float32, gy : Float32, gz : Float32) { AndroidDriver.current.motion(gx, gy, gz) })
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
        @presenter.try &.renderer.collect
        world.request_collect(unmap: true)
      end
      shutdown if event.close?
    end

    # :nodoc:
    def frame(width : Int32, height : Int32) : Nil
      world, runtime = @world || return, @runtime || return
      started = Time.instant
      @presenter ||= begin
        created = AndroidPresenter.new
        world.add_resource(created.as(Presenter))
        world.add_resource(created.renderer)
        created
      end
      {% if flag?(:garnet_profile) %}
        @recorder ||= RenderProfile.install(world, @presenter.try(&.renderer), directory: Garnet::Android.files_dir)
      {% end %}
      scale = Garnet::Android.display_scale
      viewport = world.resource(Viewport)
      viewport.update(width / scale, height / scale, width, height)
      viewport.apply(world.resource(Scene::Screen))
      policy = world.resource(FramePolicy)
      advanced = (delta = policy.fixed_delta) ? runtime.step(delta) : runtime.frame
      if advanced
        world.frame_boundary
        {% if flag?(:garnet_profile) %}
          @recorder.try &.end_frame(world, started)
        {% end %}
      end
      Garnet::Android.finish if world.exiting?
    end

    # :nodoc:
    def touch(id : UInt64, phase : Int32, x : Float32, y : Float32, tool : Int32 = 1,
              pressure : Float32 = 1_f32, tilt : Float32 = 0_f32, orientation : Float32 = 0_f32) : Nil
      world = @world || return
      scale = Garnet::Android.display_scale
      lx, ly = world.resource(Viewport).to_logical(x / scale, y / scale)
      pointer = Garnet::Android.pointer_info(tool, pressure, tilt, orientation)
      world.resource(Input::Devices).touch(id, Input::TouchPhase.new(phase), lx, ly, pointer)
    end

    # :nodoc:
    def key(code : Int32, pressed : Bool, meta : Int32, source : Int32 = 0, device_id : Int32 = 0) : Bool
      world = @world || return false
      if button = Garnet::Android.gamepad_button(code, source)
        sample = @gamepads.key(device_id, button, pressed)
        world.resource(Input::Devices).gamepad(device_id, sample)
        return true
      end
      key = code == BACK ? (@app.handle_back? ? Input::Key::Escape : Input::Key::Unknown) : Garnet::Android.key(code)
      return false if key.unknown?
      transition = pressed ? Input::Transition::Press : Input::Transition::Release
      world.resource(Input::Devices).key(key, transition, Garnet::Android.modifiers(meta))
      true
    end

    # :nodoc:
    def gamepad_axes(device_id : Int32, lx : Float32, ly : Float32, rx : Float32, ry : Float32,
                     lt : Float32, rt : Float32, hx : Float32, hy : Float32) : Nil
      world = @world || return
      sample = @gamepads.axes(device_id, lx, ly, rx, ry, lt, rt, hx, hy)
      world.resource(Input::Devices).gamepad(device_id, sample)
    end

    # :nodoc:
    def motion(gx : Float32, gy : Float32, gz : Float32) : Nil
      world = @world || return
      world.resource(Input::Devices).motion(gx, gy, gz)
    end

    # `AKEYCODE_BACK`.
    BACK = 4

    private def shutdown : Nil
      world = @world || return
      @world = nil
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

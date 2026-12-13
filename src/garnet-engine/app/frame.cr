module Garnet::App
  # An immutable description of one rendered frame, built on the world
  # thread and submitted by a `Presenter`, which never touches the world.
  #
  # *drawing* is in render-target pixels with a top-left origin.
  record Frame, drawing : Graphics::Drawing, width : Int32, height : Int32,
    present_width : Int32, present_height : Int32, clear : Color, index : UInt64

  # Composes a `Scene::RenderQueue` into a `Frame`: clear color, logical to
  # pixel scaling, and letterbox bars. Reads world resources only through its
  # arguments.
  module FrameBuilder
    private WHITE = Graphics::TextureRegion.new(Graphics::Drawing.white)

    # Builds the frame for *queue* under *viewport*.
    def self.build(queue : Scene::RenderQueue, viewport : Viewport, index : UInt64 = 0_u64,
                   letterbox : Color = Color.new(0_f32, 0_f32, 0_f32, 1_f32)) : Frame
      clear = queue.clear_color
      content = queue.compose
      scale = viewport.scale
      drawing = Graphics::Drawing.record do |canvas|
        width, height = viewport.target_width.to_f32, viewport.target_height.to_f32
        if viewport.letterboxed?
          rect(canvas, 0_f32, 0_f32, width, height, letterbox)
          rect(canvas, viewport.offset_x, viewport.offset_y, viewport.logical_width * scale, viewport.logical_height * scale, clear)
        else
          rect(canvas, 0_f32, 0_f32, width, height, clear)
        end
        canvas.save do
          canvas.translate(viewport.offset_x, viewport.offset_y)
          canvas.scale(scale, scale)
          canvas.draw(content)
        end
        if viewport.letterboxed?
          # Cover content that strays outside the logical area.
          right = viewport.offset_x + viewport.logical_width * scale
          bottom = viewport.offset_y + viewport.logical_height * scale
          rect(canvas, 0_f32, 0_f32, viewport.offset_x, height, letterbox) if viewport.offset_x > 0
          rect(canvas, right, 0_f32, width - right, height, letterbox) if right < width
          rect(canvas, 0_f32, 0_f32, width, viewport.offset_y, letterbox) if viewport.offset_y > 0
          rect(canvas, 0_f32, bottom, width, height - bottom, letterbox) if bottom < height
        end
      end
      Frame.new(drawing, viewport.target_width, viewport.target_height, viewport.pixel_width, viewport.pixel_height, clear, index)
    end

    private def self.rect(canvas : Graphics::Recorder, x : Float32, y : Float32, width : Float32, height : Float32, color : Color) : Nil
      return if width <= 0 || height <= 0
      canvas.save do
        canvas.translate(x, y)
        canvas.scale(width, height)
        canvas.draw_mesh(Graphics::Drawing::QUAD, Graphics::Material.new(WHITE, tint: color))
      end
    end
  end

  # Submits frames to a GPU backend and a host surface.
  #
  # A presenter owns its renderer and never reads the world, so frame
  # submission can later move to a dedicated render thread. Host plugins
  # install one as the `Presenter` resource for the lifetime of the window.
  abstract class Presenter
    # Renders *frame*, presents it, and collects unused GPU resources.
    abstract def submit(frame : Frame) : Nil

    # Reads back the most recently submitted frame as top-down RGBA8, or `nil`.
    abstract def readback : Graphics::Image?

    # Renders *drawing* offscreen at *width*x*height* and reads it back as
    # top-down RGBA8 without presenting to the window. Returns `nil` when the
    # presenter does not support offscreen rendering.
    def render_to_image(drawing : Graphics::Drawing, width : Int32, height : Int32) : Graphics::Image?
      nil
    end

    # Releases the renderer. Called by the host plugin before the window closes.
    abstract def close : Nil

    # Thread-safe signal to cancel in-flight frame preparation (such as texture
    # decoding) before `#close` joins the render thread.
    def request_abort : Nil
    end

    # Frees the GPU copy of *texture* or *mesh* once frames in flight are
    # done with it (`Graphics::ResidentCache#release`). Thread-safe; the
    # `OwnedGPU` component calls it when its entity is removed.
    def release(texture : Graphics::Texture) : Nil
      cache.try &.release(texture)
    end

    # :ditto:
    def release(mesh : Graphics::Mesh) : Nil
      cache.try &.release(mesh)
    end

    # Sets the native presentation target (drawable and its texture) for the
    # next `#submit`, for hosts that receive one per frame (iOS). Most
    # presenters own their surface and ignore it.
    def target(drawable : Void*, surface : Void*) : Nil
    end

    # Reports whether frames are submitted on a dedicated render thread.
    def pipelined? : Bool
      false
    end

    # Waits until all previously submitted frames have been presented.
    def flush : Nil
    end

    # The renderer's resident cache, for `#release`. `nil` when the
    # presenter has no renderer (yet).
    protected def cache : Graphics::ResidentCache?
      nil
    end

    # The renderer this presenter draws with on the calling thread, for
    # profiling, or `nil` (none yet, or it lives on another thread).
    def drawing_renderer : Graphics::DrawingRenderer?
      cache.as?(Graphics::DrawingRenderer)
    end
  end

  # Marks GPU resources an entity owns, so they are released as soon as the
  # entity is destroyed or the component removed, instead of when the
  # garbage collector clears the renderer cache's `WeakRef`s.
  #
  # ```
  # texture = Texture.load(source, decoder)
  # world.spawn(Sprite.new(TextureRegion.new(texture)), App::OwnedGPU.new(texture))
  # ```
  #
  # Only list resources no other live entity draws: drawing a released
  # resource again uploads it again. `App::Rendering` installs the observer.
  struct OwnedGPU < Garnet::Component
    # Textures released with the component.
    getter textures : Array(Graphics::Texture)
    # Meshes whose buffers are released with the component.
    getter meshes : Array(Graphics::Mesh)

    def initialize(@textures : Array(Graphics::Texture) = [] of Graphics::Texture, @meshes : Array(Graphics::Mesh) = [] of Graphics::Mesh)
    end

    # Owns a single texture.
    def self.new(texture : Graphics::Texture) : OwnedGPU
      new([texture])
    end

    # Owns a single mesh.
    def self.new(mesh : Graphics::Mesh) : OwnedGPU
      new(meshes: [mesh])
    end
  end

  # Renders `Scene::RenderQueue` every frame.
  #
  # System `render.frame` (Render phase, order 0) builds a `Frame` from the
  # queue and `Viewport` on the world thread, clears the queue, and hands the
  # frame to the `Presenter` resource when one is installed. Without a
  # presenter (headless), frames are built and kept in `#last_frame` only.
  class Rendering
    include Garnet::Plugin

    # Letterbox bar color.
    property letterbox : Color
    # The most recently built frame.
    getter last_frame : Frame? = nil
    # Number of frames built.
    getter frames = 0_u64

    def initialize(@letterbox : Color = Color.new(0_f32, 0_f32, 0_f32, 1_f32))
    end

    def build(world : World) : Nil
      world.resource(Scene::Screen) { Scene::Screen.new }
      world.resource(Scene::RenderQueue) { Scene::RenderQueue.new }
      world.resource(Viewport) { Viewport.new }
      world.schedule.add(:render, name: "render.frame") { |w, _| render(w) }
      world.schedule.add(:render, order: 500, name: "render.video_cameras") { |w, _| render_video_cameras(w) }
      world.on_remove(OwnedGPU) do |_, owned|
        if presenter = world.resource?(Presenter)
          owned.textures.each { |texture| presenter.release(texture) }
          owned.meshes.each { |mesh| presenter.release(mesh) }
        end
      end
    end

    private def render_video_cameras(world : World) : Nil
      presenter = world.resource?(Presenter) || return
      scene_plugin = world.plugin?(Scene::Plugin) || return
      world.query(VideoCamera) do |entity, cam|
        next unless cam.active?
        rec = cam.recorder
        next if rec.finished? || rec.closed?
        drawing = scene_plugin.extract_camera(world, entity, cam.width, cam.height, clear_color: cam.clear_color) || next
        if image = presenter.render_to_image(drawing, cam.width, cam.height)
          rec.write_frame(image)
          rec.flush_fragment if cam.flush_each_frame? && rec.fragmented?
        end
      end
    end

    private def render(world : World) : Nil
      queue = world.resource(Scene::RenderQueue)
      viewport = world.resource(Viewport)
      if viewport.target_width <= 0 || viewport.target_height <= 0
        screen = world.resource(Scene::Screen)
        # Headless worlds have no host; size the viewport from the screen.
        viewport.update(screen.width, screen.height, screen.pixel_width, screen.pixel_height) if screen.visible?
      end
      if viewport.target_width > 0 && viewport.target_height > 0
        frame = FrameBuilder.build(queue, viewport, @frames, @letterbox)
        @last_frame = frame
        @frames += 1
        world.resource?(Presenter).try &.submit(frame)
      end
      queue.clear
    end
  end
end

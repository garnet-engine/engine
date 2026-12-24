require "garnet-platform"

module Garnet::App
  # `Host` adapter backed by any `Garnet::Platform::Window` (`AppKitHost`,
  # `Win32Host`, `WaylandHost`, `SDL3Host`, `GLFWPlatformHost`, or `MockWindow`).
  #
  # Translates backend-neutral `Platform::WindowEvent`s directly into
  # `Input::Devices` (mapping window coordinates through `App::Viewport`),
  # keeps `Viewport` and `Scene::Screen` synchronized with logical/framebuffer
  # dimensions, and applies `Input::Devices#cursor` changes back to the window.
  class PlatformWindow(W)
    include Host
    include Closable
    include WindowMetrics

    getter window : W
    @devices : Input::Devices
    @viewport : Viewport
    @cursor_applied : Input::Cursor? = nil
    @applied : UInt64? = nil
    @dark_applied : Bool? = nil
    @vsync_applied : Bool? = nil
    @mode_applied : Window::Mode = Window::Mode::Windowed
    @closed = false

    def initialize(@window : W, world : World)
      @devices = world.resource(Input::Devices)
      @viewport = world.resource(Viewport)
      world.resource?(Window).try(&.titlebar_insets=(@window.titlebar_insets))
    end

    def poll : Nil
      return if @closed || @window.closed?
      @window.poll_events { |event| handle(event) }
    end

    def close_requested? : Bool
      @closed || @window.close_requested? || @window.closed?
    end

    def focused? : Bool
      @window.focused?
    end

    def drawable? : Bool
      return false if @closed || @window.closed? || @window.iconified?
      width, height = @window.framebuffer_size
      width > 0 && height > 0
    end

    def wait(timeout : Time::Span) : Nil
      return if @closed || @window.closed?
      @window.wait_events(timeout)
    end

    def before_frame(world : World) : Nil
      world.resource?(Window).try { |app_win| apply(app_win) }
      update_metrics(world, @window.logical_size, @window.framebuffer_size)
    end

    def apply(app_win : Window) : Nil
      return if @applied == app_win.revision
      @applied = app_win.revision
      if @vsync_applied != app_win.vsync?
        @window.vsync = app_win.vsync?
        @vsync_applied = app_win.vsync?
      end
      if @mode_applied != app_win.mode
        @window.mode = Platform::WindowMode.new(app_win.mode.value)
        @mode_applied = app_win.mode
      end
      if !(dark = app_win.dark_appearance).nil? && dark != @dark_applied
        @window.dark_appearance = dark
        @dark_applied = dark
      end
      @window.toggle_maximize if app_win.take_pending_maximize?
      @window.minimize if app_win.take_pending_minimize?
      @window.begin_drag if app_win.take_pending_drag?
    end

    def after_frame(world : World) : Nil
      return if @closed || @window.closed?
      sync_text_input(world)
      present_accessibility(world) { @window.native_handles.ns_window }
      cursor = @devices.cursor
      if cursor != @cursor_applied
        @window.cursor = cursor
        @cursor_applied = cursor
      end
    end

    def on_live_resize(&block : -> Nil) : Nil
      return if @closed || @window.closed?
      @window.on_live_resize(&block)
    end

    def clear_live_resize : Nil
      @window.clear_live_resize unless @window.closed?
    end

    def close : Nil
      return if @closed
      close_accessibility
      @window.text_input_rect = nil if @last_text_rect && !@window.closed?
      clear_live_resize
      @closed = true
    end

    private def handle(event : Platform::WindowEvent) : Nil
      case event.kind
      in .key?
        @devices.key(event.key, event.transition, event.modifiers) unless event.key.unknown?
      in .text?
        @devices.text(event.text) unless event.text.empty?
      in .mouse_move?
        x, y = @viewport.to_logical(event.x.to_f64, event.y.to_f64)
        @devices.mouse_move(x, y, event.pointer)
      in .mouse_button?
        x, y = @viewport.to_logical(event.x.to_f64, event.y.to_f64)
        @devices.mouse_move(x, y, event.pointer)
        transition = event.pressed ? Input::Transition::Press : Input::Transition::Release
        @devices.mouse_button(event.button, transition, event.modifiers, event.pointer)
      in .mouse_scroll?
        @devices.scroll(event.dx, event.dy)
      in .cursor_enter?
        @devices.mouse_leave unless event.entered
      in .focus?
        @devices.focus(event.focused)
      in .text_editing?
        @devices.text_preedit(event.text)
      in .resize?, .close_requested?, .drop_files?
        # Handled by UIInput or the window state directly.
      end
    end
  end

  {% unless flag?(:garnet_no_gl) %}
    # Submits frames to OpenGL and swaps buffers on any `Garnet::Platform::Window`
    # (Win32 WGL, Wayland EGL, SDL3 GL, or GLFW GL).
    class PlatformGLPresenter(W) < Presenter
      getter renderer : OpenGL::Renderer
      @last : Graphics::Texture?

      def initialize(@window : W, @renderer : OpenGL::Renderer)
      end

      def submit(frame : Frame) : Nil
        @renderer.with_frame_targets do
          texture = @renderer.render(frame.drawing, Graphics::RenderTarget.new(frame.width, frame.height))
          @renderer.present(texture, frame.present_width, frame.present_height)
          @window.swap_gl_buffers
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
  {% end %}
end

require "../garnet-engine"
require "garnet-platform"
{% if flag?(:darwin) && !flag?(:ios) %}
  require "garnet-platform/macos_accessibility"
  require "garnet-platform/macos_gamepads"
{% end %}
{% if flag?(:garnet_host_appkit) && flag?(:darwin) %}
  require "garnet-platform-appkit"
{% elsif flag?(:garnet_host_win32) && flag?(:win32) %}
  require "garnet-platform-win32"
{% elsif flag?(:garnet_host_wayland) && flag?(:linux) %}
  require "garnet-platform-wayland"
{% elsif flag?(:garnet_host_sdl3) %}
  require "garnet-platform-sdl3"
{% elsif flag?(:garnet_host_platform) %}
  require "garnet-platform-glfw/platform"
{% end %}
{% unless flag?(:garnet_no_gl) && !flag?(:garnet_vulkan) && !flag?(:garnet_backend_vulkan) && !flag?(:garnet_d3d12) && !flag?(:garnet_backend_d3d12) %}
  require "garnet-platform-glfw/input"
  require "garnet-platform-glfw/display"
{% end %}
require "./app/window"
{% unless flag?(:garnet_no_gl) %}
  require "garnet-renderer-gl"
  require "garnet-platform-glfw"
{% end %}
{% if (flag?(:garnet_vulkan) || flag?(:garnet_backend_vulkan)) %}
  require "garnet-platform-glfw-vulkan"
{% end %}
{% if (flag?(:garnet_d3d12) || flag?(:garnet_backend_d3d12)) %}
  require "garnet-platform-glfw-d3d12"
{% end %}
{% if (flag?(:garnet_metal) || flag?(:garnet_backend_metal)) %}
  require "garnet-renderer-metal"
  require "appkit"
{% end %}

module Garnet::App
  # Desktop application host: a window, a GPU backend and a frame loop.
  #
  # ```
  # world = Garnet::World.new
  # world.add_plugin(Garnet::App::Desktop.new(title: "Hello", width: 960, height: 540))
  # world.add_plugin(MyGame.new)
  # world.run
  # ```
  #
  # Building the plugin installs `Input::Plugin`, `App::Rendering`,
  # `Scene::Screen`, `Scene::RenderQueue`, `App::Viewport`, `FramePolicy` and a
  # driver, plus `App::Capture.from_env` when capture variables are set.
  # `World#run` then opens the window and, until the window closes or
  # `World#exit`:
  #
  # 1. polls native events into `Input::Devices` (window points mapped to
  #    logical units, including letterboxing);
  # 2. maps focus and minimising to `Resume`/`Suspend` and
  #    `SurfaceAvailable`/`SurfaceLost` through `Runtime`, clamping deltas to
  #    `max_frame`;
  # 3. updates `Viewport` and `Scene::Screen`, then advances one frame, whose
  #    `Render` phase composes the queue and submits it to the `Presenter`.
  #
  # Teardown order is fixed: the world closes (plugins release GPU objects
  # while the renderer lives), then the renderer, input callbacks and window.
  #
  # While running, the window (`Platform::GLFWHost`, `Platform::VulkanGLFWHost`,
  # `Platform::D3D12GLFWHost` or `AppKit::MetalWindow`), the concrete renderer
  # (`OpenGL::Renderer`, `Vulkan::Renderer`, `D3D12::Renderer` or
  # `Metal::Renderer`) and the `App::Presenter` are world resources, for custom
  # passes.
  #
  # The window's mode, size, vsync and minimum size live in the `App::Window`
  # resource and follow `Garnet::Settings#display` when the World has
  # settings (see `App::Window`). Set `Input::Devices#pointer_lock = true` to
  # hide and hold the pointer for mouse look; `Mouse#delta` keeps reporting
  # relative movement.
  #
  # Backends: OpenGL by default. Compile with `-Dgarnet_vulkan`, `-Dgarnet_d3d12`
  # or `-Dgarnet_metal` (or the `garnet` CLI's `-Dgarnet_backend_vulkan` /
  # `-Dgarnet_backend_d3d12` / `-Dgarnet_backend_metal`) to include Vulkan,
  # Direct3D 12 or AppKit Metal and make it the default; `backend:` selects
  # among the compiled ones. `-Dgarnet_no_gl` omits OpenGL.
  class Desktop
    include Garnet::Plugin

    # A windowing and GPU backend.
    enum Backend
      OpenGL
      Vulkan
      Metal
      D3D12

      def d3d12? : Bool
        self == D3D12
      end
    end

    # Backend used when none is given.
    DEFAULT_BACKEND = {% if (flag?(:garnet_metal) || flag?(:garnet_backend_metal)) %}Backend::Metal{% elsif (flag?(:garnet_d3d12) || flag?(:garnet_backend_d3d12)) %}Backend::D3D12{% elsif (flag?(:garnet_vulkan) || flag?(:garnet_backend_vulkan)) %}Backend::Vulkan{% else %}Backend::OpenGL{% end %}

    # Reports whether a unified `Garnet::Platform::Window` host was selected at
    # compile time (`-Dgarnet_host_appkit`, `-Dgarnet_host_win32`,
    # `-Dgarnet_host_wayland`, `-Dgarnet_host_sdl3`, or `-Dgarnet_host_platform`).
    def self.platform_host_enabled? : Bool
      {{ (flag?(:garnet_host_appkit) && flag?(:darwin)) ||
           (flag?(:garnet_host_win32) && flag?(:win32)) ||
           (flag?(:garnet_host_wayland) && flag?(:linux)) ||
           flag?(:garnet_host_sdl3) ||
           flag?(:garnet_host_platform) }}
    end

    # Opens a desktop window through whichever `garnet-platform-*` host shard
    # was compiled in (`appkit`, `win32`, `wayland`, `sdl3`, or `glfw`).
    def self.open_platform_window(options : Platform::WindowOptions, &)
      {% if flag?(:garnet_host_appkit) && flag?(:darwin) %}
        Platform::AppKitHost.open(options) { |window| yield window }
      {% elsif flag?(:garnet_host_win32) && flag?(:win32) %}
        Platform::Win32Host.open(options) { |window| yield window }
      {% elsif flag?(:garnet_host_wayland) && flag?(:linux) %}
        Platform::WaylandHost.open(options) { |window| yield window }
      {% elsif flag?(:garnet_host_sdl3) %}
        Platform::SDL3Host.open(options) { |window| yield window }
      {% elsif flag?(:garnet_host_platform) %}
        Platform::GLFWPlatformHost.open(options) { |window| yield window }
      {% else %}
        raise Error.new("No garnet-platform-* host compiled in; build with -Dgarnet_host_appkit / -Dgarnet_host_win32 / -Dgarnet_host_wayland / -Dgarnet_host_sdl3 / -Dgarnet_host_platform")
      {% end %}
    end

    # Reports whether *backend* was compiled in.
    def self.available?(backend : Backend) : Bool
      case backend
      in .open_gl?      then {{ !flag?(:garnet_no_gl) }}
      in .vulkan?       then {{ (flag?(:garnet_vulkan) || flag?(:garnet_backend_vulkan)) }}
      in .metal?        then {{ (flag?(:garnet_metal) || flag?(:garnet_backend_metal)) && flag?(:darwin) }}
      in Backend::D3D12 then {{ (flag?(:garnet_d3d12) || flag?(:garnet_backend_d3d12)) && flag?(:win32) }}
      end
    end

    getter title : String
    getter width : Int32
    getter height : Int32
    getter backend : Backend
    getter? vsync : Bool
    # Whether frames are submitted on a render thread.
    getter? pipelined : Bool
    # Whether the native OS titlebar is merged into the window content area.
    getter? unified_titlebar : Bool
    # Logical height of the merged titlebar / toolbar area in points.
    getter titlebar_height : Int32
    # Optional explicit OS chrome appearance (`true` = dark, `false` = light).
    getter dark_appearance : Bool?
    # The viewport installed by this plugin.
    getter viewport : Viewport
    @visible : Bool?

    # *pipelined* submits frames on a dedicated render thread one frame
    # behind the World (`PipelinedPresenter`, see `docs/threading.md`). It
    # needs Metal or Vulkan and `-Dpreview_mt -Dexecution_context`; without
    # the flags it runs inline, as if off. OpenGL raises, because its context
    # stays on the main thread. While pipelined, the concrete renderer is not
    # a world resource (it belongs to the render thread); use the
    # `App::Presenter` resource instead.
    #
    # *gc_policy*, when given, is installed as a plugin so Boehm collects at the
    # frame boundary (see `Garnet::GCPolicy` and `docs/gc.md`); without it the
    # collector behaves as before.
    #
    # *render_scale* sizes the render target relative to the framebuffer, or
    # to window points with *render_scale_base* `Points` (see `Viewport`).
    # *virtual_size* fixes the logical resolution and letterboxes it;
    # *integer_scaling* restricts that scale to whole multiples. *visible*
    # defaults to shown unless a capture asks for a hidden window.
    #
    # *width*, *height*, *vsync*, *min_size* and *window_mode* seed the
    # `App::Window` resource. With *display_settings* (the default) and a
    # `Garnet::Settings` resource, `Settings#display` overrides them at
    # startup and whenever it changes.
    def initialize(@title : String = "Garnet", @width : Int32 = 960, @height : Int32 = 540, *,
                   @backend : Backend = DEFAULT_BACKEND, visible : Bool? = nil, @vsync : Bool = true,
                   render_scale : Float32 = 1_f32, virtual_size : Tuple(Int32, Int32)? = nil,
                   integer_scaling : Bool = false, @clear_color : Color? = nil,
                   @max_frame : Time::Span = 100.milliseconds, @pause_when_unfocused : Bool = true,
                   @capture_from_env : Bool = true, @gc_policy : GCPolicy? = nil, @pipelined : Bool = false,
                   min_size : Tuple(Int32, Int32)? = nil, window_mode : Window::Mode = Window::Mode::Windowed,
                   render_scale_base : Viewport::ScaleBase = Viewport::ScaleBase::Framebuffer,
                   @display_settings : Bool = true, @unified_titlebar : Bool = false,
                   @titlebar_height : Int32 = 44, @dark_appearance : Bool? = nil)
      raise ArgumentError.new("Window size must be positive") unless @width > 0 && @height > 0
      @visible = visible
      @viewport = Viewport.new(virtual_size, render_scale, integer_scaling, render_scale_base)
      @window = Window.new(@width, @height, mode: window_mode, vsync: @vsync, min_size: min_size,
        unified_titlebar: @unified_titlebar, titlebar_height: @titlebar_height, dark_appearance: @dark_appearance)
    end

    # The window resource installed by this plugin.
    getter window : Window
    @settings_link : Schedule::Registration? = nil

    def build(world : World) : Nil
      unless Desktop.available?(@backend)
        raise Error.new("#{@backend} backend is not compiled in; build with -Dgarnet_#{@backend.to_s.downcase.sub("opengl", "gl")}")
      end
      if @pipelined && @backend.open_gl?
        raise Error.new("App::Desktop pipelined: true needs the Metal, Vulkan or D3D12 backend. OpenGL keeps its context on the main thread, so submission can't move to a render thread; drop pipelined: or build with -Dgarnet_metal / -Dgarnet_vulkan / -Dgarnet_d3d12")
      end
      world.require_plugin(Input::Plugin)
      world.resource(Scene::Screen) { Scene::Screen.new }
      queue = world.resource(Scene::RenderQueue) { Scene::RenderQueue.new }
      @clear_color.try { |color| queue.clear_color = color }
      world.add_resource(@viewport)
      world.add_resource(@window)
      # Cameras, transforms, sprite animation and world extraction.
      world.require_plugin(Scene::Plugin)
      world.require_plugin(Rendering)
      @gc_policy.try { |gc| world.add_plugin(gc) unless world.plugin?(GCPolicy) }
      if @capture_from_env && !world.plugin?(Capture)
        Capture.from_env.try { |capture| world.add_plugin(capture) }
      end
      policy = world.resource(FramePolicy) { FramePolicy.new }
      policy.max_frame = @max_frame
      policy.pause_when_unfocused = pause_when_unfocused?(world)
      world.driver = DesktopDriver.new(self)
    end

    # Whether frames pause while the window is unfocused: the
    # *pause_when_unfocused* option, except that a running `Capture` never
    # pauses. A capture launched from a terminal may never get focus, and a
    # hidden one can't. Plugin order doesn't matter: the driver checks again
    # when it starts.
    def pause_when_unfocused?(world : World) : Bool
      @pause_when_unfocused && !world.plugin?(Capture)
    end

    # Copies `Garnet::Settings#display` into `#window` now and after every
    # display change, when *display_settings* is on and the World has
    # settings. `DesktopDriver` calls it before opening the window, so the
    # window opens at the stored size whatever the plugin order.
    def follow_settings(world : World) : Nil
      return unless @display_settings && @settings_link.nil?
      {% if Garnet.has_constant?(:Settings) %}
        settings = world.resource?(Garnet::Settings) || return
        window = @window
        sync = -> do
          display = settings.display
          window.mode = Window::Mode.new(display.window_mode.value)
          window.size = {display.width, display.height}
          window.vsync = display.vsync
          window.monitor = display.monitor
          world.resource(FramePolicy) { FramePolicy.new }.max_fps = display.max_fps
          nil
        end
        sync.call
        @settings_link = settings.on_change { |section| sync.call if section.display? }
      {% end %}
    end

    def close(world : World) : Nil
      @settings_link.try &.close
      @settings_link = nil
      world.remove_resource(Window) if world.resource?(Window).same?(@window)
    end

    # Whether the window should be shown, given the installed capture.
    def visible?(world : World) : Bool
      @visible.nil? ? !world.plugin?(Capture).try(&.hidden?) : @visible.not_nil!
    end
  end

  # Opens the `Desktop` window and runs a `HostDriver` inside it.
  class DesktopDriver
    include Garnet::Driver

    def initialize(@app : Desktop)
    end

    def run(world : World) : Nil
      app = @app
      # A Capture added after App::Desktop built (or one whose own build
      # left focus pausing on, such as a real-time capture) still runs
      # unfocused.
      world.resource(FramePolicy).pause_when_unfocused = false unless app.pause_when_unfocused?(world)
      app.follow_settings(world)
      visible = app.visible?(world)
      width, height = app.window.size
      case app.backend
      in .open_gl?
        {% unless flag?(:garnet_no_gl) %}
          {% if (flag?(:garnet_host_appkit) && flag?(:darwin)) || (flag?(:garnet_host_win32) && flag?(:win32)) || (flag?(:garnet_host_wayland) && flag?(:linux)) || flag?(:garnet_host_sdl3) || flag?(:garnet_host_platform) %}
            options = Platform::WindowOptions.new(
              width: width,
              height: height,
              title: app.title,
              visible: visible,
              graphics_api: Platform::GraphicsAPI::OpenGL,
              vsync: app.window.vsync?,
              min_size: app.window.min_size,
              unified_titlebar: app.unified_titlebar?,
              titlebar_height: app.titlebar_height,
              dark_appearance: app.dark_appearance,
            )
            Desktop.open_platform_window(options) do |platform_window|
              platform_window.make_gl_context_current
              renderer = OpenGL::Renderer.new
              drive(world, PlatformWindow.new(platform_window, world), PlatformGLPresenter.new(platform_window, renderer), platform_window, renderer)
            end
          {% else %}
            Platform::GLFWHost.open(width, height, app.title, visible: visible) do |host|
              vsync = ->(on : Bool) { ::GLFW.swap_interval(on ? 1 : 0); nil }
              renderer = OpenGL::Renderer.new
              drive(world, GLFWWindow.new(host.window, world, vsync), GLPresenter.new(host, renderer), host, renderer)
            end
          {% end %}
        {% end %}
      in .vulkan?
        {% if (flag?(:garnet_vulkan) || flag?(:garnet_backend_vulkan)) %}
          Platform::VulkanGLFWHost.open(width, height, app.title, visible: visible, renderer: !app.pipelined?) do |host|
            vsync = ->(on : Bool) { host.vsync = on; nil }
            if app.pipelined?
              # The renderer (device, queue, swapchain) is created on and
              # owned by the render thread; GLFW stays on main.
              presenter = PipelinedPresenter.new(-> { host.create_renderer; VulkanPresenter.new(host, owns_renderer: true).as(Presenter) })
              drive(world, GLFWWindow.new(host.window, world, vsync), presenter, host, nil)
            else
              drive(world, GLFWWindow.new(host.window, world, vsync), VulkanPresenter.new(host), host, host.renderer)
            end
          end
        {% end %}
      in .metal?
        {% if (flag?(:garnet_metal) || flag?(:garnet_backend_metal)) %}
          # Ordering a window out after opening it has already made the
          # app active. Hidden captures must never take the player's focus.
          AppKit::MetalWindow.open(width, height, app.title, visible: false) do |window|
            if app.unified_titlebar?
              window.configure_unified_titlebar(app.titlebar_height.to_f64)
              app.window.titlebar_insets = app.titlebar_height >= 48 ? {98, 0} : {84, 0}
            end
            if !(dark = app.dark_appearance).nil?
              window.dark_appearance = dark
            end
            window.visible = true if visible
            parallel_decode = ->(count : Int32, body : Proc(Int32, Nil)) do
              Garnet::Jobs.shared.parallel_for(count, chunk_size: 1) do |range, _|
                range.each { |idx| body.call(idx) }
              end
            end
            if app.pipelined?
              presenter = PipelinedPresenter.new(-> {
                r = Metal::Renderer.new
                r.parallel_for = parallel_decode
                MetalPresenter.new(window, r, render_thread: true).as(Presenter)
              })
              drive(world, AppKitWindow.new(window, world, presenter), presenter, window, nil)
            else
              renderer = Metal::Renderer.new
              renderer.parallel_for = parallel_decode
              drive(world, AppKitWindow.new(window, world), MetalPresenter.new(window, renderer), window, renderer)
            end
          end
        {% end %}
      in Desktop::Backend::D3D12
        {% if (flag?(:garnet_d3d12) || flag?(:garnet_backend_d3d12)) %}
          Platform::D3D12GLFWHost.open(width, height, app.title, visible: visible, renderer: !app.pipelined?) do |host|
            vsync = ->(on : Bool) { host.vsync = on; nil }
            if app.pipelined?
              # The renderer (device, queue, swapchain) is created on and
              # owned by the render thread; GLFW stays on main.
              presenter = PipelinedPresenter.new(-> { host.create_renderer; D3D12Presenter.new(host, owns_renderer: true).as(Presenter) })
              drive(world, GLFWWindow.new(host.window, world, vsync), presenter, host, nil)
            else
              drive(world, GLFWWindow.new(host.window, world, vsync), D3D12Presenter.new(host), host, host.renderer)
            end
          end
        {% end %}
      end
    end

    private def drive(world : World, window : W, presenter : Presenter, host : H, renderer : R) : Nil forall W, H, R
      world.add_resource(host)
      {% unless R == Nil %}
        world.add_resource(renderer)
      {% end %}
      world.add_resource(presenter.as(Presenter))
      {% if flag?(:garnet_profile) %}
        # A pipelined renderer lives on the render thread, which publishes
        # its passes to the recorder through a `RenderProfile::PassFeed`.
        {% if R == Nil %}
          RenderProfile.install(world, presenter)
        {% else %}
          RenderProfile.install(world, renderer)
        {% end %}
      {% end %}
      begin
        HostDriver.new(window).run(world)
      ensure
        presenter.request_abort
        {% if (flag?(:garnet_metal) || flag?(:garnet_backend_metal)) %}
          host.visible = false if host.is_a?(AppKit::MetalWindow) && !host.closed?
        {% end %}
        begin
          world.close
        ensure
          world.remove_resource(Presenter)
          {% unless R == Nil %}
            world.remove_resource(R)
          {% end %}
          world.remove_resource(H)
          # A pipelined presenter drains the last frame, closes the renderer
          # on the render thread and joins it before the window goes away.
          presenter.close
          window.close
        end
      end
    end
  end

  # A host adapter that releases its native hooks on `#close`.
  module Closable
    abstract def close : Nil
  end

  # Updates `Viewport` and `Scene::Screen` for a window before a frame.
  module WindowMetrics
    {% if flag?(:darwin) && !flag?(:ios) %}
      @accessibility : Platform::MacAccessibility?
    {% end %}

    @last_text_rect : Tuple(Int32, Int32, Int32, Int32)?

    # Invert Viewport#to_logical. The native text service expects window
    # points even when the UI is letterboxed or rendered off screen at 2x.
    private def sync_text_input(world : World) : Nil
      {% if Garnet.has_constant?("UI") && Garnet::UI.has_constant?("Plugin") %}
        bounds = world.plugin?(Garnet::UI::Plugin).try &.router.text_input_rect
        viewport = world.resource(Viewport)
        rect = if bounds && viewport.target_width > 0 && viewport.target_height > 0
                 sx = viewport.window_width / viewport.target_width
                 sy = viewport.window_height / viewport.target_height
                 {
                   ((viewport.offset_x + bounds.x * viewport.scale) * sx).round.to_i,
                   ((viewport.offset_y + bounds.y * viewport.scale) * sy).round.to_i,
                   {(bounds.width * viewport.scale * sx).round.to_i, 1}.max,
                   {(bounds.height * viewport.scale * sy).round.to_i, 1}.max,
                 }
               end
        return if rect == @last_text_rect
        @window.text_input_rect = rect
        @last_text_rect = rect
      {% end %}
    end

    # The desktop entry point also supports games built without garnet-ui.
    private def present_accessibility(world : World, &)
      {% if flag?(:darwin) && !flag?(:ios) && Garnet.has_constant?("UI") && Garnet::UI.has_constant?("Plugin") %}
        ui = world.plugin?(Garnet::UI::Plugin)
        viewport = world.resource(Viewport)
        width, height = viewport.target_width, viewport.target_height
        unless ui && width > 0 && height > 0
          @accessibility.try &.present(nil)
          return
        end
        bridge = @accessibility ||= Platform::MacAccessibility.new(yield)
        if viewport.letterboxed?
          bridge.present(ui.frame, {viewport.offset_x / width, viewport.offset_y / height,
                                    viewport.logical_width * viewport.scale / width,
                                    viewport.logical_height * viewport.scale / height})
        else
          bridge.present(ui.frame)
        end
      {% end %}
    end

    private def close_accessibility : Nil
      {% if flag?(:darwin) && !flag?(:ios) %}
        @accessibility.try &.close
        @accessibility = nil
      {% end %}
    end

    private def update_metrics(world : World, points : Tuple(Number, Number), pixels : Tuple(Int32, Int32)) : Nil
      viewport = world.resource(Viewport)
      viewport.update(points[0], points[1], pixels[0], pixels[1])
      viewport.apply(world.resource(Scene::Screen))
      {% if flag?(:darwin) && !flag?(:ios) && Garnet.has_constant?("UI") && Garnet::UI.has_constant?("Plugin") %}
        if bridge = @accessibility
          world.plugin?(Garnet::UI::Plugin).try { |ui| bridge.dispatch(ui.router) }
        end
      {% end %}
    end
  end

  {% unless flag?(:garnet_no_gl) && !flag?(:garnet_vulkan) && !flag?(:garnet_backend_vulkan) && !flag?(:garnet_d3d12) && !flag?(:garnet_backend_d3d12) %}
    # `Host` adapter for any GLFW window (OpenGL or Vulkan).
    #
    # Before each frame it applies `App::Window` changes (mode, size, minimum
    # size and, given a *vsync* hook, vsync); after it, the cursor shape and
    # `Input::Devices#pointer_lock?`.
    class GLFWWindow
      include Host
      include Closable
      include WindowMetrics
      @input : Platform::GLFWInput
      @display : Platform::GLFWDisplay
      @applied : UInt64? = nil
      @vsync_applied : Bool? = nil
      @min_size_applied : Tuple(Int32, Int32)? = nil
      @live_resize : Proc(Nil)? = nil
      @in_live_resize = false
      @last_live_fb : Tuple(Int32, Int32)? = nil

      def initialize(@window : ::GLFW::Window, world : World, @vsync : Proc(Bool, Nil)? = nil)
        viewport = world.resource(Viewport)
        @input = Platform::GLFWInput.new(@window, world.resource(Input::Devices),
          ->(x : Float64, y : Float64) { viewport.to_logical(x, y) })
        @display = Platform::GLFWDisplay.new(@window)
      end

      def poll : Nil
        ::GLFW.poll_events
        @input.poll_gamepads
      end

      def close_requested? : Bool
        @window.should_close?
      end

      def focused? : Bool
        @window.attribute(::GLFW::WindowHint::Focused) != 0
      end

      def drawable? : Bool
        return false if @window.attribute(::GLFW::WindowHint::Iconified) != 0
        width, height = @window.framebuffer_size
        width > 0 && height > 0
      end

      def wait(timeout : Time::Span) : Nil
        ::GLFW.wait_events(timeout.total_seconds)
      end

      def before_frame(world : World) : Nil
        world.resource?(Window).try { |window| apply(window) }
        update_metrics(world, @window.size, @window.framebuffer_size)
      end

      def after_frame(world : World) : Nil
        present_accessibility(world) { @window.cocoa_window }
        @input.sync_cursor
        @input.sync_haptics
      end

      def on_live_resize(&block : -> Nil) : Nil
        @live_resize = block
        fire = ->(from_size : Bool) do
          return if @in_live_resize || @window.closed? || @window.should_close?
          fb = @window.framebuffer_size
          return if !from_size && @last_live_fb == fb
          @last_live_fb = fb
          @in_live_resize = true
          begin
            @live_resize.try &.call
          ensure
            @in_live_resize = false
          end
        end
        @window.on_framebuffer_size(immediate: true) { |_w, _h| fire.call(true) }
        @window.on_refresh(immediate: true) { fire.call(false) }
      end

      def clear_live_resize : Nil
        @live_resize = nil
        @last_live_fb = nil
        return if @window.closed?
        @window.clear_refresh_callback
        @window.clear_framebuffer_size_callback
      end

      def close : Nil
        close_accessibility
        clear_live_resize
        @input.close
      end

      # Applies *window* if it changed since the last call. A platform refusal
      # (no monitor, say) is reported once on STDERR and the frame goes on.
      def apply(window : Window) : Nil
        return if @applied == window.revision
        @applied = window.revision
        if (hook = @vsync) && @vsync_applied != window.vsync?
          hook.call(window.vsync?)
          @vsync_applied = window.vsync?
        end
        if @min_size_applied != window.min_size
          @display.min_size = window.min_size
          @min_size_applied = window.min_size
        end
        @display.apply(Platform::GLFWDisplay::Mode.new(window.mode.value), window.width, window.height, window.monitor,
          fullscreen_size: window.fullscreen_size)
        if window.take_pending_maximize?
          if @window.attribute(::GLFW::WindowHint::Maximized) != 0
            @window.restore
          else
            @window.maximize
          end
        end
        @window.iconify if window.take_pending_minimize?
        window.take_pending_drag?
      rescue ex : ::GLFW::Error
        STDERR.puts "App::Window: could not apply #{window.mode} #{window.width}x#{window.height}: #{ex.message}"
      end
    end
  {% end %}

  {% unless flag?(:garnet_no_gl) %}
    # Submits frames to OpenGL and swaps the GLFW window's buffers.
    #
    # Thread affinity: the GL context is current on the thread that opened the
    # window (the process main thread on macOS), so submission must stay there.
    class GLPresenter < Presenter
      getter renderer : OpenGL::Renderer
      @last : Graphics::Texture?

      def initialize(@host : Platform::GLFWHost, @renderer : OpenGL::Renderer)
      end

      def submit(frame : Frame) : Nil
        @renderer.with_frame_targets do
          texture = @renderer.render(frame.drawing, Graphics::RenderTarget.new(frame.width, frame.height))
          @renderer.present(texture, frame.present_width, frame.present_height)
          @host.swap_buffers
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

  {% if (flag?(:garnet_vulkan) || flag?(:garnet_backend_vulkan)) %}
    # Submits frames to Vulkan and presents to the GLFW surface.
    #
    # Thread affinity: Vulkan queues may be used from another thread, but GLFW
    # event polling and the swapchain's window stay on the main thread.
    class VulkanPresenter < Presenter
      @last : Graphics::Texture?

      # With *owns_renderer*, `#close` closes the host's renderer (a render
      # thread created it); otherwise the host closes it when its block exits.
      def initialize(@host : Platform::VulkanGLFWHost, *, @owns_renderer : Bool = false)
      end

      def submit(frame : Frame) : Nil
        renderer = @host.renderer
        texture = renderer.render(frame.drawing, Graphics::RenderTarget.new(frame.width, frame.height))
        # The frame carries the framebuffer size, so no window call is needed
        # here and this also works on a render thread.
        renderer.present(texture, frame.present_width, frame.present_height)
        renderer.collect
        @last = texture
      end

      def readback : Graphics::Image?
        @last.try { |texture| @host.renderer.readback(texture) }
      end

      def render_to_image(drawing : Graphics::Drawing, width : Int32, height : Int32) : Graphics::Image?
        renderer = @host.renderer
        texture = renderer.render(drawing, Graphics::RenderTarget.new(width, height))
        renderer.readback(texture)
      end

      def close : Nil
        @last = nil
        @host.close_renderer if @owns_renderer
      end

      protected def cache : Graphics::ResidentCache?
        @host.renderer?
      end
    end
  {% end %}

  {% if (flag?(:garnet_d3d12) || flag?(:garnet_backend_d3d12)) %}
    # Submits frames to Direct3D 12 and presents to the GLFW DXGI swapchain.
    #
    # Thread affinity: Direct3D 12 queues may be used from another thread, but
    # GLFW event polling and the swapchain's window stay on the main thread.
    class D3D12Presenter < Presenter
      @last : Graphics::Texture?

      # With *owns_renderer*, `#close` closes the host's renderer (a render
      # thread created it); otherwise the host closes it when its block exits.
      def initialize(@host : Platform::D3D12GLFWHost, *, @owns_renderer : Bool = false)
      end

      def submit(frame : Frame) : Nil
        renderer = @host.renderer
        texture = renderer.render(frame.drawing, Graphics::RenderTarget.new(frame.width, frame.height))
        # The frame carries the framebuffer size, so no window call is needed
        # here and this also works on a render thread.
        renderer.present(texture, frame.present_width, frame.present_height)
        renderer.collect
        @last = texture
      end

      def readback : Graphics::Image?
        @last.try { |texture| @host.renderer.readback(texture) }
      end

      def render_to_image(drawing : Graphics::Drawing, width : Int32, height : Int32) : Graphics::Image?
        renderer = @host.renderer
        texture = renderer.render(drawing, Graphics::RenderTarget.new(width, height))
        renderer.readback(texture)
      end

      def close : Nil
        @last = nil
        @host.close_renderer if @owns_renderer
      end

      protected def cache : Graphics::ResidentCache?
        @host.renderer?
      end
    end
  {% end %}

  {% if (flag?(:garnet_metal) || flag?(:garnet_backend_metal)) %}
    # Submits frames to Metal and presents them in the AppKit window.
    #
    # Thread affinity: AppKit presentation and event polling must run on the
    # process main thread; Metal encoding itself is thread-agnostic.
    class MetalPresenter < Presenter
      @last : Graphics::Texture?

      # With *render_thread*, presentation skips AppKit's main-thread check
      # (only the `CAMetalLayer` is used) and waits for the GPU inside
      # `GC_do_blocking`, so a collection on the World thread neither waits
      # for nor suspends the render thread while it is parked on the GPU.
      def initialize(@window : AppKit::MetalWindow, @renderer : Metal::Renderer, *, @render_thread : Bool = false)
      end

      def submit(frame : Frame) : Nil
        @renderer.with_frame_targets do
          texture = @renderer.render(frame.drawing, Graphics::RenderTarget.new(frame.width, frame.height))
          return if @renderer.aborted?
          handle = texture.to_gpu(@renderer).handle.handle
          queue = @renderer.command_queue_handle
          if @render_thread
            window = @window
            raw = handle.handle
            presented = false
            GCRuntime.blocking { presented = window.present_from_render_thread(raw, queue) }
            raise Error.new("Metal presentation failed: #{window.present_error}") unless presented
          else
            @window.present(handle, queue)
          end
          @last = texture
        end
        @renderer.collect
      rescue Metal::AbortedError
        nil
      end

      def request_abort : Nil
        @renderer.request_abort
      end

      protected def cache : Graphics::ResidentCache?
        @renderer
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
    end

    # `Host` adapter for `AppKit::MetalWindow`, mapping its events to
    # `Input::Devices`.
    class AppKitWindow
      include Host
      include Closable
      include WindowMetrics

      private class Pasteboard < Input::Clipboard
        def text : String?
          AppKit.clipboard
        end

        def text=(value : String)
          AppKit.clipboard = value
        end
      end

      @devices : Input::Devices
      @viewport : Viewport
      @applied : UInt64? = nil
      @vsync_applied : Bool? = nil
      @min_size_applied : Tuple(Int32, Int32)? = nil
      @size_applied : Tuple(Int32, Int32)? = nil
      @mode_applied = Window::Mode::Windowed
      @dark_applied : Bool? = nil
      @cursor_applied : Input::Cursor? = nil
      @locked = false
      # Pointer position in points; while locked, a virtual position moved
      # by the raw deltas.
      @point_x = 0.0
      @point_y = 0.0

      def initialize(@window : AppKit::MetalWindow, world : World, @presenter : Presenter? = nil)
        @devices = world.resource(Input::Devices)
        @viewport = world.resource(Viewport)
        @devices.clipboard = Pasteboard.new
      end

      # Applies *window* if it changed since the last call. Native full
      # screen uses the window's own screen; `Window#monitor` is ignored.
      def apply(window : Window) : Nil
        return if @applied == window.revision
        @applied = window.revision
        if @vsync_applied != window.vsync?
          @window.vsync = window.vsync?
          @vsync_applied = window.vsync?
        end
        if @min_size_applied != window.min_size
          @window.min_size = window.min_size
          @min_size_applied = window.min_size
        end
        if @mode_applied != window.mode
          @window.mode = AppKit::MetalWindow::Mode.new(window.mode.value)
          @mode_applied = window.mode
        end
        if !(dark = window.dark_appearance).nil? && dark != @dark_applied
          @window.dark_appearance = dark
          @dark_applied = dark
        end
        @window.zoom if window.take_pending_maximize?
        @window.minimize if window.take_pending_minimize?
        @window.begin_drag if window.take_pending_drag?
        if window.mode.windowed? && @size_applied != window.size
          @window.size = window.size
          @size_applied = window.size
        end
      end

      def after_frame(world : World) : Nil
        sync_text_input(world)
        present_accessibility(world) { @window.ns_window }
        cursor = @devices.cursor
        if cursor != @cursor_applied
          @window.cursor_shape = cursor.value
          @cursor_applied = cursor
        end
        lock = @devices.pointer_lock?
        return if lock == @locked
        @locked = lock
        @window.pointer_lock = lock
        # The first movement after a change reports no delta.
        @devices.mouse_leave
      end

      def poll : Nil
        @window.poll_events
        @window.each_event { |event| feed(event) }
        @devices.poll_gamepads(Platform::MacGamepads.samples)
      end

      def close_requested? : Bool
        @window.close_requested?
      end

      def focused? : Bool
        @window.focused?
      end

      def drawable? : Bool
        return false if @window.iconified?
        width, height = @window.framebuffer_size
        width > 0 && height > 0
      end

      def wait(timeout : Time::Span) : Nil
        @window.wait_events(timeout)
      end

      def before_frame(world : World) : Nil
        world.resource?(Window).try { |window| apply(window) }
        update_metrics(world, @window.logical_size, @window.framebuffer_size)
      end

      def on_live_resize(&block : -> Nil) : Nil
        @window.on_live_resize do
          @presenter.try &.flush
          @window.begin_live_resize_frame
          begin
            block.call
            @presenter.try &.flush
          ensure
            @window.end_live_resize_frame
          end
        end
      end

      def clear_live_resize : Nil
        @window.clear_live_resize
      end

      def close : Nil
        close_accessibility
        @window.text_input_rect = nil if @last_text_rect && !@window.closed?
        clear_live_resize
        @window.pointer_lock = false if @locked
        @devices.clipboard = nil
      end

      private def feed(event : AppKit::Event) : Nil
        modifiers = Input::Modifiers.new(event.modifiers.value)
        case event.kind
        in .key_down?, .key_up?, .key_repeat?
          transition = event.kind.key_down? ? Input::Transition::Press : event.kind.key_up? ? Input::Transition::Release : Input::Transition::Repeat
          @devices.key(AppKitWindow.key(event.key_code), transition, modifiers)
        in .mouse_down?, .mouse_up?
          point(event)
          button = case event.button
                   when 0 then Input::MouseButton::Left
                   when 1 then Input::MouseButton::Right
                   when 2 then Input::MouseButton::Middle
                   else        Input::MouseButton.from_value?(event.button) || return
                   end
          @devices.mouse_button(button, event.kind.mouse_down? ? Input::Transition::Press : Input::Transition::Release, modifiers,
            AppKitWindow.pointer(event))
        in .mouse_move? then point(event)
        in .scroll?     then @devices.scroll(event.dx, event.dy)
        in .text?
          if preview = event.preedit
            @devices.text_preedit(preview)
          else
            event.character.try { |character| @devices.text(character) }
          end
        in .focus_in?   then @devices.focus(true)
        in .focus_out?  then @devices.focus(false)
        in .mouse_exit? then @devices.mouse_leave
        end
      end

      private def point(event : AppKit::Event) : Nil
        if @locked && event.kind.mouse_move?
          @point_x += event.dx
          @point_y += event.dy
        elsif !@locked
          @point_x, @point_y = event.x, event.y
        end
        x, y = @viewport.to_logical(@point_x, @point_y)
        @devices.mouse_move(x, y, AppKitWindow.pointer(event))
      end

      # The pointing device behind a mouse event: `Input::PointerInfo::MOUSE`
      # for a mouse (`Input::Devices` fills in its pressure), or a tablet
      # pen's or eraser's pressure, tilt and proximity.
      def self.pointer(event : AppKit::Event) : Input::PointerInfo
        case event.pointer_type
        in .pen?, .eraser?
          Input::PointerInfo.pen(event.pressure, event.tilt_x, event.tilt_y,
            eraser: event.pointer_type.eraser?, in_range: event.in_range)
        in .touch? then Input::PointerInfo::TOUCH
        in .mouse? then Input::PointerInfo::MOUSE
        end
      end

      # Maps a macOS virtual key code (`kVK_*`) to a neutral key.
      def self.key(code : Int32) : Input::Key
        KEYS[code]? || Input::Key::Unknown
      end

      private KEYS = {
        0x00 => Input::Key::A, 0x01 => Input::Key::S, 0x02 => Input::Key::D, 0x03 => Input::Key::F,
        0x04 => Input::Key::H, 0x05 => Input::Key::G, 0x06 => Input::Key::Z, 0x07 => Input::Key::X,
        0x08 => Input::Key::C, 0x09 => Input::Key::V, 0x0B => Input::Key::B, 0x0C => Input::Key::Q,
        0x0D => Input::Key::W, 0x0E => Input::Key::E, 0x0F => Input::Key::R, 0x10 => Input::Key::Y,
        0x11 => Input::Key::T, 0x12 => Input::Key::Num1, 0x13 => Input::Key::Num2, 0x14 => Input::Key::Num3,
        0x15 => Input::Key::Num4, 0x16 => Input::Key::Num6, 0x17 => Input::Key::Num5, 0x18 => Input::Key::Equal,
        0x19 => Input::Key::Num9, 0x1A => Input::Key::Num7, 0x1B => Input::Key::Minus, 0x1C => Input::Key::Num8,
        0x1D => Input::Key::Num0, 0x1E => Input::Key::RightBracket, 0x1F => Input::Key::O, 0x20 => Input::Key::U,
        0x21 => Input::Key::LeftBracket, 0x22 => Input::Key::I, 0x23 => Input::Key::P, 0x24 => Input::Key::Enter,
        0x25 => Input::Key::L, 0x26 => Input::Key::J, 0x27 => Input::Key::Apostrophe, 0x28 => Input::Key::K,
        0x29 => Input::Key::Semicolon, 0x2A => Input::Key::Backslash, 0x2B => Input::Key::Comma, 0x2C => Input::Key::Slash,
        0x2D => Input::Key::N, 0x2E => Input::Key::M, 0x2F => Input::Key::Period, 0x30 => Input::Key::Tab,
        0x31 => Input::Key::Space, 0x32 => Input::Key::GraveAccent, 0x33 => Input::Key::Backspace, 0x35 => Input::Key::Escape,
        0x36 => Input::Key::RightSuper, 0x37 => Input::Key::LeftSuper, 0x38 => Input::Key::LeftShift, 0x39 => Input::Key::CapsLock,
        0x3A => Input::Key::LeftAlt, 0x3B => Input::Key::LeftControl, 0x3C => Input::Key::RightShift, 0x3D => Input::Key::RightAlt,
        0x3E => Input::Key::RightControl, 0x41 => Input::Key::KpDecimal, 0x43 => Input::Key::KpMultiply, 0x45 => Input::Key::KpAdd,
        0x47 => Input::Key::NumLock, 0x4B => Input::Key::KpDivide, 0x4C => Input::Key::KpEnter, 0x4E => Input::Key::KpSubtract,
        0x51 => Input::Key::KpEqual, 0x52 => Input::Key::Kp0, 0x53 => Input::Key::Kp1, 0x54 => Input::Key::Kp2,
        0x55 => Input::Key::Kp3, 0x56 => Input::Key::Kp4, 0x57 => Input::Key::Kp5, 0x58 => Input::Key::Kp6,
        0x59 => Input::Key::Kp7, 0x5B => Input::Key::Kp8, 0x5C => Input::Key::Kp9, 0x60 => Input::Key::F5,
        0x61 => Input::Key::F6, 0x62 => Input::Key::F7, 0x63 => Input::Key::F3, 0x64 => Input::Key::F8,
        0x65 => Input::Key::F9, 0x67 => Input::Key::F11, 0x6D => Input::Key::F10, 0x6F => Input::Key::F12,
        0x72 => Input::Key::Insert, 0x73 => Input::Key::Home, 0x74 => Input::Key::PageUp, 0x75 => Input::Key::Delete,
        0x76 => Input::Key::F4, 0x77 => Input::Key::End, 0x78 => Input::Key::F2, 0x79 => Input::Key::PageDown,
        0x7A => Input::Key::F1, 0x7B => Input::Key::Left, 0x7C => Input::Key::Right, 0x7D => Input::Key::Down,
        0x7E => Input::Key::Up,
      }
    end
  {% end %}
end

require "./app/platform_window"
require "./default_plugins"

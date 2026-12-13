module Garnet::App
  # The desktop window's mode, size, vsync and minimum size, as a resource.
  #
  # `App::Desktop` installs one from its options and applies changes to the
  # native window before the next frame, on the main thread. When the World
  # has a `Garnet::Settings` resource (from `Garnet::Storage`), the window
  # follows `Settings#display` from startup and whenever it changes, so a
  # settings menu only edits the settings:
  #
  # ```
  # display = settings.display
  # display.window_mode = Garnet::Settings::WindowMode::Fullscreen
  # settings.display = display # the window goes full screen next frame
  #
  # world.resource(Garnet::App::Window).size = {1600, 900} # without Storage
  # ```
  #
  # Sizes are window points. Vsync applies to OpenGL and Metal; the Vulkan
  # host keeps its swapchain's present mode.
  class Window
    # How the window occupies the screen. Values match
    # `Garnet::Settings::WindowMode`.
    enum Mode
      # A decorated, resizable window of `#size`.
      Windowed
      # Exclusive full screen at the monitor's current video mode.
      Fullscreen
      # An undecorated window covering the monitor.
      Borderless
    end

    getter mode : Mode
    # Windowed width and height in points.
    getter width : Int32
    # :ditto:
    getter height : Int32
    getter? vsync : Bool
    # Smallest size, in points, the user can resize the window to.
    getter min_size : Tuple(Int32, Int32)?
    # Monitor for full screen and borderless modes: an index into the
    # platform's monitor list, or 0 for the one showing the window.
    getter monitor : Int32
    # Video mode for `Mode::Fullscreen` (the closest the monitor offers), or
    # `nil` for the monitor's current mode. GLFW hosts only.
    getter fullscreen_size : Tuple(Int32, Int32)? = nil
    # Whether the native OS titlebar is merged into the window content area.
    getter? unified_titlebar : Bool
    # Logical height of the merged titlebar / toolbar area in points.
    getter titlebar_height : Int32
    # Horizontal `{left, right}` insets in logical points reserved for native OS
    # window controls in a merged titlebar (populated by the active host).
    property titlebar_insets : Tuple(Int32, Int32) = {0, 0}
    # Explicit OS chrome appearance (`true` = dark, `false` = light, `nil` = OS default).
    getter dark_appearance : Bool?
    # Increases on every effective change; hosts compare it to what they applied.
    getter revision = 0_u64

    @pending_maximize = false
    @pending_minimize = false
    @pending_drag = false

    def initialize(@width : Int32, @height : Int32, *, @mode : Mode = Mode::Windowed, @vsync : Bool = true,
                   @min_size : Tuple(Int32, Int32)? = nil, @monitor : Int32 = 0,
                   @unified_titlebar : Bool = false, @titlebar_height : Int32 = 44,
                   @dark_appearance : Bool? = nil)
      check_size(@width, @height)
      @min_size.try { |size| check_size(*size) }
    end

    # Windowed size in points.
    def size : Tuple(Int32, Int32)
      {@width, @height}
    end

    def size=(size : Tuple(Int32, Int32)) : Tuple(Int32, Int32)
      check_size(*size)
      changed unless size == {@width, @height}
      @width, @height = size
      size
    end

    def mode=(mode : Mode) : Mode
      changed unless mode == @mode
      @mode = mode
    end

    def vsync=(vsync : Bool) : Bool
      changed unless vsync == @vsync
      @vsync = vsync
    end

    def min_size=(size : Tuple(Int32, Int32)?) : Tuple(Int32, Int32)?
      size.try { |limit| check_size(*limit) }
      changed unless size == @min_size
      @min_size = size
    end

    def fullscreen_size=(size : Tuple(Int32, Int32)?) : Tuple(Int32, Int32)?
      size.try { |limit| check_size(*limit) }
      changed unless size == @fullscreen_size
      @fullscreen_size = size
    end

    def monitor=(monitor : Int32) : Int32
      changed unless monitor == @monitor
      @monitor = {monitor, 0}.max
    end

    # Reports whether the window should cover a monitor.
    def full_screen? : Bool
      !@mode.windowed?
    end

    # Sets the native OS window chrome appearance (`true` = dark, `false` = light).
    def dark_appearance=(value : Bool?) : Bool?
      changed unless value == @dark_appearance
      @dark_appearance = value
    end

    # Requests a cross-platform maximize / zoom / restore toggle before the next frame.
    def toggle_maximize : Nil
      @pending_maximize = true
      changed
    end

    # Requests minimizing / iconifying the window before the next frame.
    def minimize : Nil
      @pending_minimize = true
      changed
    end

    # Requests starting an interactive OS window drag before the next frame.
    def begin_drag : Nil
      @pending_drag = true
      changed
    end

    # :nodoc:
    def take_pending_maximize? : Bool
      return false unless @pending_maximize
      @pending_maximize = false
      true
    end

    # :nodoc:
    def take_pending_minimize? : Bool
      return false unless @pending_minimize
      @pending_minimize = false
      true
    end

    # :nodoc:
    def take_pending_drag? : Bool
      return false unless @pending_drag
      @pending_drag = false
      true
    end

    private def changed : Nil
      @revision += 1
    end

    private def check_size(width : Int32, height : Int32) : Nil
      raise ArgumentError.new("Window size must be positive, got #{width}x#{height}") unless width > 0 && height > 0
    end
  end
end

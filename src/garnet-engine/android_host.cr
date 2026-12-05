require "garnet-input"

# Bindings to the NativeActivity host in `engine/native/android/host.c`,
# which `garnet build --target android` links into `libmain.so`. The host
# calls these callbacks on the activity's app thread, which also owns the
# EGL context.
module Garnet::Android
  lib Native
    alias Lifecycle = Int32 -> Void
    alias Frame = Int32, Int32 -> Void
    alias Touch = UInt64, Int32, Float32, Float32, Int32, Float32, Float32, Float32 -> Void
    alias Key = Int32, Int32, Int32, Int32, Int32 -> Bool
    alias GamepadAxes = Int32, Float32, Float32, Float32, Float32, Float32, Float32, Float32, Float32 -> Void
    alias Motion = Float32, Float32, Float32 -> Void

    struct Callbacks
      lifecycle : Lifecycle
      frame : Frame
      touch : Touch
      key : Key
      gamepad_axes : GamepadAxes
      motion : Motion
    end

    fun main = garnet_android_main(callbacks : Callbacks*) : Int32
    fun finish = garnet_android_finish
    fun files_dir = garnet_android_files_dir : UInt8*
    fun display_scale = garnet_android_display_scale : Float32
    fun swap_interval = garnet_android_swap_interval(interval : Int32)
    fun sdk_version = garnet_android_sdk_version : Int32
    fun request_permission = garnet_android_request_permission(permission : UInt8*) : Int32
  end

  # Runs the activity's event loop until it is destroyed, calling the
  # callbacks on this thread. *frame* receives the surface size in pixels;
  # the host swaps buffers after it returns.
  def self.main(lifecycle : Native::Lifecycle, frame : Native::Frame, touch : Native::Touch, key : Native::Key,
                gamepad_axes : Native::GamepadAxes, motion : Native::Motion) : Int32
    callbacks = Native::Callbacks.new(lifecycle: lifecycle, frame: frame, touch: touch, key: key,
      gamepad_axes: gamepad_axes, motion: motion)
    Native.main(pointerof(callbacks))
  end

  # Ends the event loop after the current frame and finishes the activity.
  def self.finish : Nil
    Native.finish
  end

  # The directory the APK's game files were extracted to: the project
  # directory on device. The host also exports it as `GARNET_PROJECT` and
  # makes it the working directory.
  def self.files_dir : String
    String.new(Native.files_dir)
  end

  # Display density relative to 160 dpi, the Android equivalent of points.
  def self.display_scale : Float32
    Native.display_scale
  end

  # Waits for vertical blank between frames when *on* (the default).
  def self.vsync=(on : Bool) : Nil
    Native.swap_interval(on ? 1 : 0)
  end

  # The device's Android API level.
  def self.sdk_version : Int32
    Native.sdk_version
  end

  # The result of `.request_permission`.
  enum Permission
    # The manifest doesn't declare it (`garnet.project.json` permissions).
    Undeclared = -1
    # The system is asking the player; the result arrives later.
    Requested = 0
    # Already granted, or granted at install (below API 23).
    Granted = 1
    # A JNI call failed; logcat has details.
    Failed = -2
  end

  # Asks for the runtime permission *name* (such as
  # `"android.permission.RECORD_AUDIO"`) when the manifest declares it and
  # it isn't granted yet; the system shows its prompt over the game. The host
  # already requests `RECORD_AUDIO` at launch when the project's permissions
  # include the microphone. Call it again to learn whether it was granted.
  def self.request_permission(name : String) : Permission
    Permission.from_value?(Native.request_permission(name)) || Permission::Failed
  end

  # Android `KeyEvent` meta-state bits (`AMETA_*`).
  @[Flags]
  enum Meta : Int32
    Alt     =     0x02
    Shift   =     0x01
    Control =   0x1000
    Meta    =  0x10000
    Caps    = 0x100000
    NumLock = 0x200000
  end

  KEYS = {
    7 => Input::Key::Num0, 8 => Input::Key::Num1, 9 => Input::Key::Num2, 10 => Input::Key::Num3,
    11 => Input::Key::Num4, 12 => Input::Key::Num5, 13 => Input::Key::Num6, 14 => Input::Key::Num7,
    15 => Input::Key::Num8, 16 => Input::Key::Num9,
    19 => Input::Key::Up, 20 => Input::Key::Down, 21 => Input::Key::Left, 22 => Input::Key::Right,
    55 => Input::Key::Comma, 56 => Input::Key::Period, 57 => Input::Key::LeftAlt, 58 => Input::Key::RightAlt,
    59 => Input::Key::LeftShift, 60 => Input::Key::RightShift, 61 => Input::Key::Tab, 62 => Input::Key::Space,
    66 => Input::Key::Enter, 67 => Input::Key::Backspace, 68 => Input::Key::GraveAccent, 69 => Input::Key::Minus,
    70 => Input::Key::Equal, 71 => Input::Key::LeftBracket, 72 => Input::Key::RightBracket,
    73 => Input::Key::Backslash, 74 => Input::Key::Semicolon, 75 => Input::Key::Apostrophe, 76 => Input::Key::Slash,
    92 => Input::Key::PageUp, 93 => Input::Key::PageDown, 111 => Input::Key::Escape, 112 => Input::Key::Delete,
    113 => Input::Key::LeftControl, 114 => Input::Key::RightControl, 115 => Input::Key::CapsLock,
    116 => Input::Key::ScrollLock, 117 => Input::Key::LeftSuper, 118 => Input::Key::RightSuper,
    120 => Input::Key::PrintScreen, 121 => Input::Key::Pause, 122 => Input::Key::Home, 123 => Input::Key::End,
    124 => Input::Key::Insert, 143 => Input::Key::NumLock,
  }

  # The engine key for an Android `KeyEvent` key code (`AKEYCODE_*`), or
  # `Input::Key::Unknown`. Letters, digits, arrows (the D-pad), editing,
  # modifier, function and keypad keys map; media and system keys do not.
  def self.key(code : Int32) : Input::Key
    return Input::Key.new(Input::Key::A.value + code - 29) if 29 <= code <= 54
    return Input::Key.new(Input::Key::F1.value + code - 131) if 131 <= code <= 142
    return Input::Key.new(Input::Key::Kp0.value + code - 144) if 144 <= code <= 153
    KEYS[code]? || keypad_key(code)
  end

  private def self.keypad_key(code : Int32) : Input::Key
    case code
    when 154 then Input::Key::KpDivide
    when 155 then Input::Key::KpMultiply
    when 156 then Input::Key::KpSubtract
    when 157 then Input::Key::KpAdd
    when 158 then Input::Key::KpDecimal
    when 160 then Input::Key::KpEnter
    when 161 then Input::Key::KpEqual
    else          Input::Key::Unknown
    end
  end

  # The engine modifiers for an Android meta state.
  def self.modifiers(meta : Int32) : Input::Modifiers
    state = Meta.new(meta)
    modifiers = Input::Modifiers::None
    modifiers |= Input::Modifiers::Shift if state.shift?
    modifiers |= Input::Modifiers::Control if state.control?
    modifiers |= Input::Modifiers::Alt if state.alt?
    modifiers |= Input::Modifiers::Super if state.meta?
    modifiers |= Input::Modifiers::CapsLock if state.caps?
    modifiers |= Input::Modifiers::NumLock if state.num_lock?
    modifiers
  end

  # Android `AMOTION_EVENT_TOOL_TYPE_*` constants.
  TOOL_TYPE_STYLUS = 2
  TOOL_TYPE_ERASER = 4

  # Android `AINPUT_SOURCE_*` flags for gamepads and joysticks.
  SOURCE_DPAD     = 0x00000201
  SOURCE_GAMEPAD  = 0x00000401
  SOURCE_JOYSTICK = 0x01000010

  # Android `AKEYCODE_BUTTON_*` and D-pad codes mapped to `Input::GamepadButton`.
  GAMEPAD_BUTTONS = {
     96 => Input::GamepadButton::A,
     97 => Input::GamepadButton::B,
     99 => Input::GamepadButton::X,
    100 => Input::GamepadButton::Y,
    102 => Input::GamepadButton::LeftBumper,
    103 => Input::GamepadButton::RightBumper,
    106 => Input::GamepadButton::LeftThumb,
    107 => Input::GamepadButton::RightThumb,
    108 => Input::GamepadButton::Start,
    109 => Input::GamepadButton::Back,
    110 => Input::GamepadButton::Guide,
     19 => Input::GamepadButton::DpadUp,
     20 => Input::GamepadButton::DpadDown,
     21 => Input::GamepadButton::DpadLeft,
     22 => Input::GamepadButton::DpadRight,
  }

  # Converts an Android `AMotionEvent` pointer tool type, pressure, tilt (radians from
  # perpendicular), and orientation (azimuth radians) into `Input::PointerInfo`.
  def self.pointer_info(tool_type : Int32, pressure : Float32, tilt : Float32 = 0_f32,
                        orientation : Float32 = 0_f32) : Input::PointerInfo
    if tool_type == TOOL_TYPE_STYLUS || tool_type == TOOL_TYPE_ERASER
      # Android tilt is 0 (vertical) to pi/2 (flat); PointerInfo.tilt expects altitude (pi/2 vertical).
      altitude = (::Math::PI * 0.5 - tilt.to_f64).clamp(0.0, ::Math::PI * 0.5)
      tx, ty = Input::PointerInfo.tilt(altitude, orientation.to_f64)
      Input::PointerInfo.pen(pressure, tx, ty, eraser: tool_type == TOOL_TYPE_ERASER)
    else
      Input::PointerInfo.new(Input::PointerType::Touch, pressure.finite? ? pressure.clamp(0_f32, 1_f32) : 1_f32)
    end
  end

  # Reports whether an Android `AInputEvent` source mask belongs to a gamepad or joystick.
  def self.gamepad_source?(source : Int32) : Bool
    (source & SOURCE_GAMEPAD) == SOURCE_GAMEPAD || (source & SOURCE_JOYSTICK) == SOURCE_JOYSTICK
  end

  # Maps an Android `AKEYCODE_*` to `Input::GamepadButton`, or `nil`.
  # D-pad keys (19..22) map only when *source* indicates a gamepad/joystick.
  def self.gamepad_button(code : Int32, source : Int32 = SOURCE_GAMEPAD) : Input::GamepadButton?
    if 19 <= code <= 22
      return unless gamepad_source?(source)
    end
    GAMEPAD_BUTTONS[code]?
  end

  # Tracks per-device Android gamepad button masks and analog axes, producing
  # normalized `Input::GamepadSample` snapshots for `Input::Devices`.
  class GamepadTracker
    @buttons = {} of Int32 => UInt16
    @hat_buttons = {} of Int32 => UInt16
    @axes = {} of Int32 => StaticArray(Float32, 6)

    def key(device_id : Int32, button : Input::GamepadButton, pressed : Bool) : Input::GamepadSample
      mask = @buttons[device_id]? || 0_u16
      bit = 1_u16 << button.value
      mask = pressed ? (mask | bit) : (mask & ~bit)
      @buttons[device_id] = mask
      build_sample(device_id)
    end

    def axes(device_id : Int32, lx : Float32, ly : Float32, rx : Float32, ry : Float32,
             lt : Float32, rt : Float32, hat_x : Float32 = 0_f32, hat_y : Float32 = 0_f32) : Input::GamepadSample
      @axes[device_id] = StaticArray[
        lx.clamp(-1_f32, 1_f32),
        ly.clamp(-1_f32, 1_f32),
        rx.clamp(-1_f32, 1_f32),
        ry.clamp(-1_f32, 1_f32),
        (lt.clamp(0_f32, 1_f32) * 2_f32 - 1_f32),
        (rt.clamp(0_f32, 1_f32) * 2_f32 - 1_f32),
      ]
      hat = 0_u16
      hat |= 1_u16 << Input::GamepadButton::DpadLeft.value if hat_x < -0.5_f32
      hat |= 1_u16 << Input::GamepadButton::DpadRight.value if hat_x > 0.5_f32
      hat |= 1_u16 << Input::GamepadButton::DpadUp.value if hat_y < -0.5_f32
      hat |= 1_u16 << Input::GamepadButton::DpadDown.value if hat_y > 0.5_f32
      @hat_buttons[device_id] = hat
      build_sample(device_id)
    end

    private def build_sample(device_id : Int32) : Input::GamepadSample
      mask = (@buttons[device_id]? || 0_u16) | (@hat_buttons[device_id]? || 0_u16)
      axes = @axes[device_id]? || Input::GamepadSample::NEUTRAL.axes
      Input::GamepadSample.new(mask, axes)
    end
  end
end

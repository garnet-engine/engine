require "garnet-input"

# Bindings to the NativeActivity host in `engine/native/android/host.c`,
# which `garnet build --target android` links into `libmain.so`. The host
# calls these callbacks on the activity's app thread, which also owns the
# EGL context.
module Garnet::Android
  lib Native
    alias Lifecycle = Int32 -> Void
    alias Frame = Int32, Int32 -> Void
    alias Touch = UInt64, Int32, Float32, Float32 -> Void
    alias Key = Int32, Int32, Int32 -> Bool

    struct Callbacks
      lifecycle : Lifecycle
      frame : Frame
      touch : Touch
      key : Key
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
  def self.main(lifecycle : Native::Lifecycle, frame : Native::Frame, touch : Native::Touch, key : Native::Key) : Int32
    callbacks = Native::Callbacks.new(lifecycle: lifecycle, frame: frame, touch: touch, key: key)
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
end

require "./ios_buttons"
require "./runtime"

# The native host calls these functions on UIKit's main thread. Drawable and
# texture pointers are borrowed for the duration of the frame callback.
module Garnet::IOS
  enum TouchPhase
    Begin
    Move
    End
    Cancel
  end

  lib Native
    alias Lifecycle = Int32 -> Void
    alias Frame = Int32, Int32, Void*, Void* -> Void
    alias Touch = UInt64, Int32, Float32, Float32 -> Void
    alias Controller = Int32, Bool, UInt32, Float32, Float32 -> Void

    alias Gamepad = Int32, Bool, UInt16, Float32* -> Void
    alias Motion = Float32, Float32, Float32 -> Void
    alias Pen = UInt64, Int32, Float32, Float32, Float32, Float32, Float32 -> Void

    struct Callbacks
      lifecycle : Lifecycle
      frame : Frame
      touch : Touch
      gamepad : Gamepad
      motion : Motion
      pen : Pen
    end

    fun run = garnet_ios_run(lifecycle : Lifecycle, frame : Frame, touch : Touch, controller : Controller) : Int32
    fun main = garnet_ios_main(callbacks : Callbacks*) : Int32
    fun enable_motion = garnet_ios_enable_motion(enabled : Bool)
    fun display_scale = garnet_ios_display_scale : Float32
    fun request_audio_activation = garnet_ios_request_audio_activation
    fun haptic_features = garnet_ios_haptic_features(id : Int32) : Int32
    fun rumble = garnet_ios_rumble(id : Int32, low : Float32, high : Float32, left : Float32, right : Float32, seconds : Float64)

    struct MotionSample
      gravity : StaticArray(Float32, 3)
      user_acceleration : StaticArray(Float32, 3)
      rotation_rate : StaticArray(Float32, 3)
      attitude : StaticArray(Float32, 4)
      roll : Float32
      pitch : Float32
      yaw : Float32
      orientation : Int32
      timestamp : Float64
    end

    fun motion_start = garnet_ios_motion_start(interval : Float64) : Bool
    fun motion_stop = garnet_ios_motion_stop
    fun motion = garnet_ios_motion(sample : MotionSample*) : Bool
    fun interface_orientation = garnet_ios_interface_orientation : Int32
    fun safe_area = garnet_ios_safe_area(insets : Float32*)
    fun keep_awake = garnet_ios_keep_awake(awake : Bool)
    fun memory_footprint = garnet_ios_memory_footprint : UInt64
  end

  # One CoreMotion device-motion sample, in device coordinates (x toward the
  # right edge and y toward the top edge in portrait, z out of the screen).
  # Gravity and user acceleration are in g, rotation rate in radians per
  # second, and attitude is a quaternion (x, y, z, w) plus roll, pitch and yaw
  # in radians. `orientation` is the interface orientation when sampled, with
  # `UIInterfaceOrientation` values (see `Garnet::Input::ScreenOrientation`).
  record Motion, gravity : Tuple(Float32, Float32, Float32), user_acceleration : Tuple(Float32, Float32, Float32),
    rotation_rate : Tuple(Float32, Float32, Float32), attitude : Tuple(Float32, Float32, Float32, Float32), roll : Float32, pitch : Float32, yaw : Float32, orientation : Int32, timestamp : Float64

  # Starts CoreMotion device-motion updates. The host samples the latest
  # update once per frame, just before the frame callback. Returns false when
  # the device has no motion sensors, such as the iOS Simulator.
  def self.start_motion(interval : Time::Span = (1.0 / 60).seconds) : Bool
    Native.motion_start(interval.total_seconds)
  end

  def self.stop_motion : Nil
    Native.motion_stop
  end

  # Physical memory footprint in bytes, as iOS counts it against the app's
  # memory limit.
  def self.memory_footprint : UInt64
    Native.memory_footprint
  end

  # Keeps the screen from dimming and locking while `awake` is true. Tilt- or
  # controller-driven play produces no touches to reset the idle timer.
  def self.keep_awake=(awake : Bool) : Nil
    Native.keep_awake(awake)
  end

  # The sample taken for the current frame, or nil before the first update
  # or while motion is stopped or unavailable.
  def self.motion : Motion?
    raw = uninitialized Native::MotionSample
    return nil unless Native.motion(pointerof(raw))
    g, a, r, q = raw.gravity, raw.user_acceleration, raw.rotation_rate, raw.attitude
    Motion.new({g[0], g[1], g[2]}, {a[0], a[1], a[2]}, {r[0], r[1], r[2]}, {q[0], q[1], q[2], q[3]}, raw.roll, raw.pitch, raw.yaw, raw.orientation, raw.timestamp)
  end

  # The window scene's interface orientation, as of the latest frame, with
  # `UIInterfaceOrientation` values.
  def self.interface_orientation : Int32
    Native.interface_orientation
  end

  # Safe-area insets of the surface in points: top, left, bottom, right.
  def self.safe_area : Tuple(Float32, Float32, Float32, Float32)
    insets = StaticArray(Float32, 4).new(0_f32)
    Native.safe_area(insets.to_unsafe)
    {insets[0], insets[1], insets[2], insets[3]}
  end

  def self.run(lifecycle : Native::Lifecycle, frame : Native::Frame,
               *, touch : Native::Touch = ->(_id : UInt64, _phase : Int32, _x : Float32, _y : Float32) { },
               controller : Native::Controller = ->(_id : Int32, _connected : Bool, _buttons : UInt32, _x : Float32, _y : Float32) { }) : Int32
    Native.run(lifecycle, frame, touch, controller)
  end

  # Runs UIKit with the generic callbacks used by `Garnet::App::IOS`.
  #
  # *gamepad* receives a `Garnet::Input::GamepadButton` mask and six axes in
  # `GamepadSample` layout (a null pointer on disconnect); *motion* receives
  # the gravity vector in g once `enable_motion` is on. *pen*, when given,
  # receives Apple Pencil samples instead of *touch*: the touch id, phase,
  # position, force (0 to 1), altitude and azimuth in radians (see
  # `IOS.pencil`), with every coalesced sample of a move.
  def self.main(lifecycle : Native::Lifecycle, frame : Native::Frame, touch : Native::Touch,
                gamepad : Native::Gamepad, motion : Native::Motion, pen : Native::Pen? = nil) : Int32
    callbacks = Native::Callbacks.new(lifecycle: lifecycle, frame: frame, touch: touch, gamepad: gamepad, motion: motion,
      pen: pen || Native::Pen.new(Pointer(Void).null, Pointer(Void).null))
    Native.main(pointerof(callbacks))
  end

  # Starts or stops CoreMotion gravity sampling (loaded on demand).
  def self.enable_motion(enabled : Bool) : Nil
    Native.enable_motion(enabled)
  end

  def self.display_scale : Float32
    Native.display_scale
  end

  # `Garnet::Input::HapticFeatures` bits of controller *id* (from the
  # gamepad callback): GameController haptics on iOS 14+, else none.
  def self.haptic_features(id : Int32) : Int32
    Native.haptic_features(id)
  end

  # Plays rumble strengths (0 to 1) on controller *id* for *seconds*,
  # replacing its current effect; zero seconds stops it.
  def self.rumble(id : Int32, low : Float32, high : Float32, left : Float32, right : Float32, seconds : Float64) : Nil
    Native.rumble(id, low, high, left, right, seconds)
  end

  # A game which owns streaming playback can reacquire its audio session.
  def self.request_audio_activation : Nil
    Native.request_audio_activation
  end
end

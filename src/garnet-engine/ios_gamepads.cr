require "garnet-input"
require "./ios_buttons"

module Garnet::IOS
  # Entries follow the ten ControllerButtons bits in the native callback ABI.
  private BUTTONS = {Input::GamepadButton::A, Input::GamepadButton::B, Input::GamepadButton::X,
                     Input::GamepadButton::Y, Input::GamepadButton::DpadUp, Input::GamepadButton::DpadDown,
                     Input::GamepadButton::DpadLeft, Input::GamepadButton::DpadRight,
                     Input::GamepadButton::LeftBumper, Input::GamepadButton::RightBumper}

  def self.controller(pads : Input::Gamepads(T), id : Int32, connected : Bool, buttons : UInt32,
                      x : Float32, y : Float32, *, focused = true) : Nil forall T
    unless connected
      pads.disconnect(id)
      return
    end
    mask = 0_u16
    BUTTONS.each_with_index { |button, bit| mask |= 1_u16 << button.value if buttons.bit(bit) == 1 }
    axes = StaticArray[x, -y, 0_f32, 0_f32, -1_f32, -1_f32]
    pads.sample(id, Input::GamepadSample.new(mask, axes), focused: focused)
  end

  # Extended iOS GameController feed supporting all 15 standard `GamepadButton` bits,
  # dual analog sticks, analog triggers (`0..1`), and automatic `DeviceKind` detection.
  def self.controller_extended(devices : Input::Devices, id : Int32, connected : Bool, buttons : UInt16,
                               move_x : Float32, move_y : Float32, look_x : Float32 = 0_f32, look_y : Float32 = 0_f32,
                               left_trigger : Float32 = 0_f32, right_trigger : Float32 = 0_f32, *,
                               name : String = "") : Nil
    unless connected
      devices.disconnect_gamepad(id)
      return
    end
    if !name.empty? && devices.gamepad_info?(id).nil?
      devices.gamepad_info(id, Input::GamepadInfo.new(name: name, kind: Input::DeviceKind.detect(name)))
    end
    axes = StaticArray[
      move_x.clamp(-1_f32, 1_f32),
      -move_y.clamp(-1_f32, 1_f32),
      look_x.clamp(-1_f32, 1_f32),
      -look_y.clamp(-1_f32, 1_f32),
      left_trigger.clamp(0_f32, 1_f32) * 2_f32 - 1_f32,
      right_trigger.clamp(0_f32, 1_f32) * 2_f32 - 1_f32,
    ]
    devices.gamepad(id, Input::GamepadSample.new(buttons, axes))
  end
end

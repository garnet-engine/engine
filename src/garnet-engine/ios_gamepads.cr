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
end

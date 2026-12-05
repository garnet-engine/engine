require "spec"
require "../src/garnet-engine/ios_gamepads"

it "feeds independent iOS callback devices with standard buttons and upward movement" do
  pads = Garnet::Input::Gamepads(Garnet::Input::Gamepad).new
  Garnet::IOS.controller(pads, 1, true, 0_u32, 0_f32, 0_f32)
  Garnet::IOS.controller(pads, 2, true, 0_u32, 0_f32, 0_f32)
  Garnet::IOS.controller(pads, 1, true, 0x111_u32, 0_f32, 1_f32)
  pads[1].pressed?(:a).should be_true
  pads[1].pressed?(:dpad_up).should be_true
  pads[1].pressed?(:left_bumper).should be_true
  pads[1].move.should eq({0.0, 1.0})
  pads[1].triggers.should eq({0_f32, 0_f32})
  Garnet::IOS.controller(pads, 2, false, 0_u32, 0_f32, 0_f32)
  pads[1].held?(:a).should be_true
  pads.assign(2, 0).should be_false
end

it "supports extended iOS dual-stick, trigger, and DeviceKind metadata feed" do
  devices = Garnet::Input::Devices.new
  Garnet::IOS.controller_extended(devices, 3, true, 0_u16, 0_f32, 0_f32, name: "DualSense Wireless Controller")
  devices.update
  mask = 1_u16 << Garnet::Input::GamepadButton::Start.value
  Garnet::IOS.controller_extended(devices, 3, true, mask, 0.5_f32, 1.0_f32, -1.0_f32, 0.0_f32, 0.5_f32, 1.0_f32,
    name: "DualSense Wireless Controller")
  devices.update
  devices.gamepad_info?(3).try(&.kind).should eq(Garnet::Input::DeviceKind::PlayStation)
  devices.last_device_kind.should eq(Garnet::Input::DeviceKind::PlayStation)
  devices.gamepads[3].pressed?(:start).should be_true
  devices.gamepads[3].triggers[0].should be_close(0.5_f32, 0.01_f32)
  devices.gamepads[3].triggers[1].should be_close(1.0_f32, 0.01_f32)
end

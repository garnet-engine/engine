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

require "spec"
require "../src/garnet-engine/ios_pencil"

private alias I = Garnet::Input

describe "Garnet::IOS.pencil" do
  it "maps UITouch force, altitude and azimuth to pen pointer info" do
    upright = Garnet::IOS.pencil(0.5_f32, Math::PI / 2, 0)
    upright.type.pen?.should be_true
    upright.pressure.should eq(0.5_f32)
    {upright.tilt_x, upright.tilt_y}.should eq({0_f32, 0_f32})
    upright.in_range?.should be_true

    # Leaning 45° toward the view's +x (right): positive tilt_x only.
    right = Garnet::IOS.pencil(1, Math::PI / 4, 0)
    right.tilt_x.should be_close(45_f32, 0.01)
    right.tilt_y.should be_close(0_f32, 0.01)

    # Azimuth π/2 points down the screen (toward the user): positive tilt_y.
    down = Garnet::IOS.pencil(1, Math::PI / 4, Math::PI / 2)
    down.tilt_x.should be_close(0_f32, 0.01)
    down.tilt_y.should be_close(45_f32, 0.01)
  end

  it "clamps force and ignores non-finite samples" do
    Garnet::IOS.pencil(3, Math::PI / 2, 0).pressure.should eq(1_f32)
    Garnet::IOS.pencil(Float32::NAN, Float64::NAN, 0).should eq(I::PointerInfo.pen(0))
  end

  it "feeds Devices touches with the pencil's pointer info" do
    devices = I::Devices.new
    devices.touch(7_u64, I::TouchPhase::Begin, 10, 20, Garnet::IOS.pencil(0.25_f32, Math::PI / 2, 0))
    events = [] of I::TouchEvent
    devices.update { |event| events << event if event.is_a?(I::TouchEvent) }
    events.size.should eq(1)
    events[0].pointer.type.pen?.should be_true
    events[0].pointer.pressure.should eq(0.25_f32)
  end
end

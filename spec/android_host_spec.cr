require "spec"
require "../src/garnet-engine/android_host"

describe Garnet::Android do
  it "maps Android key codes to engine keys" do
    Garnet::Android.key(29).should eq Garnet::Input::Key::A
    Garnet::Android.key(54).should eq Garnet::Input::Key::Z
    Garnet::Android.key(7).should eq Garnet::Input::Key::Num0
    Garnet::Android.key(16).should eq Garnet::Input::Key::Num9
    Garnet::Android.key(19).should eq Garnet::Input::Key::Up
    Garnet::Android.key(22).should eq Garnet::Input::Key::Right
    Garnet::Android.key(62).should eq Garnet::Input::Key::Space
    Garnet::Android.key(66).should eq Garnet::Input::Key::Enter
    Garnet::Android.key(111).should eq Garnet::Input::Key::Escape
    Garnet::Android.key(131).should eq Garnet::Input::Key::F1
    Garnet::Android.key(142).should eq Garnet::Input::Key::F12
    Garnet::Android.key(144).should eq Garnet::Input::Key::Kp0
    Garnet::Android.key(153).should eq Garnet::Input::Key::Kp9
    Garnet::Android.key(160).should eq Garnet::Input::Key::KpEnter
    Garnet::Android.key(59).should eq Garnet::Input::Key::LeftShift
  end

  it "leaves system and media keys unmapped" do
    {3, 4, 24, 25, 85, 0, -1, 9999}.each { |code| Garnet::Android.key(code).should eq Garnet::Input::Key::Unknown }
  end

  it "maps the meta state to modifiers" do
    Garnet::Android.modifiers(0).should eq Garnet::Input::Modifiers::None
    Garnet::Android.modifiers(0x01 | 0x40 | 0x1000).should eq(Garnet::Input::Modifiers::Shift | Garnet::Input::Modifiers::Control)
    Garnet::Android.modifiers(0x02 | 0x10000 | 0x100000 | 0x200000).should eq(
      Garnet::Input::Modifiers::Alt | Garnet::Input::Modifiers::Super | Garnet::Input::Modifiers::CapsLock | Garnet::Input::Modifiers::NumLock)
  end

  it "matches the host's permission request results" do
    host = File.read(File.join(__DIR__, "..", "native", "android", "host.c"))
    values = host.match!(/enum \{ PermissionGranted = (-?\d+), PermissionRequested = (-?\d+), PermissionUndeclared = (-?\d+), PermissionFailed = (-?\d+) \}/)
    Garnet::Android::Permission::Granted.value.should eq(values[1].to_i)
    Garnet::Android::Permission::Requested.value.should eq(values[2].to_i)
    Garnet::Android::Permission::Undeclared.value.should eq(values[3].to_i)
    Garnet::Android::Permission::Failed.value.should eq(values[4].to_i)
    # The host asks for the microphone at launch when the manifest declares it.
    host.should contain(%(garnet_android_request_permission("android.permission.RECORD_AUDIO")))
  end

  it "maps Android gamepad buttons, analog sticks/triggers/hats, and stylus pointers" do
    Garnet::Android.gamepad_button(96).should eq Garnet::Input::GamepadButton::A
    Garnet::Android.gamepad_button(108).should eq Garnet::Input::GamepadButton::Start
    Garnet::Android.gamepad_button(19, Garnet::Android::SOURCE_GAMEPAD).should eq Garnet::Input::GamepadButton::DpadUp
    Garnet::Android.gamepad_button(19, 0).should be_nil

    tracker = Garnet::Android::GamepadTracker.new
    sample = tracker.key(7, Garnet::Input::GamepadButton::A, true)
    sample.buttons.should eq(1_u16 << Garnet::Input::GamepadButton::A.value)
    sample = tracker.axes(7, 0.5_f32, -0.5_f32, 0.25_f32, 0.75_f32, 0.5_f32, 1.0_f32, 1.0_f32, 0_f32)
    sample.axes[0].should be_close(0.5_f32, 1e-5_f32)
    sample.axes[4].should be_close(0.0_f32, 1e-5_f32)
    sample.axes[5].should be_close(1.0_f32, 1e-5_f32)
    (sample.buttons & (1_u16 << Garnet::Input::GamepadButton::DpadRight.value)).should_not eq(0_u16)

    stylus = Garnet::Android.pointer_info(Garnet::Android::TOOL_TYPE_STYLUS, 0.75_f32, 0.4_f32, 0.0_f32)
    stylus.type.should eq Garnet::Input::PointerType::Pen
    stylus.pressure.should be_close(0.75_f32, 1e-5_f32)

    eraser = Garnet::Android.pointer_info(Garnet::Android::TOOL_TYPE_ERASER, 0.5_f32)
    eraser.type.should eq Garnet::Input::PointerType::Eraser

    finger = Garnet::Android.pointer_info(1, 0.9_f32)
    finger.type.should eq Garnet::Input::PointerType::Touch
  end
end

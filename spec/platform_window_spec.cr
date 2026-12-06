require "spec"
require "../src/garnet-engine/desktop"
require "garnet-platform/testing"

describe Garnet::App::PlatformWindow do
  it "bridges Platform::Window events into Input::Devices, updates Viewport/Screen metrics, and syncs cursor" do
    world = Garnet::World.new
    world.add_plugin(Garnet::Input::Plugin.new)
    world.add_resource(Garnet::Scene::Screen.new)
    world.add_resource(Garnet::App::Viewport.new)

    mock = Garnet::Platform::MockWindow.new(logical_size: {800, 600}, framebuffer_size: {1600, 1200})
    host = Garnet::App::PlatformWindow.new(mock, world)

    host.before_frame(world)
    screen = world.resource(Garnet::Scene::Screen)
    screen.width.should eq(800_f32)
    screen.height.should eq(600_f32)
    host.drawable?.should be_true
    host.focused?.should be_true

    mock.push(Garnet::Platform::WindowEvent.key(Garnet::Input::Key::Space, Garnet::Input::Transition::Press))
    mock.push(Garnet::Platform::WindowEvent.mouse_move(120_f32, 80_f32))
    mock.push(Garnet::Platform::WindowEvent.mouse_button(Garnet::Input::MouseButton::Left, true, 120_f32, 80_f32))
    mock.push(Garnet::Platform::WindowEvent.mouse_scroll(120_f32, 80_f32, 0_f32, 2_f32))
    mock.push(Garnet::Platform::WindowEvent.text("a"))
    host.poll
    world.frame(1_f32 / 60_f32)

    devices = world.resource(Garnet::Input::Devices)
    devices.keyboard.held?(Garnet::Input::Key::Space).should be_true
    devices.mouse.position.should eq(Garnet::Math::Vec2.new(120_f32, 80_f32))
    devices.mouse.held?(Garnet::Input::MouseButton::Left).should be_true
    devices.mouse.wheel.should eq(Garnet::Math::Vec2.new(0_f32, 2_f32))
    devices.text.should eq("a")

    devices.cursor = Garnet::Input::Cursor::Hand
    host.after_frame(world)
    mock.cursor.should eq(Garnet::Input::Cursor::Hand)

    mock.push(Garnet::Platform::WindowEvent.close_requested)
    host.poll
    host.close_requested?.should be_true
    host.close
    world.close
  end
end

require "spec"
require "garnet-ui/plugin"
require "garnet-text-harfbuzz"
require "harfbuzz/testing"
require "../src/garnet-engine/desktop"
require "garnet-platform/testing"

private class ResizeTestWindow < Garnet::Platform::MockWindow
  property callback : Proc(Nil)?

  def on_live_resize(&block : -> Nil) : Nil
    @callback = block
  end

  def clear_live_resize : Nil
    @callback = nil
  end
end

describe Garnet::App::PlatformWindow do
  it "applies custom titlebar actions once and disconnects resize before closing" do
    world = Garnet::World.new
    world.add_plugin(Garnet::Input::Plugin.new)
    world.add_resource(Garnet::App::Viewport.new)
    window = Garnet::App::Window.new(800, 600, unified_titlebar: true, titlebar_height: 48, dark_appearance: true)
    world.add_resource(window)
    mock = ResizeTestWindow.new
    mock.titlebar_insets = {98, 0}
    host = Garnet::App::PlatformWindow.new(mock, world)
    window.titlebar_insets.should eq({98, 0})
    window.toggle_maximize
    window.minimize
    window.begin_drag
    host.apply(window)
    mock.dark_appearance.should be_true
    window.dark_appearance = false
    host.apply(window)
    mock.dark_appearance.should be_false
    {mock.maximize_count, mock.minimize_count, mock.drag_count}.should eq({1, 1, 1})

    count = 0
    host.on_live_resize { count += 1 }
    mock.callback.try &.call
    count.should eq(1)
    host.close
    mock.callback.should be_nil
    host.on_live_resize { count += 1 }
    mock.callback.should be_nil
  ensure
    world.try &.close
  end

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

it "projects an active IME caret through letterboxing and sends composition only to the editor" do
  world = Garnet::World.new
  input = world.add_plugin(Garnet::Input::Plugin.new(tick_mode: :frame))
  world.add_resource(Garnet::Scene::Screen.new)
  world.add_resource(Garnet::App::Viewport.new(virtual_size: {160, 160}))
  mock = Garnet::Platform::MockWindow.new(logical_size: {480, 320}, framebuffer_size: {960, 640})
  host = Garnet::App::PlatformWindow.new(mock, world)
  font = Garnet::Text::HarfBuzzFont.new(Garnet::Content::FileSource.new(HarfBuzz::Testing::SANS))
  field = Garnet::UI::TextField.new("", Garnet::Text::FontFamily.new([font.as(Garnet::Text::Font)]))
  node = Garnet::UI::Widgets.text_field(field)
  ui = world.add_plugin(Garnet::UI::Plugin.new(node))
  host.before_frame(world)
  world.frame(0_f32)
  ui.router.focus_entity(node).should be_true
  world.frame(0_f32)
  host.after_frame(world)
  rect = ui.router.text_input_rect || fail("Focused field has no caret")
  mock.text_input_rect.should eq({80 + (rect.x * 2).round.to_i, (rect.y * 2).round.to_i,
                                  (rect.width * 2).round.to_i, (rect.height * 2).round.to_i})
  mock.push(Garnet::Platform::WindowEvent.text_editing("みず"))
  host.poll
  world.frame(0_f32)
  field.buffer.display.should eq("みず")
  field.buffer.text.should be_empty
  mock.push(Garnet::Platform::WindowEvent.text_editing(""))
  mock.push(Garnet::Platform::WindowEvent.text("水"))
  host.poll
  world.frame(0_f32)
  field.buffer.text.should eq("水")
  input.devices.text.should be_empty
  ui.router.blur
  host.after_frame(world)
  mock.text_input_rect.should be_nil
ensure
  host.try &.close
  world.try &.close
end

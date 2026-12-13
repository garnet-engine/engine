require "spec"
require "file_utils"
require "../src/garnet-engine/desktop"
# After desktop on purpose: App::Desktop must still find Garnet::Settings.
require "garnet-storage"

private def built(capture : Garnet::App::Capture? = nil, desktop = Garnet::App::Desktop.new(capture_from_env: false)) : Garnet::World
  world = Garnet::World.new
  capture.try { |plugin| world.add_plugin(plugin) }
  world.add_plugin(desktop)
  world
end

describe Garnet::App::Desktop do
  it "pauses unfocused frames by default" do
    world = built
    world.resource(Garnet::FramePolicy).pause_when_unfocused?.should be_true
    world.close
  end

  it "keeps an earlier hidden capture running unfocused" do
    # Regression: Desktop#build reset the policy after Capture#build had
    # turned focus pausing off, so a hidden capture waited forever.
    world = built(Garnet::App::Capture.new(frames: 3))
    world.resource(Garnet::FramePolicy).pause_when_unfocused?.should be_false
    world.close
  end

  it "chooses capture visibility before opening the native window" do
    desktop = Garnet::App::Desktop.new(capture_from_env: false)
    world = built(desktop: desktop)
    desktop.visible?(world).should be_true
    world.add_plugin(Garnet::App::Capture.new(frames: 3))
    desktop.visible?(world).should be_false
    world.close

    desktop = Garnet::App::Desktop.new(capture_from_env: false, visible: true)
    world = built(Garnet::App::Capture.new(frames: 3), desktop)
    desktop.visible?(world).should be_true
    world.close
  end

  it "doesn't pause a visible real-time capture in either plugin order" do
    capture = Garnet::App::Capture.new(frames: 3, fixed: false, hidden: false)
    world = built(capture)
    world.resource(Garnet::FramePolicy).pause_when_unfocused?.should be_false
    world.close

    desktop = Garnet::App::Desktop.new(capture_from_env: false)
    world = Garnet::World.new
    world.add_plugin(desktop)
    world.add_plugin(Garnet::App::Capture.new(frames: 3, fixed: false, hidden: false))
    # The driver applies the rule when it starts, whatever the order.
    desktop.pause_when_unfocused?(world).should be_false
    world.close
  end

  it "honours pause_when_unfocused: false without a capture" do
    world = built(desktop: Garnet::App::Desktop.new(capture_from_env: false, pause_when_unfocused: false))
    world.resource(Garnet::FramePolicy).pause_when_unfocused?.should be_false
    world.close
  end

  it "reports D3D12 backend availability matching platform and compile flags" do
    expected = {{ (flag?(:garnet_d3d12) || flag?(:garnet_backend_d3d12)) && flag?(:win32) }}
    Garnet::App::Desktop.available?(Garnet::App::Desktop::Backend::D3D12).should eq(expected)
  end

  {% if (flag?(:garnet_d3d12) || flag?(:garnet_backend_d3d12)) && flag?(:win32) %}
    it "runs a capture through the Direct3D 12 backend" do
      captured = nil.as(Garnet::Graphics::Image?)
      capture = Garnet::App::Capture.new(frames: 3, hidden: true)
      capture.on_finish do |w|
        captured = w.resource(Garnet::App::Presenter).readback
      end
      world = built(
        capture: capture,
        desktop: Garnet::App::Desktop.new(
          width: 160,
          height: 120,
          backend: Garnet::App::Desktop::Backend::D3D12,
          clear_color: Garnet::Color.new(0.25_f32, 0.5_f32, 0.75_f32),
          capture_from_env: false,
        ),
      )
      world.run
      image = captured.should_not be_nil
      image.width.should be > 0
      image.height.should be > 0
      offset = ((image.height // 2) * image.width + (image.width // 2)) * 4
      bytes = image.bytes
      bytes[offset].to_i.should be_close(64, 4)
      bytes[offset + 1].to_i.should be_close(128, 4)
      bytes[offset + 2].to_i.should be_close(191, 4)
      bytes[offset + 3].should eq(255_u8)
    end
  {% end %}
end

describe Garnet::App::Window do
  it "counts effective changes and validates sizes" do
    window = Garnet::App::Window.new(800, 600, min_size: {320, 240})
    window.revision.should eq(0)
    window.size = {800, 600}
    window.vsync = true
    window.revision.should eq(0)
    window.size = {1024, 768}
    window.mode = Garnet::App::Window::Mode::Borderless
    window.fullscreen_size = {1920, 1080}
    window.revision.should eq(3)
    window.full_screen?.should be_true
    expect_raises(ArgumentError) { window.size = {0, 10} }
    expect_raises(ArgumentError) { window.min_size = {10, -1} }
    expect_raises(ArgumentError) { Garnet::App::Window.new(-1, 10) }
  end

  it "is installed from the desktop options" do
    desktop = Garnet::App::Desktop.new(width: 640, height: 360, vsync: false, min_size: {320, 180},
      window_mode: Garnet::App::Window::Mode::Fullscreen, capture_from_env: false)
    world = built(desktop: desktop)
    window = world.resource(Garnet::App::Window)
    window.should be(desktop.window)
    {window.size, window.vsync?, window.min_size, window.mode}.should eq({ {640, 360}, false, {320, 180}, Garnet::App::Window::Mode::Fullscreen })
    world.close
    world.resource?(Garnet::App::Window).should be_nil
  end

  it "follows Settings#display at startup and on every change" do
    directory = File.tempname("garnet-desktop-settings")
    world = Garnet::World.new
    world.add_plugin(Garnet::Storage.new("Desktop Spec", root: directory))
    settings = world.resource(Garnet::Settings)
    display = settings.display
    display.width, display.height, display.vsync = 1600, 900, false
    settings.display = display
    desktop = Garnet::App::Desktop.new(width: 640, height: 360, capture_from_env: false)
    world.add_plugin(desktop)
    desktop.follow_settings(world) # the driver calls this before opening the window
    window = desktop.window
    {window.size, window.vsync?, window.mode}.should eq({ {1600, 900}, false, Garnet::App::Window::Mode::Windowed })

    display.window_mode = Garnet::Settings::WindowMode::Borderless
    display.monitor = 1
    settings.display = display
    {window.mode, window.monitor}.should eq({Garnet::App::Window::Mode::Borderless, 1})
    world.close
  ensure
    directory.try { |path| FileUtils.rm_rf(path) }
  end

  it "can ignore display settings" do
    world = Garnet::World.new
    directory = File.tempname("garnet-desktop-settings")
    world.add_plugin(Garnet::Storage.new("Desktop Spec", root: directory))
    display = world.resource(Garnet::Settings).display
    display.width = 2000
    world.resource(Garnet::Settings).display = display
    desktop = Garnet::App::Desktop.new(width: 640, height: 360, capture_from_env: false, display_settings: false)
    world.add_plugin(desktop)
    desktop.follow_settings(world)
    desktop.window.size.should eq({640, 360})
    world.close
  ensure
    directory.try { |path| FileUtils.rm_rf(path) }
  end
end

describe Garnet::App::Viewport do
  it "scales the render target from window points on request" do
    viewport = Garnet::App::Viewport.new(render_scale: 1_f32, render_scale_base: Garnet::App::Viewport::ScaleBase::Points)
    viewport.update(800, 600, 1600, 1200) # a 2x display
    {viewport.target_width, viewport.target_height}.should eq({800, 600})
    viewport.to_logical(400, 300).should eq({400_f32, 300_f32})
    viewport.render_scale = 1.5
    viewport.update(800, 600, 1600, 1200)
    {viewport.target_width, viewport.target_height}.should eq({1200, 900})
    viewport.render_scale_base = Garnet::App::Viewport::ScaleBase::Framebuffer
    viewport.update(800, 600, 1600, 1200)
    {viewport.target_width, viewport.target_height}.should eq({2400, 1800})
    expect_raises(ArgumentError) { viewport.render_scale = 0 }
  end
end

describe Garnet::Input::Devices do
  it "carries the pointer-lock request for the host" do
    devices = Garnet::Input::Devices.new
    devices.pointer_lock?.should be_false
    devices.pointer_lock = true
    devices.pointer_lock?.should be_true
  end
end

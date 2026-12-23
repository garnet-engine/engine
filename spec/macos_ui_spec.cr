{% if flag?(:darwin) && !flag?(:ios) %}
  require "spec"
  require "../src/garnet-engine/desktop"
  require "garnet-ui/plugin"

  @[Link(framework: "AppKit")]
  @[Link(ldflags: "-fobjc-arc '#{__DIR__}/macos_ui.m'")]
  lib MacUISpecProbe
    fun press = garnet_test_press(window : Void*) : Bool
  end

  private def verify_native_menu(world, host, window)
    clicks = 0
    button = Garnet::UI::Widgets.button
    button << Garnet::UI::Semantics.new(:button, "Battle skills")
    button[Garnet::UI::Interactive].state.on(:click) { |_| clicks += 1 }
    world.add_plugin(Garnet::UI::Plugin.new(button))
    host.before_frame(world)
    world.frame(0.016)
    host.after_frame(world)
    MacUISpecProbe.press(window).should be_true
    clicks.should eq(0)
    host.poll
    host.before_frame(world)
    clicks.should eq(1)
    host.close
    MacUISpecProbe.press(window).should be_false
  ensure
    host.close
    world.close
  end

  private def menu_world
    Garnet::World.new.tap do |world|
      world.add_plugin(Garnet::Input::Plugin.new)
      world.add_resource(Garnet::App::Viewport.new(virtual_size: {160, 160}))
    end
  end

  {% unless flag?(:garnet_no_gl) %}
    it "routes a Cocoa accessibility press through the GLFW player UI plugin" do
      # The player needs a Cocoa window for accessibility, even on runners
      # where NSGL cannot provide an OpenGL pixel format.
      GLFW.run do
        GLFW.default_window_hints
        GLFW.window_hint(GLFW::WindowHint::Visible, false)
        GLFW.window_hint(GLFW::WindowHint::ClientAPI, GLFW::ClientAPI::None)
        window = GLFW::Window.new(240, 160, "Menu")
        window.attribute(GLFW::WindowHint::ClientAPI).should eq(GLFW::ClientAPI::None.value)
        world = menu_world
        verify_native_menu(world, Garnet::App::GLFWWindow.new(window, world), window.cocoa_window)
      end
    end
  {% end %}

  {% if flag?(:garnet_metal) || flag?(:garnet_backend_metal) %}
    it "delivers current controller snapshots and Cocoa presses through the Metal host" do
      AppKit::MetalWindow.open(240, 160, "Menu", visible: false) do |window|
        world = menu_world
        host = Garnet::App::AppKitWindow.new(window, world)
        pads = world.resource(Garnet::Input::Devices).gamepads
        pads.sample(-1, Garnet::Input::GamepadSample::NEUTRAL)
        pads.assign(-1, 0).should be_true
        host.poll
        verify_native_menu(world, host, window.ns_window)
        pads.device(0).should be_nil
      end
    end
  {% end %}
{% end %}

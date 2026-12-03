# The AppKit Metal host only builds with -Dgarnet_metal:
#   crystal spec -Dgarnet_metal spec/appkit_pointer_spec.cr
# Not `skip_file`: CI builds every spec into one binary, and `skip_file` there
# drops the files compiled after this one.
{% if flag?(:darwin) && (flag?(:garnet_metal) || flag?(:garnet_backend_metal)) %}
  require "spec"
  require "../src/garnet-engine/desktop"

  private alias I = Garnet::Input

  describe Garnet::App::AppKitWindow do
    it "maps AppKit tablet events to pen pointer info and plain mice to MOUSE" do
      mouse = AppKit::Event.new(AppKit::Event::Kind::MouseMove, x: 5.0, y: 6.0)
      Garnet::App::AppKitWindow.pointer(mouse).should eq(I::PointerInfo::MOUSE)

      pen = AppKit::Event.new(AppKit::Event::Kind::MouseMove, pointer_type: AppKit::PointerType::Pen,
        pressure: 0.4_f32, tilt_x: 20_f32, tilt_y: -10_f32)
      Garnet::App::AppKitWindow.pointer(pen).should eq(I::PointerInfo.pen(0.4, 20, -10))

      eraser = AppKit::Event.new(AppKit::Event::Kind::MouseMove, pointer_type: AppKit::PointerType::Eraser,
        pressure: 2_f32, in_range: false)
      info = Garnet::App::AppKitWindow.pointer(eraser)
      info.type.eraser?.should be_true
      info.pressure.should eq(1_f32)
      info.in_range?.should be_false
    end
  end
{% end %}

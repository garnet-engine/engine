require "spec"
require "compress/zlib"
require "../src/garnet-engine"

private def image(bytes : Bytes, space = Garnet::Graphics::ColorSpace::SRGB)
  Garnet::Graphics::Image.new(bytes.size // 4, 1, bytes, color_space: space)
end

describe Garnet::App::Viewport do
  it "follows the window in points with the framebuffer and render scale" do
    viewport = Garnet::App::Viewport.new(render_scale: 0.5_f32)
    viewport.update(800, 600, 1600, 1200)
    {viewport.target_width, viewport.target_height}.should eq({800, 600})
    viewport.scale.should eq(1)
    screen = Garnet::Scene::Screen.new
    viewport.apply(screen)
    {screen.width, screen.height, screen.scale}.should eq({800, 600, 1})
    viewport.to_logical(400, 300).should eq({400, 300})
  end

  it "letterboxes a virtual resolution and maps pointer input into it" do
    viewport = Garnet::App::Viewport.new({320, 180})
    viewport.update(1000, 500, 2000, 1000)
    viewport.scale.should be_close(1000 / 180, 0.001)
    viewport.offset_y.should eq(0)
    viewport.offset_x.should be_close((2000 - 320 * viewport.scale) / 2, 0.5)
    x, y = viewport.to_logical(500, 250)
    x.should be_close(160, 0.1)
    y.should be_close(90, 0.1)
    integer = Garnet::App::Viewport.new({320, 180}, integer_scaling: true)
    integer.update(1000, 500, 2000, 1000)
    integer.scale.should eq(5)
  end

  it "switches between a virtual size and window points at runtime" do
    viewport = Garnet::App::Viewport.new
    viewport.update(1000, 500, 2000, 1000)
    viewport.logical_width.should eq(1000)
    viewport.virtual_size = {480, 270}
    viewport.letterboxed?.should be_true
    viewport.logical_width.should eq(480)
    viewport.to_logical(500, 250)[0].should be_close(240, 0.5)
    viewport.integer_scaling = true
    viewport.scale.should eq(3)
    viewport.virtual_size = nil
    viewport.logical_width.should eq(1000)
    viewport.offset_x.should eq(0)
    expect_raises(ArgumentError) { viewport.virtual_size = {0, 10} }
  end
end

describe Garnet::App::FrameBuilder do
  it "composes the queue with clear color and pixel scale" do
    queue = Garnet::Scene::RenderQueue.new
    queue.clear_color = Garnet::Color.new(0.1_f32, 0.2_f32, 0.3_f32, 1_f32)
    queue.submit(Garnet::Graphics::Drawing.new([] of Garnet::Graphics::DrawingOp), Garnet::Scene::RenderQueue::UI)
    viewport = Garnet::App::Viewport.new({100, 100})
    viewport.update(200, 100, 400, 200)
    frame = Garnet::App::FrameBuilder.build(queue, viewport, 7_u64)
    {frame.width, frame.height, frame.present_width, frame.index}.should eq({400, 200, 400, 7_u64})
    frame.clear.should eq(queue.clear_color)
    frame.drawing.size.should be >= 4 # bars, clear, content, side bars
  end
end

describe Garnet::App::Screenshot do
  it "encodes linear pixels to sRGB" do
    linear = image(Bytes[0, 55, 255, 255, 128, 128, 128, 255], Garnet::Graphics::ColorSpace::Linear)
    Garnet::App::Screenshot.rgb(linear).should eq(Bytes[0, 128, 255, 188, 188, 188])
    Garnet::App::Screenshot.rgb(image(Bytes[1, 2, 3, 4])).should eq(Bytes[1, 2, 3])
  end

  it "writes a valid PNG" do
    io = IO::Memory.new
    Garnet::App::Screenshot.write_png(image(Bytes[10, 20, 30, 255, 40, 50, 60, 255]), io)
    bytes = io.to_slice
    bytes[0, 8].should eq(Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    String.new(bytes[12, 4]).should eq("IHDR")
    idat = bytes.size.times.find { |i| String.new(bytes[i, 4]) == "IDAT" rescue false }.not_nil!
    length = IO::ByteFormat::BigEndian.decode(UInt32, bytes[idat - 4, 4])
    raw = Compress::Zlib::Reader.open(IO::Memory.new(bytes[idat + 4, length])) { |zlib| zlib.getb_to_end }
    raw.should eq(Bytes[0, 10, 20, 30, 40, 50, 60])
    String.new(bytes[bytes.size - 8, 4]).should eq("IEND")
    # Every chunk's CRC covers its type and data; IEND's is the well-known AE426082.
    IO::ByteFormat::BigEndian.decode(UInt32, bytes[bytes.size - 4, 4]).should eq(0xAE426082_u32)
  end
end

describe Garnet::App::Capture do
  it "writes shots in the configured image format" do
    Garnet::App::Capture.new.format.should eq("png")
    Garnet::App::Capture.from_env({"GARNET_CAPTURE_FRAMES" => "2", "GARNET_CAPTURE_FORMAT" => "qoi"}).not_nil!.format.should eq("qoi")
    expect_raises(ArgumentError, /png, qoi or ppm/) { Garnet::App::Capture.new(format: "gif") }
  end

  it "is configured from the environment" do
    Garnet::App::Capture.from_env({} of String => String).should be_nil
    capture = Garnet::App::Capture.from_env({"GARNET_CAPTURE_FRAMES" => "12", "GARNET_CAPTURE_SHOTS" => "3, 12"}).not_nil!
    capture.frames.should eq(12)
    capture.shots.should eq([3, 12])
    capture.hidden?.should be_true
    capture.fixed?.should be_true
  end

  it "fixes the frame delta, stops at the limit and runs finish checks" do
    world = Garnet::World.new
    capture = world.add_plugin(Garnet::App::Capture.new(frames: 3))
    world.resource(Garnet::FramePolicy).fixed_delta.should eq(world.schedule.fixed_seconds.to_f64.seconds)
    world.resource(Garnet::FramePolicy).pause_when_unfocused?.should be_false
    finished = 0
    capture.on_finish { |w| finished = w.schedule.frame_count.to_i + 1 }
    world.driver = Garnet::HeadlessDriver.new(frames: 10)
    world.run
    finished.should eq(3)
  end
end

module PreludeSpec
  include Garnet::Prelude

  def self.run
    world = World.new
    entity = world.spawn(Transform.new(x: 3), Name.new("thing"))
    entity.mut(Transform).x += 1
    entity[Transform].x.should eq(4)
    Key::Space.should eq(Garnet::Input::Key::Space)
    App::Rendering.should eq(Garnet::App::Rendering)
    (Vec2.new(1, 2) * 2).should eq(Garnet::Math::Vec2.new(2, 4))
    Vec3.new(0, 3, 4).length.should eq(5_f32)
    Color.hex("#ffffff").should eq(Color::WHITE)
    Rect.new(0, 0, 4, 2).center.should eq(Vec2.new(2, 1))
    Content::MemorySource.should eq(Garnet::Content::MemorySource)
  end
end

describe Garnet::Prelude do
  it "provides short names inside the including scope" do
    PreludeSpec.run
  end
end

require "spec"
require "file_utils"
require "../src/garnet-engine"

# A presenter whose readback is a 1x1 image, so captures can write files.
private class StubPresenter < Garnet::App::Presenter
  def submit(frame : Garnet::App::Frame) : Nil
  end

  def readback : Garnet::Graphics::Image?
    Garnet::Graphics::Image.new(1, 1, Bytes[10, 20, 30, 255], color_space: Garnet::Graphics::ColorSpace::SRGB)
  end

  def close : Nil
  end
end

describe "Garnet::App::Capture shots" do
  it "writes named shots and shots requested by systems" do
    directory = File.tempname("garnet-shots")
    Dir.mkdir_p(directory)
    begin
      world = Garnet::World.new
      world.add_resource(StubPresenter.new.as(Garnet::App::Presenter))
      capture = world.add_plugin(Garnet::App::Capture.new(frames: 5, directory: directory, shots: [2], named: {"title" => 1}))
      world.schedule.add(:update, name: "boss") do |w, _|
        w.plugin(Garnet::App::Capture).shoot("boss-roar") if w.schedule.frame_count == 3
        w.plugin(Garnet::App::Capture).shoot if w.schedule.frame_count == 4
      end
      world.driver = Garnet::HeadlessDriver.new(frames: 10)
      world.run
      capture.written.map { |path| File.basename(path) }.should eq(["title.png", "frame-00002.png", "boss-roar.png", "frame-00005.png"])
      capture.written.all? { |path| File.exists?(path) }.should be_true
      expect_raises(ArgumentError) { capture.shoot("../escape") }
    ensure
      FileUtils.rm_rf(directory)
    end
  end

  it "hands the shot's image to a check block, even without a directory" do
    world = Garnet::World.new
    world.add_resource(StubPresenter.new.as(Garnet::App::Presenter))
    capture = world.add_plugin(Garnet::App::Capture.new(frames: 3))
    seen = [] of UInt8
    world.schedule.add(:update) do |w, _|
      w.plugin(Garnet::App::Capture).shoot("check") { |image| seen << image.pixels[0] } if w.schedule.frame_count == 1
    end
    world.driver = Garnet::HeadlessDriver.new(frames: 10)
    world.run
    seen.should eq([10_u8])
    capture.written.should be_empty
  end

  it "reads named shots from the environment" do
    capture = Garnet::App::Capture.from_env({"GARNET_CAPTURE_DIR" => "/tmp/x", "GARNET_CAPTURE_SHOTS" => "1, title=4"}).not_nil!
    capture.shots.should eq([1])
    capture.named.should eq({"title" => 4})
  end
end

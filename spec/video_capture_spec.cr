require "spec"
require "file_utils"
require "json"
require "../src/garnet-engine"
require "garnet-audio/plugin"

private class ColorBarPresenter < Garnet::App::Presenter
  getter frame_index = 0
  getter offscreen_calls = 0

  def initialize(@width : Int32 = 64, @height : Int32 = 48)
  end

  def submit(frame : Garnet::App::Frame) : Nil
    @frame_index += 1
  end

  def readback : Garnet::Graphics::Image?
    make_image(@width, @height)
  end

  def render_to_image(drawing : Garnet::Graphics::Drawing, width : Int32, height : Int32) : Garnet::Graphics::Image?
    @offscreen_calls += 1
    make_image(width, height)
  end

  def close : Nil
  end

  private def make_image(w : Int32, h : Int32) : Garnet::Graphics::Image
    @frame_index += 1 if @frame_index == 0
    bytes = Bytes.new(w * h * 4)
    r = ((@frame_index * 17) % 256).to_u8
    g = ((@frame_index * 9 + 64) % 256).to_u8
    b = 180_u8
    (w * h).times do |i|
      off = i * 4
      bytes[off] = r
      bytes[off + 1] = g
      bytes[off + 2] = b
      bytes[off + 3] = 255_u8
    end
    @frame_index += 1
    Garnet::Graphics::Image.new(w, h, bytes, color_space: Garnet::Graphics::ColorSpace::SRGB)
  end
end

private def sine_tone(freq : Float64 = 440.0, frames : Int32 = 48_000, rate : Int32 = 48_000) : Garnet::Audio::Sound
  samples = Slice(Float32).new(frames * 2) do |i|
    Math.sin(2.0 * Math::PI * freq * (i // 2) / rate).to_f32 * 0.4_f32
  end
  Garnet::Audio::Sound.new(samples, rate)
end

private def ffprobe_streams(path : String) : Array(JSON::Any)
  ffprobe = Process.find_executable("ffprobe") || "/opt/homebrew/bin/ffprobe"
  output = IO::Memory.new
  status = Process.run(
    ffprobe,
    args: ["-v", "error", "-show_streams", "-of", "json", path],
    output: output,
    error: Process::Redirect::Close,
  )
  status.success?.should be_true
  JSON.parse(output.to_s)["streams"].as_a
end

describe "Garnet::App::Capture pure-Crystal MP4 video + audio (Kino)" do
  it "parses video capture options including region and fragmented mode from the environment" do
    capture = Garnet::App::Capture.from_env({
      "GARNET_CAPTURE_FRAMES"           => "120",
      "GARNET_CAPTURE_VIDEO"            => "/tmp/demo.mp4",
      "GARNET_CAPTURE_FPS"              => "30",
      "GARNET_CAPTURE_VIDEO_SCALE"      => "720p",
      "GARNET_CAPTURE_VIDEO_REGION"     => "10, 20, 640, 360",
      "GARNET_CAPTURE_VIDEO_CRF"        => "18",
      "GARNET_CAPTURE_VIDEO_AUDIO"      => "0",
      "GARNET_CAPTURE_VIDEO_FRAGMENTED" => "1",
    }).not_nil!
    capture.frames.should eq(120)
    capture.video.should eq("/tmp/demo.mp4")
    capture.fps.should eq(30)
    capture.video_scale.should eq("720p")
    capture.video_region.should eq(Garnet::App::VideoRecorder::Region.new(10, 20, 640, 360))
    capture.video_crf.should eq(18)
    capture.video_audio?.should be_false
    capture.video_fragmented?.should be_true
    capture.hidden?.should be_true
  end

  it "resolves arbitrary dimensions, scale specs, and viewport regions" do
    Garnet::App::VideoRecorder.resolve_dimensions(65, 49, nil).should eq({66, 50})
    Garnet::App::VideoRecorder.resolve_dimensions(1920, 1080, "1280").should eq({1280, 720})
    Garnet::App::VideoRecorder.resolve_dimensions(1920, 1080, "720p").should eq({1280, 720})
    Garnet::App::VideoRecorder.resolve_dimensions(1920, 1080, "641x361").should eq({642, 362})
    Garnet::App::VideoRecorder.parse_region("8,16,320,180").should eq(Garnet::App::VideoRecorder::Region.new(8, 16, 320, 180))
    expect_raises(ArgumentError) { Garnet::App::VideoRecorder.resolve_dimensions(16, 16, "bogus") }
    expect_raises(ArgumentError) { Garnet::App::VideoRecorder.parse_region("1,2,3") }
  end

  it "captures headless MP4 with pure-Crystal H.264 video and AAC-LC audio" do
    dir = File.tempname("garnet-kino-av")
    Dir.mkdir_p(dir)
    mp4 = File.join(dir, "clip.mp4")
    begin
      world = Garnet::World.new
      world.add_resource(ColorBarPresenter.new(65, 49).as(Garnet::App::Presenter))
      capture = world.add_plugin(Garnet::App::Capture.new(frames: 60, video: mp4, fps: 30))
      world.add_plugin(Garnet::Audio::Plugin.new(device: true))
      tone = sine_tone(440.0, frames: 48_000)
      world.schedule.add(:startup, name: "play.tone") do |w, _|
        w.resource(Garnet::Audio::Output).play(tone)
      end

      finished_seen = false
      capture.on_finish { |_| finished_seen = File.exists?(mp4) && capture.video_written? }

      world.driver = Garnet::HeadlessDriver.new(frames: 120, seconds: 1_f32 / 60_f32)
      world.run
      world.close

      finished_seen.should be_true
      capture.video_frames.should eq(30)
      capture.audio_frames.should eq(48_000_u64)
      File.exists?(mp4).should be_true
      File.size(mp4).should be > 1000

      streams = ffprobe_streams(mp4)
      video = streams.find { |s| s["codec_type"] == "video" }.not_nil!
      audio = streams.find { |s| s["codec_type"] == "audio" }.not_nil!
      video["codec_name"].should eq("h264")
      video["pix_fmt"].should eq("yuv420p")
      video["width"].as_i.should eq(66)
      video["height"].as_i.should eq(50)
      audio["codec_name"].should eq("aac")
      audio["channels"].as_i.should eq(2)
      audio["sample_rate"].as_s.should eq("48000")

      # Verify decoded AAC audio contains real tone energy (not silence).
      ffmpeg = Process.find_executable("ffmpeg") || "/opt/homebrew/bin/ffmpeg"
      vol_err = IO::Memory.new
      Process.run(ffmpeg, args: ["-i", mp4, "-af", "volumedetect", "-f", "null", "-"],
        output: Process::Redirect::Close, error: vol_err)
      max_vol_match = /max_volume:\s*(-?\d+(?:\.\d+)?)\s*dB/.match(vol_err.to_s).not_nil!
      max_vol_match[1].to_f64.should be > -15.0
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "captures audio when Audio::Plugin is registered before Capture and crops viewport regions" do
    dir = File.tempname("garnet-kino-order")
    Dir.mkdir_p(dir)
    mp4 = File.join(dir, "order.mp4")
    begin
      world = Garnet::World.new
      world.add_resource(ColorBarPresenter.new(128, 96).as(Garnet::App::Presenter))
      audio = world.add_plugin(Garnet::Audio::Plugin.new(device: true))
      region = Garnet::App::VideoRecorder::Region.new(16, 12, 80, 60)
      capture = world.add_plugin(Garnet::App::Capture.new(frames: 30, video: mp4, video_region: region, video_scale: "64x36"))
      audio.device?.should be_false
      world.resource(Garnet::Audio::Output).play(sine_tone(523.25, frames: 24_000))
      world.driver = Garnet::HeadlessDriver.new(frames: 60, seconds: 1_f32 / 60_f32)
      world.run
      world.close

      capture.video_written?.should be_true
      capture.video_frames.should eq(30)
      capture.audio_frames.should eq(24_000_u64)

      streams = ffprobe_streams(mp4)
      video = streams.find { |s| s["codec_type"] == "video" }.not_nil!
      audio_stream = streams.find { |s| s["codec_type"] == "audio" }.not_nil!
      video["width"].as_i.should eq(64)
      video["height"].as_i.should eq(36)
      audio_stream["codec_name"].should eq("aac")
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "streams continuous fragmented MP4 directly to an arbitrary IO" do
    dir = File.tempname("garnet-kino-stream")
    Dir.mkdir_p(dir)
    mp4 = File.join(dir, "streamed.mp4")
    begin
      io = IO::Memory.new
      world = Garnet::World.new
      world.add_resource(ColorBarPresenter.new(80, 60).as(Garnet::App::Presenter))
      capture = world.add_plugin(Garnet::App::Capture.new(frames: 20, video_io: io, fps: 30))
      world.add_plugin(Garnet::Audio::Plugin.new(device: false))
      world.resource(Garnet::Audio::Output).play(sine_tone(440.0, frames: 24_000))
      world.driver = Garnet::HeadlessDriver.new(frames: 40, seconds: 1_f32 / 60_f32)
      world.run
      world.close

      capture.video_written?.should be_true
      capture.video_fragmented?.should be_true
      File.write(mp4, io.to_slice)
      streams = ffprobe_streams(mp4)
      streams.find { |s| s["codec_type"] == "video" }.not_nil!["codec_name"].should eq("h264")
      streams.find { |s| s["codec_type"] == "audio" }.not_nil!["codec_name"].should eq("aac")
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "attaches App::VideoCamera to any arbitrary ECS camera entity at an independent resolution" do
    dir = File.tempname("garnet-kino-cam")
    Dir.mkdir_p(dir)
    mp4 = File.join(dir, "camera.mp4")
    begin
      io = IO::Memory.new
      rec = Garnet::App::VideoRecorder.new(io, fps: 30, fragmented: true)

      world = Garnet::World.new
      presenter = ColorBarPresenter.new(320, 240)
      world.add_resource(presenter.as(Garnet::App::Presenter))
      world.add_plugin(Garnet::Scene::Plugin.new)
      world.add_plugin(Garnet::App::Rendering.new)
      world.resource(Garnet::Scene::Screen).resize(320_f32, 240_f32)

      cam = world.spawn(
        Garnet::Scene::Components::Camera2D.new,
        Garnet::Scene::Components::Transform.new,
        Garnet::App::VideoCamera.new(rec, width: 96, height: 54, flush_each_frame: true),
      )
      world.adopt(cam)

      world.driver = Garnet::HeadlessDriver.new(frames: 10, seconds: 1_f32 / 30_f32)
      world.run
      rec.finish
      world.close

      presenter.offscreen_calls.should eq(10)
      rec.video_frames.should eq(10)
      rec.fragments_written.should eq(10) # flushed every frame for live streaming!

      File.write(mp4, io.to_slice)
      streams = ffprobe_streams(mp4)
      v = streams.find { |s| s["codec_type"] == "video" }.not_nil!
      v["codec_name"].should eq("h264")
      v["width"].as_i.should eq(96)
      v["height"].as_i.should eq(54)
    ensure
      FileUtils.rm_rf(dir)
    end
  end
end

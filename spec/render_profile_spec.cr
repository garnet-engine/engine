require "spec"
require "../src/garnet-engine"

# Runs only in builds with the recorder: `crystal spec -Dgarnet_profile`.
{% if flag?(:garnet_profile) %}
  private class PassReportingRenderer
    include Garnet::Graphics::DrawingRenderer

    getter timings = Garnet::Graphics::GPUTimings.new

    def gpu_timings : Garnet::Graphics::GPUTimings?
      @timings
    end

    def renderer_backend_name : String
      "fake"
    end

    def render(draws : Enumerable(Garnet::Graphics::Draw), target : Garnet::Graphics::RenderTarget) : Garnet::Graphics::Texture
      raise "not rendered in this spec"
    end

    # Ends a frame with *passes*, as a real render would.
    def finish_frame(passes : Array(Garnet::Graphics::RenderPassDump)) : Nil
      frame_profiler.begin_frame
      passes.each { |pass| frame_profiler.record_pass(pass) }
      frame_profiler.end_frame(@timings)
    end
  end

  # A presenter whose renderer reports *passes* for each submitted frame.
  private class PassReportingPresenter < Garnet::App::Presenter
    class_getter threads = [] of UInt64
    getter renderer = PassReportingRenderer.new

    def initialize(@passes : Array(Garnet::Graphics::RenderPassDump))
    end

    def submit(frame : Garnet::App::Frame) : Nil
      PassReportingPresenter.threads << Thread.current.object_id
      @renderer.finish_frame(@passes)
    end

    def readback : Garnet::Graphics::Image?
      nil
    end

    def close : Nil
    end

    def drawing_renderer : Garnet::Graphics::DrawingRenderer?
      @renderer
    end
  end

  private def frame(index : Int) : Garnet::App::Frame
    Garnet::App::Frame.new(Garnet::Graphics::Drawing.record { }, 4, 4, 4, 4, Garnet::Color.new(0_f32, 0_f32, 0_f32, 1_f32), index.to_u64)
  end

  private def allocated_during(&) : Int64
    before = GC.stats.total_bytes
    yield
    (GC.stats.total_bytes - before).to_i64
  end

  describe Garnet::RenderProfile do
    it "records each new frame dump's passes into the session" do
      world = Garnet::World.new
      renderer = PassReportingRenderer.new
      recorder = Garnet::RenderProfile.install(world, renderer, directory: Dir.tempdir).not_nil!
      renderer.frame_profiler.enabled?.should be_true
      renderer.timings.enabled?.should be_true
      recorder.meta["backend"].as_s.should eq("fake")
      recorder.path.not_nil!.should start_with(Dir.tempdir)

      renderer.timings.publish([Garnet::Graphics::GPUPassTiming.new("scene", 2.0)])
      renderer.finish_frame([
        Garnet::Graphics::RenderPassDump.new("scene", 64, 64, 1, "rgba8", 5, 9, 120_i64, 1.5),
        Garnet::Graphics::RenderPassDump.new("2d", 64, 64, 1, "rgba8", 2, 2, 4_i64, 0.25),
      ])
      started = Time.instant
      recorder.end_frame(world, started)
      # No new dump: the next frame records no passes.
      recorder.end_frame(world, started)

      session = recorder.session
      session.passes.map { |pass| {pass.frame, session.name(pass.name), pass.draws, pass.gpu_ns} }.should eq([
        {0_u32, "scene", 5, 2_000_000_i64}, {0_u32, "2d", 2, Garnet::Profile::NO_GPU},
      ])
      session.passes.first.cpu_ns.should eq(1_500_000)
      summary = session.summary
      summary.draws.max.should eq(7.0)
      summary.gpu_milliseconds.try(&.max).should eq(2.0)
    end

    it "records without a renderer on this thread" do
      world = Garnet::World.new
      recorder = Garnet::RenderProfile.install(world, nil).not_nil!
      recorder.end_frame(world, Time.instant)
      recorder.session.frames.size.should eq(1)
      recorder.session.passes.should be_empty
    end

    it "records a pipelined presenter's passes from its render thread" do
      world = Garnet::World.new
      passes = [Garnet::Graphics::RenderPassDump.new("scene", 64, 64, 1, "rgba8", 3, 3, 30_i64, 0.5)]
      PassReportingPresenter.threads.clear
      presenter = Garnet::App::PipelinedPresenter.new(-> { PassReportingPresenter.new(passes).as(Garnet::App::Presenter) })
      presenter.drawing_renderer.should be_nil
      recorder = Garnet::RenderProfile.install(world, presenter, directory: Dir.tempdir).not_nil!
      # The first published frame turns the render thread's profiler on.
      4.times do |index|
        presenter.submit(frame(index))
        presenter.readback # waits until the render thread has presented it
        recorder.end_frame(world, Time.instant)
      end
      presenter.close
      session = recorder.session
      session.passes.map { |pass| {session.name(pass.name), pass.draws, pass.cpu_ns} }.should eq([{"scene", 3, 500_000_i64}] * 3)
      session.passes.map(&.frame).should eq([1_u32, 2_u32, 3_u32])
      recorder.meta["backend"].as_s.should eq("fake")
      PassReportingPresenter.threads.uniq.size.should eq(1)
      if presenter.pipelined?
        PassReportingPresenter.threads.first.should_not eq(Thread.current.object_id)
      end
    end

    it "attaches a presenter's own renderer directly" do
      world = Garnet::World.new
      presenter = PassReportingPresenter.new([Garnet::Graphics::RenderPassDump.new("2d", 8, 8, 1, "rgba8", 1, 1, 2_i64, 0.1)])
      recorder = Garnet::RenderProfile.install(world, presenter.as(Garnet::App::Presenter), directory: Dir.tempdir).not_nil!
      presenter.renderer.frame_profiler.enabled?.should be_true
      presenter.submit(frame(0))
      recorder.end_frame(world, Time.instant)
      recorder.session.passes.size.should eq(1)
    end

    it "records frames and passes without allocating once its window is full" do
      world = Garnet::World.new
      world.schedule.add(:update, name: "game.tick") { |_, _| }
      renderer = PassReportingRenderer.new
      recorder = Garnet::Profile::Recorder.new(File.join(Dir.tempdir, "alloc.gprof"), window: 16)
      recorder.attach(world)
      # One profiled frame; each recorded frame then samples its timing.
      world.frame(0.016_f32)
      Garnet::RenderProfile.attach(recorder, renderer)
      renderer.timings.publish([Garnet::Graphics::GPUPassTiming.new("scene", 1.0), Garnet::Graphics::GPUPassTiming.new("ssao", 0.2)])
      passes = [
        Garnet::Graphics::RenderPassDump.new("scene", 64, 64, 1, "rgba8", 5, 9, 120_i64, 1.5),
        Garnet::Graphics::RenderPassDump.new("2d", 64, 64, 1, "rgba8", 2, 2, 4_i64, 0.25),
      ]
      step = -> do
        renderer.finish_frame(passes)
        recorder.end_frame(world, Time.instant)
        nil
      end
      # Fill the window (the rings grow until they hold it), then measure.
      40.times { step.call }
      allocated_during { 1000.times { step.call } }.should eq(0)
      session = recorder.session
      session.frames.size.should eq(16)
      session.passes.size.should eq(16 * 3)
      session.systems.count { |sample| session.name(sample.name) == "game.tick" }.should eq(16)
    end

    it "moves pipelined passes through the feed without allocating" do
      world = Garnet::World.new
      renderer = PassReportingRenderer.new
      recorder = Garnet::Profile::Recorder.new(File.join(Dir.tempdir, "feed.gprof"), window: 16)
      recorder.attach(world)
      feed = Garnet::RenderProfile::PassFeed.new
      recorder.add_collector { |active| feed.drain(active) }
      passes = [Garnet::Graphics::RenderPassDump.new("scene", 64, 64, 1, "rgba8", 5, 9, 120_i64, 1.5)]
      step = -> do
        renderer.finish_frame(passes)
        feed.publish(renderer)
        recorder.end_frame(world, Time.instant)
        nil
      end
      40.times { step.call }
      allocated_during { 1000.times { step.call } }.should eq(0)
      recorder.session.passes.size.should eq(16)
      feed.dropped.should eq(0)
    end
  end
{% end %}

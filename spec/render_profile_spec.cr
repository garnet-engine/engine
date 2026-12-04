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
  end
{% end %}

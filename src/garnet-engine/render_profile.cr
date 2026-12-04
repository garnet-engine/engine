{% if flag?(:garnet_profile) %}
  module Garnet
    # Feeds a renderer's per-pass metrics into a profiling session, in
    # builds compiled with `-Dgarnet_profile`. The app drivers attach their
    # renderer when they install the recorder.
    module RenderProfile
      # Turns on *renderer*'s `FrameProfiler` and GPU timings, and records
      # each new `FrameDump`'s passes (CPU and GPU time, draws, instances
      # and triangles) at the end of every frame.
      def self.attach(recorder : Profile::Recorder, renderer : Graphics::DrawingRenderer) : Nil
        profiler = renderer.frame_profiler
        profiler.enabled = true
        renderer.gpu_timings.try &.enabled = true
        recorder.meta["backend"] = JSON::Any.new(profiler.backend)
        seen = 0_u64
        recorder.add_collector do |active|
          dump = profiler.latest
          if dump && dump.frame != seen
            seen = dump.frame
            dump.passes.each do |pass|
              active.pass(pass.name, pass.cpu_milliseconds.milliseconds, pass.gpu_milliseconds.try(&.milliseconds),
                pass.draws, pass.instances, pass.triangles)
            end
          end
        end
      end

      # Installs the recorder on *world* (see `Profile::Recorder.install`)
      # and attaches *renderer* when there is one on this thread.
      def self.install(world : World, renderer : Graphics::DrawingRenderer?, *, directory : String? = nil) : Profile::Recorder?
        recorder = Profile::Recorder.install(world, directory: directory)
        if recorder && renderer
          attach(recorder, renderer)
        end
        recorder
      end
    end
  end
{% end %}

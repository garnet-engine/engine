{% if flag?(:garnet_profile) %}
  module Garnet
    # Feeds a renderer's per-pass metrics into a profiling session, in
    # builds compiled with `-Dgarnet_profile`. The app drivers attach their
    # renderer, or their pipelined presenter, when they install the
    # recorder.
    module RenderProfile
      # Hands the passes a renderer on another thread (a pipelined
      # presenter's render thread) finished to the World thread's recorder.
      #
      # The render thread calls `#publish` after each frame it presents; the
      # recorder drains the feed at the end of every World frame (see
      # `RenderProfile.attach`). Passes land in the World frame during which
      # the render thread finished them, usually one frame after the World
      # built that frame. Neither side allocates once the buffers have grown
      # to a frame's passes; if the World stops draining, the feed keeps the
      # first `CAPACITY` passes and drops the rest.
      class PassFeed
        # Passes kept between drains.
        CAPACITY = 4096

        private record Entry, name : String, cpu_ns : Int64, gpu_ns : Int64, draws : Int32, instances : Int32,
          triangles : Int64, allocated_bytes : Int64 = 0_i64, gpu_start_ns : Int64? = nil

        @lock = Thread::Mutex.new
        @pending = [] of Entry
        @draining = [] of Entry
        @seen = 0_u64
        @backend : String? = nil
        @backend_noted = false
        @vram_bytes = 0_i64

        # How many passes were dropped because nothing drained them.
        getter dropped = 0

        # Copies *renderer*'s newest finished frame's passes into the feed.
        # The first call turns on its frame profiler and GPU timings, so
        # passes arrive from the next frame on. Call it on the renderer's
        # thread.
        def publish(renderer : Graphics::DrawingRenderer) : Nil
          profiler = renderer.frame_profiler
          unless profiler.enabled?
            profiler.enabled = true
            renderer.gpu_timings.try &.enabled = true
            @lock.synchronize { @backend = profiler.backend }
            return
          end
          frame = profiler.latest_frame
          return if frame == 0 || frame == @seen
          @seen = frame
          @lock.synchronize do
            @vram_bytes = profiler.vram_bytes
            profiler.each_latest_pass do |pass|
              if @pending.size >= CAPACITY
                @dropped += 1
                next
              end
              gpu = pass.gpu_milliseconds
              @pending << Entry.new(pass.name, (pass.cpu_milliseconds * 1e6).to_i64, gpu ? (gpu * 1e6).to_i64 : Profile::NO_GPU,
                pass.draws, pass.instances, pass.triangles, pass.allocated_bytes, pass.gpu_start_ns)
            end
          end
        end

        # Records every pass published since the last drain into *recorder*'s
        # current frame. Call it on the World thread.
        def drain(recorder : Profile::Recorder) : Nil
          backend = nil
          vram = 0_i64
          @lock.synchronize do
            @pending, @draining = @draining, @pending
            backend = @backend
            vram = @vram_bytes
          end
          if backend && !@backend_noted
            @backend_noted = true
            recorder.meta["backend"] = JSON::Any.new(backend)
          end
          recorder.count("vram_bytes", vram.to_f64) if vram > 0
          @draining.each do |entry|
            gpu = entry.gpu_ns == Profile::NO_GPU ? nil : entry.gpu_ns.nanoseconds
            recorder.pass(entry.name, entry.cpu_ns.nanoseconds, gpu, entry.draws, entry.instances, entry.triangles,
              allocated_bytes: entry.allocated_bytes, gpu_start_ns: entry.gpu_start_ns)
          end
          @draining.clear
        end
      end

      # Turns on *renderer*'s `FrameProfiler` and GPU timings, and records
      # each newly finished frame's passes (CPU and GPU time, draws,
      # instances and triangles) at the end of every World frame. Reading
      # them doesn't allocate.
      def self.attach(recorder : Profile::Recorder, renderer : Graphics::DrawingRenderer) : Nil
        profiler = renderer.frame_profiler
        profiler.enabled = true
        renderer.gpu_timings.try &.enabled = true
        recorder.meta["backend"] = JSON::Any.new(profiler.backend)
        seen = 0_u64
        recorder.add_collector do |active|
          frame = profiler.latest_frame
          if frame != 0 && frame != seen
            seen = frame
            vram = profiler.vram_bytes
            active.count("vram_bytes", vram.to_f64) if vram > 0
            profiler.each_latest_pass do |pass|
              active.pass(pass.name, pass.cpu_milliseconds.milliseconds, pass.gpu_milliseconds.try(&.milliseconds),
                pass.draws, pass.instances, pass.triangles, allocated_bytes: pass.allocated_bytes,
                gpu_start_ns: pass.gpu_start_ns)
            end
          end
        end
      end

      # Records the passes of *presenter*'s render thread through a
      # `PassFeed` that the presenter publishes to after each frame.
      def self.attach(recorder : Profile::Recorder, presenter : App::PipelinedPresenter) : PassFeed
        feed = PassFeed.new
        presenter.pass_feed = feed
        recorder.add_collector { |active| feed.drain(active) }
        feed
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

      # Installs the recorder on *world* and attaches *presenter*'s renderer:
      # through a `PassFeed` for a `App::PipelinedPresenter`, whose renderer
      # lives on its render thread, or directly otherwise.
      def self.install(world : World, presenter : App::Presenter, *, directory : String? = nil) : Profile::Recorder?
        recorder = Profile::Recorder.install(world, directory: directory)
        return recorder unless recorder
        if pipelined = presenter.as?(App::PipelinedPresenter)
          attach(recorder, pipelined)
        elsif renderer = presenter.drawing_renderer
          attach(recorder, renderer)
        end
        recorder
      end
    end
  end
{% end %}

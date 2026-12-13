require "garnet-jobs"

{% if flag?(:darwin) %}
  lib LibGarnetQoS
    # QOS_CLASS_USER_INTERACTIVE, the class of the process main thread.
    USER_INTERACTIVE = 0x21_u32
    fun pthread_set_qos_class_self_np(qos_class : UInt32, relative_priority : Int32) : Int32
  end
{% end %}

module Garnet::App
  # Submits frames on a dedicated render thread, one frame behind the World.
  #
  # The World thread builds each immutable `Frame` (in `Rendering`) and
  # pushes it into a depth-1 `Garnet::Pipeline`. The pipeline's own thread
  # owns the real presenter: *factory* runs in the pipeline's `setup`, so the
  # renderer is created on, and its owner checks bind to, the render thread.
  # While the GPU thread submits frame N, the World simulates N+1; it waits
  # only when the GPU falls a whole frame behind.
  #
  # - `#readback` (used by `Capture`) runs on the render thread after every
  #   frame pushed so far, and returns that frame's pixels.
  # - `#release` forwards to the renderer's thread-safe release list.
  # - `#close` drains the last frame, closes the inner presenter (and so
  #   the renderer) on the render thread and joins it. Host plugins call it
  #   before destroying the window.
  #
  # Without `-Dpreview_mt` the pipeline runs inline, which reproduces the
  # unpipelined behaviour exactly. Window and event calls stay on the main
  # thread: frames carry their sizes as data.
  class PipelinedPresenter < Presenter
    # Reads back the latest frame on the render thread.
    private class Readback
      property image : Graphics::Image? = nil
    end

    # Renders an offscreen drawing and reads it back on the render thread.
    private class RenderOffscreen
      getter drawing : Graphics::Drawing
      getter width : Int32
      getter height : Int32
      property image : Graphics::Image? = nil

      def initialize(@drawing, @width, @height)
      end
    end

    # A frame with the native target it must be presented into.
    private record Targeted, frame : Frame, drawable : Void*, surface : Void*

    @pipeline : Pipeline(Frame | Readback | RenderOffscreen | Targeted)
    @inner : Presenter? = nil
    @closed = false
    @aborted = Atomic(Bool).new(false)
    @drawable = Pointer(Void).null
    @surface = Pointer(Void).null
    {% if flag?(:garnet_profile) %}
      @pass_feed : RenderProfile::PassFeed? = nil
    {% end %}

    # Starts the render thread and waits until *factory* has created the
    # inner presenter there. Raises `Pipeline::Error` if it fails.
    #
    # *release_target*, when given, runs on the render thread after a frame
    # with a `#target` was presented, to release the retained drawable.
    def initialize(factory : -> Presenter, *, name : String = "garnet.render", threaded : Bool = Jobs::PARALLEL,
                   @release_target : Proc(Void*, Void*, Nil)? = nil)
      @pipeline = Pipeline(Frame | Readback | RenderOffscreen | Targeted).new(name, depth: 1, threaded: threaded,
        setup: -> { PipelinedPresenter.raise_priority; @inner = factory.call; nil },
        teardown: -> { @inner.try &.close; nil }) do |message|
        consume(message)
      end
      # Setup has run once the pipeline consumed everything pushed so far.
      @pipeline.flush
    end

    # Gives the calling (render) thread the main thread's scheduling class.
    # On macOS and iOS a new thread otherwise runs at a lower QoS and may be
    # placed on efficiency cores, which made pipelined frames slower than
    # unpipelined ones in measurements.
    def self.raise_priority : Nil
      {% if flag?(:darwin) %}
        LibGarnetQoS.pthread_set_qos_class_self_np(LibGarnetQoS::USER_INTERACTIVE, 0)
      {% end %}
    end

    def pipelined? : Bool
      @pipeline.threaded?
    end

    # Waits until every frame queued on the render thread has finished presenting.
    def flush : Nil
      @pipeline.flush unless @closed
    end

    # The renderer lives on the render thread, so there is none to profile
    # on the calling thread; see `#pass_feed=`.
    def drawing_renderer : Graphics::DrawingRenderer?
      nil
    end

    {% if flag?(:garnet_profile) %}
      # Sets the feed the render thread publishes each presented frame's
      # render passes to (`RenderProfile.attach` does), in profiling builds.
      def pass_feed=(feed : RenderProfile::PassFeed?) : Nil
        @pass_feed = feed
      end
    {% end %}

    # Returns how many frames the render thread has finished.
    def frames_presented : UInt64
      @pipeline.consumed
    end

    def submit(frame : Frame) : Nil
      if @drawable.null?
        @pipeline.push(frame)
      else
        @pipeline.push(Targeted.new(frame, @drawable, @surface))
        @drawable = @surface = Pointer(Void).null
      end
    end

    # Attaches *drawable* to the next submitted frame. The caller retains it;
    # `release_target` releases it on the render thread after presenting.
    #
    # Replacing a target that no frame used (the frame was skipped) releases
    # it at once.
    def target(drawable : Void*, surface : Void*) : Nil
      unless @drawable.null?
        @release_target.try &.call(@drawable, @surface)
      end
      @drawable, @surface = drawable, surface
    end

    def readback : Graphics::Image?
      request = Readback.new
      @pipeline.push(request)
      @pipeline.flush
      request.image
    end

    def render_to_image(drawing : Graphics::Drawing, width : Int32, height : Int32) : Graphics::Image?
      request = RenderOffscreen.new(drawing, width, height)
      @pipeline.push(request)
      @pipeline.flush
      request.image
    end

    def request_abort : Nil
      @aborted.set(true, :release)
      @inner.try &.request_abort
    end

    def close : Nil
      return if @closed
      @closed = true
      request_abort
      @pipeline.close
    end

    protected def cache : Graphics::ResidentCache?
      @inner.try &.cache
    end

    # Runs on the render thread after *inner* presented a frame.
    private def publish_passes(inner : Presenter) : Nil
      {% if flag?(:garnet_profile) %}
        if feed = @pass_feed
          inner.drawing_renderer.try { |renderer| feed.publish(renderer) }
        end
      {% end %}
    end

    # Runs on the render thread.
    private def consume(message : Frame | Readback | RenderOffscreen | Targeted) : Nil
      inner = @inner || raise Error.new("Render pipeline has no presenter")
      case message
      in Frame
        return if @aborted.get(:acquire)
        inner.submit(message)
        publish_passes(inner)
      in Readback        then message.image = inner.readback
      in RenderOffscreen then message.image = inner.render_to_image(message.drawing, message.width, message.height)
      in Targeted
        begin
          unless @aborted.get(:acquire)
            inner.target(message.drawable, message.surface)
            inner.submit(message.frame)
            publish_passes(inner)
          end
        ensure
          inner.target(Pointer(Void).null, Pointer(Void).null)
          @release_target.try &.call(message.drawable, message.surface)
        end
      end
    end
  end
end

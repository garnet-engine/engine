require "kino"

module Garnet::App
  # Pure-Crystal MP4 video + audio recorder powered by `Kino` (`kino-h264`,
  # `kino-aac`, `kino-mp4`) with zero external binaries or native dependencies.
  #
  # Accepts either a file *path* (progressive `+faststart` MP4 by default) or
  # any Crystal `IO` (fragmented MP4 by default for continuous live streaming),
  # supports arbitrary output resolutions, optional viewport sub-region
  # cropping, and synchronized stereo/mono AAC-LC audio.
  class VideoRecorder
    DEFAULT_CRF = Kino::Recorder::DEFAULT_QP
    DEFAULT_GOP = Kino::Recorder::DEFAULT_GOP

    alias Region = Kino::H264::Region

    # Destination file path, or `nil` when backed directly by an `IO`.
    getter path : String?
    # Output video framerate.
    getter fps : Int32
    # Quantization parameter (10..48; lower is higher quality).
    getter crf : Int32
    # Optional scaling specification (`WIDTH`, `WIDTHxHEIGHT`, or `HEIGHTp`).
    getter scale : String?
    # Optional pixel crop region applied to source frames before encoding.
    getter region : Region?
    # Whether the output uses fragmented MP4 (`moof`+`mdat` streaming).
    getter? fragmented : Bool
    # Video frames encoded so far.
    getter video_frames = 0
    # Stereo audio sample frames encoded so far.
    getter audio_frames = 0_u64
    # Audio sample rate in Hz, once audio has been written.
    getter audio_sample_rate : Int32? = nil
    # Output dimensions once the first frame has been written.
    getter width = 0
    getter height = 0
    # Whether `#finish` completed successfully.
    getter? finished = false
    # Whether the recorder has been closed or aborted.
    getter? closed = false

    @io : IO?
    @gop_size : Int32
    @accept_audio : Bool
    @audio_channels : Int32
    @audio_bitrate : Int32
    @recorder : Kino::Recorder? = nil
    @rgb_buffer = Bytes.empty
    @buffered_audio = [] of Tuple(Slice(Float32), Int32)

    # Records to a file at *path*. Defaults to progressive `+faststart` MP4.
    def initialize(path : String, *, @fps : Int32 = 30, @scale : String? = nil,
                   @region : Region? = nil, @crf : Int32 = DEFAULT_CRF,
                   @gop_size : Int32 = DEFAULT_GOP, @accept_audio : Bool = true,
                   @audio_channels : Int32 = 2, @audio_bitrate : Int32 = Kino::Recorder::DEFAULT_AUDIO_BITRATE,
                   @fragmented : Bool = false)
      raise ArgumentError.new("Capture video path cannot be empty") if path.empty?
      validate_options
      @path = path
      @io = nil
    end

    # Streams or records into any Crystal *io* (socket, HTTP response, pipe,
    # `IO::Memory`, or `File`). Defaults to fragmented MP4 (`fragmented: true`)
    # so continuous streaming works without seeking or temporary files.
    def initialize(io : IO, *, @fps : Int32 = 30, @scale : String? = nil,
                   @region : Region? = nil, @crf : Int32 = DEFAULT_CRF,
                   @gop_size : Int32 = DEFAULT_GOP, @accept_audio : Bool = true,
                   @audio_channels : Int32 = 2, @audio_bitrate : Int32 = Kino::Recorder::DEFAULT_AUDIO_BITRATE,
                   @fragmented : Bool = true)
      validate_options
      @path = nil
      @io = io
    end

    # Parses an optional scale specification (`"1280"`, `"1280x720"`, `"720p"`)
    # against source dimensions *src_w*x*src_h* and returns even output `{w, h}`.
    def self.resolve_dimensions(src_w : Int32, src_h : Int32, scale : String?) : Tuple(Int32, Int32)
      spec = scale.try(&.strip)
      if spec.nil? || spec.empty?
        return {even_positive(src_w, "#{src_w}"), even_positive(src_h, "#{src_h}")}
      end
      if match = /\A(\d+)[pP]\z/.match(spec)
        h = even_positive(match[1].to_i, spec)
        w = even_positive(((src_w.to_f64 * h / src_h).round.to_i).clamp(2, 16_384), spec)
        {w, h}
      elsif match = /\A(\d+)\z/.match(spec)
        w = even_positive(match[1].to_i, spec)
        h = even_positive(((src_h.to_f64 * w / src_w).round.to_i).clamp(2, 16_384), spec)
        {w, h}
      elsif match = /\A(\d+)[xX](\d+)\z/.match(spec)
        w = even_positive(match[1].to_i, spec)
        h = even_positive(match[2].to_i, spec)
        {w, h}
      else
        raise ArgumentError.new("Invalid capture video scale #{spec.inspect}; expected WIDTH, WIDTHxHEIGHT, or HEIGHTp")
      end
    end

    # Parses a region string `"x,y,w,h"` into a `Region`.
    def self.parse_region(spec : String) : Region
      parts = spec.split(',').map(&.strip)
      unless parts.size == 4
        raise ArgumentError.new("Invalid capture video region #{spec.inspect}; expected x,y,w,h")
      end
      x, y, w, h = parts[0].to_i, parts[1].to_i, parts[2].to_i, parts[3].to_i
      raise ArgumentError.new("Capture video region width and height must be positive") unless w > 0 && h > 0
      Region.new(x, y, w, h)
    end

    private def self.even_positive(value : Int32, raw : String) : Int32
      raise ArgumentError.new("Capture video dimension must be positive: #{raw.inspect}") unless value > 0
      value.even? ? value : value + 1
    end

    private def validate_options : Nil
      raise ArgumentError.new("Capture video FPS must be positive") unless @fps > 0
      raise ArgumentError.new("Capture video GOP size must be positive") unless @gop_size > 0
      unless (0..51).includes?(@crf)
        raise ArgumentError.new("Capture video CRF/QP must be within 0..51, got #{@crf}")
      end
      VideoRecorder.resolve_dimensions(16, 16, @scale)
    end

    # Encodes one rendered `Graphics::Image` frame (applying `#region` crop
    # and `#scale` if configured).
    def write_frame(image : Graphics::Image) : Nil
      raise Error.new("VideoRecorder is already closed") if @closed || @finished
      needed = image.width * image.height * 3
      @rgb_buffer = Bytes.new(needed) if @rgb_buffer.size < needed
      rgb = Screenshot.rgb(image, @rgb_buffer)

      rec = @recorder || start_recorder(image.width, image.height)
      rec.write_rgb(rgb, image.width, image.height, region: @region)
      @video_frames = rec.video_frames
    end

    # Encodes one block of interleaved `Float32` PCM samples.
    def write_audio(samples : Slice(Float32), sample_rate : Int32) : Nil
      return unless @accept_audio
      raise Error.new("VideoRecorder is already closed") if @closed || @finished
      return if samples.empty?
      raise ArgumentError.new("Audio sample rate must be positive") unless sample_rate > 0
      if rec = @recorder
        rec.write_audio(samples, sample_rate)
        @audio_sample_rate = rec.audio_sample_rate
        @audio_frames = rec.audio_frames
      else
        # Audio phase runs before Render on frame 1; buffer until frame 1 sets video size.
        @audio_sample_rate ||= sample_rate
        @buffered_audio << {samples.dup, sample_rate}
      end
    end

    # In `fragmented: true` mode, immediately flushes a `moof` + `mdat` fragment
    # to the backing `IO` for low-latency live streaming.
    def flush_fragment : Nil
      @recorder.try &.flush_fragment
    end

    # Number of fragments flushed so far in fragmented mode.
    def fragments_written : Int32
      @recorder.try(&.fragments_written) || 0
    end

    # Finalizes the MP4 output (flushing remaining audio and writing final boxes).
    def finish : Nil
      return if @finished
      raise Error.new("VideoRecorder was aborted") if @closed
      if rec = @recorder
        rec.finish
        @video_frames = rec.video_frames
        @audio_frames = rec.audio_frames
      end
      @buffered_audio.clear
      @finished = true
    end

    # Aborts an unfinished recording and releases resources.
    def close : Nil
      return if @closed
      @closed = true
      @recorder.try &.close
      @buffered_audio.clear
    end

    private def start_recorder(src_w : Int32, src_h : Int32) : Kino::Recorder
      crop = @region ? @region.not_nil!.clamp(src_w, src_h) : Region.new(0, 0, src_w, src_h)
      out_w, out_h = VideoRecorder.resolve_dimensions(crop.width, crop.height, @scale)
      @width = out_w
      @height = out_h

      qp = @crf.clamp(10, 48)
      rec = if path = @path
              Kino::Recorder.new(
                path,
                width: out_w,
                height: out_h,
                fps: @fps,
                qp: qp,
                gop_size: @gop_size,
                audio_sample_rate: @audio_sample_rate,
                audio_channels: @audio_channels,
                audio_bitrate: @audio_bitrate,
                accept_audio: @accept_audio,
                fragmented: @fragmented,
              )
            elsif io = @io
              Kino::Recorder.new(
                io,
                width: out_w,
                height: out_h,
                fps: @fps,
                qp: qp,
                gop_size: @gop_size,
                audio_sample_rate: @audio_sample_rate,
                audio_channels: @audio_channels,
                audio_bitrate: @audio_bitrate,
                accept_audio: @accept_audio,
                fragmented: @fragmented,
              )
            else
              raise Error.new("VideoRecorder has neither a file path nor an IO")
            end
      @recorder = rec
      unless @buffered_audio.empty?
        @buffered_audio.each { |(samples, rate)| rec.write_audio(samples, rate) }
        @buffered_audio.clear
        @audio_frames = rec.audio_frames
      end
      rec
    end
  end

  # Pure ECS component that attaches a `VideoRecorder` (file or live fragmented
  # MP4 `IO` stream) to ANY `Camera2D` or `Camera3D` entity at an arbitrary
  # resolution, independent of the main window's active camera or viewport.
  #
  # ```
  # cam = world.spawn(Scene::Components::Camera2D.new, Transform.new)
  # rec = App::VideoRecorder.new(socket_io, fps: 30, fragmented: true)
  # cam << App::VideoCamera.new(rec, width: 640, height: 360, flush_each_frame: true)
  # ```
  struct VideoCamera < Garnet::Component
    getter recorder : VideoRecorder
    getter width : Int32
    getter height : Int32
    getter clear_color : Color?
    getter? active : Bool
    getter? flush_each_frame : Bool

    def initialize(@recorder : VideoRecorder, @width : Int32, @height : Int32, *,
                   @clear_color : Color? = nil, @active : Bool = true,
                   @flush_each_frame : Bool = false)
      raise ArgumentError.new("VideoCamera dimensions must be positive") unless @width > 0 && @height > 0
    end
  end
end

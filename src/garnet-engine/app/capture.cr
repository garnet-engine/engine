module Garnet::App
  # Scripted, deterministic runs for smoke tests, screenshots, and MP4 video
  # captures with frame-locked audio.
  #
  # - *frames*: exit after this many frames.
  # - *fixed*: advance exactly one fixed step per frame (`FramePolicy#fixed_delta`),
  #   keep running without focus, and (with a hidden window) never wait on the user.
  # - *directory* and *shots*: after rendering those frame numbers (1-based;
  #   the last frame when *shots* and *named* are empty), write
  #   `frame-NNNNN.png` there, sRGB-encoded.
  # - *named*: shots by name, written as `<name>.png` after their frame, for
  #   example `{"title" => 1, "boss" => 940}`.
  # - *format*: image format and file extension: `"png"` (default), `"qoi"`
  #   (about 5x faster to write, for bulk captures) or `"ppm"`.
  # - *video*: write an H.264 `.mp4` video of the run to this path via `ffmpeg`.
  #   When `Audio::Plugin` is present and *video_audio* is true (the default),
  #   audio is mixed deterministically on the world thread and muxed as AAC.
  # - *fps*: output video framerate (defaults to the simulation fixed rate,
  #   usually 60; lower rates subsample smoothly while keeping full audio sync).
  # - *video_scale*: optional output scaling (`"1280"`, `"1280x720"`, `"720p"`).
  # - *video_crf*: H.264 CRF quality (`0..51`, default `20`).
  # - *tape*: replay scripted input through `Input::Plugin`, one tick per frame.
  # - *record*: write the input seen during the run to this path as a tape.
  #
  # Systems can also take a shot of the current frame on demand, for moments
  # that don't fall on a known frame:
  #
  # ```
  # world.plugin?(App::Capture).try &.shoot("boss-roar") # boss-roar.png
  # ```
  #
  # `on_finish` callbacks run at the last frame, before the world exits, and
  # may raise to fail the run. `App::Desktop` installs `.from_env` automatically.
  class Capture
    include Garnet::Plugin

    # Frame limit.
    getter frames : Int32?
    # Screenshot directory.
    getter directory : String?
    # Frames to capture.
    getter shots : Array(Int32)
    # Named shots: name to frame.
    getter named : Hash(String, Int32)
    # Whether each frame advances exactly one fixed step.
    getter? fixed : Bool
    # Whether the host window should stay hidden.
    getter? hidden : Bool
    # Image format and extension of written shots.
    getter format : String
    # Output MP4 video path, when recording video to a file.
    getter video : String?
    # Output MP4 IO stream, when streaming video directly to an `IO`.
    getter video_io : IO?
    # Requested video framerate, or `nil` to match the simulation fixed rate.
    getter fps : Int32?
    # Whether video capture records and muxes `Audio::Plugin` output.
    getter? video_audio : Bool
    # Optional video scaling specification.
    getter video_scale : String?
    # Optional viewport crop region (`x, y, width, height`).
    getter video_region : VideoRecorder::Region?
    # H.264 quantization quality (`0..51`, lower is higher quality).
    getter video_crf : Int32
    # Whether to write fragmented MP4 (`moof`+`mdat`, ideal for live streaming).
    getter? video_fragmented : Bool
    # Paths of screenshots written so far.
    getter written = [] of String
    # Frames rendered so far.
    getter count = 0
    # Video frames encoded so far.
    getter video_frames = 0
    # Stereo audio sample frames captured so far.
    getter audio_frames = 0_u64
    # Whether the output MP4 video has been finalized.
    getter? video_written = false

    @finish = [] of Proc(World, Nil)
    @requests = [] of String?
    @inspections = [] of Proc(Graphics::Image, Nil)
    @recorder : VideoRecorder? = nil
    @video_step = 1.0
    @video_accum = 0.0

    def initialize(*, @frames : Int32? = nil, @directory : String? = nil, shots : Enumerable(Int32) = [] of Int32,
                   named : Hash(String, Int32) = {} of String => Int32,
                   @tape : Input::Tape? = nil, @record : String? = nil, @fixed : Bool = true, hidden : Bool? = nil,
                   @format : String = "png", @video : String? = nil, @video_io : IO? = nil, @fps : Int32? = nil,
                   @video_audio : Bool = true, @video_scale : String? = nil,
                   @video_region : VideoRecorder::Region? = nil,
                   @video_crf : Int32 = VideoRecorder::DEFAULT_CRF,
                   video_fragmented : Bool? = nil)
      unless {"png", "qoi", "ppm"}.includes?(@format)
        raise ArgumentError.new("Capture format must be png, qoi or ppm, not #{@format.inspect}")
      end
      if (limit = @frames) && limit < 1
        raise ArgumentError.new("Capture frame limit must be positive")
      end
      if (rate = @fps) && rate < 1
        raise ArgumentError.new("Capture video FPS must be positive")
      end
      if @video && @video_io
        raise ArgumentError.new("Specify either video path or video_io, not both")
      end
      @video_fragmented = video_fragmented.nil? ? !@video_io.nil? : video_fragmented
      if @video || @video_io
        VideoRecorder.resolve_dimensions(16, 16, @video_scale)
        unless (0..51).includes?(@video_crf)
          raise ArgumentError.new("Capture video CRF must be within 0..51, got #{@video_crf}")
        end
      end
      @shots = shots.to_a
      named.each_key { |name| Capture.check_name(name) }
      @named = named.dup
      @hidden = hidden.nil? ? !@frames.nil? : hidden
    end

    # Writes a screenshot of the current frame once it has rendered: to
    # `<name>.png` in the capture directory, or `frame-NNNNN.png` without a
    # name. Call it from any system, for example when a boss roars. Does
    # nothing without a directory. Raises `ArgumentError` for a name that
    # isn't a plain file name.
    def shoot(name : String? = nil) : Nil
      Capture.check_name(name) if name
      @requests << name
    end

    # Like `#shoot`, and also yields the frame's image to *block* once it has
    # rendered, for checks on its pixels (blank frames, flicker, colours). The
    # block runs even without a capture directory, and shares the readback
    # with any shots of that frame.
    def shoot(name : String? = nil, &block : Graphics::Image ->) : Nil
      shoot(name)
      @inspections << block
    end

    protected def self.check_name(name : String) : Nil
      if name.empty? || name.includes?('/') || name.includes?('\\') || name.starts_with?('.')
        raise ArgumentError.new("Invalid capture shot name #{name.inspect}")
      end
    end

    # Builds a capture from environment variables, or returns `nil` when none
    # is set:
    #
    # - `GARNET_CAPTURE_FRAMES`: frame limit;
    # - `GARNET_CAPTURE_DIR`: screenshot directory;
    # - `GARNET_CAPTURE_SHOTS`: comma-separated frame numbers to capture, or
    #   `name=frame` entries for named shots;
    # - `GARNET_CAPTURE_VIDEO`: output `.mp4` video path (pure-Crystal H.264 + AAC);
    # - `GARNET_CAPTURE_FPS`: output video framerate (defaults to simulation FPS);
    # - `GARNET_CAPTURE_VIDEO_AUDIO`: set to `0`/`false`/`off` to omit audio;
    # - `GARNET_CAPTURE_VIDEO_SCALE`: optional scale (`1280`, `1280x720`, `720p`);
    # - `GARNET_CAPTURE_VIDEO_REGION`: optional viewport crop `x,y,w,h`;
    # - `GARNET_CAPTURE_VIDEO_CRF`: H.264 quantization quality (`0..51`, default `24`);
    # - `GARNET_CAPTURE_VIDEO_FRAGMENTED=1`: emit fragmented MP4 (`moof`+`mdat`);
    # - `GARNET_CAPTURE_TAPE`: input tape JSON to replay;
    # - `GARNET_CAPTURE_RECORD`: path to write the recorded input tape;
    # - `GARNET_CAPTURE_REALTIME=1`: use the wall clock instead of fixed steps;
    # - `GARNET_CAPTURE_VISIBLE=1`: show the window;
    # - `GARNET_CAPTURE_FORMAT`: `png` (default), `qoi` or `ppm`.
    def self.from_env(env = ENV) : Capture?
      frames = env["GARNET_CAPTURE_FRAMES"]?.presence
      directory = env["GARNET_CAPTURE_DIR"]?.presence
      tape = env["GARNET_CAPTURE_TAPE"]?.presence
      record = env["GARNET_CAPTURE_RECORD"]?.presence
      video = env["GARNET_CAPTURE_VIDEO"]?.presence
      return nil unless frames || directory || tape || record || video
      shots = [] of Int32
      named = {} of String => Int32
      env["GARNET_CAPTURE_SHOTS"]?.presence.try &.split(',').each do |entry|
        name, separator, frame = entry.strip.rpartition('=')
        separator.empty? ? shots << frame.to_i : (named[name] = frame.to_i)
      end
      audio_env = env["GARNET_CAPTURE_VIDEO_AUDIO"]?.try(&.strip.downcase)
      video_audio = !{"0", "false", "off", "no"}.includes?(audio_env)
      frag_env = env["GARNET_CAPTURE_VIDEO_FRAGMENTED"]?.try(&.strip.downcase)
      video_fragmented = {"1", "true", "on", "yes"}.includes?(frag_env)
      region = env["GARNET_CAPTURE_VIDEO_REGION"]?.presence.try { |spec| VideoRecorder.parse_region(spec) }
      new(frames: frames.try(&.to_i), directory: directory, shots: shots, named: named,
        tape: tape.try { |path| File.open(path) { |io| Input::Tape.from_json(io) } }, record: record,
        fixed: env["GARNET_CAPTURE_REALTIME"]? != "1",
        hidden: env["GARNET_CAPTURE_VISIBLE"]? == "1" ? false : nil,
        format: env["GARNET_CAPTURE_FORMAT"]?.presence || "png",
        video: video,
        fps: env["GARNET_CAPTURE_FPS"]?.presence.try(&.to_i),
        video_audio: video_audio,
        video_scale: env["GARNET_CAPTURE_VIDEO_SCALE"]?.presence,
        video_region: region,
        video_crf: env["GARNET_CAPTURE_VIDEO_CRF"]?.presence.try(&.to_i) || VideoRecorder::DEFAULT_CRF,
        video_fragmented: video_fragmented)
    end

    # Registers *block* to run (and possibly raise) at the final frame.
    def on_finish(&block : World ->) : Nil
      @finish << block
    end

    def build(world : World) : Nil
      input = world.require_plugin(Input::Plugin)
      policy = world.resource(FramePolicy) { FramePolicy.new }
      if @fixed
        policy.fixed_delta = world.schedule.fixed_seconds.to_f64.seconds
        policy.pause_when_unfocused = false
      end
      input.record if @record
      if tape = @tape
        input.replay(tape)
      end
      if @video || @video_io
        sim_fps = 1.0 / world.schedule.fixed_seconds.to_f64
        target_fps = @fps || {sim_fps.round.to_i, 1}.max
        @video_step = {target_fps.to_f64 / sim_fps, 1.0}.min
        @video_accum = 1.0 - @video_step
        @recorder = if video_path = @video
                      VideoRecorder.new(
                        video_path,
                        fps: target_fps,
                        scale: @video_scale,
                        region: @video_region,
                        crf: @video_crf,
                        accept_audio: @video_audio,
                        fragmented: @video_fragmented,
                      )
                    elsif io = @video_io
                      VideoRecorder.new(
                        io,
                        fps: target_fps,
                        scale: @video_scale,
                        region: @video_region,
                        crf: @video_crf,
                        accept_audio: @video_audio,
                        fragmented: @video_fragmented,
                      )
                    end
        setup_audio_capture(world) if @video_audio
      end
      world.schedule.add(:render, order: 1_000, name: "capture.frame") { |w, _| frame(w, input) }
    end

    def close(world : World) : Nil
      if recorder = @recorder
        begin
          finalize_video unless recorder.finished? || recorder.closed?
        ensure
          recorder.close
        end
      end
    end

    private def setup_audio_capture(world : World) : Nil
      {% if Garnet.has_constant?(:Audio) %}
        {% if Garnet::Audio.has_constant?(:Plugin) %}
          world.resource(Garnet::Audio::OfflineCapture) { Garnet::Audio::OfflineCapture.new }
          world.plugin?(Garnet::Audio::Plugin).try &.use_headless!
          world.schedule.add(:startup, order: -10_000, name: "capture.audio.setup") do |w, _|
            w.plugin?(Garnet::Audio::Plugin).try &.use_headless!
          end
          world.schedule.add(:audio, order: 1_000, name: "capture.audio") do |w, _|
            if (recorder = @recorder) && !recorder.finished? && !recorder.closed?
              if audio = w.plugin?(Garnet::Audio::Plugin)
                headless = audio.headless || audio.use_headless!
                if headless && !headless.last.empty?
                  recorder.write_audio(headless.last, audio.output.sample_rate)
                  @audio_frames = recorder.audio_frames
                end
              end
            end
          end
        {% end %}
      {% end %}
    end

    private def frame(world : World, input : Input::Plugin) : Nil
      @count += 1
      last = (limit = @frames) && @count >= limit
      names = @requests.dup
      @requests.clear
      inspections = @inspections.dup
      @inspections.clear
      @named.each { |name, frame| names << name if frame == @count }
      names << nil if @shots.includes?(@count) || (last && @shots.empty? && @named.empty?)
      directory = @directory
      record_video_frame = false
      if (recorder = @recorder) && !recorder.finished? && !recorder.closed?
        @video_accum += @video_step
        if @video_accum >= 1.0 - 1e-9
          @video_accum -= 1.0
          record_video_frame = true
        end
      end
      if record_video_frame || (directory && !names.empty?) || !inspections.empty?
        if image = world.resource?(Presenter).try(&.readback)
          if record_video_frame && (recorder = @recorder)
            recorder.write_frame(image)
            @video_frames = recorder.video_frames
          end
          if directory
            names.uniq.each do |name|
              path = File.join(directory, "#{name || "frame-#{@count.to_s.rjust(5, '0')}"}.#{@format}")
              Screenshot.write(image, path)
              @written << path
            end
          end
          inspections.each &.call(image)
        end
      end
      return unless last
      finalize_video
      if (path = @record) && (tape = input.recording)
        Dir.mkdir_p(File.dirname(path))
        File.write(path, tape.to_json)
      end
      @finish.each(&.call(world))
      world.exit
    end

    private def finalize_video : Nil
      recorder = @recorder || return
      return if recorder.finished? || recorder.closed?
      recorder.finish
      @video_frames = recorder.video_frames
      @audio_frames = recorder.audio_frames
      @video_written = recorder.video_frames > 0
    end
  end
end

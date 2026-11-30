require "garnet-engine/ios"
require "garnet-ui/plugin"
require "garnet-ui/ios"
require "garnet-audio/plugin"

module Garnet::Examples::IOSHost
  # Pure ECS iOS host probe exercising `Garnet::DefaultPlugins` (via `App::IOS`),
  # `Audio::Plugin`, `UI::Plugin`, `UI::IOSBridge`, touch handling, and lifecycle
  # / audio-session interruption logging (`GARNET_IOS_HOST ...`).
  struct OpenEditor
  end

  class ProbeState
    property frames : Int32 = 0
    property touches : Int32 = 0
    property interrupted : Bool = false
    property audio_at_resume : UInt64? = nil
    property loop_path : String? = nil
    getter editor = Garnet::UI::TextBuffer.new("Input test", multiline: true)
    property bridge : Garnet::UI::IOSBridge? = nil

    def record(message : String) : Nil
      line = "GARNET_IOS_HOST pid=#{Process.pid} #{message}"
      puts line
      STDOUT.flush
      File.open(File.join(Dir.tempdir, "garnet-host-probe.log"), "a") { |io| io.puts(line) }
    rescue IO::Error
      nil
    end
  end

  class Probe
    include Garnet::Plugin

    alias A = Garnet::Audio
    alias U = Garnet::UI
    alias L = Garnet::Layout

    EVEN_BG = Garnet::Color.new(0.06_f32, 0.2_f32, 0.5_f32, 1_f32)
    ODD_BG  = Garnet::Color.new(0.4_f32, 0.2_f32, 0.05_f32, 1_f32)

    def build(world : Garnet::World) : Nil
      world.require_plugin(A::Plugin)
      state = world.resource(ProbeState) { ProbeState.new }

      root = U::Widgets.panel(U::Style.new(layout: L::Style.new(padding: 24_f32)))
      button = U::Widgets.button(style: U::Style.new(
        layout: L::Style.new(width: L::Length.points(90), height: L::Length.points(48)),
        background: Garnet::Color.new(0.15_f32, 0.7_f32, 0.8_f32, 1_f32),
      ))
      button << U::Semantics.new(:button, "Open text editor")
      button[U::Interactive].state.on_click_emit(OpenEditor.new)
      root << button

      ui = world.add_plugin(U::Plugin.new(root))
      state.bridge = U::IOSBridge.new(ui.router)

      world.resource(Garnet::Lifecycle).subscribe(world) do |event|
        state.interrupted = true if event.audio_interrupted?
        state.interrupted = false if event.audio_restored?
        if event.surface_available? && !state.loop_path
          prepare_audio(world, state)
        end
        clock = world.resource?(A::Output).try(&.sample_clock) || 0_u64
        state.audio_at_resume = clock if event.surface_available?
        if event.surface_available? && state.interrupted
          state.record("AudioActivationRequested")
          Garnet::IOS.request_audio_activation
        end
        state.record("#{event} frames=#{state.frames} audio_clock=#{clock} touches=#{state.touches}")
      end

      world.schedule.add(:update, name: "ios_host.probe") do |w, _|
        s = w.resource(ProbeState)
        s.frames += 1

        w.events(Garnet::Input::TouchEvent).each do |touch|
          if touch.phase.begin?
            s.touches += 1
            w.resource(Garnet::Scene::RenderQueue).clear_color = s.touches.even? ? EVEN_BG : ODD_BG
          end
        end

        w.events(OpenEditor).each do
          s.bridge.try &.open_text(s.editor, L::Rect.new(24_f32, 86_f32, 210_f32, 72_f32))
        end

        if (previous = s.audio_at_resume) && (output = w.resource?(A::Output))
          clock = output.sample_clock
          if clock > previous
            s.record("AudioProgress frames=#{s.frames} audio_clock=#{clock}")
            s.audio_at_resume = nil
          end
        end
      end

      world.schedule.add(:post_update, order: 100, name: "ios_host.bridge") do |w, _|
        if frame = w.plugin(U::Plugin).frame
          w.resource(ProbeState).bridge.try &.present(frame)
        end
      end
    end

    def close(world : Garnet::World) : Nil
      if state = world.resource?(ProbeState)
        state.bridge.try &.close
        state.bridge = nil
        if (path = state.loop_path) && File.exists?(path)
          File.delete(path)
        end
      end
    end

    private def prepare_audio(world : Garnet::World, state : ProbeState) : Nil
      path = File.join(Dir.tempdir, "garnet-host-loop.wav")
      state.loop_path = path
      rate = A::SAMPLE_RATE.to_u32
      extent = rate * 4
      File.open(path, "wb") do |io|
        io << "RIFF"
        io.write_bytes(extent + 36_u32, IO::ByteFormat::LittleEndian)
        io << "WAVEfmt "
        io.write_bytes(16_u32, IO::ByteFormat::LittleEndian)
        io.write_bytes(1_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(1_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(rate, IO::ByteFormat::LittleEndian)
        io.write_bytes(rate * 2, IO::ByteFormat::LittleEndian)
        io.write_bytes(2_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(16_u16, IO::ByteFormat::LittleEndian)
        io << "data"
        io.write_bytes(extent, IO::ByteFormat::LittleEndian)
        io.write(Bytes.new(extent))
      end
      world.resource(A::Output).stream(path, loop: true)
    rescue ex
      STDERR.puts "GARNET_IOS_HOST audio_error=#{ex.message}"
    end
  end
end

world = Garnet::World.new
world.add_plugins(Garnet::DefaultPlugins.new(clear_color: Garnet::Examples::IOSHost::Probe::EVEN_BG))
world.add_plugin(Garnet::Examples::IOSHost::Probe.new)
world.run

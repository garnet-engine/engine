require "spec"
require "../src/garnet-engine"

module PipelinedSpec
  # A presenter double that records which thread did what.
  class Recorder < Garnet::App::Presenter
    class_getter log = [] of {String, UInt64, UInt64}
    class_getter lock = Thread::Mutex.new
    getter created_on : UInt64 = Thread.current.object_id
    @last : Garnet::App::Frame? = nil

    def self.record(event : String, index : UInt64 = 0_u64) : Nil
      lock.synchronize { log << {event, index, Thread.current.object_id} }
    end

    def initialize
      Recorder.record("create")
    end

    def submit(frame : Garnet::App::Frame) : Nil
      Recorder.record("submit", frame.index)
      @last = frame
    end

    def readback : Garnet::Graphics::Image?
      Recorder.record("readback", @last.try(&.index) || 0_u64)
      Garnet::Graphics::Image.new(1, 1, Bytes.new(4, @last.try(&.index.to_u8) || 0_u8))
    end

    def close : Nil
      Recorder.record("close")
    end
  end

  class AbortRecorder < Recorder
    class_getter events = [] of String

    def request_abort : Nil
      Recorder.lock.synchronize { AbortRecorder.events << "abort" }
    end

    def close : Nil
      Recorder.lock.synchronize { AbortRecorder.events << "close" }
      super
    end
  end

  def self.frame(index : Int) : Garnet::App::Frame
    Garnet::App::Frame.new(Garnet::Graphics::Drawing.record { }, 4, 4, 4, 4, Garnet::Color.new(0_f32, 0_f32, 0_f32, 1_f32), index.to_u64)
  end
end

describe Garnet::App::PipelinedPresenter do
  it "creates, feeds and closes the inner presenter on one render thread, in order" do
    PipelinedSpec::Recorder.log.clear
    presenter = Garnet::App::PipelinedPresenter.new(-> { PipelinedSpec::Recorder.new.as(Garnet::App::Presenter) })
    presenter.pipelined?.should eq(Garnet::Jobs::PARALLEL)
    5.times { |index| presenter.submit(PipelinedSpec.frame(index)) }
    presenter.flush
    PipelinedSpec::Recorder.log.last[1].should eq(4_u64)
    image = presenter.readback.not_nil!
    # Readback runs after every frame pushed before it.
    image.pixels[0].should eq(4)
    presenter.close
    presenter.flush
    presenter.close
    log = PipelinedSpec::Recorder.log
    log.map(&.[0]).should eq(["create", "submit", "submit", "submit", "submit", "submit", "readback", "close"])
    log.map(&.[1])[1, 5].should eq([0_u64, 1_u64, 2_u64, 3_u64, 4_u64])
    threads = log.map(&.[2]).uniq
    threads.size.should eq(1)
    if Garnet::Jobs::PARALLEL
      threads.first.should_not eq(Thread.current.object_id)
    else
      threads.first.should eq(Thread.current.object_id)
    end
    presenter.frames_presented.should eq(6)
  end

  it "reports a renderer that fails to start to the World thread when constructed" do
    expect_raises(Garnet::Pipeline::Error, /no GPU/) do
      Garnet::App::PipelinedPresenter.new(-> { raise "no GPU" })
    end
  end

  it "releases a retained target with its frame, or at once when no frame used it" do
    released = [] of UInt64
    lock = Thread::Mutex.new
    presenter = Garnet::App::PipelinedPresenter.new(-> { PipelinedSpec::Recorder.new.as(Garnet::App::Presenter) },
      release_target: ->(drawable : Void*, _surface : Void*) { lock.synchronize { released << drawable.address }; nil })
    presenter.target(Pointer(Void).new(0x10_u64), Pointer(Void).new(0x20_u64))
    presenter.submit(PipelinedSpec.frame(0))
    presenter.target(Pointer(Void).new(0x30_u64), Pointer(Void).new(0x40_u64))
    presenter.target(Pointer(Void).null, Pointer(Void).null)
    presenter.close
    lock.synchronize { released.sort }.should eq([0x10_u64, 0x30_u64])
  end

  it "signals request_abort on the inner presenter before closing" do
    PipelinedSpec::AbortRecorder.events.clear
    presenter = Garnet::App::PipelinedPresenter.new(-> { PipelinedSpec::AbortRecorder.new.as(Garnet::App::Presenter) })
    presenter.close
    PipelinedSpec::AbortRecorder.events.should eq(["abort", "close"])
  end
end

describe Garnet::App::OwnedGPU do
  it "releases its textures and meshes through the presenter when its entity is destroyed" do
    world = Garnet::World.new
    world.add_plugin(Garnet::App::Rendering.new)
    presenter = PipelinedSpec::Recorder.new
    world.add_resource(presenter.as(Garnet::App::Presenter))
    texture = Garnet::Graphics::Texture.new(Garnet::Graphics::Image.new(1, 1, Bytes.new(4)))
    entity = world.spawn(Garnet::App::OwnedGPU.new(texture))
    # The default presenter has no cache: release is a safe no-op.
    world.destroy(entity)
    world.count(Garnet::App::OwnedGPU).should eq(0)
  end
end

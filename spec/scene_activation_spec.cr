require "spec"
require "file_utils"
require "random/secure"
require "../src/garnet-engine/scene_activation"

describe Garnet::SceneActivation do
  it "preserves the active scene until a replacement is fully ready and built" do
    root = File.join(Dir.tempdir, "garnet-activation-#{Random::Secure.hex(8)}")
    Dir.mkdir(root)
    File.write(File.join(root, "map"), "map")
    manifest = Garnet::Content::Manifest.new([Garnet::Content::Asset.new("map", "map")])
    loader = Garnet::Content::Loader.new(manifest, root)
    set = Garnet::Content::ResidentSet(String).new(loader, upload_budget: 16_i64) do |id, sources|
      value = sources[id].open(&.gets_to_end)
      Garnet::Content::Staged(String).new(value.bytesize.to_i64, -> { value })
    end
    world = Garnet::World.new
    activation = Garnet::SceneActivation(String).new(world, set)
    activation.request(["map"]) do |assets|
      assets["map"].should eq("map")
      Garnet::Entity.new
    end
    deadline = Time.instant + 5.seconds
    until activation.active
      set.pump
      activation.poll
      raise "Scene activation timed out" if Time.instant > deadline
      sleep 1.millisecond
    end
    first = activation.active.not_nil!
    activation.request(["map"]) { |_| raise "Invalid scene" }
    activation.poll
    activation.error.not_nil!.message.should eq("Invalid scene")
    activation.active.should be(first)
    first.dead?.should be_false
    activation.request(["map"]) { |_| Garnet::Entity.new }
    world.boundary do
      activation.poll
      activation.active.should be(first)
    end
    first.dead?.should be_true
    set.resident_bytes.should eq(3_i64)
    activation.close
    activation.closed?.should be_true
    set.resident_bytes.should eq(0_i64)
    expect_raises(Garnet::Content::ClosedError, "Scene activation is closed") do
      activation.request(["map"]) { |_| Garnet::Entity.new }
    end
  ensure
    activation.try &.close
    set.try &.close
    loader.try &.close
    FileUtils.rm_r(root) if root
  end
end

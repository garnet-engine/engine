require "spec"
require "../src/garnet-engine/authored_scene_activation"
require "../src/garnet-engine/navigation"

private module NavFixture
  alias D = Garnet::SceneData
  alias Grid = Garnet::Navigation::Grid
  ROOT = "#{__DIR__}/fixtures/navigation"

  struct Setup < Garnet::Component
    getter grid : String

    def initialize(@grid)
    end
  end

  struct Walkable < Garnet::Component
    getter grid : Grid

    def initialize(@grid)
    end
  end

  BINDING = D::Binding(Setup).new(
    D::Schema.new("level.navigation", 1, [D::Field.asset("grid", "nav-grid")]),
    read: ->(p : D::Properties) { Setup.new(p.text("grid")) },
    write: ->(s : Setup) { {"grid" => JSON::Any.new(s.grid)} })

  struct Visits < Garnet::Component
    getter count : Int32

    def initialize(@count = 0)
    end
  end

  VISITS = D::Binding(Visits).new(
    D::Schema.new("level.visits", 1, [D::Field.new("count", :number, minimum: 0.0)]),
    read: ->(p : D::Properties) { Visits.new(p.number("count").to_i) },
    write: ->(v : Visits) { {"count" => JSON::Any.new(v.count.to_i64)} })

  def self.install(entity, grids)
    entity << Walkable.new(grids[entity[Setup].grid])
    entity
  end

  def self.pump(set, &)
    deadline = Time.instant + 5.seconds
    until yield
      raise "navigation grid timed out" if Time.instant > deadline
      sleep 1.millisecond
      set.pump
    end
  end
end

describe "Authored navigation scene activation" do
  it "validates typed IDs before acquisition and swaps the leased grid at a world boundary" do
    registry = Garnet::SceneData::Registry.new
    registry.register(NavFixture::BINDING, NavFixture::Setup) { |setup| setup }
    ids = %w(courtyard tunnel missing)
    ids.each { |id| registry.asset(id, "nav-grid") }
    field = registry.schema("level.navigation").fields.first
    registry.asset_ids(field.reference_type.not_nil!).should eq(ids)
    registry.scene_asset("room", File.read(File.join(NavFixture::ROOT, "room.json")))
    source = %({"version":1,"root":{"id":"level","instance":"room"}})
    manifest = Garnet::Content::Manifest.new(ids.map { |id| Garnet::Content::Asset.new(id, id) })
    loader = Garnet::Content::Loader.new(manifest, NavFixture::ROOT)
    retired = [] of NavFixture::Grid
    set = Garnet::Content::ResidentSet(NavFixture::Grid).new(loader, upload_budget: 16_i64,
      retire: ->(grid : NavFixture::Grid) { retired << grid; nil }) do |id, sources|
      costs = sources[id].open(&.gets_to_end).split.map(&.to_f32)
      Garnet::Content::Staged(NavFixture::Grid).new(12_i64, -> { NavFixture::Grid.new(3, 1, costs) })
    end
    world = Garnet::World.new
    activation = Garnet::SceneActivation(NavFixture::Grid).new(world, set)
    load = ->(doc : String) do
      activation.request_scene(registry, doc, "nav-grid") { |scene, assets| NavFixture.install(scene.root, assets) }
    end
    document = Garnet::SceneData::Document.new(registry, source)
    load.call(document.to_json)
    NavFixture.pump(set) { activation.poll; activation.active }
    first = activation.active.not_nil!
    grid = first[NavFixture::Walkable].grid
    grid.path({0, 0}, {2, 0}).should eq([{0, 0}, {1, 0}, {2, 0}])

    replacement = File.read(File.join(NavFixture::ROOT, "room.json"))
    expect_raises(Garnet::SceneData::Error, /asset of type/) { load.call(replacement.sub("courtyard", "unknown")) }
    world.boundary do
      expect_raises(Garnet::SceneData::Error, /World boundary/) { load.call(replacement.sub("courtyard", "tunnel")) }
    end
    load.call(replacement.sub("courtyard", "missing"))
    NavFixture.pump(set) { activation.poll; activation.error }
    activation.active.should be(first)
    first[NavFixture::Walkable].grid.path({0, 0}, {2, 0}).should_not be_nil
    retired.should be_empty

    load.call(replacement.sub("courtyard", "tunnel"))
    NavFixture.pump(set) { set.resident_bytes == 24 }
    world.boundary do
      activation.poll
      activation.cancel
    end
    retired.size.should eq(1)
    activation.active.should be(first)
    set.resident_bytes.should eq(12)

    # A factory can cancel its own replacement while attaching the ready grid.
    activation.request_scene(registry, source, "nav-grid") do |scene, assets|
      NavFixture.install(scene.root, assets)
      activation.cancel
    end
    activation.poll
    activation.active.should be(first)
    first.dead?.should be_false

    # Code uses the same setup, factory, and resident grid as the authored room.
    activation.request(["courtyard"]) do |assets|
      root = Garnet::Entity.new
      root << NavFixture::Setup.new("courtyard")
      NavFixture.install(root, assets)
    end
    world.boundary do
      activation.poll
      first.dead?.should be_false
    end
    first.dead?.should be_true
    activation.active.not_nil![NavFixture::Walkable].grid.should be(grid)
    before = document.to_json
    expect_raises(Garnet::SceneData::Error, /asset of type/) do
      document.edit_live { |draft| draft.set_override("level", "room", "level.navigation", "grid", JSON::Any.new("unknown")) }
    end
    document.to_json.should eq(before)
    document.preview.root[NavFixture::Setup].grid.should eq("courtyard")
    document.edit_live { |draft| draft.set_override("level", "room", "level.navigation", "grid", JSON::Any.new("tunnel")) }
    load.call(document.to_json)
    NavFixture.pump(set) { set.resident_bytes == 24 }
    world.boundary do
      activation.poll
      retired.should_not contain(grid)
      activation.active.not_nil![NavFixture::Walkable].grid.should be(grid)
    end
    retired.last.should be(grid)
    tunnel = activation.active.not_nil![NavFixture::Walkable].grid
    tunnel.path({0, 0}, {2, 0}).should be_nil
    set.resident_bytes.should eq(12)
    activation.close
    retired.last.should be(tunnel)
    set.resident_bytes.should eq(0)
  ensure
    activation.try &.close
    set.try &.close
    loader.try &.close
  end
  it "requests a registered scene asset with overrides and restores runtime state before adoption" do
    registry = Garnet::SceneData::Registry.new
    registry.register(NavFixture::BINDING, NavFixture::Setup) { |setup| setup }
    %w(courtyard tunnel).each { |id| registry.asset(id, "nav-grid") }
    registry.scene_asset("room", File.read(File.join(NavFixture::ROOT, "room.json")))
    registry.state(NavFixture::VISITS, NavFixture::Visits)
    manifest = Garnet::Content::Manifest.new(%w(courtyard tunnel).map { |id| Garnet::Content::Asset.new(id, id) })
    loader = Garnet::Content::Loader.new(manifest, NavFixture::ROOT)
    set = Garnet::Content::ResidentSet(NavFixture::Grid).new(loader, upload_budget: 16_i64) do |id, sources|
      costs = sources[id].open(&.gets_to_end).split.map(&.to_f32)
      Garnet::Content::Staged(NavFixture::Grid).new(12_i64, -> { NavFixture::Grid.new(3, 1, costs) })
    end
    world = Garnet::World.new
    activation = Garnet::SceneActivation(NavFixture::Grid).new(world, set)
    snapshot = JSON.parse(%({"version":1,"nodes":{"level":[{"type":"level.visits","version":1,"values":{"count":3}}]}}))
    activation.request_instance(registry, "room", "nav-grid", node: "level", snapshot: snapshot,
      overrides: [Garnet::SceneData::Override.new("room", NavFixture::BINDING, NavFixture::Setup.new("tunnel"))]) do |scene, assets|
      NavFixture.install(scene.root, assets)
    end
    NavFixture.pump(set) { activation.poll; activation.active }
    root = activation.active.not_nil!
    root[NavFixture::Setup].grid.should eq("tunnel")
    root[NavFixture::Visits].count.should eq(3)
    root[Garnet::SceneData::SceneNode].id.should eq("level")
  ensure
    activation.try &.close
    set.try &.close
    loader.try &.close
  end
end

require "spec"
require "file_utils"
require "../src/garnet-engine/default_plugins"
require "garnet-physics3d-scene/scene_data"

describe "Phase 3 World3D data components and swappable plugins" do
  it "loads terrain, water, foliage, particles, shafts, collision, character, flipbook, camera follow, and atmosphere from .scene.json" do
    tmp = File.join("/tmp", "garnet-phase3-#{Process.pid}-#{Random.rand(100_000)}")
    FileUtils.mkdir_p(File.join(tmp, "assets", "scenes"))
    begin
      # 3x3 sloped heightfield: rises along +Z from y=0 to y=2
      heights = [
        0.0, 0.0, 0.0,
        1.0, 1.0, 1.0,
        2.0, 2.0, 2.0,
      ]
      scene = {
        "version" => 1,
        "root"    => {
          "id"         => "island",
          "components" => [
            {"type" => "garnet.environment3d", "version" => 1, "values" => {} of String => JSON::Any},
            {
              "type"    => "garnet.atmosphere_presets3d",
              "version" => 1,
              "values"  => {
                "active"        => "morning",
                "blend_seconds" => 0.2,
                "presets"       => [
                  {"name" => "morning", "sun_intensity" => 1.4, "exposure" => 1.0},
                  {"name" => "dusk", "sun_intensity" => 0.6, "exposure" => 1.3},
                ],
              },
            },
          ],
          "children" => [
            {
              "id"         => "sun",
              "components" => [
                {"type" => "garnet.light3d", "version" => 1, "values" => {"kind" => "directional", "intensity" => 1.4}},
              ],
            },
            {
              "id"         => "terrain",
              "components" => [
                {"type" => "garnet.transform3d", "version" => 1, "values" => {"x" => 0.0, "y" => 0.0, "z" => 0.0}},
                {
                  "type"    => "garnet.terrain3d",
                  "version" => 1,
                  "values"  => {
                    "width"   => 20.0,
                    "depth"   => 20.0,
                    "columns" => 3,
                    "rows"    => 3,
                    "heights" => heights,
                  },
                },
              ],
            },
            {
              "id"         => "water",
              "components" => [
                {"type" => "garnet.transform3d", "version" => 1, "values" => {"y" => -0.5}},
                {"type" => "garnet.water_plane3d", "version" => 1, "values" => {"width" => 40.0, "depth" => 40.0, "subdivisions" => 8}},
              ],
            },
            {
              "id"         => "pier_deck",
              "components" => [
                {"type" => "garnet.transform3d", "version" => 1, "values" => {"x" => 0.0, "y" => 0.0, "z" => 0.0}},
                {"type" => "garnet.walk_surface3d", "version" => 1, "values" => {"width" => 4.0, "depth" => 4.0, "surface_y" => 1.5}},
              ],
            },
            {
              "id"         => "pillar",
              "components" => [
                {"type" => "garnet.transform3d", "version" => 1, "values" => {"x" => 3.0, "y" => 0.0, "z" => 0.0, "ry" => 45.0}},
                {"type" => "garnet.collider3d", "version" => 1, "values" => {"shape" => "box", "half_extents" => [1.0, 2.0, 1.0]}},
              ],
            },
            {
              "id"         => "grass",
              "components" => [
                {"type" => "garnet.transform3d", "version" => 1, "values" => {"x" => 3.0, "y" => 0.0, "z" => 0.0}},
                {"type" => "garnet.foliage_field3d", "version" => 1, "values" => {"width" => 8.0, "depth" => 8.0, "count" => 40, "exclude_colliders" => true}},
              ],
            },
            {
              "id"         => "campfire",
              "components" => [
                {"type" => "garnet.transform3d", "version" => 1, "values" => {"x" => -4.0, "y" => 1.0, "z" => 0.0}},
                {"type" => "garnet.particle_emitter3d", "version" => 1, "values" => {"kind" => "flame", "count" => 6}},
              ],
            },
            {
              "id"         => "sunbeams",
              "components" => [
                {"type" => "garnet.transform3d", "version" => 1, "values" => {"x" => -2.0, "y" => 0.0, "z" => -2.0}},
                {"type" => "garnet.light_shaft3d", "version" => 1, "values" => {"count" => 2}},
              ],
            },
            {
              "id"         => "mood_shrine",
              "components" => [
                {"type" => "garnet.transform3d", "version" => 1, "values" => {"x" => 1.5, "y" => 1.0, "z" => 0.0}},
                {
                  "type"    => "garnet.trigger_zone",
                  "version" => 1,
                  "values"  => {
                    "radius"   => 1.2,
                    "on_enter" => {"id" => "garnet.set_mood", "version" => 1, "values" => {"mood" => "dusk", "instant" => false}},
                  },
                },
              ],
            },
            {
              "id"         => "hero",
              "components" => [
                {"type" => "garnet.transform3d", "version" => 1, "values" => {"x" => 0.0, "y" => 1.5, "z" => 0.0}},
                {"type" => "garnet.character_controller3d", "version" => 1, "values" => {"move_speed" => 8.0, "radius" => 0.45}},
                {"type" => "garnet.trigger_actor", "version" => 1, "values" => {"tag" => "player"}},
                {"type" => "garnet.flipbook3d", "version" => 1, "values" => {"columns" => 4, "rows" => 4, "fps" => 10.0}},
                {"type" => "garnet.contact_shadow3d", "version" => 1, "values" => {"radius" => 0.5}},
                {"type" => "garnet.floating_popup", "version" => 1, "values" => {"text" => "+12", "lifetime" => 0.2}},
              ],
            },
            {
              "id"         => "camera",
              "components" => [
                {"type" => "garnet.transform3d", "version" => 1, "values" => {"x" => 0.0, "y" => 10.0, "z" => 16.0}},
                {"type" => "garnet.camera3d", "version" => 1, "values" => {} of String => JSON::Any},
                {"type" => "garnet.camera_follow3d", "version" => 1, "values" => {"target" => "hero", "offset" => [0.0, 12.0, 18.0], "smoothing" => 10.0}},
              ],
            },
          ],
        },
      }

      File.write(File.join(tmp, "assets", "scenes", "island.scene.json"), scene.to_json)
      File.write(File.join(tmp, "garnet.project.json"), {
        "schema"  => 1,
        "name"    => "Phase3World",
        "app_id"  => "org.garnet.phase3world",
        "assets"  => {"roots" => ["assets"]},
        "scenes"  => {"start" => "scenes/island.scene.json"},
        "targets" => {"desktop" => {"platform" => "desktop", "backend" => "gl"}},
      }.to_json)

      world = Garnet::World.new
      world.add_plugins(Garnet::DefaultPlugins.headless(project_dir: tmp))

      # Frame 1: startup loads scene and syncs renderables; with execution
      # contexts, background terrain and foliage jobs attach on a later frame.
      world.frame(0.016_f32)
      manager = world.resource(Garnet::SceneData::SceneManager)
      inst = manager.instance.not_nil!
      deadline = Time.instant + 5.seconds
      until inst["terrain"].has_component?(Garnet::Scene::Components::Drawables3D) &&
            inst["grass"].has_component?(Garnet::Scene::Components::Drawables3D)
        raise "Timed out waiting for async terrain/foliage build" if Time.instant > deadline
        sleep 1.millisecond
        world.frame(0.0_f32)
      end

      # Terrain, Water, Foliage, Particles, LightShafts, Flipbook+ContactShadow all produced Drawables3D
      inst["terrain"].has_component?(Garnet::Scene::Components::Drawables3D).should be_true
      inst["water"].has_component?(Garnet::Scene::Components::Drawables3D).should be_true
      inst["grass"].has_component?(Garnet::Scene::Components::Drawables3D).should be_true
      inst["campfire"][Garnet::Scene::Components::Drawables3D].size.should eq(6)
      inst["sunbeams"][Garnet::Scene::Components::Drawables3D].size.should eq(2)
      # Flipbook + ContactShadow = 2 draws
      inst["hero"][Garnet::Scene::Components::Drawables3D].size.should eq(2)

      # TerrainSampler & WalkSurface3D height sampling
      sampler = world.resource(Garnet::Scene::TerrainSampler)
      sampler.sample_height(world, 0.0_f32, 0.0_f32).not_nil!.should be_close(1.0_f32, 0.01_f32)
      sampler.sample_height(world, 0.0_f32, 10.0_f32).not_nil!.should be_close(2.0_f32, 0.01_f32)
      collision = world.resource(Garnet::Scene::CollisionWorld3D)
      # Version 1 collider documents load as physics colliders, which answer movement queries.
      inst["pillar"][Garnet::Physics3D::Scene::Collider].shape.box?.should be_true
      world.resource?(Garnet::Scene::Obstacles3D).should be_a(Garnet::Physics3D::Scene::Obstacles)
      # On pier deck: elevated to 1.5 above terrain's 1.0
      collision.sample_ground_y(world, 0.0_f32, 0.0_f32, 1.5_f32).should be_close(1.5_f32, 0.01_f32)
      # Rotated OBB collider blocks its center
      collision.blocked?(world, 3.0_f32, 0.0_f32, 0.4_f32).should be_true

      # Hold D key -> hero walks right, hits mood_shrine (triggers dusk), stops at pillar collider!
      devices = world.resource(Garnet::Input::Devices)
      devices.key(Garnet::Input::Key::D, Garnet::Input::Transition::Press)
      15.times { world.frame(0.03_f32) }
      devices.key(Garnet::Input::Key::D, Garnet::Input::Transition::Release)

      scene_helper = Garnet::Scene.new
      hero_pos = scene_helper.world_position_3d(inst["hero"])
      hero_pos.x.should be > 0.5_f32
      hero_pos.x.should be < 2.2_f32 # Stopped cleanly by the rotated pillar box at x=3!

      # Flipbook switched to right_row (3) while moving right
      inst["hero"][Garnet::Scene::Components::Flipbook3D].row.should eq(3)

      # Camera followed hero
      cam_pos = scene_helper.world_position_3d(inst["camera"])
      cam_pos.x.should be > 0.2_f32

      # Atmosphere blended to dusk after crossing mood_shrine!
      atmo = world.resource(Garnet::Scene::AtmosphereController)
      atmo.target_mood.should eq("dusk")
      inst["sun"][Garnet::Scene::Components::Light3D].light.intensity.should be < 1.0_f32

      # FloatingPopup expired after 0.45s (> 0.2s lifetime)
      inst["hero"].has_component?(Garnet::Scene::Components::FloatingPopup).should be_false
    ensure
      FileUtils.rm_rf(tmp)
    end
  end
end

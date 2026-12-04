require "spec"
require "file_utils"
require "garnet-model-gltf"
require "garnet-physics3d-scene/scene_data"
require "../src/garnet-engine/default_plugins"

describe "DefaultPlugins collider mesh hulls" do
  it "builds a Collider's hull from the project's glTF model" do
    tmp = File.join(Dir.tempdir, "garnet-mesh-hulls-#{Random::Secure.hex(6)}")
    FileUtils.mkdir_p(File.join(tmp, "assets", "scenes"))
    begin
      # A 2-unit cube raised 1 unit inside the model.
      box = Garnet::Graphics::Draw3D.new(Garnet::Graphics::Mesh3D::UNIT_BOX,
        Garnet::Math::Mat4.identity.translate(0_f32, 1_f32, 0_f32).scale(2_f32, 2_f32, 2_f32))
      Garnet::GLTF.write_glb([box], File.join(tmp, "assets", "rock.glb"))
      scene = {"version" => 1, "root" => {"id" => "stage", "children" => [
        {"id" => "rock", "components" => [
          {"type" => "garnet.transform3d", "version" => 1, "values" => {"x" => 4.0}},
          {"type" => "garnet.collider3d", "version" => 1, "values" => {"shape" => "convex_hull", "mesh" => "rock.glb"}},
        ]},
      ]}}
      File.write(File.join(tmp, "assets", "scenes", "main.scene.json"), scene.to_json)
      File.write(File.join(tmp, "garnet.project.json"), {
        "schema" => 1, "name" => "Hulls", "app_id" => "org.garnet.hulls", "assets" => {"roots" => ["assets"]},
        "scenes" => {"start" => "scenes/main.scene.json"}, "targets" => {"desktop" => {"platform" => "desktop", "backend" => "gl"}},
      }.to_json)

      world = Garnet::World.new
      world.add_plugins(Garnet::DefaultPlugins.headless(project_dir: tmp))
      world.frame(0.016_f32)
      world.resource(Garnet::Physics3D::Scene::MeshHulls).points?("rock.glb").try(&.size).should eq(8)
      physics = world.resource(Garnet::Physics3D::World)
      down = Garnet::Math::Vec3.new(0_f32, -1_f32, 0_f32)
      hit = physics.raycast(Garnet::Math::Vec3.new(4.5_f32, 10_f32, 0_f32), down, 20_f32) || raise "no hit"
      hit.distance.should be_close(8_f32, 1e-3_f32)
      physics.raycast(Garnet::Math::Vec3.new(5.5_f32, 10_f32, 0_f32), down, 20_f32).should be_nil
      world.close
    ensure
      FileUtils.rm_rf(tmp)
    end
  end
end

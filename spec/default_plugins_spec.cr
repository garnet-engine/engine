require "spec"
require "file_utils"
require "garnet-physics3d-scene/scene_data"
require "../src/garnet-engine/default_plugins"

private class CustomTriggerPlugin
  include Garnet::Plugin
  getter ticks = 0

  def build(world : Garnet::World) : Nil
    world.schedule.add(:update, name: "custom.triggers") do |_, _|
      @ticks += 1
    end
  end
end

describe Garnet::DefaultPlugins do
  it "composes defaults and lets games replace or disable behavior plugins while keeping schemas intact" do
    tmp = File.join("/tmp", "garnet-default-plugins-#{Process.pid}-#{Random.rand(100_000)}")
    FileUtils.mkdir_p(File.join(tmp, "assets", "scenes"))
    begin
      scene = {
        "version" => 1,
        "root"    => {
          "id"       => "stage",
          "children" => [
            {
              "id"         => "cam",
              "components" => [
                {"type" => "garnet.transform3d", "version" => 1, "values" => {"x" => 0.0, "y" => 2.0, "z" => 5.0}},
                {"type" => "garnet.camera3d", "version" => 1, "values" => {} of String => JSON::Any},
              ],
            },
            {
              "id"         => "zone",
              "components" => [
                {"type" => "garnet.transform3d", "version" => 1, "values" => {"x" => 0.0, "y" => 0.0, "z" => 0.0}},
                {"type" => "garnet.trigger_zone", "version" => 1, "values" => {"radius" => 3.0}},
              ],
            },
          ],
        },
      }
      File.write(File.join(tmp, "assets", "scenes", "main.scene.json"), scene.to_json)
      File.write(File.join(tmp, "garnet.project.json"), {
        "schema"  => 1,
        "name"    => "DefaultPluginsTest",
        "app_id"  => "org.garnet.defaultpluginstest",
        "assets"  => {"roots" => ["assets"]},
        "scenes"  => {"start" => "scenes/main.scene.json"},
        "targets" => {"desktop" => {"platform" => "desktop", "backend" => "gl"}},
      }.to_json)

      custom = CustomTriggerPlugin.new
      world = Garnet::World.new
      world.add_plugins(
        Garnet::DefaultPlugins.headless(project_dir: tmp)
          .replace(Garnet::Physics3D::Scene::TriggersPlugin, custom)
      )

      # Built-in TriggersPlugin was swapped out for CustomTriggerPlugin
      world.plugin?(Garnet::Physics3D::Scene::TriggersPlugin).should be_nil
      world.plugin?(Garnet::Physics3D::Scene::Plugin).should_not be_nil
      world.plugin?(CustomTriggerPlugin).should eq(custom)
      world.plugin?(Garnet::SceneData::AnimatorPlugin).should_not be_nil

      # SchemaPlugin and LoaderPlugin stayed intact: trigger_zone schema still loads!
      world.frame(0.016_f32)
      custom.ticks.should eq(1)
      manager = world.resource(Garnet::SceneData::SceneManager)
      manager.active_id.should eq("scenes/main.scene.json")
      manager.instance.not_nil!["zone"][Garnet::SceneData::TriggerZone].radius.should eq(3.0_f32)
    ensure
      FileUtils.rm_rf(tmp)
    end
  end
end

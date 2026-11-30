require "spec"
require "../src/garnet-engine"

# Loose guards on bytes allocated per frame along the 2D render path. The
# budgets sit well above the measured values (see engine/bench/
# frame_alloc_bench.cr) and well below what they were before the
# allocation pass, so they catch regressions without being brittle.
private def bytes_per_frame(frames : Int32, &) : Int64
  2.times { yield } # warm up caches and size hints
  before = GC.stats.total_bytes
  frames.times { yield }
  ((GC.stats.total_bytes - before) // frames).to_i64
end

describe "per-frame allocation" do
  sprites = 2000
  region = Garnet::Graphics::TextureRegion.new(Garnet::Graphics::Drawing.white)

  it "keeps transform propagation free of per-entity allocation" do
    world = Garnet::World.new
    world.add_plugin(Garnet::Scene::Plugin.new)
    parent = world.spawn(Garnet::Scene::Components::Transform.new(0, 0))
    sprites.times { |index| world.adopt(Garnet::Scene.sprite(region, at: {index % 50, index % 30}), parent) }
    frame = 0
    bytes = bytes_per_frame(20) do
      frame += 1
      parent << Garnet::Scene::Components::Transform.new(frame % 7, 0)
      Garnet::Scene::Transforms.propagate(world)
    end
    # Measured ~5 KB per pass, independent of entity count (was ~470 B per entity).
    bytes.should be < 32 * 1024
  end

  it "extracts and builds a frame with about one operation object per sprite" do
    world = Garnet::World.new
    plugin = world.add_plugin(Garnet::Scene::Plugin.new)
    world.resource(Garnet::Scene::Screen).resize(640, 360)
    sprites.times { |index| world.adopt(Garnet::Scene.sprite(region, at: {index % 50, index % 30})) }
    Garnet::Scene::Transforms.propagate(world)
    queue = world.resource(Garnet::Scene::RenderQueue)
    viewport = Garnet::App::Viewport.new({640, 360})
    viewport.update(640, 360, 640, 360)
    bytes = bytes_per_frame(20) do
      plugin.submit(world)
      Garnet::App::FrameBuilder.build(queue, viewport)
      queue.clear
    end
    # Measured ~104 B per sprite: one PrimitiveOp plus its list slot (was ~172).
    bytes.should be < sprites * 140
  end

  it "records repeated images without a primitive per image" do
    bytes = bytes_per_frame(20) do
      Garnet::Graphics::Drawing.record do |canvas|
        sprites.times do |index|
          canvas.save do
            canvas.translate(index % 50, index % 30)
            canvas.rotate(index * 0.01)
            canvas.draw_image(region, 16, 16)
          end
        end
      end
    end
    # Measured ~138 B per image (was ~754).
    bytes.should be < sprites * 200
  end
end

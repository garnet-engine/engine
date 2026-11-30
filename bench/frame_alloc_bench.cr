# Bytes allocated and time per frame for 2D scene extraction and frame
# building. Not a spec; run with:
#
#   eval "$(scripts/garnet env --for engine/bench)"
#   crystal run --release engine/bench/frame_alloc_bench.cr
#
# Environment knobs: SPRITES (10000), PARENTS (100), FRAMES (300).
#
# Scenarios:
#
# - `scene`: `Scene::Plugin#submit` (extract every root through the
#   identity view into the `RenderQueue`) then `App::FrameBuilder.build`,
#   the path `App::Rendering` runs each frame. Transform propagation is
#   measured separately.
# - `recorder`: a `Drawing.record` of SPRITES `draw_image` calls, the
#   per-frame drawing in `docs/experiments/gc/world_pause.cr` (docs/gc.md §3.1).
#
# Bytes come from `GC.stats.total_bytes` deltas; times are medians.
require "../src/garnet-engine"

SPRITES = ENV.fetch("SPRITES", "10000").to_i
PARENTS = ENV.fetch("PARENTS", "100").to_i
FRAMES  = ENV.fetch("FRAMES", "300").to_i

alias G = Garnet::Graphics

def median(values : Array(Float64)) : Float64
  sorted = values.sort
  sorted[sorted.size // 2]
end

class Phase
  getter name : String
  getter bytes = [] of Int64
  getter micros = [] of Float64

  def initialize(@name)
  end

  def measure(&)
    before = GC.stats.total_bytes
    started = Time.instant
    yield
    @micros << (Time.instant - started).total_microseconds
    @bytes << (GC.stats.total_bytes - before).to_i64
  end

  def row : String
    per_frame = bytes.sum // bytes.size
    "| #{name} | #{per_frame} | #{(per_frame / SPRITES).round(1)} | #{median(micros).round(1)} |"
  end
end

region = G::TextureRegion.new(G::Drawing.white)
world = Garnet::World.new
plugin = world.add_plugin(Garnet::Scene::Plugin.new)
screen = world.resource(Garnet::Scene::Screen)
screen.resize(1280, 720)
parents = Array.new(PARENTS) do |index|
  world.spawn(Garnet::Scene::Components::Transform.new((index % 10) * 120, (index // 10) * 70))
end
SPRITES.times do |index|
  world.adopt(Garnet::Scene.sprite(region, at: {index % 97, index % 53}, width: 8, height: 8, angle: index * 0.01), parents[index % PARENTS])
end
queue = world.resource(Garnet::Scene::RenderQueue)
viewport = Garnet::App::Viewport.new({1280, 720})
viewport.update(1280, 720, 2560, 1440)

propagate = Phase.new("propagate")
extract = Phase.new("extract (Plugin#submit)")
build = Phase.new("FrameBuilder.build")
total = Phase.new("extract + build")
recorder = Phase.new("Drawing.record (world_pause)")
in_flight = [] of Garnet::App::Frame

(FRAMES + 30).times do |frame|
  warm = frame < 30
  # Move every parent so propagation does real work each frame.
  parents.each { |parent| parent << Garnet::Scene::Components::Transform.new(frame % 7, frame % 5) }
  propagate.measure { Garnet::Scene::Transforms.propagate(world) }
  built = nil
  total.measure do
    extract.measure { plugin.submit(world) }
    build.measure { built = Garnet::App::FrameBuilder.build(queue, viewport, frame.to_u64) }
  end
  queue.clear
  # Keep the last two frames alive, like a pipelined render thread.
  in_flight << built.not_nil!
  in_flight.shift if in_flight.size > 2
  recorder.measure do
    drawing = G::Drawing.record do |canvas|
      SPRITES.times do |index|
        canvas.save do
          canvas.translate(index % 97, index % 53)
          canvas.rotate(index * 0.01)
          canvas.draw_image(region, 16, 16)
        end
      end
    end
    raise "empty" if drawing.empty?
  end
  if warm
    {propagate, extract, build, total, recorder}.each { |phase| phase.bytes.clear; phase.micros.clear }
  end
end

puts "#{SPRITES} sprites under #{PARENTS} parents, #{FRAMES} frames, #{Garnet::Jobs::PARALLEL ? "MT" : "no MT"} build"
puts
puts "| phase | bytes/frame | bytes/sprite | median µs |"
puts "| --- | ---: | ---: | ---: |"
{propagate, extract, build, total, recorder}.each { |phase| puts phase.row }

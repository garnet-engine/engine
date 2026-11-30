require "spec"
require "../src/garnet-engine/runtime"

describe Garnet::Runtime do
  it "stops while suspended or without a surface and resets the resumed clock" do
    world = Garnet::World.new(fixed_seconds: 0.01_f32)
    fixed = 0
    world.schedule.add(:fixed_update) { |_, _| fixed += 1 }
    diagnostics = Garnet::Diagnostics.new(capacity: 2)
    runtime = Garnet::Runtime.new(world, diagnostics: diagnostics)
    time = Time.instant
    runtime.frame(time).should be_false
    runtime.handle(:resume)
    runtime.handle(:surface_available)
    runtime.frame(time).should be_true
    runtime.frame(time + 15.milliseconds)
    fixed.should eq(1)
    runtime.handle(:suspend)
    runtime.frame(time + 2.seconds).should be_false
    runtime.handle(:resume)
    runtime.frame(time + 3.seconds)
    fixed.should eq(1)
    runtime.handle(:surface_lost)
    runtime.frame(time + 4.seconds).should be_false
    diagnostics.samples.map(&.name).should eq([:frame, :frame])
  end
end

describe Garnet::Diagnostics do
  it "exports timings and counters for trace viewers" do
    diagnostics = Garnet::Diagnostics.new
    diagnostics.measure(:update) { 42 }.should eq(42)
    diagnostics.count(:draw_calls, by: 3)
    trace = JSON.parse(String.build { |io| diagnostics.write_trace(io) })
    timing, counter = trace["traceEvents"].as_a
    timing["name"].as_s.should eq("update")
    timing["ph"].as_s.should eq("X")
    counter["ph"].as_s.should eq("C")
    counter["args"]["value"].as_i.should eq(3)
  end
end

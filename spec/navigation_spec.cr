require "spec"
require "../src/garnet-engine/navigation"

describe Garnet::Navigation do
  it "routes around unavailable and costly grid tiles" do
    grid = Garnet::Navigation::Grid.new(3, 2, [1_f32, 9_f32, 1_f32, 1_f32, 1_f32, 1_f32])
    grid.path({0, 0}, {2, 0}).should eq([{0, 0}, {0, 1}, {1, 1}, {2, 1}, {2, 0}])
    blocked = Garnet::Navigation::Grid.new(3, 1, [1_f32, 0_f32, 1_f32])
    blocked.path({0, 0}, {2, 0}).should be_nil
  end

  it "finds the triangle corridor across a shared indexed edge" do
    v = Garnet::Math::Vec3
    vertices = [v.new(0_f32, 0_f32, 0_f32), v.new(1_f32, 0_f32, 0_f32), v.new(0_f32, 0_f32, 1_f32), v.new(1_f32, 0_f32, 1_f32)]
    mesh = Garnet::Navigation::Mesh.new(vertices, [{0, 1, 2}, {2, 1, 3}])
    mesh.locate(v.new(0.8_f32, 0_f32, 0.8_f32)).should eq(1)
    mesh.corridor(0, 1).should eq([0, 1])
    mesh.portal(0, 1).should eq({vertices[1], vertices[2]})
  end
end

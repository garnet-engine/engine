require "garnet-math"

module Garnet::Navigation
  private module Search
    alias Visit = Tuple(Float64, Int32)

    def self.path(size : Int32, start : Int32, goal : Int32, &neighbors : Int32 -> Array(Tuple(Int32, Float32))) : Array(Int32)?
      distance = Array(Float64).new(size, Float64::INFINITY)
      previous = Array(Int32).new(size, -1)
      queue = [{0_f64, start}]
      distance[start] = 0_f64
      until queue.empty?
        cost, current = pop(queue)
        next unless cost == distance[current]
        if current == goal
          path = [goal]
          until path.last == start
            path << previous[path.last]
          end
          return path.reverse!
        end
        neighbors.call(current).each do |neighbor, weight|
          total = cost + weight
          if total < distance[neighbor]
            distance[neighbor] = total
            previous[neighbor] = current
            push(queue, {total, neighbor})
          end
        end
      end
      nil
    end

    private def self.push(queue : Array(Visit), item : Visit) : Nil
      index = queue.size
      queue << item
      while index > 0
        parent = (index - 1) // 2
        break if queue[parent][0] <= item[0]
        queue[index] = queue[parent]
        index = parent
      end
      queue[index] = item
    end

    private def self.pop(queue : Array(Visit)) : Visit
      head = queue.first
      tail = queue.pop
      unless queue.empty?
        index = 0
        while (left = index * 2 + 1) < queue.size
          right = left + 1
          child = right < queue.size && queue[right][0] < queue[left][0] ? right : left
          break if queue[child][0] >= tail[0]
          queue[index] = queue[child]
          index = child
        end
        queue[index] = tail
      end
      head
    end
  end

  # Four-connected cells. Positive weights are the cost of entering a cell.
  class Grid
    alias Cell = Tuple(Int32, Int32)

    def initialize(@width : Int32, @height : Int32, costs : Indexable(Float32))
      unless @width > 0 && @height > 0 && @width.to_i64 * @height == costs.size && costs.all? { |cost| cost.finite? && cost >= 0 }
        raise ArgumentError.new("Invalid grid dimensions or movement costs")
      end
      @costs = costs.to_a.dup
    end

    def path(start : Cell, goal : Cell) : Array(Cell)?
      source = index(start) || return
      destination = index(goal) || return
      return if @costs[source].zero? || @costs[destination].zero?
      indices = Search.path(@costs.size, source, destination) do |current|
        y, x = current.divmod(@width)
        [{x - 1, y}, {x + 1, y}, {x, y - 1}, {x, y + 1}].compact_map do |cell|
          if (neighbor = index(cell)) && @costs[neighbor] > 0
            {neighbor, @costs[neighbor]}
          end
        end
      end
      indices.try(&.map { |offset| {offset % @width, offset // @width} })
    end

    private def index(cell : Cell) : Int32?
      x, y = cell
      y * @width + x if 0 <= x < @width && 0 <= y < @height
    end
  end

  # Walkable Y-up triangles with indexed portals. Game code owns baking and agents.
  class Mesh
    alias Vector = Garnet::Math::Vec3
    alias Triangle = Tuple(Int32, Int32, Int32)
    alias Edge = Tuple(Int32, Int32)

    def initialize(vertices : Indexable(Vector), triangles : Indexable(Triangle))
      @vertices = vertices.to_a.dup
      @triangles = triangles.to_a.dup
      @portals = {} of Tuple(Int32, Int32) => Edge
      @neighbors = Array(Array(Tuple(Int32, Float32))).new(triangles.size) { [] of Tuple(Int32, Float32) }
      centers = @triangles.map do |indices|
        unless indices.all? { |i| 0 <= i < @vertices.size }
          raise ArgumentError.new("Navigation triangle vertex out of range")
        end
        a, b, c = indices.map { |i| @vertices[i] }
        unless a.all?(&.finite?) && b.all?(&.finite?) && c.all?(&.finite?) && area(a, b, c).abs > 1e-8
          raise ArgumentError.new("Navigation triangles require nondegenerate XZ coverage")
        end
        (a + b + c) * (1_f32 / 3_f32)
      end
      edges = {} of Edge => Int32
      @triangles.each_with_index do |(a, b, c), index|
        [{a, b}.minmax, {b, c}.minmax, {a, c}.minmax].each do |edge|
          if first = edges[edge]?
            raise ArgumentError.new("Navigation edge joins more than two triangles") if first < 0
            delta = centers[first] - centers[index]
            weight = ::Math.sqrt(delta.dot(delta))
            @neighbors[first] << {index, weight}
            @neighbors[index] << {first, weight}
            @portals[{first, index}] = edge
            edges[edge] = -1
          else
            edges[edge] = index
          end
        end
      end
    end

    def locate(point : Vector, *, vertical_limit : Float32 = Float32::INFINITY) : Int32?
      nearest = nil.as(Int32?)
      distance = vertical_limit
      @triangles.each_with_index do |indices, index|
        a, b, c = indices.map { |i| @vertices[i] }
        extent = area(a, b, c)
        u, v, w = {area(point, b, c), area(a, point, c), area(a, b, point)}.map { |value| value / extent }
        next unless u >= -1e-6 && v >= -1e-6 && w >= -1e-6
        delta = (point.y - (u * a.y + v * b.y + w * c.y)).abs
        if delta <= distance && (nearest.nil? || delta < distance)
          nearest, distance = index, delta
        end
      end
      nearest
    end

    def corridor(start : Int32, goal : Int32) : Array(Int32)?
      return unless 0 <= start < @triangles.size && 0 <= goal < @triangles.size
      Search.path(@triangles.size, start, goal) { |triangle| @neighbors[triangle] }
    end

    def portal(first : Int32, second : Int32) : Tuple(Vector, Vector)?
      @portals[{first, second}.minmax]?.try { |a, b| {@vertices[a], @vertices[b]} }
    end

    private def area(a, b, c) : Float32
      (b.x - a.x) * (c.z - a.z) - (b.z - a.z) * (c.x - a.x)
    end
  end
end

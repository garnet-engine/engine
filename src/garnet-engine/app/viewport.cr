module Garnet::App
  # Maps a window to the logical coordinate space games and UI use.
  #
  # Installed as a resource by host plugins and updated before each frame.
  # Without a virtual size, logical units are the window's points. With
  # `virtual_size`, the logical space is that fixed size, scaled to fit the
  # window and centred with letterbox bars. `render_scale` shrinks or grows the
  # render target relative to the framebuffer (the presenter stretches it),
  # or relative to window points with `render_scale_base = Points`.
  class Viewport
    # What `render_scale` multiplies.
    enum ScaleBase
      # Framebuffer pixels: 1.0 renders at full native resolution.
      Framebuffer
      # Window points: 1.0 renders one pixel per point, so a 2x (Retina)
      # display renders a quarter of the pixels and the presenter upscales.
      Points
    end

    # Fixed logical size, or `nil` to follow the window.
    getter virtual_size : Tuple(Int32, Int32)?
    # Render target pixels per framebuffer pixel, or per window point with
    # `render_scale_base = Points`. Takes effect at the next `#update`.
    getter render_scale : Float32
    # What `render_scale` multiplies.
    property render_scale_base : ScaleBase
    # Scale virtual content by whole multiples only (pixel art).
    getter? integer_scaling : Bool
    # Window size in points.
    getter window_width = 0_f32
    # :ditto:
    getter window_height = 0_f32
    # Framebuffer size in pixels.
    getter pixel_width = 0
    # :ditto:
    getter pixel_height = 0
    # Render target size in pixels.
    getter target_width = 0
    # :ditto:
    getter target_height = 0
    # Logical size.
    getter logical_width = 0_f32
    # :ditto:
    getter logical_height = 0_f32
    # Render target pixels per logical unit.
    getter scale = 1_f32
    # Top-left of the logical area in render target pixels.
    getter offset_x = 0_f32
    # :ditto:
    getter offset_y = 0_f32

    def initialize(@virtual_size : Tuple(Int32, Int32)? = nil, @render_scale : Float32 = 1_f32, @integer_scaling : Bool = false,
                   @render_scale_base : ScaleBase = ScaleBase::Framebuffer)
      check_scale(@render_scale)
      if (size = @virtual_size) && (size[0] <= 0 || size[1] <= 0)
        raise ArgumentError.new("Virtual size must be positive")
      end
    end

    # Switches between a fixed virtual size (letterboxed, with pointer input
    # mapped into it) and the window's own points (`nil`), for example
    # letterboxed menus over full-window gameplay. Applies immediately; the
    # `Scene::Screen` follows on the next frame.
    def virtual_size=(size : Tuple(Int32, Int32)?) : Tuple(Int32, Int32)?
      if size && (size[0] <= 0 || size[1] <= 0)
        raise ArgumentError.new("Virtual size must be positive")
      end
      @virtual_size = size
      remap
      size
    end

    # Scales virtual content by whole multiples only. Applies immediately.
    def integer_scaling=(value : Bool) : Bool
      @integer_scaling = value
      remap
      value
    end

    private def remap : Nil
      update(@window_width, @window_height, @pixel_width, @pixel_height) if @pixel_width > 0 && @pixel_height > 0
    end

    # Changes the render scale, for example from a settings menu.
    def render_scale=(scale : Number) : Float32
      scale = scale.to_f32
      check_scale(scale)
      @render_scale = scale
    end

    private def check_scale(scale : Float32) : Nil
      unless scale.finite? && 0 < scale <= 4
        raise ArgumentError.new("Render scale must be within (0, 4]")
      end
    end

    # Recomputes the mapping for a window of *window_width* by *window_height*
    # points backed by *pixel_width* by *pixel_height* framebuffer pixels.
    def update(window_width : Number, window_height : Number, pixel_width : Int32, pixel_height : Int32) : Nil
      @window_width, @window_height = window_width.to_f32, window_height.to_f32
      @pixel_width, @pixel_height = pixel_width, pixel_height
      base_width, base_height = @render_scale_base.points? ? {@window_width, @window_height} : {pixel_width, pixel_height}
      @target_width = pixel_width <= 0 ? 0 : {(base_width * @render_scale).round.to_i, 1}.max
      @target_height = pixel_height <= 0 ? 0 : {(base_height * @render_scale).round.to_i, 1}.max
      if size = @virtual_size
        @logical_width, @logical_height = size[0].to_f32, size[1].to_f32
        fit = {@target_width / @logical_width, @target_height / @logical_height}.min.to_f32
        fit = fit.floor if @integer_scaling && fit >= 1
        @scale = fit > 0 ? fit : 1_f32
        @offset_x = ((@target_width - @logical_width * @scale) / 2).round.to_f32
        @offset_y = ((@target_height - @logical_height * @scale) / 2).round.to_f32
      else
        @logical_width, @logical_height = @window_width, @window_height
        @scale = @window_width > 0 ? @target_width / @window_width : 1_f32
        @offset_x = @offset_y = 0_f32
      end
    end

    # Reports whether a virtual size adds letterbox bars.
    def letterboxed? : Bool
      !@virtual_size.nil?
    end

    # Converts window points to logical coordinates.
    def to_logical(x : Number, y : Number) : Tuple(Float32, Float32)
      return {x.to_f32, y.to_f32} if @window_width <= 0 || @window_height <= 0
      tx = x.to_f32 * @target_width / @window_width
      ty = y.to_f32 * @target_height / @window_height
      {(tx - @offset_x) / @scale, (ty - @offset_y) / @scale}
    end

    # Updates *screen* to the logical size and render scale.
    def apply(screen : Scene::Screen) : Nil
      screen.resize(@logical_width, @logical_height, @scale)
    end
  end
end

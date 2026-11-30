require "./runtime"
require "garnet-platform-glfw"

module Garnet
  class Runtime
    # Call after polling host events. An unfocused window can keep simulating if requested.
    def frame(host : Platform::GLFWHost, *, now = Time.instant, pause_when_unfocused = true) : Bool
      if host.closed?
        handle(:close)
        return false
      end

      width, height = host.framebuffer_size
      surface = width > 0 && height > 0 && host.window.attribute(::GLFW::WindowHint::Iconified) == 0
      foreground = !pause_when_unfocused || host.focused?
      handle(surface ? HostEvent::SurfaceAvailable : HostEvent::SurfaceLost) if @surface != surface
      handle(foreground ? HostEvent::Resume : HostEvent::Suspend) if @foreground != foreground
      frame(now)
    end
  end
end

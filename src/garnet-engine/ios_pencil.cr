require "garnet-input"

module Garnet::IOS
  # Pointer info for an Apple Pencil sample from the native host's pen
  # callback: *force* from 0 to 1, *altitude* in radians from the screen
  # (π/2 upright) and *azimuth* in radians clockwise from the view's x axis,
  # as `UITouch` reports them. Tilt follows the W3C Pointer Events convention
  # used by `Input::PointerInfo`.
  def self.pencil(force : Number, altitude : Number, azimuth : Number) : Input::PointerInfo
    tilt_x, tilt_y = Input::PointerInfo.tilt(altitude, azimuth)
    Input::PointerInfo.pen(force, tilt_x, tilt_y)
  end
end

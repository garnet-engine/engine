require "garnet-runtime"
require "garnet-input"
require "garnet-scene"

module Garnet::App
  # Raised when an app plugin or capture operation fails.
  class Error < Garnet::Error
  end
end

require "./app/viewport"
require "./app/frame"
require "./app/pipelined"
require "./app/screenshot"
require "./app/video"
require "./app/capture"

# Portable Garnet engine umbrella: ECS, runtime, input, scene, the app core
# (rendering plugin, viewport, capture harness) and helpers. It loads no
# windowing or GPU backend; require `garnet-engine/desktop` for the desktop
# app plugin or `garnet-engine/ios` on iOS.
require "garnet-color"
require "garnet-math"
require "garnet-ecs"
require "garnet-runtime"
require "garnet-input"
require "garnet-scene"
require "./garnet-engine/runtime"
require "./garnet-engine/app"
require "./garnet-engine/scene_activation"
require "./garnet-engine/navigation"
require "./garnet-engine/prelude"

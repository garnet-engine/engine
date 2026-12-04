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
require "./garnet-engine/render_profile"

{% if flag?(:win32) %}
  # Load DbgHelp's debug info for backtraces now, on the main thread, while
  # the program starts. Crystal 1.19.1 loads it lazily at the first `raise`.
  # When that first raise happens on another thread, such as the audio
  # thread finding no output device, while a GPU driver starts up, the lazy
  # load can fail and re-enter itself until that thread's stack overflows.
  Exception::CallStack.load_debug_info
{% end %}

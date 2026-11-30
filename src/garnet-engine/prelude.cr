require "garnet-runtime"
require "garnet-input"
require "garnet-scene"

module Garnet
  # Short, documented names for the types most games use.
  #
  # Include it instead of inventing local aliases: in a game's namespace or
  # class (preferred for code that specs also compile), or at the top of an
  # entry file:
  #
  # ```
  # class MyGame
  #   include Garnet::Prelude
  #   include Plugin
  #
  #   def build(world : World) : Nil
  #     world.spawn(Transform.new(x: 10), Sprite.new(TextureRegion.new(Drawing.white)))
  #   end
  # end
  # ```
  #
  # A top-level `include` makes the names global; avoid it in files that share
  # a program with code defining the same names (such as a combined spec run).
  #
  # Module aliases (`Input`, `Graphics`, `Scene`, `App`, and `Audio`, `UI`,
  # `Layout`, `Physics` when their shards are required) give access to
  # everything else. Names are only defined for shards that are loaded.
  module Prelude
    # ECS core.
    alias World = Garnet::World
    alias Entity = Garnet::Entity
    alias Component = Garnet::Component
    alias Mut = Garnet::Mut
    alias Plugin = Garnet::Plugin
    alias Name = Garnet::Name
    alias Schedule = Garnet::Schedule
    alias HeadlessDriver = Garnet::HeadlessDriver
    alias GCPolicy = Garnet::GCPolicy

    # Runtime.
    alias HostEvent = Garnet::HostEvent
    alias Lifecycle = Garnet::Lifecycle
    alias FramePolicy = Garnet::FramePolicy

    # Math and color. `Vec2`/`Vec3` take any `Number` and do `+ - * /`,
    # `dot`, `length`, `normalized` and `lerp`; `Color.hex("#ff8800")` and
    # `Color.rgb(255, 136, 0)` convert sRGB to the linear channels renderers use.
    alias Color = Garnet::Color
    alias Vec2 = Garnet::Math::Vec2
    alias Vec3 = Garnet::Math::Vec3
    alias Quaternion = Garnet::Math::Quaternion
    alias Rect = Garnet::Math::Rect
    alias Mat4 = Garnet::Math::Mat4

    # Content. Asset types load with `X.load(source)`, e.g.
    # `Texture.load(FileSource.new("hero.png"), decoder)`.
    alias Content = Garnet::Content
    alias FileSource = Garnet::Content::FileSource

    # Input.
    alias Input = Garnet::Input
    alias Key = Garnet::Input::Key
    alias MouseButton = Garnet::Input::MouseButton
    alias GamepadButton = Garnet::Input::GamepadButton
    alias Actions = Garnet::Input::Actions
    alias ActionMap = Garnet::Input::ActionMap
    alias Devices = Garnet::Input::Devices
    alias Player = Garnet::Input::Player
    alias ActionState = Garnet::Input::ActionState
    alias Tape = Garnet::Input::Tape

    # Graphics and scene.
    alias Graphics = Garnet::Graphics
    alias Drawing = Garnet::Graphics::Drawing
    alias Texture = Garnet::Graphics::Texture
    alias TextureRegion = Garnet::Graphics::TextureRegion
    alias Material = Garnet::Graphics::Material
    alias Sprite = Garnet::Graphics::Components::Sprite
    alias Scene = Garnet::Scene
    alias Transform = Garnet::Scene::Components::Transform
    alias Transform3D = Garnet::Scene::Components::Transform3D
    alias GlobalTransform = Garnet::Scene::Components::GlobalTransform
    alias Camera2D = Garnet::Scene::Components::Camera2D
    alias CameraFollow = Garnet::Scene::Components::CameraFollow
    alias CameraShake = Garnet::Scene::Components::CameraShake
    alias SpriteAnimation = Garnet::Scene::Components::SpriteAnimation
    alias SpriteClip = Garnet::Scene::SpriteClip
    alias Screen = Garnet::Scene::Screen
    alias RenderQueue = Garnet::Scene::RenderQueue

    macro finished
      {% garnet = @top_level.constant("Garnet") %}
      {% if garnet.has_constant?("App") %}
        # Application plugins.
        alias App = Garnet::App
      {% end %}
      {% if garnet.has_constant?("Audio") %}
        # Audio (`garnet-audio`).
        alias Audio = Garnet::Audio
      {% end %}
      {% if garnet.has_constant?("UI") %}
        # Retained UI (`garnet-ui`).
        alias UI = Garnet::UI
      {% end %}
      {% if garnet.has_constant?("Layout") %}
        # Flexbox layout (`garnet-layout`).
        alias Layout = Garnet::Layout
      {% end %}
      {% if garnet.has_constant?("Physics") %}
        # 2D physics (`garnet-physics`).
        alias Physics = Garnet::Physics
      {% end %}
    end
  end
end

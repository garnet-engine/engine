require "../garnet-engine"
require "garnet-scene-data/runtime"

module Garnet
  # Composable default plugin set for Garnet projects (Next.js / Bevy-style
  # progressive disclosure).
  #
  # Separates pure data/schema registration (`SceneData::SchemaPlugin`) from
  # swappable behavior plugins (`SceneData::LoaderPlugin`,
  # `Physics3D::Scene::TriggersPlugin`, etc.). Call `.set(...)`, `.replace(...)`, `.disable(...)`, `.add_before(...)`,
  # or `.add_after(...)` on the group to customize or opt out of individual
  # engine systems without abandoning `.scene.json` or any Garnet asset format.
  #
  # ```
  # world = Garnet::World.new
  # world.add_plugins(
  #   Garnet::DefaultPlugins.new(project_dir: ".")
  #     .disable(Garnet::Scene::FloatingPopupPlugin)
  # )
  # world.run
  # ```
  class DefaultPlugins < PluginGroup
    # Creates a portable/headless default plugin group (input, 3D scene pipeline,
    # scene-data schemas and the project/scene loader).
    #
    # With `garnet-physics3d-scene` loaded, also installs
    # `Physics3D::Scene::Plugin`, the one collision system (colliders,
    # sensors, and the obstacles character movement collides with), reading
    # `Collider#mesh` hulls from the project's glTF models. With
    # `garnet-physics3d-scene/scene_data` loaded, `SceneData::SchemaPlugin`
    # also registers `garnet.collider3d` and `garnet.rigid_body3d`, and
    # `Physics3D::Scene::TriggersPlugin` runs `garnet.trigger_zone`s on
    # physics sensors.
    #
    # When `garnet-engine/desktop` is loaded and *window* is `true`, also
    # includes `Garnet::App::Desktop` so `World#run` opens a native window
    # (`Garnet::App::IOS` with `garnet-engine/ios`, `Garnet::App::Android`
    # with `garnet-engine/android`).
    def initialize(*,
                   project_dir : String? = nil,
                   scene : String? = nil,
                   scene_source : String? = nil,
                   title : String? = nil,
                   width : Int32 = 1280,
                   height : Int32 = 720,
                   window : Bool = true,
                   visible : Bool? = nil,
                   clear_color : Color? = nil,
                   min_size : Tuple(Int32, Int32)? = nil,
                   virtual_size : Tuple(Int32, Int32)? = nil,
                   pause_when_unfocused : Bool = true,
                   capture_from_env : Bool = true,
                   pipelined : Bool = false,
                   gc_policy : GCPolicy? = nil,
                   motion : Bool = false,
                   input_tick_mode : Input::Plugin::TickMode = Input::Plugin::TickMode::Fixed,
                   texture_resolver : Proc(String, Graphics::Texture?)? = nil,
                   auto_lod : Bool = true,
                   lod_config : Scene::AutoLODConfig3D = Scene::AutoLODConfig3D.new,
                   configure : Proc(SceneData::Registry, Nil)? = nil)
      super()

      resolved_dir = SceneData::LoaderPlugin.resolve_project_dir(project_dir)
      resolved_title = title || default_title(resolved_dir)
      resolved_tex = texture_resolver || default_texture_resolver(resolved_dir)
      resolved_model = default_model_loader(resolved_dir)
      resolved_lod_model = default_lod_model_loader(resolved_dir)

      add(Garnet::Input::Plugin.new(tick_mode: input_tick_mode))
      add(Garnet::Scene::Plugin.new)

      {% if Garnet::App.has_constant?(:Desktop) %}
        if window
          add(Garnet::App::Desktop.new(
            title: resolved_title,
            width: width,
            height: height,
            visible: visible,
            clear_color: clear_color,
            min_size: min_size,
            virtual_size: virtual_size,
            pause_when_unfocused: pause_when_unfocused,
            capture_from_env: capture_from_env,
            pipelined: pipelined,
            gc_policy: gc_policy,
          ))
        end
      {% elsif Garnet::App.has_constant?(:IOS) %}
        if window
          add(Garnet::App::IOS.new(
            motion: motion,
            virtual_size: virtual_size,
            clear_color: clear_color,
            gc_policy: gc_policy,
            pipelined: pipelined,
          ))
        end
      {% elsif Garnet::App.has_constant?(:Android) %}
        if window
          add(Garnet::App::Android.new(
            virtual_size: virtual_size,
            clear_color: clear_color,
            gc_policy: gc_policy,
          ))
        end
      {% end %}

      add(Garnet::SceneData::SchemaPlugin.new(
        texture_resolver: resolved_tex,
        configure: configure,
      ))
      add(Garnet::SceneData::LoaderPlugin.new(
        project_dir: resolved_dir,
        scene: scene,
        scene_source: scene_source,
      ))
      add(Garnet::SceneData::AnimatorPlugin.new)
      {% if Garnet.has_constant?(:Physics3D) && Garnet::Physics3D.has_constant?(:Scene) %}
        add(Garnet::Physics3D::Scene::Plugin.new(mesh_points: default_mesh_points(resolved_dir)))
        {% if Garnet::Physics3D::Scene.has_constant?(:TriggersPlugin) %}
          add(Garnet::Physics3D::Scene::TriggersPlugin.new)
        {% end %}
      {% end %}
      add(Garnet::Scene::Terrain3DPlugin.new(texture_resolver: resolved_tex))
      add(Garnet::Scene::WaterPlane3DPlugin.new)
      add(Garnet::Scene::Foliage3DPlugin.new(texture_resolver: resolved_tex))
      add(Garnet::Scene::Particles3DPlugin.new)
      add(Garnet::Scene::LightShafts3DPlugin.new)
      add(Garnet::Scene::Flipbook3DPlugin.new(texture_resolver: resolved_tex))
      add(Garnet::Scene::Atmosphere3DPlugin.new(texture_resolver: resolved_tex))
      add(Garnet::Scene::CharacterController3DPlugin.new)
      add(Garnet::Scene::CameraFollow3DPlugin.new)
      add(Garnet::Scene::Model3DLoaderPlugin.new(resolved_model,
        lod_loader: resolved_lod_model, auto_lod: auto_lod, lod_config: lod_config))
      add(Garnet::Scene::FloatingPopupPlugin.new)
    end

    def self.new(*,
                 project_dir : String? = nil,
                 scene : String? = nil,
                 scene_source : String? = nil,
                 title : String? = nil,
                 width : Int32 = 1280,
                 height : Int32 = 720,
                 window : Bool = true,
                 visible : Bool? = nil,
                 clear_color : Color? = nil,
                 min_size : Tuple(Int32, Int32)? = nil,
                 virtual_size : Tuple(Int32, Int32)? = nil,
                 pause_when_unfocused : Bool = true,
                 capture_from_env : Bool = true,
                 pipelined : Bool = false,
                 gc_policy : GCPolicy? = nil,
                 motion : Bool = false,
                 input_tick_mode : Input::Plugin::TickMode = Input::Plugin::TickMode::Fixed,
                 texture_resolver : Proc(String, Graphics::Texture?)? = nil,
                 &configure : SceneData::Registry ->) : self
      new(
        project_dir: project_dir,
        scene: scene,
        scene_source: scene_source,
        title: title,
        width: width,
        height: height,
        window: window,
        visible: visible,
        clear_color: clear_color,
        min_size: min_size,
        virtual_size: virtual_size,
        pause_when_unfocused: pause_when_unfocused,
        capture_from_env: capture_from_env,
        pipelined: pipelined,
        gc_policy: gc_policy,
        motion: motion,
        input_tick_mode: input_tick_mode,
        texture_resolver: texture_resolver,
        configure: ->(r : SceneData::Registry) { configure.call(r); nil },
      )
    end

    # Convenience constructor for headless/test worlds without opening a window.
    def self.headless(*,
                      project_dir : String? = nil,
                      scene : String? = nil,
                      scene_source : String? = nil,
                      input_tick_mode : Input::Plugin::TickMode = Input::Plugin::TickMode::Fixed,
                      texture_resolver : Proc(String, Graphics::Texture?)? = nil,
                      configure : Proc(SceneData::Registry, Nil)? = nil) : self
      new(
        project_dir: project_dir,
        scene: scene,
        scene_source: scene_source,
        window: false,
        input_tick_mode: input_tick_mode,
        texture_resolver: texture_resolver,
        configure: configure,
      )
    end

    # :ditto:
    def self.headless(*,
                      project_dir : String? = nil,
                      scene : String? = nil,
                      scene_source : String? = nil,
                      input_tick_mode : Input::Plugin::TickMode = Input::Plugin::TickMode::Fixed,
                      texture_resolver : Proc(String, Graphics::Texture?)? = nil,
                      &configure : SceneData::Registry ->) : self
      new(
        project_dir: project_dir,
        scene: scene,
        scene_source: scene_source,
        window: false,
        input_tick_mode: input_tick_mode,
        texture_resolver: texture_resolver,
        configure: ->(r : SceneData::Registry) { configure.call(r); nil },
      )
    end

    private def default_title(project_dir : String?) : String
      if dir = project_dir
        path = File.join(dir, CLI::Project::FILENAME)
        if File.file?(path)
          return CLI::Project.load(dir).name
        end
      end
      "Garnet"
    rescue Exception
      "Garnet"
    end

    private def default_texture_resolver(project_dir : String?) : Proc(String, Graphics::Texture?)?
      {% if Garnet::Graphics.has_constant?(:STBDecoder) %}
        cache = {} of String => Graphics::Texture
        decoder = Graphics::STBDecoder.new
        roots = asset_search_roots(project_dir)
        ->(id : String) : Graphics::Texture? do
          return cache[id] if cache.has_key?(id)
          path = find_asset_file(id, roots) || return nil
          tex = Graphics::Texture.load(Content::FileSource.new(path), decoder)
          cache[id] = tex
rescue Exception
  nil
        end
      {% else %}
        nil
      {% end %}
    end

    private def default_model_loader(project_dir : String?) : Scene::Model3DLoaderPlugin::Loader?
      {% if Garnet.has_constant?(:GLTF) %}
        roots = asset_search_roots(project_dir)
        decoder = {% if Garnet::Graphics.has_constant?(:STBDecoder) %}Graphics::STBDecoder.new{% else %}nil{% end %}
        ->(id : String) : Array(Graphics::Draw3D)? { load_gltf(id, roots, decoder).try(&.pose.draws) }
      {% else %}
        nil
      {% end %}
    end

    private def default_lod_model_loader(project_dir : String?) : Scene::Model3DLoaderPlugin::LODLoader?
      {% if Garnet.has_constant?(:GLTF) %}
        roots = asset_search_roots(project_dir)
        decoder = {% if Garnet::Graphics.has_constant?(:STBDecoder) %}Graphics::STBDecoder.new{% else %}nil{% end %}
        ->(id : String) : Array(Scene::Components::LODDrawablesLevel3D)? do
          asset = load_gltf(id, roots, decoder) || return nil
          if asset.has_lods?
            asset.pose.lod_chain.map do |tier|
              Scene::Components::LODDrawablesLevel3D.new(tier.draws, tier.min_screen_fraction, tier.error)
            end
          else
            [Scene::Components::LODDrawablesLevel3D.new(asset.pose.draws, 0_f32, 0_f32)]
          end
        end
      {% else %}
        nil
      {% end %}
    end

    # Vertex positions of a glTF model in its own space, posed as it loads,
    # for `Collider#mesh` hulls. Skips textures.
    private def default_mesh_points(project_dir : String?) : Proc(String, Array(Math::Vec3)?)?
      {% if Garnet.has_constant?(:GLTF) %}
        roots = asset_search_roots(project_dir)
        ->(id : String) : Array(Math::Vec3)? do
          asset = load_gltf(id, roots, nil) || return nil
          points = [] of Math::Vec3
          asset.pose.draws(gpu_skinning: false).each do |draw|
            draw.mesh.positions.each_slice(3) do |xyz|
              points << draw.transform.transform_point(Math::Vec3.new(xyz[0], xyz[1], xyz[2]))
            end
          end
          points
        end
      {% else %}
        nil
      {% end %}
    end

    # Loads a glTF model by asset id from *roots*, or `nil`. Only called when
    # garnet-model-gltf is loaded. Honors optional `.garnet.json` sidecar
    # `max_texture_size` and `mipmaps` settings non-destructively.
    private def load_gltf(id : String, roots : Array(String), decoder)
      {% if Garnet.has_constant?(:GLTF) %}
        path = find_asset_file(id, roots) || return nil
        base_dir = File.dirname(path)
        mipmaps, max_tex = model_sidecar_options(path)
        Garnet::GLTF.load(
          Content::FileSource.new(path),
          resolve: ->(uri : String) : Content::Source {
            candidate = File.expand_path(uri, base_dir)
            Content::FileSource.new(candidate)
          },
          decoder: decoder,
          mipmaps: mipmaps,
          max_texture_size: max_tex,
        )
      {% end %}
    rescue Exception
      nil
    end

    private def model_sidecar_options(path : String) : Tuple(Bool, Int32)
      sidecar = "#{path}#{Content::AssetDatabase::SIDECAR}"
      return {true, 0} unless File.file?(sidecar)
      parsed = JSON.parse(File.read(sidecar))
      settings = parsed["settings"]? || return {true, 0}
      platforms = {% if flag?(:ios) %} ["ios", "metal"] {% elsif flag?(:android) %} ["android", "gl"] {% elsif flag?(:wasm32) %} ["web", "gl"] {% else %} ["desktop"] {% end %}
      resolved = Content::Importer.resolve_settings(settings, platforms)
      mipmaps = resolved["mipmaps"]?.try(&.as_bool?)
      mipmaps = true if mipmaps.nil?
      max_tex = resolved["max_texture_size"]?.try { |v| v.as_i? || v.as_i64?.try(&.to_i) } || 0
      {mipmaps, max_tex}
    rescue Exception
      {true, 0}
    end

    private def asset_search_roots(project_dir : String?) : Array(String)
      roots = [] of String
      if dir = project_dir
        if File.file?(File.join(dir, CLI::Project::FILENAME))
          begin
            proj = CLI::Project.load(dir)
            proj.asset_roots.each { |rel| roots << proj.path(rel) }
          rescue Exception
          end
        end
        roots << File.join(dir, "assets")
        roots << dir
      end
      roots.uniq
    end

    private def find_asset_file(id : String, roots : Array(String)) : String?
      return id if File.file?(id)
      roots.each do |root|
        candidate = File.join(root, id)
        return candidate if File.file?(candidate)
      end
      nil
    end
  end

  module App
    # Zero-boilerplate entry point that creates a `Garnet::World`, installs
    # *plugins* (defaulting to `Garnet::DefaultPlugins`), and runs the app.
    #
    # ```
    # # Tier 0: zero-code project runner
    # Garnet::App.run
    #
    # # Tier 1: register game components and @[Action] handlers
    # Garnet::App.run(project_dir: ".") do |registry|
    #   registry.register_all(MyGame)
    # end
    #
    # # Tier 1.5: customize or replace individual engine plugins
    # Garnet::App.run(
    #   plugins: Garnet::DefaultPlugins.new(project_dir: ".")
    #     .replace(Garnet::SceneData::TriggersPlugin, MyTriggerPlugin.new)
    # )
    # ```
    def self.run(*,
                 project_dir : String? = nil,
                 scene : String? = nil,
                 title : String? = nil,
                 width : Int32 = 1280,
                 height : Int32 = 720,
                 plugins : PluginGroup? = nil) : Nil
      world = Garnet::World.new
      group = plugins || Garnet::DefaultPlugins.new(
        project_dir: project_dir,
        scene: scene,
        title: title,
        width: width,
        height: height,
      )
      world.add_plugins(group)
      {% if Garnet.has_constant?(:Behaviors) %}
        world.add_plugins(Garnet::Behaviors::Plugins.new)
      {% end %}
      world.run
    end

    # :ditto:
    def self.run(*,
                 project_dir : String? = nil,
                 scene : String? = nil,
                 title : String? = nil,
                 width : Int32 = 1280,
                 height : Int32 = 720,
                 &configure : SceneData::Registry ->) : Nil
      world = Garnet::World.new
      group = Garnet::DefaultPlugins.new(
        project_dir: project_dir,
        scene: scene,
        title: title,
        width: width,
        height: height,
        &configure
      )
      world.add_plugins(group)
      {% if Garnet.has_constant?(:Behaviors) %}
        world.add_plugins(Garnet::Behaviors::Plugins.new)
      {% end %}
      world.run
    end
  end
end

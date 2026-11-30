require "./scene_activation"
require "garnet-scene-data"

module Garnet
  class SceneActivation(T)
    # Request a committed document on the owner thread, between world updates.
    # The registry constructs a detached candidate before any leases are acquired.
    # Attach ready runtime resources to that candidate just before adoption.
    #
    # With *snapshot*, runtime state captured by `SceneData::Registry#snapshot`
    # (for example before the game was rebuilt and relaunched) is restored onto
    # the candidate after *attach* runs and before it is adopted.
    def request_scene(registry : SceneData::Registry, source : String, kind : String, *, snapshot : JSON::Any? = nil,
                      &attach : SceneData::Instance, Hash(String, T) ->) : Nil
      raise Content::ClosedError.new("Scene activation is closed") if @closed
      unless @world.at_boundary?
        raise SceneData::Error.new("Request the authored scene at a World boundary")
      end
      scene, ids = registry.build_with_assets(source, kind)
      request(ids) do |assets|
        attach.call(scene, assets)
        snapshot.try { |state| registry.restore(scene, state) }
        scene.root
      end
    end

    # Request the registered scene asset (or factory) *asset* without writing a document.
    #
    # *node* and *overrides* are passed to `SceneData::Registry#instance_document`.
    def request_instance(registry : SceneData::Registry, asset : String, kind : String, *, node : String? = nil,
                         overrides : Enumerable(SceneData::Override) = [] of SceneData::Override,
                         snapshot : JSON::Any? = nil, &attach : SceneData::Instance, Hash(String, T) ->) : Nil
      document = registry.instance_document(asset, node: node, overrides: overrides)
      request_scene(registry, document.to_json, kind, snapshot: snapshot, &attach)
    end
  end
end

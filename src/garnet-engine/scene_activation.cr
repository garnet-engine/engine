require "garnet-content"
require "garnet-ecs"

module Garnet
  # Builds a replacement detached subtree and publishes it at a World boundary.
  class SceneActivation(T)
    private record SceneRequest(T), leases : Array(Content::AssetLease(T)), build : Proc(Hash(String, T), Entity)

    @pending : SceneRequest(T)?
    @leases = [] of Content::AssetLease(T)
    @closed = false
    getter active : Entity?
    getter error : Exception?

    def initialize(@world : World, @assets : Content::ResidentSet(T), *, @parent : Entity? = nil)
    end

    def request(ids : Enumerable(String), &build : Hash(String, T) -> Entity) : Nil
      raise Content::ClosedError.new("Scene activation is closed") if @closed
      cancel
      @error = nil
      leases = [] of Content::AssetLease(T)
      begin
        ids.to_a.uniq.each { |id| leases << @assets.acquire(id) }
        @pending = SceneRequest(T).new(leases, build)
      rescue ex
        leases.each &.close
        raise ex
      end
    end

    def poll : Nil
      pending = @pending || return
      return if pending.leases.any?(&.state.pending?) && pending.leases.none?(&.state.failed?)
      @world.defer { commit(pending) if current?(pending) }
    end

    # Abandons the pending request, if any, and releases its leases. The
    # activation stays usable; this is not teardown (see `#close`).
    def cancel : Nil
      pending, @pending = @pending, nil
      pending.try(&.leases.each(&.close))
    end

    # Cancels the pending request and, at the next World boundary, destroys
    # the active subtree and releases its leases. Repeated calls have no
    # effect; later requests raise `Content::ClosedError`.
    def close : Nil
      return if @closed
      @closed = true
      cancel
      @world.defer do
        destroy_active
        @active = nil
        @leases.each &.close
        @leases.clear
      end
    end

    # Reports whether `#close` has run.
    def closed? : Bool
      @closed
    end

    private def current?(request : SceneRequest(T))
      @pending.try(&.leases.same?(request.leases))
    end

    private def commit(request : SceneRequest(T)) : Nil
      begin
        request.leases.find(&.state.failed?).try(&.value)
        assets = request.leases.to_h { |lease| {lease.id, lease.value} }
        next_scene = request.build.call(assets)
        return unless current?(request)
        raise ArgumentError.new("Scene builder must return a detached root") if next_scene.world || next_scene.parent
        @world.adopt(next_scene, @parent)
      rescue ex
        return unless current?(request)
        @error = ex
        cancel
        return
      end

      destroy_active
      previous, @leases = @leases, request.leases
      @active = next_scene
      @pending = nil
      previous.each &.close
    end

    private def destroy_active : Nil
      if (current = @active) && !current.dead?
        @world.destroy(current)
      end
    end
  end
end

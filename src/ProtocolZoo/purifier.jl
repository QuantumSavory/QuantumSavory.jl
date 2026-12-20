"""
$TYPEDEF

A protocol that purifies entanglement between two nodes.
Whenever two entangled pairs between `nodeA` and `nodeB` are available, the protocol locks them,
applies the per-node purification circuits `circuitA` (at `nodeA`) and `circuitB` (at `nodeB`),
and compares their measurement results.

The purification is speculative: the kept pair is released immediately and may be used
(e.g. swapped) before the nodes learn the outcome. On failure, each node sends an
[`EntanglementDelete`](@ref) message to the other over the classical channel, so the
outcome arrives after the classical delay of the link. The [`EntanglementTracker`](@ref)
on the receiving node then discards its half of the pair, or forwards the deletion
to wherever that half has been swapped. An `EntanglementTracker` must therefore be running
on both nodes.

$TYPEDFIELDS
"""
@kwdef struct PurifierProt <: AbstractProtocol
    """time-and-schedule-tracking instance from `ConcurrentSim`"""
    sim::Simulation
    """a network graph of registers"""
    net::RegisterNet
    """the vertex index of node A"""
    nodeA::Int
    """the vertex index of node B"""
    nodeB::Int
    """fixed "busy time" duration immediately before starting the purification"""
    local_busy_time_pre::Float64 = 0.0
    """fixed "busy time" duration immediately after purification"""
    local_busy_time_post::Float64 = 0.0
    """how long to wait before retrying to lock qubits if no qubits are available (`nothing` for queuing up)"""
    retry_lock_time::Union{Float64,Nothing} = 0.1
    """how many rounds of this protocol to run (`-1` for infinite)"""
    rounds::Int = -1
    """the per-node purification circuit applied at `nodeA`"""
    circuitA::AbstractCircuit = Purify2to1Node()
    """the per-node purification circuit applied at `nodeB`"""
    circuitB::AbstractCircuit = Purify2to1Node()
    """how many successful purifications every pair on this link needs before other protocols may use it"""
    required::Int = 1

    function PurifierProt(sim, net, nodeA, nodeB, local_busy_time_pre, local_busy_time_post, retry_lock_time, rounds, circuitA, circuitB, required)
        @domain local_busy_time_pre ≥ 0
        @domain local_busy_time_post ≥ 0
        @domain isnothing(retry_lock_time) || retry_lock_time > 0
        @domain rounds == -1 || rounds ≥ 0
        @domain required ≥ 1
        net[(nodeA, nodeB), :purifications_required] = required
        return new(sim, net, nodeA, nodeB, local_busy_time_pre, local_busy_time_post, retry_lock_time, rounds, circuitA, circuitB, required)
    end
end

function PurifierProt(sim::Simulation, net::RegisterNet, nodeA::Int, nodeB::Int; kwargs...)
    return PurifierProt(;sim, net, nodeA, nodeB, kwargs...)
end

@resumable function (prot::PurifierProt)()
    round = 1
    while prot.rounds == -1 || round <= prot.rounds
        pairs = queryall(prot.net[prot.nodeA], EntanglementCounterpart, prot.nodeB, ❓, ❓, ❓; locked=false, assigned=true, filo=false)
        if length(pairs) < 2
            if isnothing(prot.retry_lock_time)
                @debug "PurifierProt between $(prot.nodeA) and $(prot.nodeB)|round $(round): Failed to find enough entangled pairs \n between waiting for changes to tags..."
                @yield onchange(prot.net[prot.nodeA], Tag) | onchange(prot.net[prot.nodeB], Tag)
            else
                @debug "PurifierProt between $(prot.nodeA) and $(prot.nodeB)|round $(round): Failed to find enough entangled pairs \n waiting a fixed amount of time..."
                @yield timeout(prot.sim, prot.retry_lock_time)
            end
            continue
        end

        keptA, sacA = pairs[1].slot, pairs[2].slot
        keptB, sacB = prot.net[prot.nodeB][pairs[1].tag[3]], prot.net[prot.nodeB][pairs[2].tag[3]]
        keptid, sacid = pairs[1].tag[4], pairs[2].tag[4]

        @yield lock(keptA) & lock(keptB) & lock(sacA) & lock(sacB)

        @yield timeout(prot.sim, prot.local_busy_time_pre)
        uptotime!((keptA, keptB, sacA, sacB), now(prot.sim))

        # Each node applies its half of the circuit and measures its sacrificed qubit
        measA = prot.circuitA(keptA, sacA)
        measB = prot.circuitB(keptB, sacB)
        success = measA == measB

        # The sacrificed pair is measured locally, so both nodes drop it right away
        untag!(sacA, pairs[2].id)
        untag!(sacB, query(sacB, EntanglementCounterpart, prot.nodeA, sacA.idx, sacid, ❓).id)

        if success
            @debug "PurifierProt between $(prot.nodeA) and $(prot.nodeB)|round $(round): Successfully purified entangled pair"
        else
            # Each node only learns of the failure once the other's measurement arrives,
            # so the kept pair stays usable until the deletion messages are delivered.
            @debug "PurifierProt between $(prot.nodeA) and $(prot.nodeB)|round $(round): Failed to purify entangled pair \n Sending deletion messages"
            msgAB = Tag(EntanglementDelete, keptid, prot.nodeA, keptA.idx, prot.nodeB, keptB.idx)
            msgBA = Tag(EntanglementDelete, keptid, prot.nodeB, keptB.idx, prot.nodeA, keptA.idx)
            # Like `CutoffProt`, leave a deletion marker on each kept slot, so that the
            # `EntanglementTracker` can recognize later updates for this pair (e.g. from a swap) as stale.
            tag!(keptA, msgAB)
            tag!(keptB, msgBA)
            put!(channel(prot.net, prot.nodeA=>prot.nodeB; permit_forward=true), msgAB)
            put!(channel(prot.net, prot.nodeB=>prot.nodeA; permit_forward=true), msgBA)
        end
        @yield timeout(prot.sim, prot.local_busy_time_post)

        unlock(keptA)
        unlock(keptB)
        unlock(sacA)
        unlock(sacB)

        round += 1
    end
end

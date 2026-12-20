"""
$TYPEDEF

A message from one end of a pair to the other, carrying that end's measurement result
from a purification by [`PurifierProt`](@ref).

$TYPEDFIELDS
"""
@kwdef struct PurificationResult <: AbstractTag
    "the identifier of the kept pair"
    pair_id::EntanglementID
    "the measurement result of the sending node"
    measurement::Int
end
Base.show(io::IO, tag::PurificationResult) = print(io, "Purification result $(tag.measurement) for pair $(tag.pair_id)")
Tag(tag::PurificationResult) = Tag(PurificationResult, tag.pair_id, tag.measurement)

"""
Find two pairs between `nodeA` and `nodeB` to purify together:
the oldest pair still needing purification that has a partner at the same purification level
(same `purifications_left`), and the oldest such partner. Returns `nothing` if there is none.
A pair is only considered once both ends know of it.
"""
function findpurifiablepairs(net, nodeA, nodeB)
    pairs = [
        p for p in queryall(net[nodeA], EntanglementCounterpart, nodeB, ❓, ❓, >(0); locked=false, assigned=true, filo=false)
        if !isnothing(query(net[nodeB][p.tag[3]], EntanglementCounterpart, nodeA, p.slot.idx, p.tag[4], p.tag[5]; locked=false, assigned=true))
    ]
    for i in eachindex(pairs)
        j = findnext(p -> p.tag[5] == pairs[i].tag[5], pairs, i+1)
        isnothing(j) || return (pairs[i], pairs[j])
    end
    return nothing
end

"""
$TYPEDEF

A protocol that purifies entanglement between two nodes.

Every pair between `nodeA` and `nodeB` must be successfully purified `required` times before
other protocols may use it. Creating the protocol records this rule as metadata of the link,
so every new pair on the link (from [`EntanglerProt`](@ref), or from a swap processed by the
[`EntanglementTracker`](@ref)) gets an [`EntanglementCounterpart`](@ref) with
`purifications_left = required`. [`SwapperProt`](@ref) and [`EntanglementConsumer`](@ref) only use pairs
with `purifications_left == 0`. Pairs created before the protocol is constructed are not affected.

Whenever two pairs on the link with the same `purifications_left` are known to both nodes, the protocol
locks them, applies the per-node purification circuits `circuitA` (at `nodeA`) and `circuitB`
(at `nodeB`), discards the sacrificed pair, and each node sends its measurement result to the other
as a [`PurificationResult`](@ref) message. The kept pair stays locked at each node until the other
node's result arrives: if the results agree, `purifications_left` is decreased by one at that end,
otherwise that end's qubit is traced out.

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
    """fixed "busy time" duration immediately after the purification circuit"""
    local_busy_time::Float64 = 0.0
    """how long to wait before retrying to lock qubits if no qubits are available (`nothing` for queuing up)"""
    retry_lock_time::Union{Float64,Nothing} = 0.1
    """how many rounds of this protocol to run (`-1` for infinite)"""
    rounds::Int = -1
    """the per-node purification circuit applied at `nodeA`"""
    circuitA::AbstractCircuit = Purify2to1Node()
    """the per-node purification circuit applied at `nodeB`"""
    circuitB::AbstractCircuit = Purify2to1Node()
    """purifications each pair on this link needs before use (stored as `net[(nodeA, nodeB), :purifications_required]`)"""
    required::Int = 1

    function PurifierProt(sim, net, nodeA, nodeB, local_busy_time, retry_lock_time, rounds, circuitA, circuitB, required)
        @domain local_busy_time ≥ 0
        @domain isnothing(retry_lock_time) || retry_lock_time > 0
        @domain rounds == -1 || rounds ≥ 0
        @domain required ≥ 1
        net[(nodeA, nodeB), :purifications_required] = required
        return new(sim, net, nodeA, nodeB, local_busy_time, retry_lock_time, rounds, circuitA, circuitB, required)
    end
end

function PurifierProt(sim::Simulation, net::RegisterNet, nodeA::Int, nodeB::Int; kwargs...)
    return PurifierProt(;sim, net, nodeA, nodeB, kwargs...)
end
PurifierProt(net::RegisterNet, nodeA::Int, nodeB::Int; kwargs...) = PurifierProt(get_time_tracker(net), net, nodeA, nodeB; kwargs...)

protocol_catalog_metadata(::Type{PurifierProt}) = (
    attachment = :edge,
    attachment_fields = (node_a=:nodeA, node_b=:nodeB),
    required_fields = (),
)
permits_virtual_edge(::Type{PurifierProt}) = true

@resumable function (prot::PurifierProt)()
    round = 1
    while prot.rounds == -1 || round <= prot.rounds
        found = findpurifiablepairs(prot.net, prot.nodeA, prot.nodeB)
        if isnothing(found)
            if isnothing(prot.retry_lock_time)
                @debug(
                    "Purifiable pairs unavailable",
                    _group=LOG_GROUPS.protocol,
                    event=:purifiable_pairs_unavailable,
                    protocol_log_context(prot)...,
                    round=round,
                    wait_mode=:tag_change,
                    retry_after_s=nothing,
                )
                @yield onchange(prot.net[prot.nodeA], Tag) | onchange(prot.net[prot.nodeB], Tag)
            else
                @debug(
                    "Purifiable pairs unavailable",
                    _group=LOG_GROUPS.protocol,
                    event=:purifiable_pairs_unavailable,
                    protocol_log_context(prot)...,
                    round=round,
                    wait_mode=:fixed_delay,
                    retry_after_s=prot.retry_lock_time,
                )
                @yield timeout(prot.sim, prot.retry_lock_time::Float64)
            end
            continue
        end

        kept, sac = found
        keptA, sacA = kept.slot, sac.slot
        keptB, sacB = prot.net[prot.nodeB][kept.tag[3]], prot.net[prot.nodeB][sac.tag[3]]
        keptid, sacid = kept.tag[4], sac.tag[4]
        left = kept.tag[5]

        @yield lock(keptA) & lock(keptB) & lock(sacA) & lock(sacB)

        # double check that in between the initial query and the lock
        # we did not have another process use these qubits for something else
        if any(isnothing, (
            query(keptA, EntanglementCounterpart, prot.nodeB, keptB.idx, keptid, left; assigned=true),
            query(sacA, EntanglementCounterpart, prot.nodeB, sacB.idx, sacid, left; assigned=true),
            query(keptB, EntanglementCounterpart, prot.nodeA, keptA.idx, keptid, left; assigned=true),
            query(sacB, EntanglementCounterpart, prot.nodeA, sacA.idx, sacid, left; assigned=true),
        ))
            @debug(
                "Purifiable pairs changed before locking",
                _group=LOG_GROUPS.protocol,
                event=:purifiable_pairs_changed,
                protocol_log_context(prot)...,
                round=round,
                pair_id=(keptid, sacid),
            )
            unlock(keptA)
            unlock(keptB)
            unlock(sacA)
            unlock(sacB)
            continue
        end

        # Each node purifies its half on its own, in a separate process
        @process purify_half(prot.sim, prot, prot.nodeA, prot.nodeB, keptA, sacA, keptid, sacid, prot.circuitA)
        @process purify_half(prot.sim, prot, prot.nodeB, prot.nodeA, keptB, sacB, keptid, sacid, prot.circuitB)

        @yield timeout(prot.sim, prot.local_busy_time)
        round += 1
    end
end

"""
One node's half of a purification started by `prot`, on the already locked slots `kept` and `sac`:
apply `circuit`, drop the sacrificed pair, send the measurement result to `other`, and after `prot.local_busy_time`
release `sac`. Then wait for `other`'s [`PurificationResult`](@ref) and apply the outcome to `kept`:
decrease its `purifications_left` if the results agree, trace it out otherwise.
"""
@resumable function purify_half(sim, prot::PurifierProt, node, other, kept, sac, keptid, sacid, circuit)
    uptotime!((kept, sac), now(prot.sim))
    meas = Tag(PurificationResult, keptid, Int(circuit(kept, sac)))
    put!(channel(prot.net, node=>other; permit_forward=true), meas)
    @debug(
        "Sent a purification result",
        _group=LOG_GROUPS.protocol,
        event=:purification_result_sent,
        protocol_log_context(prot)...,
        src_node=node,
        src_slot=kept.idx,
        dst_node=other,
        message_type=:PurificationResult,
        pair_id=keptid,
        measurement=meas[3],
    )

    untag!(sac, query(sac, EntanglementCounterpart, other, ❓, sacid, ❓).id)
    @yield timeout(prot.sim, prot.local_busy_time)
    unlock(sac)

    # The kept qubit stays locked until the other node's result arrives
    mb = messagebuffer(prot.net, node)
    msg = querydelete!(mb, PurificationResult, keptid, ❓)
    while isnothing(msg)
        @yield onchange(mb)
        msg = querydelete!(mb, PurificationResult, keptid, ❓)
    end

    counterpart = query(kept, EntanglementCounterpart, ❓, ❓, keptid, ❓)
    untag!(kept, counterpart.id)
    success = msg.tag[3] == meas[3]
    if success
        tag!(kept, EntanglementCounterpart, counterpart.tag[2], counterpart.tag[3], keptid, counterpart.tag[5] - 1)
    else
        traceout!(kept)
    end
    @debug(
        "Applied a purification outcome",
        _group=LOG_GROUPS.protocol,
        event=:purification_outcome_applied,
        protocol_log_context(prot)...,
        node=node,
        slot=kept.idx,
        pair_id=keptid,
        success=success,
    )
    unlock(kept)
end

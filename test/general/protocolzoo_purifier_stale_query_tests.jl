using Test
using Logging
using QuantumSavory
using QuantumSavory.ProtocolZoo: PurifierProt, EntanglementCounterpart, fresh_entanglement_id
using ConcurrentSim
using ResumableFunctions

const perfect_pair = (Z1⊗Z1 + Z2⊗Z2) / sqrt(2)

"""Run `f` and return the logged events whose `event` is `event`."""
function purifier_events(f, event)
    logger = Test.TestLogger(min_level=Logging.Debug)
    with_logger(f, logger)
    return filter(r -> get(r.kwargs, :event, nothing) == event, logger.logs)
end


@testset "ProtocolZoo PurifierProt stale query result" begin
    net = RegisterNet([Register(2), Register(2)]; classical_delay=0.1)
    sim = get_time_tracker(net)
    for slot in 1:2
        pair_id = fresh_entanglement_id()
        initialize!((net[1][slot], net[2][slot]), perfect_pair)
        tag!(net[1][slot], EntanglementCounterpart, 2, slot, pair_id, 1)
        tag!(net[2][slot], EntanglementCounterpart, 1, slot, pair_id, 1)
    end

    # Runs after the purifier has chosen the pairs but before it holds the locks.
    @resumable function delete_selected_tag(sim)
        querydelete!(net[2][2], EntanglementCounterpart, 1, 2, ❓, 1)
    end

    changed = purifier_events(:purifiable_pairs_changed) do
        @process PurifierProt(net, 1, 2; rounds=1)()
        @process delete_selected_tag(sim)
        run(sim, 0.5)
    end
    @test length(changed) == 1
    @test all(!islocked(net[node][slot]) for node in 1:2, slot in 1:2)
    @test isempty(messagebuffer(net, 1).buffer)
    @test isempty(messagebuffer(net, 2).buffer)
    @test !isnothing(query(net[1][1], EntanglementCounterpart, 2, 1, ❓, 1))
    @test !isnothing(query(net[2][1], EntanglementCounterpart, 1, 1, ❓, 1))
    @test !isnothing(query(net[1][2], EntanglementCounterpart, 2, 2, ❓, 1))
    @test all(isassigned(net[node][slot]) for node in 1:2, slot in 1:2)
end

using Test
using ConcurrentSim
using QuantumSavory
using QuantumSavory.ProtocolZoo
using QuantumSavory.ProtocolZoo: EntanglementDelete

@testset "ProtocolZoo Swapper failed swap" begin
    net = RegisterNet([Register(1), Register(2), Register(1)])
    sim = get_time_tracker(net)
    bell = (Z1 ⊗ Z1 + Z2 ⊗ Z2) / sqrt(2.0)
    left_pair_id = 101
    right_pair_id = 202

    initialize!((net[1][1], net[2][1]), bell)
    initialize!((net[2][2], net[3][1]), bell)
    tag!(net[1][1], EntanglementCounterpart, 2, 1, left_pair_id)
    tag!(net[2][1], EntanglementCounterpart, 1, 1, left_pair_id)
    tag!(net[2][2], EntanglementCounterpart, 3, 1, right_pair_id)
    tag!(net[3][1], EntanglementCounterpart, 2, 2, right_pair_id)

    for node in (1, 3)
        @process EntanglementTracker(sim, net, node)()
    end
    swapper = SwapperProt(sim, net, 2; nodeL=1, nodeH=3, chooseL=_ -> 1, chooseH=_ -> 1, success_prob=0.0)
    @process swapper()
    run(sim, 1.0)

    # The swapper discards both of its pairs, leaving a delete tag but no history
    for (slot, pair_id, remote_node) in ((net[2][1], left_pair_id, 1), (net[2][2], right_pair_id, 3))
        @test !isassigned(slot)
        @test !islocked(slot)
        @test isnothing(query(slot, EntanglementCounterpart, ❓, ❓, ❓))
        @test isempty(queryall(slot, EntanglementHistory, ❓, ❓, ❓, ❓, ❓, ❓, ❓))
        @test Tag(EntanglementDelete, pair_id, 2, slot.idx, remote_node, 1) in
              [result.tag for result in queryall(slot, EntanglementDelete, ❓, ❓, ❓, ❓, ❓)]
    end

    # The trackers at the end nodes receive the deletions and discard the other halves
    for node in (1, 3)
        @test !isassigned(net[node][1])
        @test isnothing(query(net[node][1], EntanglementCounterpart, ❓, ❓, ❓))
    end
end

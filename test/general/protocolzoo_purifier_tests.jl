using Test
using QuantumSavory
using QuantumSavory.CircuitZoo: AbstractCircuit
using QuantumSavory.ProtocolZoo: PurifierProt, EntanglementCounterpart, fresh_entanglement_id
using ConcurrentSim

const perfect_pair = (Z1⊗Z1 + Z2⊗Z2) / sqrt(2)
purifier_levels(net) = sort([r.tag[5] for r in queryall(net[1], EntanglementCounterpart, 2, ❓, ❓, ❓)])
all_unlocked(net) = all(!islocked(slot) for reg in net.registers for slot in reg)

"""Records the node it is called on and always reports the same measurement result."""
struct RecordingCircuit <: AbstractCircuit
    nodes::Vector{Int}
end
function (c::RecordingCircuit)(kept, sac)
    push!(c.nodes, kept.reg.netindex[])
    return 1
end


@testset "PurifierProt" begin

@testset "successful purification" begin
    net = RegisterNet([Register(2), Register(2)]; classical_delay=0.1)
    for slot in 1:2
        pair_id = fresh_entanglement_id()
        initialize!((net[1][slot], net[2][slot]), perfect_pair)
        tag!(net[1][slot], EntanglementCounterpart, 2, slot, pair_id, 1)
        tag!(net[2][slot], EntanglementCounterpart, 1, slot, pair_id, 1)
    end
    @process PurifierProt(net, 1, 2; rounds=1)()
    run(get_time_tracker(net), 1.0)

    kept = only(queryall(net[1], EntanglementCounterpart, 2, ❓, ❓, ❓))
    @test kept.tag[5] == 0
    @test !isnothing(query(net[2][kept.tag[3]], EntanglementCounterpart, 1, kept.slot.idx, kept.tag[4], 0))
    @test observable((kept.slot, net[2][kept.tag[3]]), Z ⊗ Z) ≈ 1
    @test observable((kept.slot, net[2][kept.tag[3]]), X ⊗ X) ≈ 1

    for sac in (net[1][3-kept.slot.idx], net[2][3-kept.tag[3]])
        @test !isassigned(sac)
        @test isnothing(query(sac, EntanglementCounterpart, ❓, ❓, ❓, ❓))
    end
    @test all_unlocked(net)
    @test isempty(messagebuffer(net, 1).buffer)
    @test isempty(messagebuffer(net, 2).buffer)
end

@testset "failed purification" begin
    net = RegisterNet([Register(2), Register(2)]; classical_delay=0.1)
    for slot in 1:2
        pair_id = fresh_entanglement_id()
        initialize!((net[1][slot], net[2][slot]), perfect_pair)
        tag!(net[1][slot], EntanglementCounterpart, 2, slot, pair_id, 1)
        tag!(net[2][slot], EntanglementCounterpart, 1, slot, pair_id, 1)
    end
    apply!(net[1][2], Z) # a phase error the default `Purify2to1Node(:X)` detects
    @process PurifierProt(net, 1, 2; rounds=1)()
    run(get_time_tracker(net), 1.0)

    for node in 1:2, slot in 1:2
        @test !isassigned(net[node][slot])
        @test isnothing(query(net[node][slot], EntanglementCounterpart, ❓, ❓, ❓, ❓))
    end
    @test all_unlocked(net)
end

@testset "outcome is applied after the classical delay" begin
    net = RegisterNet([Register(2), Register(2)]; classical_delay=1.0)
    for slot in 1:2
        pair_id = fresh_entanglement_id()
        initialize!((net[1][slot], net[2][slot]), perfect_pair)
        tag!(net[1][slot], EntanglementCounterpart, 2, slot, pair_id, 1)
        tag!(net[2][slot], EntanglementCounterpart, 1, slot, pair_id, 1)
    end
    @process PurifierProt(net, 1, 2; rounds=1, local_busy_time=0.2)()
    sim = get_time_tracker(net)

    run(sim, 0.5) # after the busy time, before the results arrive
    @test purifier_levels(net) == [1]
    kept = only(queryall(net[1], EntanglementCounterpart, 2, ❓, ❓, ❓))
    @test islocked(kept.slot)
    @test islocked(net[2][kept.tag[3]])
    @test !islocked(net[1][3 - kept.slot.idx])
    @test !islocked(net[2][3 - kept.tag[3]])
    @test !isassigned(net[1][3 - kept.slot.idx])

    run(sim, 1.5) # results have arrived
    @test purifier_levels(net) == [0]
    @test all_unlocked(net)
end

@testset "only pairs at the same level are combined" begin
    @testset "two pairs at different levels are left alone" begin
        net = RegisterNet([Register(2), Register(2)]; classical_delay=0.1)
        for (slot, left) in ((1, 2), (2, 1))
            pair_id = fresh_entanglement_id()
            initialize!((net[1][slot], net[2][slot]), perfect_pair)
            tag!(net[1][slot], EntanglementCounterpart, 2, slot, pair_id, left)
            tag!(net[2][slot], EntanglementCounterpart, 1, slot, pair_id, left)
        end
        @process PurifierProt(net, 1, 2; rounds=1)()
        run(get_time_tracker(net), 1.0)
        @test purifier_levels(net) == [1, 2]
        @test all(isassigned(net[node][slot]) for node in 1:2, slot in 1:2)
    end

    @testset "mixed levels are paired up by level" begin
        net = RegisterNet([Register(4), Register(4)]; classical_delay=0.1)
        for (slot, left) in ((1, 2), (2, 1), (3, 2), (4, 1))
            pair_id = fresh_entanglement_id()
            initialize!((net[1][slot], net[2][slot]), perfect_pair)
            tag!(net[1][slot], EntanglementCounterpart, 2, slot, pair_id, left)
            tag!(net[2][slot], EntanglementCounterpart, 1, slot, pair_id, left)
        end
        @process PurifierProt(net, 1, 2; rounds=2)()
        run(get_time_tracker(net), 2.0)
        @test purifier_levels(net) == [0, 1]
        @test all_unlocked(net)
    end
end

@testset "required purifications are counted down to zero" begin
    net = RegisterNet([Register(4), Register(4)]; classical_delay=0.1)
    for slot in 1:4
        pair_id = fresh_entanglement_id()
        initialize!((net[1][slot], net[2][slot]), perfect_pair)
        tag!(net[1][slot], EntanglementCounterpart, 2, slot, pair_id, 2)
        tag!(net[2][slot], EntanglementCounterpart, 1, slot, pair_id, 2)
    end
    @process PurifierProt(net, 1, 2; required=2)()
    run(get_time_tracker(net), 5.0)
    @test purifier_levels(net) == [0]
    @test count(isassigned(net[1][slot]) for slot in 1:4) == 1
    @test all_unlocked(net)
end

@testset "pairs that are not purifiable are ignored" begin
    cases = (
        "one-sided tag" => net -> begin
            initialize!((net[1][2], net[2][2]), perfect_pair)
            tag!(net[1][2], EntanglementCounterpart, 2, 2, fresh_entanglement_id(), 1)
        end,
        "mismatched pair id" => net -> begin
            initialize!((net[1][2], net[2][2]), perfect_pair)
            tag!(net[1][2], EntanglementCounterpart, 2, 2, fresh_entanglement_id(), 1)
            tag!(net[2][2], EntanglementCounterpart, 1, 2, fresh_entanglement_id(), 1)
        end,
        "locked slot" => net -> begin
            pair_id = fresh_entanglement_id()
            initialize!((net[1][2], net[2][2]), perfect_pair)
            tag!(net[1][2], EntanglementCounterpart, 2, 2, pair_id, 1)
            tag!(net[2][2], EntanglementCounterpart, 1, 2, pair_id, 1)
            request(net[1][2])
        end,
        "unassigned slots" => net -> begin
            pair_id = fresh_entanglement_id()
            tag!(net[1][2], EntanglementCounterpart, 2, 2, pair_id, 1)
            tag!(net[2][2], EntanglementCounterpart, 1, 2, pair_id, 1)
        end,
        "already purified" => net -> begin
            pair_id = fresh_entanglement_id()
            initialize!((net[1][2], net[2][2]), perfect_pair)
            tag!(net[1][2], EntanglementCounterpart, 2, 2, pair_id, 0)
            tag!(net[2][2], EntanglementCounterpart, 1, 2, pair_id, 0)
        end,
    )
    for (name, add_second_pair!) in cases
        @testset "$name" begin
            net = RegisterNet([Register(2), Register(2)]; classical_delay=0.1)
            initialize!((net[1][1], net[2][1]), perfect_pair)
            tag!(net[1][1], EntanglementCounterpart, 2, 1, 1, 1)
            tag!(net[2][1], EntanglementCounterpart, 1, 1, 1, 1)
            add_second_pair!(net)
            @process PurifierProt(net, 1, 2; rounds=1)()
            run(get_time_tracker(net), 1.0)
            @test !isnothing(query(net[1][1], EntanglementCounterpart, 2, 1, 1, 1))
            @test !isnothing(query(net[2][1], EntanglementCounterpart, 1, 1, 1, 1))
            @test isassigned(net[1][1])
            @test isassigned(net[2][1])
            @test !islocked(net[1][1])
            @test !islocked(net[2][1])
        end
    end
end

@testset "rounds limits the number of purifications" begin
    net = RegisterNet([Register(4), Register(4)]; classical_delay=0.1)
    for slot in 1:4
        pair_id = fresh_entanglement_id()
        initialize!((net[1][slot], net[2][slot]), perfect_pair)
        tag!(net[1][slot], EntanglementCounterpart, 2, slot, pair_id, 1)
        tag!(net[2][slot], EntanglementCounterpart, 1, slot, pair_id, 1)
    end
    @process PurifierProt(net, 1, 2; rounds=1)()
    run(get_time_tracker(net), 2.0)
    @test purifier_levels(net) == [0, 1, 1]
end

@testset "each node applies its own circuit" begin
    net = RegisterNet([Register(6), Register(6)]; classical_delay=0.1)
    for slot in 1:6
        pair_id = fresh_entanglement_id()
        initialize!((net[1][slot], net[2][slot]), perfect_pair)
        tag!(net[1][slot], EntanglementCounterpart, 2, slot, pair_id, 1)
        tag!(net[2][slot], EntanglementCounterpart, 1, slot, pair_id, 1)
    end
    circuitA = RecordingCircuit(Int[])
    circuitB = RecordingCircuit(Int[])
    @process PurifierProt(net, 1, 2; rounds=3, circuitA, circuitB)()
    run(get_time_tracker(net), 2.0)
    @test circuitA.nodes == [1, 1, 1]
    @test circuitB.nodes == [2, 2, 2]
    @test purifier_levels(net) == [0, 0, 0]
end

end

using Test
using QuantumSavory
using QuantumSavory.ProtocolZoo: EntanglerProt, SwapperProt, EntanglementTracker, EntanglementConsumer, PurifierProt, EntanglementCounterpart, fresh_entanglement_id
using Graphs
using ConcurrentSim

const perfect_pair = (Z1⊗Z1 + Z2⊗Z2) / sqrt(2)

@testset "PurifierProt with other protocols" begin

@testset "swapper and consumer only use pairs at zero" begin
    @testset "swapper" begin
        for left in (1, 0)
            net = RegisterNet([Register(1), Register(2), Register(1)]; classical_delay=0.1)
            left_pair_id = fresh_entanglement_id()
            right_pair_id = fresh_entanglement_id()
            initialize!((net[1][1], net[2][1]), perfect_pair)
            initialize!((net[2][2], net[3][1]), perfect_pair)
            tag!(net[1][1], EntanglementCounterpart, 2, 1, left_pair_id, left)
            tag!(net[2][1], EntanglementCounterpart, 1, 1, left_pair_id, left)
            tag!(net[2][2], EntanglementCounterpart, 3, 1, right_pair_id, left)
            tag!(net[3][1], EntanglementCounterpart, 2, 2, right_pair_id, left)
            @process SwapperProt(net, 2; nodeL=1, nodeH=3, rounds=1, retry_lock_time=0.1)()
            run(get_time_tracker(net), 1.0)
            @test isassigned(net[2][1]) == (left != 0)
            @test isassigned(net[2][2]) == (left != 0)
        end
    end

    @testset "consumer" begin
        for left in (1, 0)
            net = RegisterNet([Register(1), Register(1)]; classical_delay=0.1)
            pair_id = fresh_entanglement_id()
            initialize!((net[1][1], net[2][1]), perfect_pair)
            tag!(net[1][1], EntanglementCounterpart, 2, 1, pair_id, left)
            tag!(net[2][1], EntanglementCounterpart, 1, 1, pair_id, left)
            consumer = EntanglementConsumer(net, 1, 2; period=0.1)
            @process consumer()
            run(get_time_tracker(net), 1.0)
            @test isempty(consumer._log) == (left != 0)
            @test isassigned(net[1][1]) == (left != 0)
        end
    end
end

@testset "new pairs take the purification rule of their link" begin
    @testset "links made by an entangler" begin
        net = RegisterNet([Register(2), Register(2), Register(2)]; classical_delay=0.1)
        PurifierProt(net, 1, 2; required=2) # only records the rule; never run
        @process EntanglerProt(net, 1, 2; rounds=1, success_prob=1.0)()
        @process EntanglerProt(net, 2, 3; rounds=1, success_prob=1.0)()
        run(get_time_tracker(net), 1.0)
        @test only(queryall(net[1], EntanglementCounterpart, 2, ❓, ❓, ❓)).tag[5] == 2
        @test only(queryall(net[2], EntanglementCounterpart, 1, ❓, ❓, ❓)).tag[5] == 2
        @test only(queryall(net[2], EntanglementCounterpart, 3, ❓, ❓, ❓)).tag[5] == 0
        @test only(queryall(net[3], EntanglementCounterpart, 2, ❓, ❓, ❓)).tag[5] == 0
    end

    @testset "links made by a swap get their rule from the tracker" begin
        net = RegisterNet([Register(1), Register(2), Register(1)]; classical_delay=0.1)
        PurifierProt(net, 1, 3; required=1) # only records the rule; never run
        @process EntanglerProt(net, 1, 2; rounds=1, success_prob=1.0)()
        @process EntanglerProt(net, 2, 3; rounds=1, success_prob=1.0)()
        @process SwapperProt(net, 2; nodeL=1, nodeH=3, rounds=1, retry_lock_time=0.1)()
        for v in 1:3
            @process EntanglementTracker(net, v)()
        end
        run(get_time_tracker(net), 2.0)
        @test only(queryall(net[1], EntanglementCounterpart, 3, ❓, ❓, ❓)).tag[5] == 1
        @test only(queryall(net[3], EntanglementCounterpart, 1, ❓, ❓, ❓)).tag[5] == 1
    end
end

@testset "four end-to-end pairs in a repeater chain are doubly purified into one" begin
    for n in 3:6
        net = RegisterNet([Register(8) for _ in 1:n]; classical_delay=1e-9)
        for e in edges(net)
            @process EntanglerProt(net, e.src, e.dst; rounds=4, success_prob=1.0)()
        end
        for v in 2:n-1
            @process SwapperProt(net, v; nodeL = <(v), nodeH = >(v), chooseL = argmin, chooseH = argmax, rounds = 4)()
        end
        for v in vertices(net)
            @process EntanglementTracker(net, v)()
        end
        # The default perfect pairs make every purification succeed, so the count is exact.
        @process PurifierProt(net, 1, n; required=2)() # 4 pairs -> 2 -> 1
        consumer = EntanglementConsumer(net, 1, n; period=1.0)
        @process consumer()

        run(get_time_tracker(net), 50)
        @test length(consumer._log) == 1
        @test only(consumer._log)[2] ≈ 1.0
        @test only(consumer._log)[3] ≈ 1.0
        @test isempty(queryall(net[1], EntanglementCounterpart, n, ❓, ❓, ❓))
        @test isempty(queryall(net[n], EntanglementCounterpart, 1, ❓, ❓, ❓))
    end
end

end

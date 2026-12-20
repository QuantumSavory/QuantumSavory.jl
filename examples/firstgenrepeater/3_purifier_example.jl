include("setup.jl")

using GLMakie # For plotting
GLMakie.activate!()

##
# Demo all three components, Entangler, Swapper, and Purifer working together
##

sizes = [4,5,6,4,3]        # Number of qubits in each register
T2 = 10.0                  # T2 dephasing time of all qubits
F = 0.9                    # Fidelity of the raw Bell pairs
entangler_wait_time = 0.1  # How long to wait if all qubits are busy before retrying entangling
entangler_busy_time = 1.0  # How long it takes to establish a newly entangled pair
swapper_wait_time = 0.1    # How long to wait if all qubits are unavailable for swapping
swapper_busy_time = 0.15   # How long it takes to swap two qubits
purifier_wait_time = 0.15  # How long to wait if there are no pairs to be purified
purifier_busy_time = 0.2   # How long the purification circuit takes to execute

noisy_pair = noisy_pair_func(F)

sim, network = simulation_setup(sizes, T2)

for (;src, dst) in edges(network)
    eprot = EntanglerProt(sim, network, src, dst; pairstate=noisy_pair, local_busy_time_post=entangler_busy_time, retry_lock_time=entangler_wait_time)
    @process eprot()
end

for node in vertices(network)
    sprot = SwapperProt(
        sim,
        network,
        node;
        nodeL = <(node),
        nodeH = >(node),
        chooseL = argmin,
        chooseH = argmax,
        local_busy_time = swapper_busy_time,
        retry_lock_time = swapper_wait_time,
    )
    @process sprot()
end

for node in vertices(network)
    @process EntanglementTracker(sim, network, node)()
end


for nodea in vertices(network)
    for nodeb in vertices(network)
        if nodeb>nodea
            @process PurifierProt(network, nodea, nodeb; 
                required = 1, 
                local_busy_time = purifier_busy_time, 
                retry_lock_time = purifier_wait_time
            )()
        end
    end
end

# set up a plot and save a handle to the plot observable
fig = Figure(size=(400,400))
_,ax,_,obs = registernetplot_axis(fig[1,1],network)
display(fig)

# record the simulation progress
step_ts = range(0, 30, step=0.1)
record(fig, "firstgenrepeater-03.purifier.mp4", step_ts, framerate=10, visible=true) do t
    run(sim, t)
    notify(obs)
    ax.title = "t=$(t)"
end

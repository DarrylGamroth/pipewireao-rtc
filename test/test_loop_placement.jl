using Test
using PipeWireAORTC
using PipeWireAO
import Clocks

const LoopPlacement = PipeWireAORTC.Placement

@testset "signed placement deadlines without affinity changes" begin
    clock = Clocks.CachedNanoClock(Int64(-100))
    previous, deadline = LoopPlacement.placement_deadline(clock, 3//1_000_000_000)
    @test (previous, deadline) === (Int64(-100), Int64(-97))
    Clocks.update!(clock, Int64(-98))
    @test LoopPlacement.placement_remaining(clock, previous, deadline) ===
        (Int64(-98), Int64(1))
    Clocks.update!(clock, deadline)
    @test LoopPlacement.placement_remaining(clock, -98, deadline) === (deadline, Int64(0))
    Clocks.update!(clock, Int64(-99))
    @test_throws LoopPlacement.PlacementError LoopPlacement.placement_remaining(
        clock, -98, deadline
    )

    # Adjacent ticks above Float64's exact-integer range stay distinct.
    origin = Int64(2)^53 + 1
    Clocks.update!(clock, origin)
    @test LoopPlacement.placement_deadline(clock, 1//1_000_000_000) === (origin, origin + 1)
    for timeout in (0, -1, Inf, NaN)
        @test_throws ArgumentError LoopPlacement.placement_deadline(clock, timeout)
    end
    @test_throws InexactError LoopPlacement.placement_deadline(clock, typemax(Int))
    @test_throws InexactError LoopPlacement.placement_deadline(clock, floatmax(Float64))
    Clocks.update!(clock, typemax(Int64))
    @test_throws OverflowError LoopPlacement.placement_deadline(clock, 1//1_000_000_000)
    @test LoopPlacement.placement_remaining(clock, Int64(-100), Int64(-97)) ===
        (typemax(Int64), Int64(0))
    Clocks.update!(clock, typemin(Int64))
    @test_throws OverflowError LoopPlacement.placement_remaining(
        clock, typemin(Int64), typemax(Int64)
    )

    # Block event dispatch, then advance the injected clock at the first poll.
    # Both paths must close the event without ever reaching taskset or /proc mutation.
    loop = ThreadLoop("RTC-placement-clock")
    try
        start!(loop)
        for next_tick in (Int64(-97), Int64(-101))
            Clocks.update!(clock, Int64(-100))
            checks = Ref(0)
            check = () -> begin
                checks[] += 1
                checks[] == 3 && Clocks.update!(clock, next_tick)
                nothing
            end
            with_thread_loop_lock(loop) do _
                @test_throws LoopPlacement.PlacementError LoopPlacement.pin_loop!(
                    loop, 2; timeout = 3//1_000_000_000, clock, check
                )
            end
            @test checks[] == 3
            @test isrunning(loop)
        end
    finally
        isrunning(loop) && stop!(loop)
        close(loop)
    end
    @test !isopen(loop)
end

function calling_thread_affinity()
    tid = Int(ccall(:gettid, Cint, ()))
    cpus = LoopPlacement.cpus_from_list(
        LoopPlacement.proc_field("/proc/self/task/$tid/status", "Cpus_allowed_list")
    )
    return tid, cpus
end

@testset "placement identifies the owned native loop by event" begin
    caller_tid, caller_cpus = calling_thread_affinity()
    cpu = first(filter(>=(2), caller_cpus))
    loop = ThreadLoop("RTC-placement")
    try
        @test_throws LoopPlacement.PlacementError LoopPlacement.pin_loop!(loop, cpu)
        start!(loop)
        report = LoopPlacement.pin_loop!(loop, cpu)
        @test report["pid"] == getpid()
        @test report["tid"] != caller_tid
        @test report["cpus"] == [cpu]
        observed = LoopPlacement.cpus_from_list(
            LoopPlacement.proc_field(
                "/proc/self/task/$(report["tid"])/status", "Cpus_allowed_list"
            ),
        )
        @test observed == [cpu]
        @test calling_thread_affinity() == (caller_tid, caller_cpus)
        @test isrunning(loop)

        rejected = Threads.Atomic{Bool}(false)
        completed = Threads.Atomic{Bool}(false)
        self_check = EventSource(
            loop,
            (_source, _count) -> begin
                try
                    LoopPlacement.pin_loop!(loop, cpu)
                catch error
                    rejected[] = error isa LoopPlacement.PlacementError
                finally
                    completed[] = true
                end
                nothing
            end,
        )
        try
            signal!(self_check)
            @test Base.timedwait(() -> completed[], 5; pollint = 0.001) === :ok
            @test rejected[]
        finally
            close(self_check)
        end

        @test_throws LoopPlacement.PlacementError LoopPlacement.pin_loop!(loop, -1)
        @test_throws LoopPlacement.PlacementError LoopPlacement.pin_loop!(loop, 0)
        @test_throws ArgumentError LoopPlacement.pin_loop!(loop, cpu; timeout = 0)
        @test_throws ArgumentError LoopPlacement.pin_loop!(loop, cpu; timeout = Inf)
        @test_throws LoopPlacement.PlacementError LoopPlacement.pin_loop!(
            loop, typemax(Int)
        )

        checks = Ref(0)
        cancel = () -> begin
            checks[] += 1
            checks[] == 2 && throw(InterruptException())
            nothing
        end
        @test_throws InterruptException LoopPlacement.pin_loop!(loop, cpu; check = cancel)
        @test checks[] == 2
        # Hold the native lock only to make this timeout test deterministic:
        # the event cannot dispatch before the bounded wait gives up.
        with_thread_loop_lock(loop) do _
            @test_throws LoopPlacement.PlacementError LoopPlacement.pin_loop!(
                loop, cpu; timeout = 0.005
            )
        end
        @test LoopPlacement.pin_loop!(loop, cpu)["tid"] == report["tid"]
        @test calling_thread_affinity() == (caller_tid, caller_cpus)
    finally
        isrunning(loop) && stop!(loop)
        # Public close rejects outstanding sources, so this also verifies
        # event cleanup after success, cancellation, timeout and taskset error.
        close(loop)
    end
    @test !isopen(loop)
end

@testset "Admission checks the live leader, thread count and locked memory" begin
    cpu = minimum(filter(>=(2), LoopPlacement.inherited_cpus()))
    required = Dict("cpus" => [cpu], "policy" => "other", "priority" => 0, "count" => 1)
    contract = Dict("cpus" => [cpu], "leader-cpu" => cpu, "rt-priority" => 0,
        "locked-bytes" => 0, "threads" => [required])
    # The shell publishes readiness after taskset has bound its single thread.
    open(`taskset --cpu-list $cpu sh -c 'echo ready; read release'`, "r+") do child
        try
            @test readline(child) == "ready"
            pid = getpid(child)
            snapshot = LoopPlacement.snapshot(pid, contract)
            @test snapshot["pid"] == pid
            @test !haskey(snapshot, "isolation")
            missing = merge(contract, Dict(
                "cpus" => [cpu, cpu + 1], "cuda-worker-cpu" => cpu + 1
            ))
            @test_throws "observed 0" LoopPlacement.snapshot(pid, missing)
            mask = "/sys/fs/cgroup/cpuset.cpus.isolated"
            if isfile(mask) && isempty(strip(read(mask, String)))
                isolated = merge(contract, Dict("isolated-cpus" => [cpu]))
                @test_throws LoopPlacement.PlacementError LoopPlacement.snapshot(
                    pid, isolated
                )
            end
            thread = only(snapshot["threads"])
            @test (thread["tid"], thread["cpus"], thread["policy"], thread["priority"]) ==
                (pid, [cpu], 0, 0)
            @test_throws "observed 1" LoopPlacement.snapshot(pid,
                merge(contract, Dict("threads" => [merge(required, Dict("count" => 2))])))
            @test_throws "below requested" LoopPlacement.snapshot(pid,
                merge(contract, Dict("locked-bytes" => snapshot["locked_bytes"] + 1)))
        finally
            println(child, "release")
            flush(child)
        end
    end
end

@testset "Supervisor placement binds every thread of the child process" begin
    _, allowed = calling_thread_affinity()
    cpu = first(filter(>=(2), allowed))
    entry = """
        using PipeWireAORTC
        P = PipeWireAORTC.Placement
        report = P.pin_supervisor(parse(Int, only(ARGS)))
        println(PipeWireAORTC.Common.metadata_json(report))
        """
    project = dirname(Base.active_project())
    child = open(`$(Base.julia_cmd()) --startup-file=no --threads=2,0 --project=$project -e $entry -- $cpu`, "r")
    pid = getpid(child)
    try
        receipt = PipeWireAORTC.Common.parse_json(read(child, String))
        wait(child)
        @test success(child)
        @test receipt["pid"] == pid
        @test pid in receipt["threads"] && length(unique(receipt["threads"])) >= 2
        @test receipt["cpus"] == [cpu]
        @test last(calling_thread_affinity()) == allowed
        @test_throws LoopPlacement.PlacementError LoopPlacement.pin_supervisor(1)
    finally
        close(child)
    end
end

@testset "Admission checks the owner's isolated partition and whole cores" begin
    mktempdir() do root
        group = "/realtime.slice/graph.service"
        slice = joinpath(root, "realtime.slice")
        service = joinpath(slice, "graph.service")
        mkpath(service)
        write(joinpath(root, "cpuset.cpus.isolated"), "2-5,8-9\n")
        write(joinpath(slice, "cpuset.cpus.effective"), "2-5\n")
        partition = joinpath(slice, "cpuset.cpus.partition")
        write(partition, "isolated\n")
        write(joinpath(service, "cpuset.cpus.partition"), "member\n")
        effective = joinpath(service, "cpuset.cpus.effective")
        write(effective, "2,4\n")
        for cpu in 2:5
            topology = joinpath(root, "cpu$cpu", "topology")
            mkpath(topology)
            siblings = cpu < 4 ? "2-3" : "4-5"
            write(joinpath(topology, "thread_siblings_list"), siblings)
        end
        check() = LoopPlacement.isolated_partition(
            group, Set([2, 4]), [2, 3, 4, 5]; cgroups = root, cpus = root
        )
        @test check() == "/realtime.slice"
        write(effective, "2")
        @test_throws "envelope" check()
        write(effective, "2,4")
        write(partition, "isolated invalid (no cpu)")
        @test_throws "invalid" check()
        write(partition, "member")
        @test_throws "no isolated partition" check()
        write(partition, "isolated")
        write(joinpath(slice, "cpuset.cpus.effective"), "2-4")
        @test_throws "partition CPUs" check()
        write(joinpath(slice, "cpuset.cpus.effective"), "2-5")
        # A user manager can inherit its reservation with no delegated controller.
        rm(effective)
        rm(joinpath(service, "cpuset.cpus.partition"))
        @test check() == "/realtime.slice"
        write(joinpath(root, "cpuset.cpus.isolated"), "8-9")
        @test_throws "kernel isolated CPU mask" check()
        write(joinpath(root, "cpuset.cpus.isolated"), "2-5")
        write(joinpath(root, "cpu5", "topology", "thread_siblings_list"), "5-6")
        @test_throws "SMT" check()
    end
end

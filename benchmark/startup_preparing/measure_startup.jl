# One process per measurement. Run with --compiled-modules=existing --pkgimages=existing.
load = @timed @eval import PipeWireAORTC
const RTC = PipeWireAORTC
const S = RTC.MediaSession
const EFFECTS = (
    S.CaptureOwners, S.ConnectOwners, S.CaptureParameters, S.CaptureSources,
    S.PrepareSources, S.DiscoverGraphs, S.HoldSources, S.ConnectLinks, S.HoldGraphs,
)

id = Base.PkgId(RTC)
ji = Base.pkgorigins[id].cachepath
@assert ji == only(Base.find_all_in_cache_path(id))
@assert startswith(ji, first(DEPOT_PATH) * "/")
@assert isfile(Base.ocachefile_from_cachefile(ji))

function boot()
    return S.Machine(
        Int64(101);
        clock = S.Clocks.CachedNanoClock(Int64(0)),
        source_end_supported = true,
        installed = true,
        startup_timeout_ns = S.DEFAULT_STARTUP_TIMEOUT_NS,
    )
end

# Earlier RTC versions exposed only the optional effect property. On versions
# with the owner accessor, measure the same ticket read as the production loop.
@static if isdefined(S, :current_effect)
    pending_ticket(machine) = S.current_effect(machine)
else
    pending_ticket(machine) = something(machine.effect)
end

function acknowledge!(machine, tickets)
    for i in eachindex(tickets)
        ticket = pending_ticket(machine)
        tickets[i] = ticket
        S.complete!(machine, S.EffectCompleted(ticket, nothing, Int64(0)))
    end
    return nothing
end

function check_preparation(machine, tickets)
    @assert length(tickets) == length(EFFECTS)
    for (index, ticket) in enumerate(tickets)
        @assert typeof(ticket.effect) === EFFECTS[index]
        @assert ticket.session == machine.session && ticket.epoch == machine.epoch
        @assert ticket.serial == index && ticket.operation == 0
        @assert ticket.deadline == machine.deadline && ticket.target === nothing
    end
    @assert machine.warmed && machine.lifecycle == RTC.RunnerCodec.Configuring
    @assert S.Hsm.current(machine) in (:VerifyingAdmission, :Configuring)
    @assert machine.effect.effect isa S.VerifyAdmission && machine.effect.serial == 10
    return nothing
end

const TICKETS = Vector{S.EffectTicket}(undef, length(EFFECTS))
constructor = @timed @eval boot()
const MACHINE = constructor.value
preparation = @timed @eval acknowledge!(MACHINE, TICKETS)
check_preparation(MACHINE, TICKETS)

function warm(samples)
    boot_times = Vector{UInt64}(undef, samples)
    ack_times = similar(boot_times)
    boot_bytes = Vector{Int}(undef, samples)
    ack_bytes = similar(boot_bytes)
    boot_allocations = similar(boot_bytes)
    ack_allocations = similar(boot_bytes)
    tickets = Vector{S.EffectTicket}(undef, length(EFFECTS))

    for i in 1:samples
        before = Base.gc_num()
        started = time_ns()
        machine = boot()
        boot_times[i] = time_ns() - started
        boot_gc = Base.GC_Diff(Base.gc_num(), before)
        boot_bytes[i] = boot_gc.allocd
        boot_allocations[i] = Base.gc_alloc_count(boot_gc)

        before = Base.gc_num()
        started = time_ns()
        acknowledge!(machine, tickets)
        ack_times[i] = time_ns() - started
        ack_gc = Base.GC_Diff(Base.gc_num(), before)
        ack_bytes[i] = ack_gc.allocd
        ack_allocations[i] = Base.gc_alloc_count(ack_gc)
        check_preparation(machine, tickets)
    end

    midpoint = cld(samples, 2)
    return (
        sort!(boot_times)[midpoint], sort!(ack_times)[midpoint],
        extrema(boot_bytes)..., extrema(ack_bytes)...,
        extrema(boot_allocations)..., extrema(ack_allocations)...,
    )
end

warm(100)
warmed = warm(10_000)

import Libdl
image = Base.ocachefile_from_cachefile(ji)
@assert image in Libdl.dllist()

println(join((
    "load_seconds", "load_jit_seconds", "load_rejit_seconds",
    "boot_seconds", "boot_jit_seconds", "boot_rejit_seconds",
    "ack9_seconds", "ack9_jit_seconds", "ack9_rejit_seconds",
    "warm_boot_ns", "warm_ack9_ns",
    "warm_boot_bytes_min", "warm_boot_bytes_max", "warm_ack9_bytes_min", "warm_ack9_bytes_max",
    "warm_boot_allocs_min", "warm_boot_allocs_max", "warm_ack9_allocs_min", "warm_ack9_allocs_max",
), '\t'))
println(join((
    load.time, load.compile_time, load.recompile_time,
    constructor.time, constructor.compile_time, constructor.recompile_time,
    preparation.time, preparation.compile_time, preparation.recompile_time,
    warmed...,
), '\t'))
println(stderr, "RTC cache ", ji)
println(stderr, "RTC native image ", image)
println(stderr, "Hsm ", pkgversion(S.Hsm), " ", pathof(S.Hsm))
println(stderr, "ValSplit ", pkgversion(S.Hsm.ValSplit), " ", pathof(S.Hsm.ValSplit))
jll = S.PipeWireAO.LibPipeWire.PipeWireAO_jll
println(stderr, "PipeWireAO_jll ", pkgversion(jll), " ", realpath(jll.artifact_dir))
println(stderr, "Julia ", VERSION, " ", Sys.KERNEL, "/", Sys.ARCH, " ", Sys.CPU_NAME)
println(stderr, "Threads default/interactive/GC ",
    Threads.nthreads(), "/", Threads.nthreads(:interactive), "/", Threads.ngcthreads())

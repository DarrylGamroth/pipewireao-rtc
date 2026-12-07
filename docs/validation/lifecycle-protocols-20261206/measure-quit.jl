# Run once per fresh process with the selected RTC image and standard system image.
using PipeWireAORTC
const S = PipeWireAORTC.MediaSession
const R = PipeWireAORTC.RunnerCodec
const controller = S.Identity(11, 12, 13, 14)
const quit = S.Request(S.Quit(); token = 27, controller)
const cleanup = (
    S.HoldSources, S.HoldGraphs, S.ShutdownGraphOwners, S.WithdrawLinks,
    S.ShutdownSources, S.ShutdownOwners, S.RemoveControls,
)

function ready()
    m = S.Machine(101; clock = S.Clocks.CachedNanoClock(Int64(0)))
    for _ in 1:9
        S.complete!(m, S.current_effect(m))
    end
    for command in (S.InspectWarmup(), S.Admit())
        S.submit!(m, S.Request(command; controller))
        S.foreach_reply!(identity, m)
    end
    @assert m.lifecycle === R.Ready && !S.effect_pending(m)
    return m
end

function retire!(m)
    S.submit!(m, quit)
    for effect in cleanup
        ticket = S.current_effect(m)
        @assert S._effect_type(ticket) === effect
        S.submitted!(m, ticket)
        S.complete!(m, ticket)
    end
    @assert m.lifecycle === R.Offline && length(m.replies) == 1
    S.foreach_reply!(m) do reply
        @assert reply.token == quit.token && reply.outcome === :Quit && reply.details === true
        @assert reply.lifecycle === R.Offline && !reply.unknown
    end
    fence = S.current_effect(m)
    @assert S._effect_type(fence) === S.PublishQuit
    S.submitted!(m, fence)
    S.complete!(m, fence)
    @assert !S.effect_pending(m) && length(m.replies) == 0
    return nothing
end

function warmed(samples)
    elapsed = Vector{UInt64}(undef, samples)
    max_bytes = max_count = 0
    for i in eachindex(elapsed)
        m = ready()
        before = Base.gc_num()
        start = time_ns()
        retire!(m)
        elapsed[i] = time_ns() - start
        diff = Base.GC_Diff(Base.gc_num(), before)
        max_bytes = max(max_bytes, diff.allocd)
        max_count = max(max_count, Base.gc_alloc_count(diff))
    end
    return sort!(elapsed)[cld(samples, 2)], max_bytes, max_count
end

const cache = Base.pkgorigins[Base.PkgId(PipeWireAORTC)].cachepath
@assert startswith(cache, first(DEPOT_PATH) * "/")
const machine = ready()
const first_quit = @timed @eval retire!(machine)
warmed(100)
println("first_seconds\tfirst_jit_seconds\twarm_ns\twarm_max_bytes\twarm_max_allocs")
println(join((first_quit.time, first_quit.compile_time, warmed(10_000)...), '\t'))

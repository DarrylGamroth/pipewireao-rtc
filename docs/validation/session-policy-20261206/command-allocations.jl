using PipeWireAORTC
const S = PipeWireAORTC.MediaSession
const H = S.Hsm
const R = PipeWireAORTC.RunnerCodec
const CONTROLLER = S.Identity(11, 12, 13, 14)
const STATUS = S.status_details((; links = (:primary,)), running = true)
const STOPPED = S.policy_struct(
    S.PolicyPod("science"),
    S.PolicyPod(S.PolicySPA.Id(UInt32(R.Stopped))),
    S.PolicyPod(S.PolicySPA.Id(UInt32(R.Stopped))),
)
const SOURCE_END = S.SourceEnd(true, false)
const PREPARATION = (
    S.CaptureOwners, S.ConnectOwners, S.CaptureParameters, S.CaptureSources,
    S.PrepareSources, S.DiscoverGraphs, S.HoldSources, S.ConnectLinks, S.HoldGraphs,
)
const DISCARD = reply -> nothing

function complete!(m, result::T) where {T}
    S.complete!(m, S.current_effect(m), result)
    return nothing
end

function measure!(m, result::T) where {T}
    before = Base.gc_num()
    bytes = @allocated complete!(m, result)
    count = Base.gc_alloc_count(Base.GC_Diff(Base.gc_num(), before))
    return bytes, count
end

function setup(running)
    m = S.Machine(101; clock = S.Clocks.CachedNanoClock(Int64(0)))
    for effect in PREPARATION
        @assert S.current_effect(m).effect isa effect
        complete!(m, nothing)
    end
    S.submit!(m, S.Request(S.InspectWarmup(); controller = CONTROLLER))
    S.foreach_reply!(DISCARD, m)
    S.submit!(m, S.Request(S.Admit(); controller = CONTROLLER))
    S.foreach_reply!(DISCARD, m)
    @assert H.current(m) === :Ready
    if running
        S.submit!(m, S.Request(S.Start()))
        for effect in (S.RunGraphs, S.RunSources)
            @assert S.current_effect(m).effect isa effect
            S.submitted!(m, S.current_effect(m))
            complete!(m, nothing)
        end
        S.foreach_reply!(DISCARD, m)
        @assert H.current(m) === :Running
    end
    return m
end

const CASES = (
    ("start", false, S.Start(), nothing, S.SESSION_START_OPERATION,
        ((S.RunGraphs, nothing, true), (S.RunSources, nothing, true)), :Running, :Lifecycle),
    ("stop", true, S.Stop(), nothing, S.SESSION_STOP_OPERATION,
        ((S.HoldSources, nothing, true), (S.HoldGraphs, nothing, true)), :Ready, :Lifecycle),
    ("reset", false, S.Reset(), nothing, S.RESET_OPERATION,
        ((S.HoldSources, nothing, true), (S.HoldGraphs, nothing, true),
         (S.ResetSources, nothing, true), (S.ResetGraphs, nothing, true)), :Ready, :Lifecycle),
    ("group", true, S.StopGroup(), "science", S.STOP_GROUP_OPERATION,
        ((S.RunGraphs, STOPPED, true),), :Running, :Group),
    ("query", true, S.Status(), (), S.STATUS_OPERATION,
        ((S.QueryStatus, STATUS, false),), :Running, :Observed),
    ("source_end", true, S.SourceEnded(), nothing, S.SOURCE_ENDED_OPERATION,
        ((S.QuerySourceEnd, SOURCE_END, false), (S.HoldSources, nothing, true),
         (S.HoldGraphs, nothing, true)), :Ready, :Lifecycle),
    ("quit", true, S.Quit(), nothing, S.QUIT_OPERATION,
        ((S.HoldSources, nothing, true), (S.HoldGraphs, nothing, true),
         (S.ShutdownGraphOwners, nothing, true), (S.WithdrawLinks, nothing, true),
         (S.ShutdownSources, nothing, true), (S.ShutdownOwners, nothing, true),
         (S.RemoveControls, nothing, true), (S.PublishQuit, nothing, true)), :Offline, :Quit),
)

function run_case(case, print_results)
    name, running, command, input, operation, stages, final, outcome = case
    m = setup(running)
    S.submit!(m, S.Request(command; token = UInt64(11), payload = input))
    for (effect, result, submitted) in stages
        ticket = S.current_effect(m)
        @assert ticket.effect isa effect && ticket.operation == operation
        submitted && S.submitted!(m, ticket)
        bytes, count = measure!(m, result)
        print_results && println(join((name, nameof(effect), bytes, count), '\t'))
    end
    @assert H.current(m) === final && !S.effect_pending(m)
    reply = only(S.take_replies!(m))
    @assert reply.token == 11 && reply.operation == operation && reply.outcome === outcome
    if name == "query" || name == "group"
        @assert reply.details === stages[1][2]
    end
    return nothing
end

println(stderr, VERSION, " ", pathof(PipeWireAORTC), " ", pathof(S.Hsm.ValSplit))
println("operation\teffect\tallocated_bytes\tallocations")
for rep in 1:5, case in CASES
    run_case(case, rep >= 4)
end

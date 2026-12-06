# Run in a fresh Julia process using the matched RTC project and dependency depot.
# Machine construction, request and proof construction, and inspection of the
# optional cancellation snapshot are outside each sample. Warmed completion
# samples include concrete ticket retrieval and receipt construction.
module StopAllocations

using PipeWireAORTC
const S = PipeWireAORTC.MediaSession
const R = PipeWireAORTC.RunnerCodec
const H = S.Hsm
const CONTROLLER = S.Identity(11, 12, 13, 14)
const PROOF = S.status_details((; links = (:primary,)), running = false)
const STOP = S.Request(S.Stop(); token = 20, payload = (), controller = CONTROLLER)
const QUIT = S.Request(S.Quit(); token = 21, payload = (), controller = CONTROLLER)
const REASON = "Hold refused"
const PREPARATION = (
    S.CaptureOwners, S.ConnectOwners, S.CaptureParameters, S.CaptureSources,
    S.PrepareSources, S.DiscoverGraphs, S.HoldSources, S.ConnectLinks, S.HoldGraphs,
)

function sample(f::F, args...) where {F}
    before = Base.gc_num()
    bytes = @allocated f(args...)
    count = Base.gc_alloc_count(Base.GC_Diff(Base.gc_num(), before))
    return bytes, count
end

function emit(log, case, phase, state, measured)
    log || return nothing
    println(join((case, phase, state, measured...), '\t'))
    return nothing
end

function finish!(m)
    S.complete!(m, S.current_effect(m))
    return nothing
end

function submitted!(m)
    S.submitted!(m, S.current_effect(m))
    return nothing
end

function setup(running)
    m = S.Machine(101; clock = S.Clocks.CachedNanoClock(Int64(0)))
    for effect in PREPARATION
        @assert S.current_effect(m).effect isa effect
        finish!(m)
    end
    S.submit!(m, S.Request(S.InspectWarmup(); controller = CONTROLLER))
    S.foreach_reply!(identity, m)
    S.submit!(m, S.Request(S.Admit(); controller = CONTROLLER))
    S.foreach_reply!(identity, m)
    @assert H.current(m) === :Ready
    if running
        S.submit!(m, S.Request(S.Start()))
        submitted!(m)
        finish!(m)
        submitted!(m)
        finish!(m)
        S.foreach_reply!(identity, m)
        @assert H.current(m) === :Running
    end
    return m
end

function check_reply!(m, outcome, lifecycle, unknown)
    @assert length(m.replies) == 1
    S.foreach_reply!(m) do reply
        @assert reply.token == STOP.token && reply.operation == S.SESSION_STOP_OPERATION
        @assert reply.outcome === outcome && reply.lifecycle === lifecycle
        @assert reply.unknown === unknown
    end
    return nothing
end

function success(running, log)
    m = setup(running)
    case = running ? "running_success" : "ready_success"
    emit(log, case, :start, m.lifecycle, sample(S.submit!, m, STOP))
    old = S.current_effect(m)
    @assert old.effect isa S.HoldSources && old.operation == S.SESSION_STOP_OPERATION
    emit(log, case, :submit_sources, m.lifecycle, sample(submitted!, m))
    allocated = sample(finish!, m)
    emit(log, case, :hold_sources, m.lifecycle, allocated)
    next = S.current_effect(m)
    @assert next.effect isa S.HoldGraphs && next.operation == old.operation
    @assert next.deadline == old.deadline && next.epoch == old.epoch
    @assert length(m.replies) == 0
    emit(log, case, :stale_completion, m.lifecycle, sample(S.complete!, m, old))
    emit(log, case, :stale_failure, m.lifecycle, sample(S.fail!, m, old, REASON))
    @assert S.current_effect(m) === next && length(m.replies) == 0
    emit(log, case, :submit_graphs, m.lifecycle, sample(submitted!, m))
    allocated = sample(finish!, m)
    emit(log, case, :hold_graphs, m.lifecycle, allocated)
    @assert H.current(m) === :Ready && !S.effect_pending(m)
    emit(log, case, :reply, m.lifecycle, sample(check_reply!, m, :Lifecycle, R.Ready, false))
    return nothing
end

refuse!(m) = S.fail!(m, S.current_effect(m), REASON; submitted = false)

function interrupt(kind, graphs, log)
    m = setup(true)
    S.submit!(m, STOP)
    if graphs
        kind === :previous_mutation && submitted!(m)
        finish!(m)
    end
    ticket = S.current_effect(m)
    @assert ticket.effect isa (graphs ? S.HoldGraphs : S.HoldSources)
    case = string(kind, graphs ? "_graphs" : "_sources")
    bytes = if kind === :submitted_failure
        sample(S.fail!, m, ticket, REASON)
    elseif kind === :quit
        sample(S.submit!, m, QUIT)
    elseif kind === :timeout
        S.Clocks.update!(m.clock, ticket.deadline)
        sample(S.tick!, m)
    elseif kind === :required_loss
        sample(S.required_lost!, m, REASON)
    else
        sample(refuse!, m)
    end
    emit(log, case, :interrupt, m.lifecycle, bytes)
    if kind === :quit
        @assert S.take_cancelled!(m) === ticket
        @assert S.current_effect(m).effect isa S.HoldSources
        @assert S.current_effect(m).operation == S.QUIT_OPERATION
        emit(log, case, :reply, m.lifecycle, sample(check_reply!, m, :Failed, m.lifecycle, false))
    elseif kind === :submitted_failure || kind === :previous_mutation || kind === :required_loss
        @assert m.lifecycle === R.Fault && length(m.replies) == 0
        kind === :required_loss && @assert S.take_cancelled!(m) === ticket
        for effect in (S.HoldSources, S.HoldGraphs, S.WithdrawLinks)
            @assert S.current_effect(m).effect isa effect
            finish!(m)
        end
        @assert !S.effect_pending(m)
        unknown = kind !== :required_loss
        emit(log, case, :reply, m.lifecycle, sample(check_reply!, m, :Failed, R.Fault, unknown))
    else
        @assert H.current(m) === :Running && !S.effect_pending(m)
        kind === :timeout && @assert S.take_cancelled!(m) === ticket
        emit(log, case, :reply, m.lifecycle, sample(check_reply!, m, :Failed, m.lifecycle, false))
    end
    @assert length(m.replies) == 0
    return nothing
end

println("case\tphase\tlifecycle\tallocated_bytes\tallocations")
for rep in 1:5
    log = rep >= 4
    success(false, log)
    success(true, log)
    for graphs in (false, true)
        for kind in (:refusal, :submitted_failure, :required_loss, :timeout, :quit)
            interrupt(kind, graphs, log)
        end
    end
    interrupt(:previous_mutation, true, log)
end
println(stderr, VERSION, " ", pathof(PipeWireAORTC), " ", pathof(S.Hsm.ValSplit))

end

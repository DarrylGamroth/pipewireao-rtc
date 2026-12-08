# Run the same file in each RTC environment and compare stdout.
using PipeWireAORTC
const S = PipeWireAORTC.MediaSession
const C = S.Clocks
Base.include(@__MODULE__, joinpath(@__DIR__, "../lifecycle-protocols-20261206/installed-probe.jl"))
const CONTROLLER = S.Identity(11, 12, 13, 14)

ticket(t) = (t.session, t.epoch, t.serial, t.operation, t.origin, t.deadline, t.effect, t.target)
ticket(::Nothing) = nothing
function record(m, step)
    replies = [(r.token, r.operation, r.lifecycle, r.outcome, r.details, r.error, r.unknown)
               for r in S.take_replies!(m)]
    # Preserve the original trace format when replaying the historical machines.
    warmup = hasfield(typeof(m), :warmed) && !("--omit-warmed" in ARGS) ? (m.warmed,) : ()
    println(repr((step, m.lifecycle, warmup..., m.epoch, m.serial, m.deadline,
                  m.mutated, m.failure, m.cleanup_failure, m.fault_unknown,
                  ticket(m.effect), ticket(S.take_cancelled!(m)), replies)))
end

function complete(m, result = nothing; submitted = true, proof = nothing)
    pending = something(m.effect)
    submitted && S.submitted!(m, pending)
    proof_receipt!(m, proof, pending, result)
    record(m, ("completed", typeof(pending.effect)))
    return pending
end

function start_session(installed)
    m = S.Machine(101; installed, clock = C.CachedNanoClock(Int64(-1_000_000)))
    record(m, ("boot", installed))
    for _ in 1:9
        complete(m)
    end
    if installed && !isdefined(S, :CheckHeldStatus)
        complete(m; submitted = false)
    elseif installed
        proof = new_proof()
        complete(m, CONTROLLER; submitted = false, proof)
        proof_status!(m, proof, S.Request(S.Status(); controller = CONTROLLER, token = 20))
        record(m, "held status")
        complete(m, :held; submitted = false, proof)
        proof_publication!(m, proof)
        record(m, "published")
        complete(m; proof)
    else
        for cmd in (S.InspectWarmup(), S.Admit())
            S.submit!(m, S.Request(cmd; controller = CONTROLLER))
            record(m, typeof(cmd))
        end
    end
    @assert m.lifecycle == PipeWireAORTC.RunnerCodec.Ready
    return m
end

function request(m, command; payload = nothing)
    S.submit!(m, S.Request(command; token = 40 + Int(m.serial), payload))
    record(m, ("request", typeof(command)))
end

for installed in (false, true)
    m = start_session(installed)
    request(m, S.Start())
    prior = complete(m)
    S.complete!(m, prior)
    record(m, "duplicate graph acknowledgement")
    complete(m)
    request(m, S.StopGroup(); payload = "science")
    complete(m, :group)
    request(m, S.StartGroup(); payload = "science")
    complete(m, :group)
    request(m, S.Status())
    complete(m, :running; submitted = false)
    request(m, S.SourceEnded())
    complete(m, S.SourceEnd(true, false); submitted = false)
    complete(m)
    complete(m)
    request(m, S.Reset())
    for _ in 1:4
        complete(m)
    end
    request(m, S.Quit())
    for _ in 1:8
        complete(m)
    end
    @assert m.lifecycle == PipeWireAORTC.RunnerCodec.Offline
end

# Failure of each shutdown effect, both before and after native submission.
for index in 1:8, submitted in (false, true)
    m = start_session(false)
    request(m, S.Quit())
    for _ in 1:(index - 1)
        complete(m)
    end
    old = something(m.effect)
    submitted && S.submitted!(m, old)
    S.fail!(m, old, "worker failed"; submitted)
    record(m, ("quit failed", index, submitted))
    S.complete!(m, old)
    record(m, "stale quit completion")
    for _ in 1:4
        m.effect === nothing && break
        complete(m)
    end
    @assert m.effect === nothing
end

# A deadline has different consequences during each stage of fault recovery.
for index in 1:3
    m = start_session(false)
    S.required_lost!(m, "link lost")
    record(m, "required loss")
    for _ in 1:(index - 1)
        complete(m)
    end
    C.update!(m.clock, m.deadline)
    S.tick!(m)
    record(m, ("recovery deadline", index))
    for _ in 1:3
        m.effect === nothing && break
        complete(m)
    end
    @assert m.effect === nothing
end

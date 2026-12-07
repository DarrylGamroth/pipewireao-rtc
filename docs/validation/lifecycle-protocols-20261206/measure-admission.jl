# Pass the lifecycle expected on the proof controller's first fresh Status.
module AdmissionProbe

using PipeWireAORTC, PipeWireAO
const S = PipeWireAORTC.MediaSession
const R = PipeWireAORTC.RunnerCodec
const H = S.Hsm
const C = S.Clocks
include("installed-probe.jl")
const CONTROLLER = S.Identity(11, 12, 13, 14)
const FOREIGN = S.Identity(21, 22, 23, 24)
const SOURCE_END = S.SourceEnd(true, false)
const HELD = S.status_details((; links = (:primary,)), running = false)
const CACHED = S.status_details((; links = (:primary, :secondary)), running = false)
length(ARGS) == 1 && only(ARGS) in ("Ready", "Configuring") ||
    error("usage: measure-admission.jl Ready|Configuring")
const SIMPLIFIED = only(ARGS) == "Configuring"
const PREPARATION = (
    S.CaptureOwners, S.ConnectOwners, S.CaptureParameters, S.CaptureSources,
    S.PrepareSources, S.DiscoverGraphs, S.HoldSources, S.ConnectLinks, S.HoldGraphs,
)
const PROPERTIES = Dict{String,R.RunnerScalar}("gain" => R.RunnerScalar(:int, Int32(1)))
const NDARRAY = R.ParameterNdArray(
    NdArrayFormat(NdArray.F32_LE, (2,); layout = NdArray.ROW_MAJOR), nothing, Float32[1, 2],
)
request(command, token, payload = (); controller = CONTROLLER) =
    S.Request(command; token, payload, controller)
const PROOF = request(S.Status(), 1)
const PROOF_RETRY = request(S.Status(), 2)
const FOREIGN_QUERY = request(S.Status(), 3; controller = FOREIGN)
const STOP = request(S.Stop(), 4)
const SOURCE_ENDED = request(S.SourceEnded(), 5)
const COMPETING_GROUP = request(S.StopGroup(), 6, "science")
const BUSY_REQUESTS = (
    request(S.Start(), 11),
    request(S.Stop(), 12),
    request(S.Reset(), 13),
    request(S.SourceEnded(), 14),
    request(S.StartGroup(), 15, "science"),
    request(S.StopGroup(), 16, "science"),
    request(S.Properties(), 17, ("science",)),
    request(S.PropertyGeneration(), 18, ("science", "gain")),
    request(S.ParameterGeneration(), 19, ("science", "reference")),
    request(S.SetProperties(), 20, ("science", PROPERTIES)),
    request(S.SetParameter(), 21,
        ("science", "reference", "F32_LE", UInt32[2], "example-schema", "/tmp/ref.f32")),
    request(S.SetParameterNdArray(), 22, ("science", "reference", NDARRAY)),
)

function sample(f::F, args::Vararg{Any,N}) where {F,N}
    stats = @timed f(args...)
    return stats.bytes, Base.gc_alloc_count(stats.gcstats)
end

function emit(log, case, action, wire_lifecycle, outcome, sample)
    log && println(join((case, action, wire_lifecycle, outcome, sample...), '\t'))
    return nothing
end

function finish!(m, result = nothing)
    S.complete!(m, S.current_effect(m), result)
    return nothing
end

function verify_reply!(m, req, lifecycle, outcome, details, error_msg)
    @assert length(m.replies) == 1
    S.foreach_reply!(m) do reply
        @assert reply.token == req.token && reply.operation == S.operation(req)
        @assert reply.lifecycle === lifecycle && reply.outcome === outcome
        @assert reply.details === details && reply.error == error_msg && !reply.unknown
    end
    return nothing
end

function prepare(installed::Bool)
    m = S.Machine(101; installed, clock = C.CachedNanoClock(Int64(0)))
    for effect in PREPARATION
        @assert S.current_effect(m).effect isa effect
        finish!(m)
    end
    return m
end

function start_running()
    m = prepare(false)
    for command in (S.InspectWarmup(), S.Admit())
        S.submit!(m, request(command, 30))
        S.foreach_reply!(identity, m)
    end
    @assert H.current(m) === :Ready
    S.submit!(m, request(S.Start(), 31))
    finish!(m)
    finish!(m)
    S.foreach_reply!(identity, m)
    @assert H.current(m) === :Running
    return m
end

snapshot(m) = (m.epoch, m.serial, m.deadline, m.request, m.mutated)

function proof_status(phase, requested, log)
    m = prepare(true)
    proof = new_proof()
    S.observe!(m, S.Observation(nothing, CACHED))
    verify = S.current_effect(m)
    @assert verify.effect isa S.VerifyAdmission
    if phase !== :verify
        proof_receipt!(m, proof, verify, CONTROLLER)
        proof_status!(m, proof, PROOF)
        @assert S.current_effect(m).effect isa S.CheckHeldStatus
        if phase !== :checking
            proof_receipt!(m, proof, S.current_effect(m), HELD)
            verify_reply!(m, PROOF, SIMPLIFIED ? R.Configuring : R.Ready, :Observed, HELD, nothing)
            if phase === :announcement
                proof_publication!(m, proof)
                @assert S.current_effect(m).effect isa S.ConfirmReady
            end
        end
    end

    phase === :verify && @assert S.current_effect(m) === verify
    before = snapshot(m)
    pending = m.effect
    outcome = SIMPLIFIED && phase !== :verify && requested.controller == CONTROLLER ? :Failed : :Observed
    case = string(phase, requested.controller == CONTROLLER ? "_proof" : "_foreign")
    emit(log, case, :status, m.lifecycle, outcome, sample(proof_status!, m, proof, requested))
    @assert m.lifecycle === R.Configuring && snapshot(m) === before && m.effect === pending
    details, error_msg = outcome === :Failed ?
        (nothing, "Installed RTC admission is in progress") : (CACHED, nothing)
    emit(log, case, :reply, m.lifecycle, outcome,
         sample(verify_reply!, m, requested, R.Configuring, outcome, details, error_msg))
    @assert snapshot(m) === before && m.effect === pending && length(m.replies) == 0
    return nothing
end

function busy(log)
    m = start_running()
    S.submit!(m, STOP)
    hold = S.current_effect(m)
    before = snapshot(m)
    for req in BUSY_REQUESTS
        command = nameof(typeof(req.command))
        emit(log, command, :busy, m.lifecycle, :Failed, sample(S.submit!, m, req))
        emit(log, command, :busy_reply, m.lifecycle, :Failed, sample(verify_reply!, m, req,
            R.Running, :Failed, nothing, "Operation is not admitted in this state"))
        @assert S.current_effect(m) === hold && snapshot(m) === before
    end
    return nothing
end

function source_ended(log)
    m = start_running()
    S.observe!(m, S.Observation(nothing, CACHED))
    emit(log, :source_end, :begin, m.lifecycle, :pending, sample(S.submit!, m, SOURCE_ENDED))
    query = S.current_effect(m)
    @assert query.effect isa S.QuerySourceEnd
    result = sample(finish!, m, SOURCE_END)
    emit(log, :source_end, :proof, m.lifecycle, :pending, result)
    hold = S.current_effect(m)
    @assert hold.effect isa S.HoldSources
    emit(log, :source_end, :stale_query_completion, m.lifecycle, :ignored,
        sample(S.complete!, m, query, SOURCE_END))
    emit(log, :source_end, :stale_query_failure, m.lifecycle, :ignored,
        sample(S.fail!, m, query, "late query failure"))
    @assert S.current_effect(m) === hold && !m.mutated && length(m.replies) == 0
    S.submitted!(m, hold)
    result = sample(finish!, m)
    emit(log, :source_end, :sources_held, m.lifecycle, :pending, result)
    graph = S.current_effect(m)
    @assert graph.effect isa S.HoldGraphs
    expected = SIMPLIFIED ? R.Running : R.Ready
    @assert m.lifecycle === expected
    emit(log, :source_end, :busy_group, m.lifecycle, :Failed, sample(S.submit!, m, COMPETING_GROUP))
    emit(log, :source_end, :busy_reply, m.lifecycle, :Failed, sample(verify_reply!, m,
        COMPETING_GROUP, expected, :Failed, nothing, "Operation is not admitted in this state"))
    emit(log, :source_end, :cached_status, m.lifecycle, :Observed, sample(S.submit!, m, FOREIGN_QUERY))
    emit(log, :source_end, :cached_reply, m.lifecycle, :Observed, sample(verify_reply!, m,
        FOREIGN_QUERY, expected, :Observed, CACHED, nothing))
    @assert S.current_effect(m) === graph
    S.submitted!(m, graph)
    result = sample(finish!, m)
    emit(log, :source_end, :graphs_held, m.lifecycle, :Lifecycle, result)
    @assert H.current(m) === :Ready && !S.effect_pending(m)
    emit(log, :source_end, :final_reply, m.lifecycle, :Lifecycle, sample(verify_reply!, m,
        SOURCE_ENDED, R.Ready, :Lifecycle, nothing, nothing))
    emit(log, :source_end, :duplicate_terminal_completion, m.lifecycle, :ignored,
        sample(S.complete!, m, graph))
    emit(log, :source_end, :stale_terminal_failure, m.lifecycle, :ignored,
        sample(S.fail!, m, graph, "late graph failure"))
    @assert length(m.replies) == 0 && !S.effect_pending(m) && H.current(m) === :Ready
    return nothing
end

println("case\taction\twire_lifecycle\toutcome\tallocated_bytes\tallocations")
for rep in 1:5
    log = rep >= 4
    for phase in (:verify, :checking, :publication, :announcement), controller in (PROOF_RETRY, FOREIGN_QUERY)
        proof_status(phase, controller, log)
    end
    busy(log)
    source_ended(log)
end

end

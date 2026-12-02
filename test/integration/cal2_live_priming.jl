# Run against one fresh standalone CAL2 session on a test-owned private core.
using PipeWireAORTC
import PipeWireAORTC.SessionRuntime: Clocks

const RTC = PipeWireAORTC
const Runtime = RTC.SessionRuntime
const Command = RTC.SessionCodec.RunnerCommand
const CLOSE = "correction:closed"
const SCC = "cal2-scc-controller"
const LLOWFS = "cal2-llowfs-controller"

function request(session, operation, args...)
    deadline = Clocks.time_nanos(Clocks.SystemNanoClock()) + 20_000_000_000
    return Runtime.control!(session, Command(operation, args...); deadline)
end

function correction(session, graph; closed, primed = nothing)
    reply = request(session, :properties, graph)
    @assert reply["ok"] reply
    properties = reply["result"]["properties"]
    @assert properties[CLOSE]["value"] === closed properties[CLOSE]
    if primed !== nothing
        evidence = properties[CLOSE * ".primed"]
        @assert evidence["value"] === primed evidence
    end
    generation = request(session, :property_generation, graph, "correction")
    @assert generation["ok"] generation
    value = generation["result"]
    @assert value["requested"] == value["active"] generation
    return (; properties = reply, generation)
end

active(snapshot) = snapshot.generation["result"]["active"]

close_correction(session) = request(
    session, :properties_set, SCC, Dict(CLOSE => RTC.RunnerCodec.RunnerScalar(:bool, true)),
)

function reject_unprimed_scc(session, ready)
    rejection = close_correction(session)
    @assert !rejection["ok"] && rejection["state"] == "Running" rejection
    message = rejection["error"]["message"]
    @assert occursin("valid live open-loop measurement", message) rejection
    scc = correction(session, SCC; closed = false, primed = false)
    @assert active(scc) == active(ready) scc
    return (; rejection, scc)
end

function checkpoint(directory, phase)
    path = joinpath(directory, phase * ".input.json")
    timedwait(() -> isfile(path), 600; pollint = 0.1) == :ok ||
        error("Timed out waiting for the independent CAL2 publisher at $phase")
    return RTC.Common.read_json(path)
end

function exercise(unit, directory)
    # The independent source driver creates each input receipt after observing
    # its camera/output traces, then holds the next exposure until our reply.
    mkdir(directory)
    report(phase, value) = RTC.Common.write_json(
        joinpath(directory, phase * ".json"), value; atomic = true,
    )
    session = Runtime.attach(unit)

    ready = request(session, :status)
    @assert ready["ok"] && ready["state"] == "Ready" && !ready["result"]["running"] ready
    scc = correction(session, SCC; closed = false, primed = false)
    llowfs = correction(session, LLOWFS; closed = false, primed = false)
    report("ready", (; ready, scc, llowfs))

    start = request(session, :session_start)
    @assert start["ok"] && start["state"] == "Running" start
    report("running", start)

    for phase in ("llowfs-only", "incomplete-scc")
        input = checkpoint(directory, phase)
        llowfs_live = correction(session, LLOWFS; closed = false, primed = true)
        @assert active(llowfs_live) == active(llowfs) llowfs_live
        report(phase, (; input, llowfs = llowfs_live, reject_unprimed_scc(session, scc)...))
    end

    input = checkpoint(directory, "paired-scc")
    primed = correction(session, SCC; closed = false, primed = true)
    @assert active(primed) == active(scc) primed
    accepted = close_correction(session)
    @assert accepted["ok"] && accepted["state"] == "Running" accepted
    result = accepted["result"]
    @assert result["active_adoption_observed"] accepted
    generation = only(result["property_generations"])
    @assert generation["node"] == "correction" &&
        generation["requested"] == generation["active"] > active(scc) accepted
    closed = correction(session, SCC; closed = true)
    @assert active(closed) == generation["active"] closed
    llowfs_live = correction(session, LLOWFS; closed = false, primed = true)
    @assert active(llowfs_live) == active(llowfs) llowfs_live
    report("paired-scc", (; input, primed, accepted, closed, llowfs = llowfs_live))

    stopped = request(session, :session_stop)
    @assert stopped["ok"] && stopped["state"] == "Ready" stopped
    quit = request(session, :quit)
    @assert quit["ok"] && quit["state"] == "Offline" quit
    report("complete", (; stopped, quit))
end

if abspath(PROGRAM_FILE) == @__FILE__
    length(ARGS) == 2 ||
        error("usage: cal2_live_priming.jl SESSION_UNIT FRESH_RECEIPT_DIRECTORY")
    exercise(ARGS...)
end

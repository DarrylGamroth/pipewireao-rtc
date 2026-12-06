module MediaSessionAllocationTests

using Test, PipeWireAORTC
import Clocks, Hsm

const S = PipeWireAORTC.MediaSession
const R = PipeWireAORTC.RunnerCodec
const CONTROLLER = S.Identity(11, 12, 13, 14)
const STOP_REQUEST = S.Request(S.Stop(); token = 20, payload = (), controller = CONTROLLER)

installed_machine() = S.Machine(101; clock = Clocks.CachedNanoClock(Int64(0)), installed = true)

function prepare!(machine)
    for _ in 1:9
        ticket = S.current_effect(machine)
        S.submitted!(machine, ticket)
        S.complete!(machine, ticket)
    end
    @assert S.current_effect(machine).effect isa S.VerifyAdmission
    return nothing
end

function confirm_ready!(machine, proof)
    S.complete!(machine, S.current_effect(machine), CONTROLLER)
    S.submit!(machine, S.Request(S.Status(); token = 1, payload = (), controller = CONTROLLER))
    ticket = S.current_effect(machine)
    @assert ticket.effect isa S.CheckHeldStatus
    S.submitted!(machine, ticket)
    S.complete!(machine, ticket, proof)
    @assert machine.lifecycle === R.Configuring && length(machine.replies) == 1
    S.foreach_reply!(machine) do reply
        @assert reply.token == 1 && reply.operation == S.STATUS_OPERATION
        @assert reply.outcome === :Observed && reply.lifecycle === R.Configuring
        @assert reply.details === proof
    end
    Hsm.dispatch!(machine, :ReadyPublished)
    ticket = S.current_effect(machine)
    @assert ticket.effect isa S.ConfirmReady
    S.submitted!(machine, ticket)
    S.complete!(machine, ticket)
    @assert machine.lifecycle === R.Ready && !S.effect_pending(machine)
    return nothing
end

function warmed_bytes(machine, proof)
    preparation = @allocated prepare!(machine)
    readiness = @allocated confirm_ready!(machine, proof)
    return preparation, readiness
end

@testset "Installed startup controller allocates zero bytes after warmup" begin
    # The native effect already owns this payload when handing it to the Hsm.
    proof = S.status_details((; links = ()), running = false)
    warmed_bytes(installed_machine(), proof)
    @test warmed_bytes(installed_machine(), proof) == (0, 0)
end

function check_cached!(machine, request, expected)
    S.submit!(machine, request)
    @assert length(machine.replies) == 1
    S.foreach_reply!(machine) do reply
        @assert reply.token == request.token && reply.operation == S.operation(request)
        @assert reply.lifecycle === R.Configuring && reply.outcome === :Observed
        @assert reply.details === expected
    end
    return nothing
end

function cached_observation_bytes(groups, status)
    machine = installed_machine()
    pending = S.current_effect(machine)
    group_request = S.Request(S.Groups(); token = 11)
    status_request = S.Request(S.Status(); token = 12)
    update = @allocated S.observe!(machine, S.Observation(groups, status))
    group_reply = @allocated check_cached!(machine, group_request, groups)
    status_reply = @allocated check_cached!(machine, status_request, status)
    @assert S.current_effect(machine) === pending
    return update, group_reply, status_reply
end

@testset "Cached native Status and Groups while an operation is outstanding" begin
    groups = S.policy_struct(S.PolicyPod(S.PolicySPA.Struct(S.PolicyPod[])))
    status = S.status_details((; links = ()), running = false)
    for facts in ((groups, status), (nothing, status), (groups, nothing), (nothing, nothing))
        cached_observation_bytes(facts...)
        @test cached_observation_bytes(facts...) == (0, 0, 0)
    end
end

function complete_effect!(machine, result = nothing)
    S.complete!(machine, S.current_effect(machine), result)
    return nothing
end

function ready_machine(proof)
    machine = installed_machine()
    prepare!(machine)
    confirm_ready!(machine, proof)
    return machine
end

function running_machine(proof)
    machine = ready_machine(proof)
    S.submit!(machine, S.Request(S.Start()))
    complete_effect!(machine)
    complete_effect!(machine)
    @assert Hsm.current(machine) === :Running
    S.foreach_reply!(identity, machine)
    return machine
end

function check_stop_reply!(machine, outcome, lifecycle, unknown)
    @assert length(machine.replies) == 1
    S.foreach_reply!(machine) do reply
        @assert reply.token == STOP_REQUEST.token && reply.operation == S.SESSION_STOP_OPERATION
        @assert reply.outcome === outcome && reply.lifecycle === lifecycle
        @assert reply.unknown === unknown
        @assert reply.error == (outcome === :Failed ? "Hold rejected" : nothing)
    end
    return nothing
end

function stop_success(make_machine, proof)
    machine = make_machine(proof)
    origin = machine.lifecycle
    submission = @allocated S.submit!(machine, STOP_REQUEST)
    source = S.current_effect(machine)
    @assert source.effect isa S.HoldSources
    S.submitted!(machine, source)
    sources = @allocated complete_effect!(machine)
    graph = S.current_effect(machine)
    @assert graph.effect isa S.HoldGraphs && graph.deadline == source.deadline
    @assert machine.lifecycle === origin && length(machine.replies) == 0

    stale_completion = @allocated S.complete!(machine, source)
    stale_failure = @allocated S.fail!(machine, source, "Late source Hold failure")
    @assert S.current_effect(machine) === graph && length(machine.replies) == 0

    competing = S.Request(S.StartGroup(); token = 21, payload = "science")
    refusal = @allocated S.submit!(machine, competing)
    @assert length(machine.replies) == 1
    S.foreach_reply!(machine) do reply
        @assert reply.token == competing.token && reply.outcome === :Failed
    end
    @assert S.current_effect(machine) === graph

    S.submitted!(machine, graph)
    graphs = @allocated complete_effect!(machine)
    @assert Hsm.current(machine) === :Ready && !S.effect_pending(machine)
    delivery = @allocated check_stop_reply!(machine, :Lifecycle, R.Ready, false)
    return submission, sources, stale_completion, stale_failure, refusal, graphs, delivery
end

function finish_stop_fault!(machine)
    @assert machine.lifecycle === R.Fault && length(machine.replies) == 0
    for effect in (S.HoldSources, S.HoldGraphs, S.WithdrawLinks)
        @assert S.current_effect(machine).effect isa effect
        complete_effect!(machine)
    end
    return nothing
end

function stop_failure(make_machine, proof, graphs; submitted, source_submitted = false)
    machine = make_machine(proof)
    origin = machine.lifecycle
    origin_state = Hsm.current(machine)
    S.submit!(machine, STOP_REQUEST)
    if graphs
        @assert S.current_effect(machine).effect isa S.HoldSources
        source_submitted && S.submitted!(machine, S.current_effect(machine))
        complete_effect!(machine)
    end
    ticket = S.current_effect(machine)
    @assert ticket.effect isa (graphs ? S.HoldGraphs : S.HoldSources)
    failure = @allocated S.fail!(machine, ticket, "Hold rejected"; submitted)
    unknown = submitted || source_submitted
    lifecycle = if unknown
        finish_stop_fault!(machine)
        R.Fault
    else
        @assert Hsm.current(machine) === origin_state && machine.lifecycle === origin
        origin
    end
    @assert !S.effect_pending(machine)
    delivery = @allocated check_stop_reply!(machine, :Failed, lifecycle, unknown)
    return failure, delivery
end

function stop_required_loss(proof, graphs)
    machine = running_machine(proof)
    S.submit!(machine, STOP_REQUEST)
    graphs && complete_effect!(machine)
    ticket = S.current_effect(machine)
    @assert ticket.effect isa (graphs ? S.HoldGraphs : S.HoldSources)
    loss = @allocated S.required_lost!(machine, "Hold rejected")
    @assert S.take_cancelled!(machine) === ticket
    @assert S.current_effect(machine).effect === S.HoldSources(true)
    finish_stop_fault!(machine)
    delivery = @allocated check_stop_reply!(machine, :Failed, R.Fault, false)
    return loss, delivery
end

@testset "Warmed Stop protocol dispatch and replies allocate zero bytes" begin
    proof = S.status_details((; links = ()), running = false)
    for make_machine in (ready_machine, running_machine)
        stop_success(make_machine, proof)
        @test stop_success(make_machine, proof) == (0, 0, 0, 0, 0, 0, 0)
    end
    for make_machine in (ready_machine, running_machine), graphs in (false, true),
            submitted in (false, true)
        stop_failure(make_machine, proof, graphs; submitted)
        @test stop_failure(make_machine, proof, graphs; submitted) == (0, 0)
    end
    stop_failure(running_machine, proof, true; submitted = false, source_submitted = true)
    @test stop_failure(running_machine, proof, true; submitted = false, source_submitted = true) == (0, 0)
    for graphs in (false, true)
        stop_required_loss(proof, graphs)
        @test stop_required_loss(proof, graphs) == (0, 0)
    end
end

function check_completion(proof, request, result)
    machine = running_machine(proof)
    S.submit!(machine, request)
    bytes = @allocated complete_effect!(machine, result)
    if request.command isa S.SourceEnded
        @assert S.current_effect(machine).effect isa S.HoldSources
    else
        @assert Hsm.current(machine) === :Running && !S.effect_pending(machine)
        @assert only(S.take_replies!(machine)).details === result
    end
    return bytes
end

function check_quit_reply!(machine)
    S.foreach_reply!(machine) do reply
        @assert reply.outcome === :Quit && reply.details === true
    end
    return nothing
end

function check_quit_completion(proof)
    machine = running_machine(proof)
    S.submit!(machine, S.Request(S.Quit()))
    for effect in (S.HoldSources, S.HoldGraphs, S.ShutdownGraphOwners, S.WithdrawLinks,
                   S.ShutdownSources, S.ShutdownOwners)
        @assert S.current_effect(machine).effect isa effect
        complete_effect!(machine)
    end
    @assert S.current_effect(machine).effect isa S.RemoveControls
    completion = @allocated complete_effect!(machine)
    @assert S.current_effect(machine).effect isa S.PublishQuit && length(machine.replies) == 1
    delivery = @allocated check_quit_reply!(machine)
    complete_effect!(machine)
    @assert Hsm.current(machine) === :Offline
    return completion, delivery
end

@testset "Ordinary completion and Quit reply delivery allocate zero bytes" begin
    proof = S.status_details((; links = ()), running = false)
    group = S.policy_struct(
        S.PolicyPod("science"),
        S.PolicyPod(S.PolicySPA.Id(UInt32(R.Stopped))),
        S.PolicyPod(S.PolicySPA.Id(UInt32(R.Stopped))),
    )
    for (request, result) in (
        (S.Request(S.StopGroup(); payload = "science"), group),
        (S.Request(S.Status(); payload = ()), S.status_details((; links = ()), running = true)),
        (S.Request(S.SourceEnded()), S.SourceEnd(true, false)),
    )
        check_completion(proof, request, result)
        @test check_completion(proof, request, result) == 0
    end
    check_quit_completion(proof)
    @test check_quit_completion(proof) == (0, 0)
end

@testset "Effect snapshots survive later owner turns" begin
    machine = installed_machine()
    first_ticket = S.current_effect(machine)
    first_deadline = first_ticket.deadline
    S.complete!(machine, first_ticket)
    second_ticket = S.current_effect(machine)
    @test first_ticket.effect isa S.CaptureOwners
    @test second_ticket.effect isa S.ConnectOwners
    @test first_ticket.serial + 1 == second_ticket.serial
    @test first_ticket.deadline == first_deadline == second_ticket.deadline
    S.complete!(machine, first_ticket)
    @test S.current_effect(machine) === second_ticket

    S.submit!(machine, S.Request(S.Quit(); token = 1))
    @test S.take_cancelled!(machine) === second_ticket
    @test S.take_cancelled!(machine) === nothing
    @test S.current_effect(machine).epoch == second_ticket.epoch + 1
    @test second_ticket.effect isa S.ConnectOwners
end

end

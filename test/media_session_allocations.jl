module MediaSessionAllocationTests

using Test, PipeWireAORTC
import Clocks, Hsm

const S = PipeWireAORTC.MediaSession
const R = PipeWireAORTC.RunnerCodec
const CONTROLLER = S.Identity(11, 12, 13, 14)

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
        @assert reply.outcome === :Observed && reply.lifecycle === R.Ready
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

function complete_effect!(machine, result = nothing)
    S.complete!(machine, S.current_effect(machine), result)
    return nothing
end

function running_machine(proof)
    machine = installed_machine()
    prepare!(machine)
    confirm_ready!(machine, proof)
    S.submit!(machine, S.Request(S.Start()))
    complete_effect!(machine)
    complete_effect!(machine)
    @assert Hsm.current(machine) === :Running
    S.foreach_reply!(identity, machine)
    return machine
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

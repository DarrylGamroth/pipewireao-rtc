module MediaSessionTests
using Test, PipeWireAORTC, PipeWireAO
import Hsm, Clocks
const S = PipeWireAORTC.MediaSession
const LAUNCHER = S.Identity(11, 12, 13, 14)
const SECOND = Int64(1_000_000_000)
const R = PipeWireAORTC.RunnerCodec
const C = PipeWireAORTC.ControlCodec
zero_clock() = Clocks.CachedNanoClock(Int64(0))

function acknowledge!(m, result = nothing; submitted = true, proof = nothing)
    ticket = something(m.effect)
    submitted && S.submitted!(m, ticket)
    if proof === nothing
        S.complete!(m, ticket, result)
    else
        S.installed_complete!(m, proof, S.EffectCompleted(ticket, result, Clocks.time_nanos(m.clock)))
    end
    @test Hsm.current(m) === Symbol(m.lifecycle)
    return ticket
end
function sequence!(m, types; proof = nothing)
    tickets = S.EffectTicket[]
    for type in types
        @test m.effect !== nothing
        @test typeof(m.effect.effect) <: type
        push!(tickets, acknowledge!(m; proof))
    end
    return tickets
end
const PREPARATION = (
    S.CaptureOwners,
    S.ConnectOwners,
    S.CaptureParameters,
    S.CaptureSources,
    S.PrepareSources,
    S.DiscoverGraphs,
    S.HoldSources,
    S.ConnectLinks,
    S.HoldGraphs,
)
const SHUTDOWN = (
    S.HoldSources,
    S.HoldGraphs,
    S.ShutdownGraphOwners,
    S.WithdrawLinks,
    S.ShutdownSources,
    S.ShutdownOwners,
    S.RemoveControls,
    S.PublishQuit,
)
function ready(; clock = zero_clock(), source_end_supported = true)
    m = S.Machine(101; clock, source_end_supported)
    sequence!(m, PREPARATION)
    S.submit!(m, S.Request(S.InspectWarmup(); controller = LAUNCHER))
    S.take_replies!(m)
    S.submit!(m, S.Request(S.Admit(); controller = LAUNCHER))
    S.take_replies!(m)
    @test Hsm.current(m) === :Ready
    return m
end
function running(; kwargs...)
    m = ready(; kwargs...)
    S.submit!(m, S.Request(S.Start(); token = 1))
    sequence!(m, (S.RunGraphs, S.RunSources))
    S.take_replies!(m)
    @test Hsm.current(m) === :Running
    return m
end

@testset "ordinary Stop drains while a required loss revokes admission" begin
    m = running()
    S.submit!(m, S.Request(S.Stop(); token=10))
    @test m.effect.effect isa S.HoldSources && !m.effect.effect.revoke
    S.required_lost!(m, "Required Link removed")
    @test m.effect.effect isa S.HoldSources && m.effect.effect.revoke
    m = running()
    S.submit!(m, S.Request(S.Stop(); token=10))
    S.fail!(m, m.effect, "uncorrelated acknowledgement"; submitted=true)
    @test m.effect.effect isa S.HoldSources && !m.effect.effect.revoke
end

@testset "Session Stop fences pending group operations" begin
    for command in (S.StartGroup(), S.StopGroup()), submitted in (false, true)
        m = running()
        S.submit!(m, S.Request(command; token = 10, payload = "science"))
        group = something(m.effect)
        submitted && S.submitted!(m, group)
        S.submit!(m, S.Request(S.Stop(); token = 11))
        @test S.take_cancelled!(m) === group
        cancelled = only(S.take_replies!(m))
        @test cancelled.token == 10 && cancelled.operation == group.operation
        @test cancelled.outcome === :Failed && cancelled.unknown == submitted
        @test cancelled.error == "Cancelled by session Stop"

        hold = something(m.effect)
        @test hold.effect === S.HoldSources() && hold.epoch > group.epoch
        S.complete!(m, group, (; group = "science"))
        S.fail!(m, group, "Late group failure"; submitted = true)
        @test m.effect === hold && !m.mutated && m.failure === nothing
        @test isempty(S.take_replies!(m))
        sequence!(m, (S.HoldSources, S.HoldGraphs))
        reply = only(S.take_replies!(m))
        @test reply.token == 11 && reply.outcome === :Lifecycle
        @test reply.lifecycle == R.Ready && Hsm.current(m) === :Ready
        S.complete!(m, group)
        S.fail!(m, group, "Late group failure"; submitted = true)
        @test m.effect === nothing && m.failure === nothing
        @test Hsm.current(m) === :Ready && isempty(S.take_replies!(m))
    end
end

@testset "Preparation advances once per correlated completion" begin
    for installed in (false, true)
        clock = Clocks.CachedNanoClock(-SECOND)
        m = S.Machine(101; clock, installed, startup_timeout_ns = 3 * SECOND)
        proof = installed ? S.InstalledProof() : nothing
        deadline = 2 * SECOND
        status = S.status_details((; links = ()), running = false)
        controller = C.ControllerIdentity(
            LAUNCHER.global_id, LAUNCHER.serial, Int64(LAUNCHER.instance)
        )
        previous = nothing
        for (serial, effect_type) in enumerate(PREPARATION)
            ticket = something(m.effect)
            @test Hsm.current(m) === :Configuring
            @test !m.warmed && m.lifecycle === R.Configuring
            @test ticket.effect === effect_type() && ticket.origin === S.ConfiguringOrigin()
            @test (ticket.session, ticket.epoch, ticket.serial) == (101, 1, serial)
            @test ticket.operation == 0 && ticket.target === nothing
            @test ticket.deadline == m.deadline == deadline

            Clocks.advance!(clock, SECOND ÷ 4)
            installed ? S.tick!(m, proof) : S.tick!(m)
            S.observe!(m, S.Observation(nothing, status))
            header = C.RequestHeader(
                controller, Int64(101), Int64(serial), S.STATUS_OPERATION, SECOND
            )
            request = S.Ingress.Ticket(
                header, R.RunnerCommand(:status), UInt8[], deadline, LAUNCHER
            )
            S.submit!(m, S.Request(request, UInt64(serial)))
            reply = only(S.take_replies!(m))
            @test (reply.token, reply.operation) == (serial, S.STATUS_OPERATION)
            @test reply.outcome === :Observed && reply.lifecycle === R.Configuring
            @test reply.details === status
            wire = R.decode_completion(S.reply_pod(request, reply))
            @test wire.header.token == serial && UInt32(wire.lifecycle) == 2
            @test !wire.result.details.running
            S.submit!(m, S.Request(S.Admit(); controller = LAUNCHER))
            @test only(S.take_replies!(m)).outcome === :Failed

            for (origin, effect, target) in (
                (ticket.origin, S.VerifyAdmission(), nothing),
                (S.ReadyOrigin(), ticket.effect, nothing),
                (ticket.origin, ticket.effect, LAUNCHER),
            )
                wrong = S.EffectTicket(
                    ticket.session, ticket.epoch, ticket.serial, ticket.operation,
                    origin, ticket.deadline, effect, target,
                )
                mutated = m.mutated
                S.submitted!(m, wrong)
                S.complete!(m, wrong)
                S.fail!(m, wrong, "wrong ticket")
                if installed
                    S.installed_complete!(
                        m, proof, S.EffectCompleted(wrong, nothing, Clocks.time_nanos(clock))
                    )
                end
                @test m.effect === ticket && m.mutated == mutated
            end
            if previous !== nothing
                S.complete!(m, previous)
                S.fail!(m, previous, "duplicate receipt")
            end
            @test m.effect === ticket && m.failure === nothing
            @test m.deadline == deadline && m.epoch == 1 && m.serial == serial
            @test S.take_cancelled!(m) === nothing && isempty(S.take_replies!(m))

            previous = acknowledge!(m; proof)
        end
        @test m.warmed && m.lifecycle === R.Configuring
        @test m.deadline == deadline && m.epoch == 1
        if installed
            verification = something(m.effect)
            @test Hsm.current(m) === :Configuring && m.effect.effect isa S.VerifyAdmission
            @test verification.effect === S.VerifyAdmission()
            @test verification.serial == length(PREPARATION) + 1
            @test verification.deadline == deadline
        else
            @test Hsm.current(m) === :Configuring && m.warmed && m.effect === nothing
        end
        next = m.effect
        S.complete!(m, previous)
        S.fail!(m, previous, "duplicate final preparation receipt")
        @test m.effect === next && m.failure === nothing
    end
end

@testset "Warmup retains Configuring until exact launcher admission" begin
    m = S.Machine(101; clock = zero_clock())
    @test m.lifecycle == R.Configuring && !m.warmed
    startup, deadline = m.effect, m.deadline
    S.observe!(
        m,
        S.Observation(("science"=>false,), (; cohort = 0, observed_at = Int64(0))),
    )
    S.submit!(m, S.Request(S.Status(); token = 1))
    @test only(S.take_replies!(m)).details.cohort == 0
    @test m.effect === startup && m.deadline == deadline
    S.submit!(m, S.Request(S.InspectWarmup(); controller = LAUNCHER))
    @test only(S.take_replies!(m)).details === false
    @test m.effect === startup && m.deadline == deadline
    S.submit!(m, S.Request(S.Admit(); controller = LAUNCHER))
    @test only(S.take_replies!(m)).outcome === :Failed
    sequence!(m, PREPARATION)
    @test Hsm.current(m) === :Configuring && m.warmed && m.effect === nothing
    @test m.effect === nothing && m.warmed && m.lifecycle == R.Configuring
    @test Hsm.current(m) === :Configuring && m.admission_controller === LAUNCHER
    S.submit!(m, S.Request(S.Admit(); controller = S.Identity(11, 12, 13, 15)))
    @test only(S.take_replies!(m)).outcome === :Failed
    @test m.lifecycle == R.Configuring
    S.submit!(m, S.Request(S.Admit(); controller = LAUNCHER))
    reply = only(S.take_replies!(m))
    @test reply.outcome === :Warmup && reply.lifecycle == R.Ready
    @test Hsm.current(m) === :Ready
end

function native_status_ticket(m, token)
    controller = C.ControllerIdentity(
        LAUNCHER.global_id, LAUNCHER.serial, Int64(LAUNCHER.instance)
    )
    header = C.RequestHeader(
        controller, Int64(m.session), Int64(token), S.STATUS_OPERATION, SECOND
    )
    return S.Ingress.Ticket(header, R.RunnerCommand(:status), UInt8[], m.deadline, LAUNCHER)
end

function held_status_reply!(m, proof)
    request = native_status_ticket(m, 15)
    S.submit_status!(m, proof, S.Request(request, UInt64(31)))
    @test m.effect.effect isa S.CheckHeldStatus
    held = S.status_details((; links = ()), running = false)
    acknowledge!(m, held; submitted = false, proof)
    reply = only(S.take_replies!(m))
    @test reply.token == 31 && reply.details === held && reply.lifecycle === R.Configuring
    return R.decode_completion(S.reply_pod(request, reply))
end

@testset "Installed RTC admits held resources and confirms its own native Status" begin
    m = S.Machine(101; clock = zero_clock(), installed = true)
    proof = S.InstalledProof()
    warmup = S.Request(S.InspectWarmup(); controller = LAUNCHER)
    S.submit_warmup!(m, proof, warmup)
    @test only(S.take_replies!(m)).error == "Installed RTC owns admission"
    sequence!(m, PREPARATION; proof)
    @test Hsm.current(m) === :Configuring && m.lifecycle === R.Configuring
    verification = something(m.effect)
    @test verification.effect isa S.VerifyAdmission
    S.submit_warmup!(m, proof, warmup)
    @test only(S.take_replies!(m)).error == "Installed RTC owns admission"
    S.submit!(m, S.Request(S.Admit(); controller = LAUNCHER))
    @test only(S.take_replies!(m)).outcome === :Failed
    @test m.effect === verification

    cached_request = native_status_ticket(m, 14)
    cached_status = S.status_details((; links = ()), running = false)
    S.observe!(m, S.Observation(nothing, cached_status))
    S.submit_status!(m, proof, S.Request(cached_request, UInt64(18)))
    cached = only(S.take_replies!(m))
    @test cached.outcome === :Observed && cached.lifecycle === R.Configuring
    cached_pod = S.reply_pod(cached_request, cached)
    cached_wire = R.decode_completion(cached_pod)
    @test_throws "fresh direct Status did not confirm installed admission" S.confirm_held_status(
        m, proof, cached_wire, 0
    )

    verified = S.EffectCompleted(verification, LAUNCHER, Int64(0))
    S.complete!(m, verified)
    @test m.effect === verification && m.lifecycle === R.Configuring
    @test !S.proof_published!(m, proof)
    wrong_session = S.EffectTicket(
        verification.session + 1, verification.epoch, verification.serial,
        verification.operation, verification.origin, verification.deadline,
        verification.effect, verification.target,
    )
    S.installed_complete!(m, proof, S.EffectCompleted(wrong_session, LAUNCHER, Int64(0)))
    @test m.effect === verification && isempty(S.take_replies!(m))
    acknowledge!(m, LAUNCHER; submitted = false, proof)
    @test S.proof_active(m, proof) && m.lifecycle === R.Configuring && m.effect === nothing
    S.submit_warmup!(m, proof, warmup)
    @test only(S.take_replies!(m)).error == "Resource admission is not available in this state"
    Hsm.dispatch!(m, :AdmissionControllerRemoved, (; id = LAUNCHER.global_id, LAUNCHER.serial))
    @test !S.proof_published!(m, proof) && m.effect === nothing
    foreign = S.Identity(LAUNCHER.global_id, LAUNCHER.serial + 1, LAUNCHER.instance, LAUNCHER.pid)
    S.submit_status!(m, proof, S.Request(S.Status(); controller = foreign))
    rejected = only(S.take_replies!(m))
    @test rejected.outcome === :Failed
    @test rejected.error == "Installed RTC admission is in progress"
    S.submit!(m, S.Request(S.Status(); controller = LAUNCHER))
    @test only(S.take_replies!(m)).details === cached_status && m.effect === nothing
    S.submit!(m, S.Request(S.Start()))
    @test only(S.take_replies!(m)).outcome === :Failed

    request = native_status_ticket(m, 15)
    S.submit_status!(m, proof, S.Request(request, UInt64(19)))
    held_check = something(m.effect)
    @test held_check.effect isa S.CheckHeldStatus
    @test (held_check.serial, held_check.operation, held_check.deadline) ==
        (verification.serial + 1, S.STATUS_OPERATION, verification.deadline)
    @test held_check.epoch == verification.epoch && held_check.origin isa S.ConfiguringOrigin
    S.complete!(m, verification, foreign)
    S.installed_complete!(m, proof, verified)
    S.fail!(m, verification, "duplicate verification receipt")
    @test !S.proof_published!(m, proof)
    S.submit_status!(m, proof, S.Request(S.Status(); controller = LAUNCHER, token = 20))
    duplicate = only(S.take_replies!(m))
    @test (duplicate.token, duplicate.lifecycle, duplicate.outcome) == (20, R.Configuring, :Failed)
    @test duplicate.error == "Installed RTC admission is in progress"
    S.submit_status!(m, proof, S.Request(S.Status(); controller = foreign, token = 21))
    unrelated = only(S.take_replies!(m))
    @test (unrelated.token, unrelated.lifecycle, unrelated.outcome, unrelated.details) ==
        (21, R.Configuring, :Observed, cached_status)
    @test m.effect === held_check && m.request.token == 19
    held_status = S.status_details((; links = ()), running = false)
    S.complete!(m, held_check, held_status)
    @test m.effect === held_check && isempty(S.take_replies!(m))
    acknowledge!(m, held_status; submitted = false, proof)
    reply = only(S.take_replies!(m))
    @test reply.token == 19 && reply.details === held_status && reply.lifecycle == R.Configuring
    observation = S.ControlClient.Observation(S.SessionProfile.Profile(), Int64(101), LAUNCHER.pid)
    observation.pending = request.header
    S.ControlClient.observe!(observation, cached_pod; at = Int64(10))
    @test S.ControlClient.matching_reply(observation, SECOND; now = Int64(10)) === nothing
    S.ControlClient.observe!(observation, S.reply_pod(request, reply); at = Int64(11))
    wire = S.ControlClient.matching_reply(observation, SECOND; now = Int64(11))
    @test wire.header.token == 15 && wire.header.operation == S.STATUS_OPERATION
    @test wire.lifecycle == R.Configuring && wire.result.details == cached_wire.result.details
    @test S.confirm_held_status(m, proof, wire, 0) === nothing
    for header in (
        C.ReplyHeader(wire.header.controller, Int64(102), wire.header.token, S.STATUS_OPERATION, Int32(0)),
        C.ReplyHeader(
            C.ControllerIdentity(foreign.global_id, foreign.serial, Int64(foreign.instance)),
            Int64(101), wire.header.token, S.STATUS_OPERATION, Int32(0),
        ),
    )
        unrelated_wire = R.Completion(header, wire.lifecycle, wire.result, wire.error)
        @test_throws "fresh direct Status did not confirm installed admission" S.confirm_held_status(
            m, proof, unrelated_wire, 0
        )
    end
    @test_throws "RTC Status did not confirm held execution and declared Links" S.confirm_held_status(
        m, proof, wire, 1
    )
    @test S.proof_active(m, proof) && m.lifecycle == R.Configuring
    S.submit_status!(m, proof, S.Request(S.Status(); controller = LAUNCHER))
    @test only(S.take_replies!(m)).outcome === :Failed
    S.submit_status!(m, proof, S.Request(S.Status(); controller = foreign))
    @test only(S.take_replies!(m)).lifecycle == R.Configuring
    S.submit!(m, S.Request(S.Start()))
    @test only(S.take_replies!(m)).outcome === :Failed
    checked = S.EffectCompleted(held_check, held_status, Int64(0))
    S.installed_complete!(m, proof, checked)
    @test isempty(S.take_replies!(m)) && m.effect === nothing
    Hsm.dispatch!(m, :ReadyPublished)
    @test m.effect === nothing
    @test !S.proof_published!(m, S.InstalledProof())
    @test S.proof_published!(m, proof)
    confirmation = something(m.effect)
    @test confirmation.effect isa S.ConfirmReady
    @test (confirmation.serial, confirmation.operation, confirmation.deadline) ==
        (held_check.serial + 1, 0, verification.deadline)
    S.submit_status!(m, proof, S.Request(S.Status(); controller = LAUNCHER))
    @test only(S.take_replies!(m)).outcome === :Failed
    @test !S.proof_published!(m, proof) && m.effect === confirmation
    S.submit_status!(m, proof, S.Request(S.Status(); controller = foreign))
    @test only(S.take_replies!(m)).lifecycle == R.Configuring
    S.submit!(m, S.Request(S.Start()))
    @test only(S.take_replies!(m)).outcome === :Failed

    announced = S.EffectCompleted(confirmation, nothing, Int64(0))
    S.complete!(m, announced)
    Hsm.dispatch!(m, :Completion, announced)
    Hsm.dispatch!(m, :AdmissionRequested, announced)
    Hsm.dispatch!(m, :AdmissionRequested, checked)
    forged = S.EffectTicket(
        confirmation.session, confirmation.epoch - 1, confirmation.serial,
        confirmation.operation, confirmation.origin, confirmation.deadline,
        confirmation.effect, confirmation.target,
    )
    Hsm.dispatch!(m, :AdmissionRequested, S.EffectCompleted(forged, nothing, Int64(0)))
    S.installed_complete!(m, S.InstalledProof(), announced)
    S.installed_complete!(m, proof, S.EffectCompleted(confirmation, LAUNCHER, Int64(0)))
    S.fail!(m, held_check, "stale held check")
    @test m.effect === confirmation && m.lifecycle === R.Configuring
    acknowledge!(m; submitted = false, proof)
    @test Hsm.current(m) === :Ready && m.lifecycle === R.Ready && m.effect === nothing
    @test !S.proof_active(m, proof) && !S.proof_published!(m, proof)
    S.installed_complete!(m, proof, announced)
    Hsm.dispatch!(m, :ReadyPublished)
    @test Hsm.current(m) === :Ready && m.effect === nothing
end

mutable struct TestPublication
    proof::S.InstalledProof
    result::Union{Nothing,S.DiscoveryPublished,S.PublicationFailed}
end

@testset "Queued shutdown takes precedence over service-ready notification" begin
    m = S.Machine(101; clock = zero_clock(), installed = true)
    proof = S.InstalledProof()
    sequence!(m, PREPARATION; proof)
    acknowledge!(m, LAUNCHER; submitted = false, proof)
    wire = held_status_reply!(m, proof)
    @test S.confirm_held_status(m, proof, wire, 0) === nothing
    queue = S.EventQueue()
    pending = TestPublication(proof, S.DiscoveryPublished(m.session, m.epoch))
    host = (; machine = m, admission = pending, queue)
    S.stage!(queue, S.ShutdownRequested())
    @test S.finish_publication!(host) == 0
    @test pending.result isa S.DiscoveryPublished
    @test S.next_event!(queue) isa S.ShutdownRequested
    S.submit!(m, S.Request(S.Quit()))
    @test S.finish_publication!(host) == 1 && pending.result === nothing
    @test !S.proof_published!(m, proof)
    @test Hsm.current(m) === :Configuring && m.lifecycle === R.Configuring
    @test Hsm.current(m.retirement) === :ShuttingDown && !S.proof_active(m, proof)
    @test m.effect.effect === S.HoldSources()
    sequence!(m, SHUTDOWN; proof)
    @test Hsm.current(m) === :Offline && m.lifecycle === R.Offline
    @test Hsm.current(m.retirement) === :Inactive
    @test only(S.take_replies!(m)).outcome === :Quit
end

@testset "Installed publication results belong to the current startup" begin
    for interruption in (:quit, :loss, :publication_failure)
        m = S.Machine(101; clock = zero_clock(), installed = true)
        proof = S.InstalledProof()
        sequence!(m, PREPARATION; proof)
        acknowledge!(m, LAUNCHER; submitted = false, proof)
        wire = held_status_reply!(m, proof)
        @test S.confirm_held_status(m, proof, wire, 0) === nothing
        host = (; machine = m, admission = TestPublication(proof, nothing), queue = S.EventQueue())
        for (session, epoch) in ((m.session + 1, m.epoch), (m.session, m.epoch - 1))
            S.update!(host, S.DiscoveryPublished(session, epoch))
            S.update!(host, S.PublicationFailed(session, epoch, "different startup"))
            @test m.lifecycle === R.Configuring && m.effect === nothing && m.failure === nothing
        end

        publication = S.DiscoveryPublished(m.session, m.epoch)
        failure = S.PublicationFailed(m.session, m.epoch, "publication failed")
        if interruption === :quit
            S.submit!(m, S.Request(S.Quit()))
        elseif interruption === :loss
            S.required_lost!(m, "required Link removed")
        else
            S.update!(host, failure)
            @test m.failure == "publication failed"
        end
        replacement, reason = m.effect, m.failure
        @test replacement.effect isa S.HoldSources
        S.update!(host, publication)
        S.update!(host, failure)
        @test m.effect === replacement && m.failure === reason
        @test !S.proof_active(m, proof) && !S.proof_published!(m, proof)
    end
end

@testset "Installed admission retires on loss, Quit and timeout" begin
    for (index, pending_work) in enumerate((
        "VerifyAdmission", "awaiting native Status", "CheckHeldStatus",
        "awaiting publication", "ConfirmReady",
    ))
        @testset "$pending_work" begin
            interruptions = index in (1, 3, 5) ?
                (:loss, :quit, :tick, :failure, :receipt_time, :clock_time) :
                (:loss, :quit, :tick)
            for interruption in interruptions
                clock = zero_clock()
                m = S.Machine(101; clock, installed = true, startup_timeout_ns = 3 * SECOND)
                proof = S.InstalledProof()
                sequence!(m, PREPARATION; proof)
                @test m.effect.effect isa S.VerifyAdmission
                index < 2 || acknowledge!(m, LAUNCHER; submitted = false, proof)
                if index == 3
                    request = native_status_ticket(m, 15)
                    S.submit_status!(m, proof, S.Request(request, UInt64(31)))
                    @test m.effect.effect isa S.CheckHeldStatus
                elseif index >= 4
                    wire = held_status_reply!(m, proof)
                    @test S.confirm_held_status(m, proof, wire, 0) === nothing
                end
                if index == 5
                    @test S.proof_published!(m, proof)
                    @test m.effect.effect isa S.ConfirmReady
                elseif index in (2, 4)
                    @test m.effect === nothing
                end
                @test Hsm.current(m) === :Configuring
                ticket, epoch, serial = m.effect, m.epoch, m.serial
                @test m.lifecycle === R.Configuring && m.deadline == 3 * SECOND
                publication = (;
                    machine = m, admission = (; proof), source_clock = clock, done = false,
                    queue = S.EventQueue(), transport_error = nothing, core = IOBuffer(),
                )
                if index in (2, 3, 4)
                    @test S.check_publication(publication, m.deadline) === nothing
                else
                    @test_throws "RTC admission was revoked during publication" S.check_publication(
                        publication, m.deadline
                    )
                end
                S.tick!(m, proof)
                @test m.effect === ticket && m.epoch == epoch
                reason = "Session effect expired; outcome unknown"
                if interruption === :loss
                    reason = "required Link removed"
                    S.required_lost!(m, reason)
                elseif interruption === :quit
                    reason = nothing
                    S.submit!(m, S.Request(S.Quit(); token = 32))
                elseif interruption === :tick
                    if index in (2, 3, 4)
                        reason = "Installed RTC readiness confirmation expired"
                    end
                    Clocks.update!(clock, m.deadline)
                    @test !S.proof_published!(m, proof)
                    @test m.effect === ticket
                    S.tick!(m, proof)
                elseif interruption === :failure
                    reason = index == 1 ? "owner CPU placement changed" : "installed admission effect failed"
                    S.fail!(m, ticket, reason; submitted = false)
                elseif interruption === :receipt_time
                    stale = S.EffectCompleted(ticket, LAUNCHER, m.deadline)
                    S.installed_complete!(m, proof, stale)
                else
                    Clocks.update!(clock, m.deadline)
                    stale = S.EffectCompleted(ticket, LAUNCHER, m.deadline - 1)
                    S.installed_complete!(m, proof, stale)
                end

                quit = interruption === :quit
                @test Hsm.current(m) === (quit ? :Configuring : :Fault)
                @test Hsm.current(m.retirement) === (quit ? :ShuttingDown : :Recovering)
                @test !S.proof_active(m, proof)
                @test_throws "RTC admission was revoked during publication" S.check_publication(
                    publication, m.deadline
                )
                @test m.lifecycle === (quit ? R.Configuring : R.Fault)
                @test m.failure == reason
                replacement = something(m.effect)
                @test replacement.effect === S.HoldSources()
                @test replacement.serial == serial + 1 && replacement.epoch == epoch + 1
                @test replacement.deadline == S.SESSION_EFFECT_TIMEOUT_NS + Clocks.time_nanos(clock)
                @test S.take_cancelled!(m) === (interruption === :failure ? nothing : ticket)
                @test S.take_cancelled!(m) === nothing
                if ticket !== nothing
                    S.submitted!(m, ticket)
                    S.complete!(m, ticket, LAUNCHER)
                    S.installed_complete!(
                        m, proof, S.EffectCompleted(ticket, LAUNCHER, Clocks.time_nanos(clock))
                    )
                    S.fail!(m, ticket, "retired admission receipt")
                end
                @test !S.proof_published!(m, proof)
                Hsm.dispatch!(m, :ReadyPublished)
                @test m.effect === replacement && m.failure == reason
                if quit
                    Hsm.dispatch!(
                        m, :AdmissionControllerRemoved, (; id = LAUNCHER.global_id, LAUNCHER.serial)
                    )
                    @test m.effect === replacement && m.epoch == replacement.epoch
                    @test Hsm.current(m.retirement) === :ShuttingDown
                end
                if index == 3 && quit
                    reply = only(S.take_replies!(m))
                    @test (reply.token, reply.lifecycle, reply.outcome) == (31, R.Configuring, :Failed)
                    @test reply.error == "Cancelled by shutdown"
                elseif index == 3
                    @test isempty(S.take_replies!(m))
                    sequence!(m, (S.HoldSources, S.HoldGraphs, S.WithdrawLinks); proof)
                    reply = only(S.take_replies!(m))
                    @test (reply.token, reply.lifecycle, reply.outcome) == (31, R.Fault, :Failed)
                    @test reply.error == reason && S.fault_settled(m)
                else
                    @test isempty(S.take_replies!(m))
                end
            end
        end
    end
end

@testset "Delivered replies survive reuse of the session outbox" begin
    m = S.Machine(101; clock = zero_clock())
    groups = ["science" => false]
    status = S.status_details((; links = ()), running = false)
    S.observe!(m, S.Observation(groups, status))
    S.submit!(m, S.Request(S.Status(); token = 1))
    S.submit!(m, S.Request(S.Groups(); token = 2))
    delivered = S.take_replies!(m)
    @test delivered isa Vector{S.Reply}
    @test map(reply -> reply.token, delivered) == [1, 2]
    @test delivered[1].details === status && delivered[2].details === groups

    newer = S.status_details((; links = (nothing,)), running = false)
    S.observe!(m, S.Observation(nothing, newer))
    S.submit!(m, S.Request(S.Groups(); token = 3))
    S.submit!(m, S.Request(S.Status(); token = 4))
    second = S.take_replies!(m)
    @test map(reply -> reply.token, second) == [3, 4]
    @test second[1].details === nothing && second[2].details === newer
    @test isempty(S.take_replies!(m))
    @test map(reply -> reply.token, delivered) == [1, 2]
    @test delivered[1].details === status && delivered[2].details === groups
    empty!(second)
    @test length(delivered) == 2
end

@testset "A payload can itself contain stored reply details" begin
    payload = S.ReplyDetails(:opaque)
    m = S.Machine(101; clock = zero_clock())
    S.observe!(m, S.Observation(nothing, payload))
    S.submit!(m, S.Request(S.Status()))
    @test only(S.take_replies!(m)).details === payload

    m = ready()
    S.submit!(m, S.Request(S.Status()))
    acknowledge!(m, payload; submitted = false)
    @test only(S.take_replies!(m)).details === payload
end

@testset "Preparation fences the current ticket on failure, loss, expiry and Quit" begin
    for installed in (false, true), index in eachindex(PREPARATION)
        @testset "$(installed ? "installed" : "launcher") $(PREPARATION[index])" begin
            for interruption in (:failure, :loss, :tick, :receipt_time, :clock_time, :quit)
                clock = zero_clock()
                m = S.Machine(101; clock, installed, startup_timeout_ns = 2 * SECOND)
                sequence!(m, PREPARATION[1:(index - 1)])
                ticket = something(m.effect)
                @test ticket.effect === PREPARATION[index]()
                S.submitted!(m, ticket)
                reason = "Session effect expired; outcome unknown"
                if interruption === :failure
                    reason = "startup operation failed"
                    S.fail!(m, ticket, reason; submitted = false)
                elseif interruption === :loss
                    reason = "required startup resource lost"
                    S.required_lost!(m, reason)
                elseif interruption === :quit
                    reason = nothing
                    S.submit!(m, S.Request(S.Quit(); token = 71))
                elseif interruption === :tick
                    Clocks.update!(clock, ticket.deadline)
                    S.tick!(m)
                elseif interruption === :receipt_time
                    S.complete!(m, ticket; at = ticket.deadline)
                else
                    Clocks.update!(clock, ticket.deadline)
                    S.complete!(m, ticket; at = ticket.deadline - 1)
                end

                quit = interruption === :quit
                replacement = something(m.effect)
                @test Hsm.current(m) === (quit ? :Configuring : :Fault)
                @test Hsm.current(m.retirement) === (quit ? :ShuttingDown : :Recovering)
                @test !m.warmed && m.lifecycle === (quit ? R.Configuring : R.Fault)
                @test replacement.effect === S.HoldSources()
                @test replacement.session == ticket.session &&
                    replacement.epoch == ticket.epoch + 1
                @test replacement.serial == ticket.serial + 1
                @test replacement.deadline ==
                    Clocks.time_nanos(clock) + S.SESSION_EFFECT_TIMEOUT_NS
                @test S.take_cancelled!(m) ===
                    (interruption === :failure ? nothing : ticket)
                @test S.take_cancelled!(m) === nothing
                @test m.failure == reason
                @test m.fault_unknown == !quit

                S.submitted!(m, ticket)
                S.complete!(m, ticket)
                S.fail!(m, ticket, "retired ticket")
                @test m.effect === replacement && m.mutated == !quit
                S.submit!(m, S.Request(S.Admit(); controller = LAUNCHER))
                @test only(S.take_replies!(m)).outcome === :Failed
                @test m.effect === replacement
            end
        end
    end
end

@testset "Lifecycle effect order, source-end proof and unchanged wire IDs" begin
    m = ready()
    S.submit!(m, S.Request(S.Start(); token = 2))
    @test m.lifecycle === R.Ready && Hsm.current(m) === :Ready && S.effect_pending(m)
    first = sequence!(m, (S.RunGraphs,)) |> only
    @test first.effect.group === nothing && first.effect.running
    @test m.lifecycle === R.Ready && Hsm.current(m) === :Ready && S.effect_pending(m)
    sequence!(m, (S.RunSources,))
    @test m.lifecycle == R.Running
    @test only(S.take_replies!(m)).outcome === :Lifecycle
    S.submit!(m, S.Request(S.SourceEnded(); token = 3))
    @test m.effect.effect === S.QuerySourceEnd()
    acknowledge!(m, S.SourceEnd(true, false); submitted = false)
    sequence!(m, (S.HoldSources,))
    @test m.lifecycle === R.Running && Hsm.current(m) === :Running && S.effect_pending(m)
    hold = S.current_effect(m)
    cached = (; running = false)
    S.observe!(m, S.Observation(nothing, cached))
    S.submit!(m, S.Request(S.Status(); token = 6))
    reply = only(S.take_replies!(m))
    @test reply.token == 6 && reply.details === cached && reply.lifecycle === R.Running
    S.submit!(m, S.Request(S.Reset(); token = 7))
    @test only(S.take_replies!(m)).outcome === :Failed
    @test S.current_effect(m) === hold
    sequence!(m, (S.HoldGraphs,))
    @test m.effect === nothing && Hsm.current(m) === :Ready
    S.take_replies!(m)
    S.submit!(m, S.Request(S.Reset(); token = 4))
    for effect in (S.HoldSources, S.HoldGraphs, S.ResetSources, S.ResetGraphs)
        @test Hsm.current(m) === :Ready && S.effect_pending(m)
        sequence!(m, (effect,))
    end
    @test m.lifecycle == R.Ready && m.effect === nothing
    @test only(S.take_replies!(m)).outcome === :Lifecycle
    S.submit!(m, S.Request(S.Quit(); token = 5))
    sequence!(m, SHUTDOWN)
    @test m.lifecycle == R.Offline && Hsm.current(m) === :Offline && m.effect === nothing
    @test only(S.take_replies!(m)).outcome === :Quit

    m = running()
    S.submit!(m, S.Request(S.SourceEnded()))
    acknowledge!(m, S.SourceEnd(false, false); submitted = false)
    @test m.lifecycle == R.Fault && m.effect.effect === S.HoldSources()
    @test m.failure == "Source end is not confirmed"
end

@testset "External stream End leaves the admitted session available" begin
    for machine in (ready, running)
        m = machine(; source_end_supported = false)
        lifecycle = m.lifecycle
        S.submit!(m, S.Request(S.SourceEnded(); token = 2))
        result = only(S.take_replies!(m))
        @test result.outcome === :Failed && !result.unknown
        @test result.lifecycle === lifecycle
        @test m.failure === nothing && m.effect === nothing
    end
end

@testset "Stop and confirmed source end publish Ready only after both holds" begin
    for setup in (ready, running), command in (S.Stop(), S.SourceEnded())
        m = setup()
        origin = m.lifecycle
        S.submit!(m, S.Request(command; token = 41, deadline = 2 * SECOND))
        if command isa S.SourceEnded
            @test S.current_effect(m).effect === S.QuerySourceEnd()
            acknowledge!(m, S.SourceEnd(true, false); submitted = false)
        end
        source = S.current_effect(m)
        @test Hsm.current(m) === Symbol(origin) && source.operation == S.operation(command)
        @test source.effect === S.HoldSources(false)
        acknowledge!(m)
        graph = S.current_effect(m)
        @test graph.effect === S.HoldGraphs() && graph.serial == source.serial + 1
        @test graph.epoch == source.epoch && m.deadline == 2 * SECOND
        @test Hsm.current(m) === Symbol(origin) && graph.operation == source.operation
        @test m.lifecycle === origin && isempty(S.take_replies!(m))
        S.complete!(m, source)
        S.fail!(m, source, "duplicate")
        @test S.current_effect(m) === graph
        competing = S.Request(S.StartGroup(); token = 42, payload = "science")
        @test Hsm.dispatch!(m, :Unrelated, competing) === Hsm.EventNotHandled
        @test isempty(S.take_replies!(m))
        S.submit!(m, competing)
        refusal = only(S.take_replies!(m))
        @test refusal.token == 42 && refusal.outcome === :Failed && refusal.lifecycle === origin
        S.submit!(m, S.Request(S.Status(); token = 43))
        status = only(S.take_replies!(m))
        @test status.token == 43 && status.outcome === :Observed && status.lifecycle === origin
        acknowledge!(m)
        reply = only(S.take_replies!(m))
        @test reply.token == 41 && reply.outcome === :Lifecycle && reply.lifecycle === R.Ready
        @test Hsm.current(m) === :Ready
        S.complete!(m, graph)
        @test isempty(S.take_replies!(m)) && !S.effect_pending(m)
    end
end

@testset "Quit retires a pending source-end query" begin
    m = running()
    S.submit!(m, S.Request(S.SourceEnded(); token = 41))
    query = S.current_effect(m)
    @test query.effect === S.QuerySourceEnd()
    S.submit!(m, S.Request(S.Quit(); token = 42))
    @test S.take_cancelled!(m) === query
    reply = only(S.take_replies!(m))
    @test reply.token == 41 && reply.outcome === :Failed && !reply.unknown
    shutdown = S.current_effect(m)
    @test shutdown.operation == S.QUIT_OPERATION && shutdown.effect === S.HoldSources()
    S.complete!(m, query, S.SourceEnd(true, false))
    @test Hsm.current(m) === :Running && m.lifecycle === R.Running
    @test Hsm.current(m.retirement) === :ShuttingDown && S.current_effect(m) === shutdown
    @test isempty(S.take_replies!(m))
end

@testset "Stop retirement fences late holds and preserves the absolute deadline" begin
    for phase in (:source, :graph), interruption in (:quit, :loss, :tick, :owner, :producer)
        clock = zero_clock()
        m = running(; clock)
        S.submit!(m, S.Request(S.Stop(); token = 41, deadline = SECOND))
        phase === :graph && acknowledge!(m; submitted = false)
        outstanding = S.current_effect(m)
        @test m.deadline == SECOND && m.lifecycle === R.Running
        if interruption === :quit
            S.submit!(m, S.Request(S.Quit(); token = 42))
            @test Hsm.current(m) === :Running && m.lifecycle === R.Running
            @test Hsm.current(m.retirement) === :ShuttingDown
            @test only(S.take_replies!(m)).error == "Cancelled by shutdown"
        elseif interruption === :loss
            S.required_lost!(m, "Link removed")
            @test Hsm.current(m) === :Fault && S.current_effect(m).effect === S.HoldSources(true)
        else
            if interruption === :producer
                S.complete!(m, outstanding; at = SECOND)
            else
                Clocks.update!(clock, SECOND)
                if interruption === :tick
                    S.tick!(m)
                else
                    S.complete!(m, outstanding; at = SECOND - 1)
                end
            end
            @test Hsm.current(m) === :Running && m.lifecycle === R.Running
            refusal = only(S.take_replies!(m))
            @test refusal.token == 41 && refusal.outcome === :Failed && !refusal.unknown
        end
        @test S.take_cancelled!(m) === outstanding
        replacement = m.effect
        S.complete!(m, outstanding)
        S.fail!(m, outstanding, "late")
        @test m.effect === replacement && isempty(S.take_replies!(m))
    end
end

@testset "Expiry after submitted source Hold reports an unknown Stop outcome" begin
    m = running()
    S.submit!(m, S.Request(S.Stop(); token = 41, deadline = SECOND))
    acknowledge!(m; submitted = true)
    graph = S.current_effect(m)
    S.complete!(m, graph; at = SECOND)
    @test Hsm.current(m) === :Fault
    @test S.take_cancelled!(m) === graph && isempty(S.take_replies!(m))
    sequence!(m, (S.HoldSources, S.HoldGraphs, S.WithdrawLinks))
    reply = only(S.take_replies!(m))
    @test reply.token == 41 && reply.lifecycle === R.Fault && reply.unknown
    @test reply.outcome === :Failed && reply.error == "Session effect expired; outcome unknown"
end

@testset "An unsubmitted graph Hold refusal restores Running" begin
    for command in (S.Stop(), S.SourceEnded())
        m = running()
        S.submit!(m, S.Request(command; token = 1))
        command isa S.SourceEnded && acknowledge!(m, S.SourceEnd(true, false); submitted = false)
        acknowledge!(m; submitted = false)
        @test Hsm.current(m) === :Running && m.lifecycle === R.Running && S.effect_pending(m)
        S.fail!(m, S.current_effect(m), "Graph Hold refused"; submitted = false)
        refusal = only(S.take_replies!(m))
        @test refusal.error == "Graph Hold refused" && refusal.operation == S.operation(command)
        @test refusal.lifecycle === R.Running && !refusal.unknown
        @test Hsm.current(m) === :Running && m.lifecycle === R.Running

        S.submit!(m, S.Request(S.StopGroup(); token = 2, payload = "science"))
        @test S.current_effect(m).effect == S.RunGraphs("science", false)
        acknowledge!(m, (; group = "science", running = false))
        @test only(S.take_replies!(m)).outcome === :Group
        @test Hsm.current(m) === :Running && m.lifecycle === R.Running
    end
end

@testset "All public command effects and state-dependent admission" begin
    m = ready()
    for (operation, effect) in (
        (S.GROUPS_OPERATION, S.QueryGroups),
        (S.STATUS_OPERATION, S.QueryStatus),
        (S.PROPERTIES_OPERATION, S.QueryProperties),
        (S.PROPERTY_GENERATION_OPERATION, S.QueryPropertyGeneration),
        (S.PARAMETER_GENERATION_OPERATION, S.QueryParameterGeneration),
        (S.PROPERTIES_SET_OPERATION, S.UpdateProperties),
        (S.PARAMETER_OPERATION, S.SubmitParameter),
    )
        payload = ("science", operation)
        S.submit!(m, S.Request(operation; token = operation, payload))
        @test typeof(m.effect.effect) <: effect
        acknowledge!(
            m,
            (; observed = operation);
            submitted = operation>=S.PROPERTIES_SET_OPERATION,
        )
        reply = only(S.take_replies!(m))
        @test reply.details.observed == operation && reply.lifecycle == R.Ready
        @test Hsm.current(m) === :Ready
    end
    S.submit!(m, S.Request(S.StopGroup(); payload = "science"))
    @test only(S.take_replies!(m)).outcome === :Failed && m.effect === nothing
    S.submit!(m, S.Request(S.Start()))
    sequence!(m, (S.RunGraphs, S.RunSources))
    S.take_replies!(m)
    for (operation, running) in
        ((S.STOP_GROUP_OPERATION, false), (S.START_GROUP_OPERATION, true))
        S.submit!(m, S.Request(operation; payload = "science"))
        @test m.effect.effect == S.RunGraphs("science", running)
        acknowledge!(m, (; group = "science", running))
        @test only(S.take_replies!(m)).outcome === :Group
        @test m.lifecycle == R.Running
    end
    S.submit!(m, S.Request(S.Reset()))
    @test only(S.take_replies!(m)).outcome === :Failed
    S.submit!(m, S.Request(S.Start()))
    @test only(S.take_replies!(m)).outcome === :Failed
    S.submit!(m, S.Request(S.Stop()))
    sequence!(m, (S.HoldSources, S.HoldGraphs))
    @test m.lifecycle == R.Ready
end

@testset "Single effect slot, exact correlation and stale completion fencing" begin
    m = ready()
    S.submit!(m, S.Request(S.Start(); token = 1))
    original = something(m.effect)
    S.submit!(m, S.Request(S.Stop(); token = 2))
    @test m.effect === original
    @test only(S.take_replies!(m)).outcome === :Failed
    for changed in (
        S.EffectTicket(
            original.session+1,
            original.epoch,
            original.serial,
            original.operation,
            original.origin,
            original.deadline,
            original.effect,
            original.target,
        ),
        S.EffectTicket(
            original.session,
            original.epoch+1,
            original.serial,
            original.operation,
            original.origin,
            original.deadline,
            original.effect,
            original.target,
        ),
        S.EffectTicket(
            original.session,
            original.epoch,
            original.serial+1,
            original.operation,
            original.origin,
            original.deadline,
            original.effect,
            original.target,
        ),
        S.EffectTicket(
            original.session,
            original.epoch,
            original.serial,
            original.operation+UInt32(1),
            original.origin,
            original.deadline,
            original.effect,
            original.target,
        ),
    )
        S.complete!(m, changed)
        @test m.effect === original
    end
    acknowledge!(m)
    next = m.effect
    S.complete!(m, original)
    S.fail!(m, original, "late failure")
    @test m.effect === next && m.failure === nothing
    S.submitted!(m, next)
    S.submit!(m, S.Request(S.Quit(); token = 3))
    @test S.take_cancelled!(m) === next
    @test S.take_cancelled!(m) === nothing
    cancelled_reply = only(S.take_replies!(m))
    @test cancelled_reply.token == 1 && cancelled_reply.unknown
    @test m.effect.effect === S.HoldSources() && m.effect.epoch > original.epoch
    replacement = m.effect
    S.complete!(m, next)
    @test m.effect === replacement
    sequence!(m, SHUTDOWN)
    @test only(S.take_replies!(m)).token == 3
end

@testset "Absolute deadlines distinguish no-effect refusal and unknown submission" begin
    clock = Clocks.CachedNanoClock(2_000_000_000)
    m = ready(; clock)
    S.submit!(
        m,
        S.Request(
            S.SetProperties();
            token = 1,
            deadline = 6 * SECOND,
            payload = ("science",),
        ),
    )
    ticket = m.effect
    @test ticket.deadline == 6 * SECOND
    Clocks.update!(clock, 5_999_999_999)
    S.tick!(m)
    @test m.effect === ticket
    Clocks.advance!(clock, 1)
    S.tick!(m)
    @test Hsm.current(m) === :Ready && m.failure === nothing
    @test !only(S.take_replies!(m)).unknown
    @test S.take_cancelled!(m) === ticket
    S.submit!(m, S.Request(S.SetParameter(); token = 2, payload = ("science",)))
    @test m.effect.deadline == 11 * SECOND
    S.submitted!(m, m.effect)
    Clocks.update!(clock, 11_000_000_000)
    S.tick!(m)
    @test m.lifecycle == R.Fault && m.deadline == 16 * SECOND
    @test S.take_cancelled!(m) !== nothing
    @test isempty(S.take_replies!(m))
    sequence!(m, (S.HoldSources, S.HoldGraphs, S.WithdrawLinks))
    @test only(S.take_replies!(m)).unknown
    @test S.fault_settled(m)

    m = ready(; clock = zero_clock())
    S.submit!(m, S.Request(S.Properties(); deadline = 2 * SECOND, payload = "science"))
    S.complete!(m, m.effect; at = 2 * SECOND)
    @test Hsm.current(m) === :Ready && m.failure === nothing
    @test only(S.take_replies!(m)).outcome === :Failed
end

@testset "Ndarray parameter effects keep original admission and deadline" begin
    controller = S.Identity(21, 22, 23, 24)
    format = NdArrayFormat(NdArray.F32_LE, (2,); layout = NdArray.ROW_MAJOR)
    data = R.ParameterNdArray(format, nothing, Float32[-0.0, 2.0])
    request = S.Request(S.SetParameterNdArray();
        token = 7, deadline = 2 * SECOND, payload = ("science", "reference", data), controller,
    )
    m = ready()
    S.submit!(m, request)
    ticket = m.effect
    @test ticket.deadline == 2 * SECOND
    @test ticket.operation == 17
    forwarded = ticket.effect.payload
    @test forwarded.controller.global_id == controller.global_id
    @test forwarded.controller.serial == controller.serial
    @test forwarded.controller.instance == controller.instance
    @test forwarded.parameter.data === data.data
    acknowledge!(m, :submission)
    @test Hsm.current(m) === :Ready
    @test only(S.take_replies!(m)).token == 7
    S.complete!(m, ticket)
    @test isempty(S.take_replies!(m))
end

@testset "Explicit effect parameter types survive ticket storage" begin
    parameter = first(R.parameter_ndarray_workload(1))
    controller = S.ControlCodec.ControllerIdentity(UInt32(21), UInt64(22), Int64(23))
    forwarded = S.ParameterSource.NdArrayParameter{R.ParameterNdArray}(
        "science", "reference", parameter, controller,
    )
    properties = Dict{String,R.RunnerScalar}("gain" => R.RunnerScalar(:int, Int32(3)))
    for effect in (
        S.SubmitParameter(forwarded),
        S.UpdateProperties{Tuple{String,Dict{String,<:R.RunnerScalar}}}(("science", properties)),
    )
        ticket = S.EffectTicket(1, 2, 3, 4, S.RunningOrigin(), 5, effect, nothing)
        @test ticket.effect === effect
    end
end

@testset "Only a timely ndarray refusal preserves an admitted session" begin
    controller = S.Identity(21, 22, 23, 24)
    format = NdArrayFormat(NdArray.F32_LE, (2,); layout = NdArray.ROW_MAJOR)
    parameter = R.ParameterNdArray(format, nothing, Float32[1, 2])
    request = S.Request(
        S.SetParameterNdArray(); token = 7, deadline = SECOND,
        payload = ("science", "reference", parameter), controller,
    )
    refusal = S.ParameterRefusal("parameter transfer rejected")
    for (admit, state) in ((ready, :Ready), (running, :Running))
        m = admit()
        S.submit!(m, request)
        acknowledge!(m, refusal)
        reply = only(S.take_replies!(m))
        @test reply.outcome === :Failed && reply.error == refusal.reason && !reply.unknown
        @test Hsm.current(m) === state && m.effect === nothing && !m.mutated
    end

    for failure in (:late_refusal, :unknown_submission)
        m = running()
        S.submit!(m, request)
        ticket = m.effect
        S.submitted!(m, ticket)
        if failure === :late_refusal
            S.complete!(m, ticket, refusal; at = ticket.deadline)
        else
            S.fail!(m, ticket, "parameter transfer outcome unknown"; submitted = false)
        end
        @test m.lifecycle === R.Fault
        sequence!(m, (S.HoldSources, S.HoldGraphs, S.WithdrawLinks))
        @test only(S.take_replies!(m)).unknown
    end
end

@testset "First fault, source-first compensation and explicit Quit recovery" begin
    m = running()
    S.submit!(m, S.Request(S.SetProperties(); token = 8, payload = "science"))
    S.submitted!(m, m.effect)
    before = m.effect
    S.required_lost!(m, "required sink lost")
    @test m.failure == "required sink lost" && m.lifecycle == R.Fault
    @test S.take_cancelled!(m) === before
    hold, deadline = m.effect, m.deadline
    S.required_lost!(m, "second loss")
    @test m.effect === hold && m.deadline == deadline && m.failure == "required sink lost"
    @test isempty(S.take_replies!(m))
    sequence!(m, (S.HoldSources,))
    S.fail!(m, m.effect, "graph hold failed"; submitted = true)
    @test m.effect.effect === S.WithdrawLinks()
    acknowledge!(m)
    @test S.fault_settled(m) && m.lifecycle == R.Fault
    @test only(S.take_replies!(m)).unknown
    @test m.cleanup_failure == "graph hold failed"
    S.submit!(m, S.Request(S.Quit(); token = 9))
    sequence!(m, SHUTDOWN)
    @test m.lifecycle == R.Offline && only(S.take_replies!(m)).outcome === :Quit

    m = running()
    S.required_lost!(m, "source disappeared")
    S.take_cancelled!(m)
    S.fail!(m, m.effect, "source Hold unknown"; submitted = true)
    @test Hsm.current(m.retirement) === :EmergencyDisconnect
    @test m.effect.effect === S.Disconnect()
    acknowledge!(m)
    @test m.lifecycle == R.Fault && m.effect === nothing

    m = S.Machine(101; clock = zero_clock())
    startup = m.effect
    S.submit!(m, S.Request(S.Quit(); token = 10))
    @test S.take_cancelled!(m) === startup
    sequence!(m, SHUTDOWN)
    @test m.lifecycle == R.Offline && only(S.take_replies!(m)).token == 10
end

@testset "Fault compensation follows each acknowledged or failed effect" begin
    effects = (S.HoldSources, S.HoldGraphs, S.WithdrawLinks)
    expiry_reasons = (
        "Fault source Hold expired; outcome unknown",
        "Fault graph Hold expired; outcome unknown",
        "Fault cleanup expired; outcome unknown",
    )
    for (index, effect) in enumerate(effects), outcome in (:complete, :failure, :tick, :late)
        clock = zero_clock()
        m = ready(; clock)
        S.required_lost!(m, "required Link lost")
        sequence!(m, effects[1:(index - 1)])
        ticket = something(m.effect)
        @test ticket.effect isa effect && Hsm.current(m) === :Fault
        @test Hsm.current(m.retirement) === :Recovering && !S.fault_settled(m)
        if outcome === :complete
            S.complete!(m, ticket)
            failure = nothing
        elseif outcome === :failure
            failure = "cleanup failed"
            S.fail!(m, ticket, failure; submitted = false)
        elseif outcome === :tick
            failure = "Fault cleanup expired; outcome unknown"
            Clocks.update!(clock, ticket.deadline)
            S.tick!(m)
        else
            failure = expiry_reasons[index]
            S.complete!(m, ticket; at = ticket.deadline)
        end
        @test m.failure == "required Link lost" && m.cleanup_failure == failure
        @test m.lifecycle === R.Fault && m.deadline == ticket.deadline
        @test S.take_cancelled!(m) === (outcome in (:tick, :late) ? ticket : nothing)
        @test S.take_cancelled!(m) === nothing
        replacement = m.effect
        if index == 1 && failure !== nothing
            @test Hsm.current(m) === :Fault && !S.fault_settled(m)
            @test Hsm.current(m.retirement) === :EmergencyDisconnect
            @test replacement.effect isa S.Disconnect && replacement.deadline == typemax(Int64)
        elseif index == 3
            @test S.fault_settled(m) && replacement === nothing
            @test Hsm.current(m) === :Fault && Hsm.current(m.retirement) === :Inactive
        else
            @test Hsm.current(m.retirement) === :Recovering && replacement.effect isa effects[index + 1]
            @test replacement.deadline == ticket.deadline
        end
        S.complete!(m, ticket)
        S.fail!(m, ticket, "stale cleanup failure")
        @test m.effect === replacement && m.cleanup_failure == failure
    end
end

@testset "Pre-effect validation does not fault and outboxes are bounded" begin
    m = running()
    S.submit!(m, S.Request(S.StopGroup(); token = 11, payload = "undeclared"))
    S.fail!(m, m.effect, "undeclared execution group"; submitted = false)
    @test m.lifecycle == R.Running && m.failure === nothing && m.effect === nothing
    @test !only(S.take_replies!(m)).unknown
    m = S.Machine(101; clock = zero_clock())
    ticket = m.effect
    S.submit!(m, S.Request(S.Start()))
    S.submit!(m, S.Request(S.Reset()))
    @test length(m.replies) == 2
    @test_throws ArgumentError S.submit!(m, S.Request(S.SetParameter()))
    @test m.effect === ticket && length(m.replies) == 2
    @test_throws ArgumentError S.Request(18)
    @test_throws ArgumentError S.Machine(0)
end

@testset "Only a timely source Hold can authorize fault cleanup" begin
    for failed_phase in (S.HoldSources, S.HoldGraphs, S.WithdrawLinks)
        clock = zero_clock()
        m = running(; clock)
        S.submit!(m, S.Request(S.SetProperties(); token = 70, payload = "science"))
        mutation = something(m.effect)
        S.submitted!(m, mutation)
        S.required_lost!(m, "required input Link removed")
        @test S.take_cancelled!(m) === mutation
        cleanup = (S.HoldSources, S.HoldGraphs, S.WithdrawLinks)
        sequence!(m, cleanup[1:(findfirst(==(failed_phase), cleanup)-1)])
        late = something(m.effect)
        @test late.effect isa failed_phase
        @test isempty(S.take_replies!(m))
        Clocks.update!(clock, late.deadline)
        S.complete!(m, late)
        @test S.take_cancelled!(m) === late

        if failed_phase === S.HoldSources
            @test m.effect.effect === S.Disconnect()
            acknowledge!(m)
        elseif failed_phase === S.HoldGraphs
            @test m.effect.effect === S.WithdrawLinks()
            S.tick!(m)
        end
        failed = only(S.take_replies!(m))
        @test failed.token == 70 && failed.unknown
        @test failed.error == "required input Link removed"
        @test failed.lifecycle == R.Fault && m.effect === nothing

        S.observe!(m, S.Observation((; loop_held = true), (; running = false)))
        S.submit!(m, S.Request(S.Groups(); token = 71))
        groups = only(S.take_replies!(m))
        @test groups.outcome === :Observed && groups.details.loop_held
        @test groups.lifecycle == R.Fault
        S.submit!(m, S.Request(S.StartGroup(); token = 72, payload = "loop"))
        refused = only(S.take_replies!(m))
        @test refused.outcome === :Failed && !refused.unknown && m.effect === nothing
    end
end

@testset "Emergency disconnect outlives the expired source-Hold budget" begin
    clock = Clocks.CachedNanoClock(0)
    m = running(; clock)
    S.required_lost!(m, "required source lost")
    held, deadline = m.effect, m.deadline
    Clocks.update!(clock, deadline)
    S.tick!(m)
    @test S.take_cancelled!(m) === held
    disconnect = m.effect
    @test disconnect.effect === S.Disconnect()
    @test !S.budgeted(disconnect.effect) && disconnect.deadline == typemax(Int64)
    @test Hsm.current(m.retirement) === :EmergencyDisconnect
    for _ = 1:3
        Clocks.advance!(clock, 5_000_000_000)
        S.tick!(m)
        S.required_lost!(m, "late required loss")
        S.complete!(m, held)
        S.fail!(m, held, "late source failure")
        @test m.effect === disconnect
        @test S.take_cancelled!(m) === nothing
    end
    S.complete!(m, disconnect)
    @test m.effect === nothing && S.fault_settled(m)
    S.complete!(m, disconnect)
    S.tick!(m)
    @test m.effect === nothing && m.failure == "required source lost"
end

@testset "Local Quit disconnects after an unsubmitted Hold expires" begin
    for cleanup in (:complete, :fail, :expire)
        clock = zero_clock()
        m = S.Machine(101; clock)
        S.submit!(m, S.Request(S.InspectWarmup(); controller = LAUNCHER))
        S.take_replies!(m)
        Hsm.dispatch!(
            m, :AdmissionControllerRemoved, (; id = LAUNCHER.global_id, LAUNCHER.serial)
        )
        S.take_cancelled!(m)
        first_hold = m.effect
        @test first_hold.effect === S.HoldSources()
        Clocks.update!(clock, m.deadline)
        S.tick!(m)
        @test S.take_cancelled!(m) === first_hold
        @test m.quit_failure.ticket === first_hold && !m.quit_failure.submitted
        sequence!(m, (S.HoldSources, S.HoldGraphs))
        @test m.effect.effect === S.WithdrawLinks()
        if cleanup === :complete
            acknowledge!(m)
        elseif cleanup === :fail
            S.fail!(m, m.effect, "Link withdrawal failed")
        else
            Clocks.update!(clock, m.deadline)
            S.tick!(m)
            S.take_cancelled!(m)
        end
        @test Hsm.current(m.retirement) === :EmergencyDisconnect
        @test m.effect !== nothing && m.effect.effect === S.Disconnect()
        if m.effect !== nothing
            acknowledge!(m)
            @test only(S.take_replies!(m)).outcome === :Failed
        end
    end
end

@testset "Quit budget starts at admission and respects the client's deadline" begin
    for client_deadline in (9SECOND, 5SECOND + SECOND ÷ 2)
        clock = zero_clock()
        m = running(; clock)
        request = S.Request(S.Quit(); token = 2, deadline = client_deadline)
        admitted_at = SECOND
        expected = min(client_deadline, admitted_at + S.SESSION_EFFECT_TIMEOUT_NS)
        S.submit!(m, request, admitted_at)
        @test Clocks.time_nanos(clock) == 0
        @test m.deadline == expected
        Clocks.update!(clock, 5SECOND + 1)
        tickets = sequence!(m, SHUTDOWN)
        @test all(ticket -> ticket.deadline == expected, tickets)
        @test only(S.take_replies!(m)).outcome === :Quit
        @test Hsm.current(m) === :Offline
    end
end

@testset "Only an admitted Quit can claim the shutdown request" begin
    m = S.Machine(101; clock = zero_clock())
    @test S.submit!(m, S.Request(S.Quit())) === true
    first_effect = m.effect
    @test S.submit!(m, S.Request(S.Quit())) === false
    @test m.effect === first_effect

    m = S.Machine(102; clock = zero_clock())
    @test S.submit!(m, S.Request(S.Quit(); token = 7)) === true
    first_effect = m.effect
    @test S.submit!(m, S.Request(S.Quit())) === false
    @test m.effect === first_effect
end

@testset "Direct events respect admitted modes during shutdown" begin
    for (setup, command, event) in (
        (ready, S.Start(), :StartRequested),
        (running, S.StartGroup(), :StartGroupRequested),
    )
        m = setup()
        lifecycle = m.lifecycle
        quit = S.Request(S.Quit(); token = 24)
        @test Hsm.dispatch!(m, :QuitRequested, (; request = quit, admitted_at = Int64(0))) ===
            Hsm.EventHandled
        cached = (; running = lifecycle === R.Running)
        S.observe!(m, S.Observation(nothing, cached))
        for effect in SHUTDOWN[1:(end - 1)]
            ticket = something(m.effect)
            @test ticket.effect isa effect
            @test Hsm.current(m) === Symbol(lifecycle) && m.lifecycle === lifecycle
            @test Hsm.current(m.retirement) === :ShuttingDown
            @test Hsm.dispatch!(m, event, S.Request(command; token = 25, payload = "science")) ===
                Hsm.EventHandled
            reply = only(S.take_replies!(m))
            @test (reply.token, reply.outcome, reply.lifecycle) == (25, :Failed, lifecycle)
            @test Hsm.dispatch!(m, :StatusRequested, S.Request(S.Status(); token = 26)) ===
                Hsm.EventHandled
            status = only(S.take_replies!(m))
            @test (status.token, status.outcome, status.lifecycle) == (26, :Observed, lifecycle)
            @test status.details === cached
            @test m.effect === ticket && S.take_cancelled!(m) === nothing
            acknowledge!(m)
        end
        @test Hsm.current(m) === :Offline && m.lifecycle === R.Offline
        @test Hsm.current(m.retirement) === :PublishingQuit
        sequence!(m, (S.PublishQuit,))
        @test Hsm.current(m.retirement) === :Inactive && !S.effect_pending(m)
        reply = only(S.take_replies!(m))
        @test (reply.token, reply.outcome, reply.lifecycle) == (24, :Quit, R.Offline)
    end
end

@testset "Unavailable direct command events preserve payload matching" begin
    m = S.Machine(101; clock = zero_clock())
    ticket = something(m.effect)
    @test Hsm.dispatch!(m, :StopRequested, S.Request(S.Start())) === Hsm.EventNotHandled
    @test Hsm.dispatch!(m, :StopRequested) === Hsm.EventNotHandled
    @test m.effect === ticket && isempty(S.take_replies!(m))

    m = ready()
    S.submit!(m, S.Request(S.Quit()))
    ticket = something(m.effect)
    @test Hsm.dispatch!(m, :PropertiesRequested, S.Request(S.Groups())) === Hsm.EventNotHandled
    @test Hsm.dispatch!(m, :PropertiesRequested) === Hsm.EventNotHandled
    @test m.effect === ticket && isempty(S.take_replies!(m))
end

@testset "Accepted Quit precedes publication fence and survives fence failure" begin
    for disposition in (:complete, :fail, :expire, :late_completion)
        clock = Clocks.CachedNanoClock(0)
        m = S.Machine(101; clock)
        S.submit!(m, S.Request(S.Quit(); token = 23))
        S.take_cancelled!(m)
        for effect in SHUTDOWN[1:(end-1)]
            @test Hsm.current(m) === :Configuring && m.lifecycle === R.Configuring
            @test Hsm.current(m.retirement) === :ShuttingDown && m.effect.effect isa effect
            retired = acknowledge!(m)
            successor = something(m.effect)
            S.complete!(m, retired)
            S.fail!(m, retired, "stale Quit receipt")
            @test m.effect === successor && m.quit_failure === nothing
        end
        @test m.lifecycle === R.Offline && Hsm.current(m) === :Offline
        @test Hsm.current(m.retirement) === :PublishingQuit
        reply = only(S.take_replies!(m))
        @test reply.outcome === :Quit && reply.details === true && !reply.unknown
        fence = m.effect
        @test fence.effect === S.PublishQuit() && fence.operation == S.QUIT_OPERATION
        serial, epoch = m.serial, m.epoch
        Hsm.dispatch!(m, :Boot)
        Hsm.dispatch!(m, :ReadyPublished)
        @test Hsm.current(m) === :Offline && m.lifecycle === R.Offline
        @test Hsm.current(m.retirement) === :PublishingQuit
        @test m.effect === fence && (m.serial, m.epoch) === (serial, epoch)
        @test isempty(S.take_replies!(m)) && S.take_cancelled!(m) === nothing
        S.submit!(m, S.Request(S.Quit(); token = 23))
        @test only(S.take_replies!(m)).outcome === :Failed
        @test m.effect === fence
        S.required_lost!(m, "expected owner disappearance")
        @test m.effect === fence && m.lifecycle == R.Offline
        S.observe!(m, S.Observation(nothing, (; closed = true)))
        S.submit!(m, S.Request(S.Status()))
        @test only(S.take_replies!(m)).lifecycle == R.Offline
        @test m.effect === fence
        if disposition === :complete
            S.complete!(m, fence)
        elseif disposition === :fail
            S.fail!(m, fence, "publication unavailable"; submitted = false)
        elseif disposition === :expire
            Clocks.update!(clock, 5_000_000_000)
            S.tick!(m)
            @test S.take_cancelled!(m) === fence
        else
            Clocks.update!(clock, fence.deadline)
            S.complete!(m, fence)
        end
        @test m.lifecycle == R.Offline &&
              Hsm.current(m) === :Offline &&
              Hsm.current(m.retirement) === :Inactive &&
              m.effect === nothing
        @test isempty(S.take_replies!(m)) && m.failure === nothing
        if disposition === :complete
            @test m.quit_failure === nothing
        else
            @test m.quit_failure.ticket === fence
            @test m.quit_failure.reason == m.cleanup_failure
            @test !m.quit_failure.submitted
        end
        S.complete!(m, fence)
        S.fail!(m, fence, "late publication failure")
        @test m.lifecycle == R.Offline && isempty(S.take_replies!(m))
    end
end

@testset "Signed nanosecond clocks and named protocol interfaces" begin
    clock = Clocks.CachedNanoClock(Int64(-2_000_000_000))
    m = S.Machine(101; clock)
    @test m.clock === clock
    @test m.deadline === Int64(298_000_000_000)
    @test m.lifecycle === R.Configuring
    @test m.effect.deadline === m.deadline
    @test S.AbstractOrigin === supertype(S.ReadyOrigin)
    @test S.AbstractCommand === supertype(S.Start)
    @test S.AbstractEffect === supertype(S.HoldSources)
    @test !isdefined(S, :Origin) && !isdefined(S, :Command) && !isdefined(S, :Effect)
    @test S.operation(S.InspectWarmup()) === PipeWireAORTC.SessionCodec.operation_id(
        PipeWireAORTC.SessionCodec.WarmupCommand(),
    )
    @test S.operation(S.Admit()) ===
          PipeWireAORTC.SessionCodec.operation_id(PipeWireAORTC.SessionCodec.AdmitCommand())
    @test S.operation(S.Start()) === R.operation_id(R.RunnerCommand(:session_start))
    @test S.Request(S.SESSION_START_OPERATION).command === S.Start()
    @test S.Request(S.Start(); deadline = Int64(-1)).deadline === Int64(-1)
    @test_throws TypeError S.Request(S.Start(); deadline = 1.0)
    @test_throws TypeError S.Request(S.Start(); deadline = UInt64(1))
    @test_throws TypeError S.Machine(101; clock = ()->0.0)
    @test_throws TypeError S.Machine(101; startup_timeout_ns = 300.0)
    ticket = m.effect
    @test_throws TypeError S.complete!(m, ticket; at = UInt64(1))
    @test m.effect === ticket
    @test_throws OverflowError S.Machine(
        101;
        clock = Clocks.CachedNanoClock(typemax(Int64)),
    )

    m = ready(; clock = Clocks.CachedNanoClock(Int64(-2_000_000_000)))
    S.submit!(m, S.Request(S.Properties(); deadline = Int64(-1), payload = "science"))
    @test m.deadline === Int64(-1)
    Clocks.update!(m.clock, Int64(-2))
    S.tick!(m)
    @test m.effect !== nothing
    Clocks.update!(m.clock, Int64(-1))
    S.tick!(m)
    @test m.lifecycle === R.Ready && m.failure === nothing
    @test only(S.take_replies!(m)).lifecycle === R.Ready
    S.take_cancelled!(m)
    epoch = m.epoch
    Clocks.update!(m.clock, typemax(Int64)-S.SESSION_EFFECT_TIMEOUT_NS+Int64(1))
    @test_throws OverflowError S.submit!(m, S.Request(S.Properties(); payload = "science"))
    @test m.effect === nothing && m.request === nothing && m.epoch == epoch
    @test m.lifecycle === R.Ready
end

@testset "Failed Quit preserves its first effect and supervises partially retired owners" begin
    for (step, trigger) in (
        (S.ShutdownOwners, :error),
        (S.ShutdownOwners, :tick),
        (S.ShutdownOwners, :late_completion),
        (S.ShutdownOwners, :required_loss),
        (S.RemoveControls, :error),
    )
        clock = zero_clock()
        m = running(; clock)
        S.required_lost!(m, "Required woofer Link removed")
        sequence!(m, (S.HoldSources, S.HoldGraphs, S.WithdrawLinks))
        @test S.fault_settled(m)

        Clocks.update!(clock, SECOND)
        S.submit!(m, S.Request(S.Quit(); token = 47, controller = LAUNCHER))
        index = findfirst(==(step), SHUTDOWN)
        sequence!(m, SHUTDOWN[1:(index-1)])
        failed = m.effect
        @test failed.effect isa step

        source_id, first_owner_id, second_owner_id = UInt32.((9, 10, 11))
        source_serial, first_owner_serial, second_owner_serial = UInt64.((275, 280, 290))
        objects = Dict(source_id => (; serial = source_serial))
        runtime = (;
            machine = m, objects,
            captured = Dict(
                source_id => objects[source_id],
                first_owner_id => (; serial = first_owner_serial),
                second_owner_id => (; serial = second_owner_serial),
            ),
            retired = Dict{UInt32,UInt64}(),
        )
        job = S.Job(failed, false)
        S.retire_object!(runtime, source_id)
        @test runtime.retired[source_id] == source_serial
        @test !haskey(runtime.captured, source_id)

        if step === S.ShutdownOwners
            S.quit_target!(
                runtime, job, :bootstrap, "source bootstrap", first_owner_id;
                pid = 325, instance = 60,
            )
            S.submitted!(m, failed)
            S.quit_acknowledge!(runtime, job)
            S.quit_target!(
                runtime, job, :bootstrap, "parameter bootstrap", second_owner_id;
                pid = 326, instance = 70,
            )
            S.submitted!(m, failed)
        else
            S.quit_target!(
                runtime, job, :retired_global, "registry withdrawal", source_id;
                serial = source_serial,
            )
        end

        reason = if trigger === :error
            message = step === S.RemoveControls ? "inventory unavailable" : "bootstrap rejected"
            S.fail!(m, failed, message; submitted = false)
            message
        elseif trigger === :required_loss
            message = "remote core incarnation changed"
            S.required_lost!(m, message)
            message
        else
            Clocks.update!(clock, failed.deadline)
            trigger === :tick ? S.tick!(m) : S.complete!(m, failed)
            "Session effect expired"
        end
        @test m.lifecycle == R.Fault && Hsm.current(m.retirement) === :EmergencyDisconnect
        disconnect = m.effect
        @test disconnect.effect === S.Disconnect()
        @test disconnect.deadline == typemax(Int64)
        @test m.failure == "Required woofer Link removed"
        first = m.quit_failure
        @test first.ticket === failed && first.reason == reason
        @test first.admitted_at == SECOND && first.failed_at == Clocks.time_nanos(clock)
        @test first.ticket.deadline == SECOND + S.SESSION_EFFECT_TIMEOUT_NS
        @test first.submitted == (step === S.ShutdownOwners)
        if step === S.ShutdownOwners
            source, parameter = first.targets
            @test source.target.serial == first_owner_serial
            @test source.submitted && source.acknowledged
            @test parameter.target.name == "parameter bootstrap"
            @test parameter.target.id == second_owner_id
            @test parameter.target.serial == second_owner_serial
            @test parameter.target.pid == UInt32(326) && parameter.target.instance == 70
            @test parameter.submitted && !parameter.acknowledged
        else
            @test only(first.targets).target.serial == source_serial
        end
        S.take_cancelled!(m)
        S.quit_acknowledge!(runtime, job)
        S.fail!(m, failed, "stale error")
        S.submit!(m, S.Request(S.Quit(); token = 48, controller = LAUNCHER))
        @test only(S.take_replies!(m)).outcome === :Failed
        @test m.effect === disconnect && m.quit_failure === first
        S.fail!(m, disconnect, "supervised transport close failed")
        reply = only(S.take_replies!(m))
        @test reply.token == 47 && reply.outcome === :Failed && reply.unknown
        @test occursin(string(nameof(step)), reply.error)
        @test occursin(reason, reply.error)
        @test m.failure == "Required woofer Link removed"
        @test m.quit_failure === first
        @test m.quit_cleanup_failure == "supervised transport close failed"
    end
end

@testset "An unsubmitted Quit Hold still checks the exact source identity" begin
    m = running()
    S.submit!(m, S.Request(S.Quit(); token = 53, controller = LAUNCHER))
    first_hold = m.effect
    source_id = UInt64(9)
    source = S.SourceControlBinding(source_id, UInt32(21), Int64(52), nothing)
    runtime = (;
        sources = [source], machine = m, captured = Dict{UInt32,S.Captured}(),
    )
    job = S.Job(first_hold, false)
    err = try
        S.perform!(runtime, job, first_hold.effect)
        nothing
    catch failure
        failure
    end
    @test err == ArgumentError("object is not captured")
    S.fail!(m, first_hold, sprint(showerror, err); submitted = false)
    first = m.quit_failure
    @test first.ticket === first_hold && !first.submitted
    @test only(first.targets).target.instance == source.instance
    @test m.effect.effect === S.HoldSources()
    @test Hsm.current(m) === :Fault && Hsm.current(m.retirement) === :Recovering
    @test_throws ArgumentError S.perform!(runtime, S.Job(m.effect, false), m.effect.effect)
    S.fail!(m, m.effect, "source identity was lost"; submitted = false)
    @test m.effect.effect === S.Disconnect()
    @test m.quit_failure === first
    @test m.quit_cleanup_failure == "source identity was lost"
end

@testset "A submitted Quit Hold is never repeated after expiry" begin
    m = running()
    S.submit!(m, S.Request(S.Quit(); token = 54, controller = LAUNCHER))
    first_hold = m.effect
    S.submitted!(m, first_hold)
    Clocks.update!(m.clock, m.deadline)
    S.tick!(m)
    @test S.take_cancelled!(m) === first_hold
    @test m.quit_failure.ticket === first_hold && m.quit_failure.submitted
    @test m.effect.effect === S.Disconnect()
    @test m.fault_unknown
end

mutable struct QuitReportSession{M}
    machine::M
    reported_quit_failure::UInt64
end

@testset "Quit from a settled fault reports the first graph that failed to hold" begin
    m = running()
    S.required_lost!(m, "required graph Link removed")
    sequence!(m, (S.HoldSources, S.HoldGraphs, S.WithdrawLinks))
    @test S.fault_settled(m)
    S.submit!(m, S.Request(S.Quit(); token = 69, controller = LAUNCHER))
    sequence!(m, (S.HoldSources,))
    ticket = m.effect
    @test ticket.effect isa S.HoldGraphs

    # Both owners are gone. Best-effort graph Hold still attempts both names.
    graphs = Dict("left" => UInt64(41), "right" => UInt64(42))
    runtime = (;
        machine = m, graphs, declared_links = (), objects = Dict{UInt32,S.Object}(),
        configuration = Dict("node.pids" => Dict("left" => 151, "right" => 152)),
        captured = Dict(
            UInt32(41) => (; serial = UInt64(101)), UInt32(42) => (; serial = UInt64(102))
        ),
    )
    err = try
        S.perform!(runtime, S.Job(ticket, false), ticket.effect)
        nothing
    catch failure
        failure
    end
    @test err == ArgumentError("required object is absent")
    S.fail!(m, ticket, sprint(showerror, err))
    attempts = m.quit_failure.targets
    @test [attempt.target.name for attempt in attempts] == ["left", "right"]
    @test [attempt.target.serial for attempt in attempts] == [101, 102]
    @test all(attempt -> !attempt.submitted && !attempt.acknowledged, attempts)
    @test occursin(
        "for graph left (id=41, serial=101, pid=151", S.quit_failure_message(m.quit_failure)
    )
    @test m.failure == "required graph Link removed"
    session = QuitReportSession(m, UInt64(0))
    @test_logs (:error, "Session Quit effect failed") (:error, "Session Quit effect target") S.report_quit_failure!(session)
    @test_logs S.report_quit_failure!(session)
end
end

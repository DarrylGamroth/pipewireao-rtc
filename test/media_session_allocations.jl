module MediaSessionAllocationTests

using Test, PipeWireAORTC
import Clocks, Hsm
using PipeWireAO: NdArray, NdArrayFormat

const S = PipeWireAORTC.MediaSession
const R = PipeWireAORTC.RunnerCodec
const CONTROLLER = S.Identity(11, 12, 13, 14)
const PAYLOAD_CONTROLLER = S.Identity(1109, 51_021, 4_000_000_013, 1307)
const STOP_REQUEST = S.Request(S.Stop(); token = 20, payload = (), controller = CONTROLLER)

installed_machine() = S.Machine(101; clock = Clocks.CachedNanoClock(Int64(0)), installed = true)
launcher_machine() = S.Machine(101; clock = Clocks.CachedNanoClock(Int64(0)))

function owner_complete!(machine, ticket, result)
    event = S.EffectCompleted(ticket, result, Clocks.time_nanos(machine.clock))
    return S.complete!(machine, event)
end

function prepare!(machine)
    for _ in 1:9
        ticket = S.current_effect(machine)
        S.submitted!(machine, ticket)
        owner_complete!(machine, ticket, nothing)
    end
    @assert machine.lifecycle === R.Configuring && Hsm.current(machine) === :AwaitingAdmission
    return nothing
end

function admit_installed!(machine)
    ticket = S.current_effect(machine)
    @assert ticket.effect isa S.VerifyAdmission
    owner_complete!(machine, ticket, nothing)
    @assert Hsm.current(machine) === :Ready && machine.lifecycle === R.Ready
    @assert !S.effect_pending(machine) && length(machine.replies) == 0
    return nothing
end

function launcher_request!(machine, request, lifecycle)
    S.submit!(machine, request)
    @assert length(machine.replies) == 1
    S.foreach_reply!(machine) do reply
        @assert reply isa S.Reply{Bool} && reply.details
        @assert reply.token == request.token && reply.operation == S.operation(request)
        @assert reply.outcome === :Warmup && reply.lifecycle === lifecycle
    end
    return nothing
end

function launcher_ready!(machine, warmup, admit)
    launcher_request!(machine, warmup, R.Configuring)
    launcher_request!(machine, admit, R.Ready)
    @assert machine.lifecycle === R.Ready && !S.effect_pending(machine)
    return nothing
end

allocations(stats) = (stats.bytes, Base.gc_alloc_count(stats.gcstats))

function measure_installed_startup()
    machine = installed_machine()
    preparation = @timed prepare!(machine)
    admission = @timed admit_installed!(machine)
    return allocations(preparation), allocations(admission)
end

function measure_launcher_startup(warmup, admit)
    machine = launcher_machine()
    preparation = @timed prepare!(machine)
    admission = @timed launcher_ready!(machine, warmup, admit)
    return allocations(preparation), allocations(admission)
end

@testset "Warmed installed and launcher startup allocate zero bytes" begin
    # Measure owner-side dispatch and typed delivery after native I/O.
    measure_installed_startup()
    @test measure_installed_startup() == ((0, 0), (0, 0))
    warmup = S.Request(S.InspectWarmup(); token = 1, controller = CONTROLLER)
    admit = S.Request(S.Admit(); token = 2, controller = CONTROLLER)
    measure_launcher_startup(warmup, admit)
    @test measure_launcher_startup(warmup, admit) == ((0, 0), (0, 0))
end

function check_cached!(machine, request, expected, lifecycle = R.Configuring)
    S.submit!(machine, request)
    @assert length(machine.replies) == 1
    S.foreach_reply!(machine) do reply
        @assert reply.token == request.token && reply.operation == S.operation(request)
        @assert reply.lifecycle === lifecycle && reply.outcome === :Observed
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

function ready_machine(; installed = true)
    machine = installed ? installed_machine() : launcher_machine()
    prepare!(machine)
    if installed
        admit_installed!(machine)
    else
        warmup = S.Request(S.InspectWarmup(); token = 1, controller = CONTROLLER)
        admit = S.Request(S.Admit(); token = 2, controller = CONTROLLER)
        launcher_ready!(machine, warmup, admit)
    end
    return machine
end

function running_machine(; installed = true)
    machine = ready_machine(; installed)
    S.submit!(machine, S.Request(S.Start()))
    owner_complete!(machine, S.current_effect(machine), nothing)
    owner_complete!(machine, S.current_effect(machine), nothing)
    @assert Hsm.current(machine) === :Running
    S.foreach_reply!(identity, machine)
    return machine
end

function check_busy_replies!(machine, status, properties, cached, lifecycle)
    check_cached!(machine, status, cached, lifecycle)
    S.submit!(machine, properties)
    @assert length(machine.replies) == 1
    S.foreach_reply!(machine) do reply
        @assert reply.token == properties.token && reply.lifecycle === lifecycle
        @assert reply.outcome === :Failed && reply.error == "Operation is not admitted in this state"
    end
    return nothing
end

@testset "Admitted modes answer cached Status and reject a busy command without allocation" begin
    for (setup, mode) in ((ready_machine, R.Ready), (running_machine, R.Running))
        machine = setup()
        cached = S.status_details((; links = ()), running = mode === R.Running)
        S.observe!(machine, S.Observation(nothing, cached))
        S.submit!(machine, S.Request(S.Groups(); token = 10))
        query = S.current_effect(machine)
        @test query.effect isa S.QueryGroups
        status = S.Request(S.Status(); token = 11)
        properties = S.Request(S.Properties(); token = 12, payload = "science")
        check_busy_replies!(machine, status, properties, cached, mode)
        @test allocations(@timed check_busy_replies!(machine, status, properties, cached, mode)) == (0, 0)
        @test S.current_effect(machine) === query
    end
end

function measure_group_supersession(command, submitted)
    machine = running_machine()
    group_request = S.Request(command; token = 10, payload = "science")
    S.submit!(machine, group_request)
    group = S.current_effect(machine)
    submitted && S.submitted!(machine, group)
    stop = STOP_REQUEST
    submission = @timed S.submit!(machine, stop)
    @assert S.take_cancelled!(machine) === group
    @assert S.current_effect(machine).operation == S.SESSION_STOP_OPERATION
    S.foreach_reply!(machine) do reply
        @assert reply.token == group_request.token
        @assert reply.outcome === :Failed && reply.unknown == submitted
    end
    return allocations(submission)
end

function measure_quit_acceptance()
    machine = running_machine()
    request = S.Request(S.Quit())
    admission = @timed S.submit!(machine, request)
    @assert admission.value === true
    hold = S.current_effect(machine)
    duplicate = @timed S.submit!(machine, request)
    @assert duplicate.value === false
    @assert S.current_effect(machine) === hold
    return allocations(admission), allocations(duplicate)
end

@testset "Warmed Stop supersession and Quit acceptance" begin
    for command in (S.StartGroup(), S.StopGroup()), submitted in (false, true)
        measure_group_supersession(command, submitted)
        @test measure_group_supersession(command, submitted) == (0, 0)
    end
    measure_quit_acceptance()
    @test measure_quit_acceptance() == ((0, 0), (0, 0))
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

function stop_success(make_machine)
    machine = make_machine()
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

function stop_failure(make_machine, graphs; submitted, source_submitted = false)
    machine = make_machine()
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

function stop_required_loss(graphs)
    machine = running_machine()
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
    for make_machine in (ready_machine, running_machine)
        stop_success(make_machine)
        @test stop_success(make_machine) == (0, 0, 0, 0, 0, 0, 0)
    end
    for make_machine in (ready_machine, running_machine), graphs in (false, true),
            submitted in (false, true)
        stop_failure(make_machine, graphs; submitted)
        @test stop_failure(make_machine, graphs; submitted) == (0, 0)
    end
    stop_failure(running_machine, true; submitted = false, source_submitted = true)
    @test stop_failure(running_machine, true; submitted = false, source_submitted = true) == (0, 0)
    for graphs in (false, true)
        stop_required_loss(graphs)
        @test stop_required_loss(graphs) == (0, 0)
    end
end

function check_completion(request, result)
    machine = running_machine()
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

function check_quit_roundtrip!(machine, request)
    S.submit!(machine, request)
    for expected in (
        S.HoldSources, S.HoldGraphs, S.ShutdownGraphOwners, S.WithdrawLinks,
        S.ShutdownSources, S.ShutdownOwners, S.RemoveControls,
    )
        ticket = S.current_effect(machine)
        @assert ticket.effect isa expected && length(machine.replies) == 0
        S.submitted!(machine, ticket)
        owner_complete!(machine, ticket, nothing)
    end
    fence = S.current_effect(machine)
    @assert fence.effect isa S.PublishQuit && length(machine.replies) == 1
    @assert Hsm.current(machine) === :Offline
    @assert Hsm.current(machine.retirement) === :PublishingQuit
    S.foreach_reply!(machine) do reply
        @assert reply.token == request.token && reply.operation == S.operation(request)
        @assert reply.outcome === :Quit && reply.details === true
        @assert reply.lifecycle === R.Offline
        @assert reply.error === nothing && !reply.unknown
    end
    S.submitted!(machine, fence)
    owner_complete!(machine, fence, nothing)
    @assert Hsm.current(machine.retirement) === :Inactive && !S.effect_pending(machine)
    @assert length(machine.replies) == 0
    return nothing
end

function quit_roundtrip_allocations(machine, request)
    return allocations(@timed check_quit_roundtrip!(machine, request))
end

@testset "Ordinary completion and Quit reply delivery allocate zero bytes" begin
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
        check_completion(request, result)
        @test check_completion(request, result) == 0
    end
    request = S.Request(S.Quit(); token = 92, controller = CONTROLLER)
    for setup in (ready_machine, running_machine), installed in (false, true)
        quit_roundtrip_allocations(setup(; installed), request)
        @test quit_roundtrip_allocations(setup(; installed), request) == (0, 0)
    end
end

function check_payload_ticket(ticket, request, serial, epoch, session)
    @assert ticket.session == session && ticket.epoch == epoch && ticket.serial == serial
    @assert ticket.operation == S.operation(request) && ticket.deadline == request.deadline
    @assert ticket.origin isa S.RunningOrigin && ticket.target === nothing
    return nothing
end

function check_payload_effect(expected::Ref{E}, effect) where {E}
    @assert (effect::E) === expected[]
    return true
end

function payload_request(command, payload)
    return S.Request(
        command; token = 30, deadline = Int64(2_000_000_000), payload,
        controller = PAYLOAD_CONTROLLER,
    )
end

function payload_command!(
    machine, request, expected, result, outcome, submitted, reply_seen,
)
    serial, epoch = machine.serial + 1, machine.epoch + 1
    S.submit!(machine, request)
    @assert Hsm.current(machine) === :Running && machine.lifecycle === R.Running
    @assert S.effect_pending(machine) && !machine.mutated
    @assert length(machine.replies) == 0
    ticket = S.current_effect(machine)
    check_payload_ticket(ticket, request, serial, epoch, machine.session)
    @assert S.with_effect(check_payload_effect, machine, expected)
    if submitted
        S.submitted!(machine, ticket)
        @assert machine.mutated && S.current_effect(machine) === ticket
        @assert length(machine.replies) == 0
    end
    owner_complete!(machine, ticket, result)
    @assert Hsm.current(machine) === :Running && !S.effect_pending(machine)
    @assert length(machine.replies) == 1
    details = result isa S.ParameterRefusal ? nothing : result
    error = result isa S.ParameterRefusal ? result.reason : nothing
    @assert error === nothing || !machine.mutated
    S.foreach_reply!(machine) do reply
        @assert reply isa S.Reply{typeof(details)} && reply.details === details
        @assert reply.token == request.token && reply.operation == ticket.operation
        @assert reply.outcome === outcome && reply.lifecycle === R.Running
        @assert reply.error === error && !reply.unknown
        @assert !reply_seen[]
        reply_seen[] = true
    end
    @assert reply_seen[] && length(machine.replies) == 0
    return ticket
end

function measure_payload_command(
    installed, command, payload, expected, result, outcome, submitted,
)
    machine = running_machine(; installed)
    request = payload_request(command, payload)
    serial, epoch = machine.serial + 1, machine.epoch + 1
    oracle = Ref(expected)
    reply_seen = Ref(false)
    measurement = @timed payload_command!(
        machine, request, oracle, result, outcome, submitted, reply_seen,
    )

    # Keep the adapter's receipt alive across publication of another effect.
    ticket = measurement.value
    next_request = S.Request(S.StartGroup(); token = request.token + 1, payload = "later")
    S.submit!(machine, next_request)
    next_ticket = S.current_effect(machine)
    @assert next_ticket.serial == serial + 1
    @assert next_ticket.effect === S.RunGraphs("later", true)
    check_payload_ticket(ticket, request, serial, epoch, machine.session)
    check_payload_effect(oracle, ticket.effect)
    owner_complete!(machine, ticket, result)
    @assert S.current_effect(machine) === next_ticket && length(machine.replies) == 0
    return allocations(measurement)
end

function measure_job_effect(job, expected)
    measurement = @timed S.with_effect(check_payload_effect, job, expected)
    @assert measurement.value
    return measurement.bytes, Base.gc_alloc_count(measurement.gcstats)
end

@testset "Warmed payload commands allocate zero bytes" begin
    graph, group, algorithm, inlet = "reconstructor", "science", "correction", "reference"
    properties = Dict{String,R.RunnerScalar}(
        "correction:gain" => R.RunnerScalar(:int, Int32(1)),
    )
    typed_properties = Dict{String,R.RunnerScalar{Int32}}(
        "correction:gain" => R.RunnerScalar(:int, Int32(1)),
    )
    path_parameter = (graph, inlet, "F32_LE", UInt32[2], "reference/1", "/tmp/ref.f32")
    format = NdArrayFormat(NdArray.F32_LE, (2,); layout = NdArray.ROW_MAJOR)
    ndarray = R.ParameterNdArray(format, "reference/1", Float32[-0.0, 2.0])
    stream_format = NdArrayFormat(NdArray.F32_LE, (2, 3, 4); layout = NdArray.ROW_MAJOR)
    stream = R.ParameterStream(UInt32(31), UInt64(32), UInt32(33), UInt64(34))
    streamed = R.ParameterNdArray(stream_format, "reference/1", stream)
    controller = PipeWireAORTC.ControlCodec.ControllerIdentity(
        PAYLOAD_CONTROLLER.global_id, PAYLOAD_CONTROLLER.serial,
        Int64(PAYLOAD_CONTROLLER.instance),
    )
    ndarray_effect = S.SubmitParameter(
        S.ParameterSource.NdArrayParameter(graph, inlet, ndarray, controller),
    )
    stream_effect = S.SubmitParameter(
        S.ParameterSource.NdArrayParameter(graph, inlet, streamed, controller),
    )

    # The effect adapter owns these PODs before it delivers its completion.
    pod, policy_struct = S.PolicyPod, S.policy_struct
    group_started = pod(S.PolicySPA.Id(UInt32(R.GroupRunning)))
    group_stopped = pod(S.PolicySPA.Id(UInt32(R.Stopped)))
    started = policy_struct(pod(group), group_started, group_started)
    stopped = policy_struct(pod(group), group_stopped, group_stopped)
    property_row = pod(policy_struct(pod("correction:gain"), pod(Int32(1))))
    properties_observed = policy_struct(pod(graph), pod(S.PolicySPA.Struct([property_row])))
    generation_row = policy_struct(pod(algorithm), pod(Int64(3)), pod(Int64(3)))
    property_generation = policy_struct(
        pod(graph), pod(algorithm), pod(Int64(3)), pod(Int64(3)),
    )
    parameter_generation = policy_struct(
        pod(graph), pod(algorithm), pod(Int64(9)), pod(Int64(8)),
    )
    properties_updated = policy_struct(
        pod(graph), pod(S.PolicySPA.Struct([pod(generation_row)])), pod(true),
    )
    parameter_submitted = policy_struct(pod(graph), pod(inlet), pod(nothing), pod(false))

    for (command, payload, effect, result, outcome, submitted) in (
        (S.StartGroup(), group, S.RunGraphs(group, true), started, :Group, true),
        (S.StopGroup(), group, S.RunGraphs(group, false), stopped, :Group, true),
        (
            S.Properties(), (graph,), S.QueryProperties((graph,)),
            properties_observed, :Observed, false,
        ),
        (
            S.PropertyGeneration(), (graph, algorithm),
            S.QueryPropertyGeneration((graph, algorithm)),
            property_generation, :Observed, false,
        ),
        (
            S.ParameterGeneration(), (graph, algorithm),
            S.QueryParameterGeneration((graph, algorithm)),
            parameter_generation, :Observed, false,
        ),
        (
            S.SetProperties(), (graph, properties), S.UpdateProperties((graph, properties)),
            properties_updated, :Updated, true,
        ),
        (
            S.SetProperties(), (graph, typed_properties),
            S.UpdateProperties((graph, typed_properties)),
            properties_updated, :Updated, true,
        ),
        (
            S.SetParameter(), path_parameter, S.SubmitParameter(path_parameter),
            parameter_submitted, :Updated, true,
        ),
        (
            S.SetParameterNdArray(), (graph, inlet, ndarray), ndarray_effect,
            parameter_submitted, :Updated, true,
        ),
        (
            S.SetParameterNdArray(), (graph, inlet, streamed), stream_effect,
            parameter_submitted, :Updated, true,
        ),
        (
            S.SetParameterNdArray(), (graph, inlet, ndarray), ndarray_effect,
            S.ParameterRefusal("parameter transfer rejected"), :Failed, true,
        ),
    )
        label = if command isa S.SetParameterNdArray
            "$(length(payload[3].format.shape))D $outcome"
        elseif command isa S.SetProperties && payload[2] isa typeof(typed_properties)
            "concrete scalars $outcome"
        else
            string(outcome)
        end
        @testset "$(nameof(typeof(command))) $label $route" for
                (route, installed) in (("launcher", false), ("installed", true))
            measure_payload_command(
                installed, command, payload, effect, result, outcome, submitted,
            )
            bytes, allocations = measure_payload_command(
                installed, command, payload, effect, result, outcome, submitted,
            )
            @test (bytes, allocations) == (0, 0)
        end
    end

    @testset "A cancelled ndarray job retains its effect" begin
        machine = running_machine()
        request = payload_request(S.SetParameterNdArray(), (graph, inlet, streamed))
        serial, epoch = machine.serial + 1, machine.epoch + 1
        S.submit!(machine, request)
        ticket = S.current_effect(machine)
        job = S.Job(ticket, false)
        S.submitted!(machine, ticket)

        S.submit!(machine, S.Request(S.Quit(); token = request.token + 1))
        @test S.take_cancelled!(machine) === ticket
        @test S.take_cancelled!(machine) === nothing
        S.cancel_job!(job)
        replacement = S.current_effect(machine)
        @test replacement.operation == S.QUIT_OPERATION && replacement.epoch > epoch
        @test job.cancelled && job.ticket === ticket
        check_payload_ticket(job.ticket, request, serial, epoch, machine.session)
        @test :effect in propertynames(job.ticket)
        @test ticket.effect === stream_effect

        expected = Ref(stream_effect)
        measure_job_effect(job, expected)
        @test measure_job_effect(job, expected) == (0, 0)
        @test length(machine.replies) == 1
        S.complete!(machine, job.ticket, parameter_submitted)
        @test S.current_effect(machine) === replacement && length(machine.replies) == 1
        S.foreach_reply!(machine) do reply
            @test reply.token == request.token && reply.operation == S.operation(request)
            @test reply.outcome === :Failed && reply.unknown
            @test reply.error == "Cancelled by shutdown"
        end
    end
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

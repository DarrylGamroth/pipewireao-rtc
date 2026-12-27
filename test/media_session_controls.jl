using Test
using PipeWireAORTC
using PipeWireAO

module MediaSessionControlsTests
using Test, PipeWireAO
import Clocks
import PipeWireAORTC:
    ControlCodec,
    ControlClient,
    OwnerBootstrapCodec,
    AcquisitionLifecycleCodec,
    RunnerCodec,
    SourceControl,
    ParameterSource,
    DeploymentConfiguration
import PipeWireAORTC.CorrectionRecovery as CR
import PipeWireAORTC.MediaSession as Session
import PipeWireAORTC.MediaSession:
    AbstractOrigin, ReadyOrigin, RunningOrigin, ParameterRefusal
include(joinpath(@__DIR__, "..", "src", "media_session", "controls.jl"))
include(joinpath(@__DIR__, "..", "src", "media_session", "correction.jl"))
const SPA = PipeWireAO.SPA
const CC = ControlCodec
const BC = OwnerBootstrapCodec
const AC = AcquisitionLifecycleCodec
const Runner = RunnerCodec
const Envelope = ControlCodec
include("helpers/correction_recovery_transport.jl")

const IDENTITY = CC.ControllerIdentity(UInt32(7), UInt64(11), Int64(13))
struct Group
    nodes::Vector{String}
    members::Vector{String}
    running::Bool
end
mutable struct Runtime{C,P,K<:Clocks.AbstractNanoClock}
    configuration::C
    declared_links::Vector{DeploymentConfiguration.LinkDeclaration}
    parameters::P
    controller::CC.ControllerIdentity
    token::Int64
    graphs::Dict{String,UInt64}
    groups::Dict{String,Group}
    machine::NamedTuple{(:lifecycle,),Tuple{RunnerCodec.Lifecycle}}
    properties::Dict{String,String}
    records::Vector{Vector{Pod}}
    index::Int
    submitted::Vector{Pod}
    mutations::Int
    queries::Int
    clock::K
    identity_valid::Bool
    send_failure::Bool
end
function Runtime(
    records;
    configuration = Dict{String,String}(),
    parameters = nothing,
    lifecycle = RunnerCodec.Running,
    clock::Clocks.AbstractNanoClock = Clocks.CachedNanoClock(
        Clocks.time_nanos(Clocks.SystemNanoClock())
    ),
    properties = Dict(
        "pipewireao.rtc-control.protocol" => ControlClient.PROTOCOL,
        "pipewireao.rtc-control.profile" => ControlClient.profile_name(BC.PROFILE),
        "pipewireao.rtc-control.instance" => "17",
        "pipewireao.rtc-control.owner-pid" => "19",
    ),
)
    Runtime(
        configuration,
        DeploymentConfiguration.session_links(get(configuration, "session", Dict())),
        parameters,
        IDENTITY,
        Int64(0),
        Dict("graph" => UInt64(1)),
        Dict("loop" => Group(["graph"], String[], true)),
        (lifecycle = lifecycle,),
        properties,
        records,
        0,
        Pod[],
        0,
        0,
        clock,
        true,
        false,
    )
end
now(runtime::Runtime)::Int64 = Clocks.time_nanos(runtime.clock)
capture!(runtime::Runtime, handle) = nothing
assert_identity!(runtime::Runtime, handle) =
    runtime.identity_valid ? nothing : throw(ArgumentError("incarnation changed"))
property(runtime::Runtime, handle, key) = get(runtime.properties, key, nothing)
function enumerate!(runtime::Runtime, job, handle, param)
    runtime.index += 1
    return runtime.records[min(runtime.index, length(runtime.records))]
end
function setparam!(
    runtime::Runtime, job, handle, param, pod, deadline = job.ticket.deadline
)
    now(runtime) < deadline <= job.ticket.deadline ||
        throw(ArgumentError("invalid fixture write deadline"))
    runtime.mutations += 1
    push!(runtime.submitted, pod)
    runtime.send_failure && throw(ErrorException("native send failed"))
end
function queryparam!(runtime::Runtime, job, handle, param, pod)
    runtime.queries += 1
    push!(runtime.submitted, pod)
    runtime.send_failure && throw(ErrorException("native send failed"))
end
synchronize!(runtime::Runtime, job) = nothing
function await_condition!(f, runtime::Runtime, job)
    for _ in 1:20
        now(runtime) < job.ticket.deadline ||
            throw(ControlClient.UnknownOutcome("absolute deadline expired"))
        value = f()
        value === nothing || value === false || return value
        Clocks.advance!(runtime.clock, Int64(1_000_000))
    end
    throw(ErrorException("test operation failed to finish"))
end
job(runtime; origin = RunningOrigin()) = (
    ticket = (
        deadline = Base.Checked.checked_add(now(runtime), Int64(5_000_000_000)),
        origin = origin,
    ),
)
function capability(
    profile = BC.PROFILE; state = UInt32(2), token = Int64(0), registered = true
)
    names = ControlClient.capability_names(profile)
    rows =
        registered ?
        Pod[Pod(
            policy_struct(
                Pod(SPA.Id(IDENTITY.global_id)),
                Pod(reinterpret(Int64, IDENTITY.serial)),
                Pod(IDENTITY.instance),
            ),
        )] : Pod[]
    values = Pod[
        Pod(Int32(1)),
        Pod(Int64(17)),
        Pod(SPA.Id(UInt32(19))),
        Pod(SPA.Id(state)),
        Pod(token),
        Pod(SPA.Struct(rows)),
    ]
    Pod(
        PipeWireAO.props_param(SPA.Props([names[i] => values[i] for i in eachindex(names)]))
    )
end
# The same numeric Node ID can be assigned to the successor before admission.
mutable struct BootstrapRegistry
    controller::CC.ControllerIdentity
    serials::Vector{UInt64}
    records::Vector{Vector{Pod}}
    reads::Int
end
function Session.find_object(
    registry::BootstrapRegistry, name::AbstractString, pid::Integer
)
    serial = registry.serials[min(registry.reads + 1, end)]
    return (; id = UInt32(8), serial, removed = false)
end
function Session._enumerate_object!(registry::BootstrapRegistry, job, object, param)
    registry.reads += 1
    return registry.records[min(registry.reads, end)]
end
Session.registry_serial(registry::BootstrapRegistry, id) =
    registry.serials[min(registry.reads + 1, end)]
function Session.await_condition!(f, ::BootstrapRegistry, job)
    for _ in 1:4
        ready = f()
        (ready === nothing || ready === false) || return ready
    end
    throw(ControlClient.UnknownOutcome("attachment discovery deadline expired"))
end

@testset "A replacement session can only capture its fresh prepared bootstrap" begin
    retired = [capability(; state = UInt32(BC.Connected), registered = false)]
    registering = [capability(; registered = false)]
    prepared = [capability()]
    registry = BootstrapRegistry(
        IDENTITY, [41, 42, 42], [retired, registering, prepared], 0
    )
    @test Session.available_bootstrap!(registry, nothing, "graph", 19, 17) == 8
    @test registry.reads == 3

    registry = BootstrapRegistry(IDENTITY, [41], [retired], 0)
    @test_throws ControlClient.UnknownOutcome Session.available_bootstrap!(
        registry, nothing, "graph", 19, 17
    )
    @test registry.reads == 1

    registry = BootstrapRegistry(IDENTITY, [42], [prepared], 0)
    @test_throws ArgumentError Session.available_bootstrap!(
        registry, nothing, "graph", 19, 18
    )
end

bootstrap_reply(token = Int64(1)) = ControlClient.encode_completion(
    BC.PROFILE,
    CC.ReplyHeader(IDENTITY, Int64(17), token, UInt32(2), Int32(0)),
    BC.Connected,
    "",
)
function source_control_pod(;
    kind = SourceControl.INITIAL,
    token = Int64(0),
    generation = Int64(1),
    sequence = Int64(0),
    running = false,
    completed = false,
    report_generation = generation,
    report_sequence = sequence,
)
    values = SourceControl.snapshot_values(
        Int64(17),
        kind,
        token,
        Int32(0),
        generation,
        sequence,
        running,
        completed,
        report_generation,
        report_sequence,
    )
    Pod(
        PipeWireAO.props_param(
            SPA.Props([
                SourceControl.SNAPSHOT_NAMES[i] => Pod(values[i]) for i in eachindex(values)
            ]),
        ),
    )
end
@testset "session native owner correlation and one-shot effects" begin
    runtime = Runtime([
        [capability(; token = Int64(50))],
        [capability(; token = Int64(51)), bootstrap_reply(Int64(51))],
    ])
    owner = capture_owner(runtime, UInt64(1), BC.PROFILE, 17, 19)
    reply = request_owner!(runtime, job(runtime), owner, BC.Command(:connect))
    @test reply.lifecycle == BC.Connected
    @test length(runtime.submitted) == 1
    @test runtime.mutations == 1 && runtime.queries == 0
    header, _ = CC.decode_request(only(runtime.submitted))
    @test header.token == 51
    @test 0 < header.budget_ns <= 5_000_000_000
    @test owner.observation.pending === nothing
    @test runtime.token == 51
    runtime = Runtime([[capability()]])
    runtime.send_failure = true
    owner = capture_owner(runtime, UInt64(1), BC.PROFILE, 17, 19)
    @test_throws ErrorException request_owner!(
        runtime, job(runtime), owner, BC.Command(:connect)
    )
    @test length(runtime.submitted) == 1
    @test runtime.mutations == 1 && runtime.queries == 0
    @test owner.observation.pending === nothing
    runtime = Runtime([[capability(; registered = false)]])
    owner = capture_owner(runtime, UInt64(1), BC.PROFILE, 17, 19)
    @test_throws ControlClient.UnknownOutcome request_owner!(
        runtime,
        (ticket = (deadline = now(runtime) + Int64(2_000_000),),),
        owner,
        BC.Command(:connect),
    )
    @test isempty(runtime.submitted)
    runtime.identity_valid = false
    @test_throws ArgumentError check_owner!(runtime, owner)
    runtime = Runtime([[capability(; state = UInt32(3))]])
    owner = capture_owner(runtime, UInt64(1), BC.PROFILE, 17, 19)
    @test_throws ArgumentError wait_prepared!(runtime, job(runtime), owner)
    runtime = Runtime([[capability(), capability()]])
    owner = capture_owner(runtime, UInt64(1), BC.PROFILE, 17, 19)
    @test_throws ArgumentError observe_owner!(runtime, job(runtime), owner)
    runtime.token = typemax(Int64)
    @test_throws ArgumentError next_control_token!(runtime)
end
@testset "Graph controls require the native status before writing" begin
    stopped = PipeWireAO.run_control_status(10, 0, :stopped)
    reset = PipeWireAO.reset_control_status(10, 0)
    for (kind, argument, available) in ((:reset, nothing, stopped), (:run, true, reset))
        runtime = Runtime([[available]])
        limited = (ticket = (deadline = now(runtime) + Int64(2_000_000),),)
        @test_throws "missing $kind-control status" node_operation!(
            runtime, limited, UInt64(1), kind, argument
        )
        @test isempty(runtime.submitted)
    end
end

@testset "Only a stopped graph may retry a refused reset during drain" begin
    handle = UInt64(1)
    properties = Dict("pipewireao.reset-control.retry-on-drain" => "true")
    graph(records) = Runtime(records; properties)
    stopped = PipeWireAO.run_control_status(10, 0, :stopped)
    running = PipeWireAO.run_control_status(10, 0, :running)
    prior = PipeWireAO.reset_control_status(9, 0)
    draining = PipeWireAO.reset_control_status(11, -Base.Libc.EAGAIN)
    done = PipeWireAO.reset_control_status(12, 0)
    runtime = graph([
        [stopped, prior], [stopped, draining], [stopped, draining], [stopped, done]
    ])
    receipt = node_operation!(runtime, job(runtime), handle, :reset)
    @test receipt.token == 12 && receipt.result == 0
    @test runtime.mutations == 2
    request = Ref{PipeWireAO.ResetControlRequest}()
    for (pod, token) in zip(runtime.submitted, (11, 12))
        @test PipeWireAO.parse_reset_control_request!(request, pod) == 0
        @test request[].token == token
    end

    # The old completion may remain visible after the retry. A timeout
    # cannot authorize a third write or renew the original deadline.
    runtime = graph([[stopped, prior], [stopped, draining]])
    limited = (ticket = (deadline = now(runtime) + Int64(2_000_000),),)
    @test_throws ControlClient.UnknownOutcome node_operation!(
        runtime, limited, handle, :reset
    )
    @test runtime.mutations == 2

    runtime = graph([
        [stopped, prior],
        [stopped, draining],
        [stopped, PipeWireAO.reset_control_status(12, -Base.Libc.EAGAIN)],
    ])
    limited = (ticket = (deadline = now(runtime) + Int64(2_000_000),),)
    @test_throws ControlClient.UnknownOutcome node_operation!(
        runtime, limited, handle, :reset
    )
    @test runtime.mutations == 3

    # Older owners can forward arbitrary callback errors, even after applying reset.
    runtime = Runtime([[stopped, prior], [stopped, draining]])
    @test_throws ArgumentError node_operation!(runtime, job(runtime), handle, :reset)
    @test runtime.mutations == 1
    for reply in (
        [stopped, PipeWireAO.reset_control_status(11, -Base.Libc.EBUSY)],
        [running, draining],
        [PipeWireAO.run_control_status(12, 0, :stopped), draining],
        [draining],
        [stopped, PipeWireAO.reset_control_status(11, -Base.Libc.EINVAL)],
        [stopped, PipeWireAO.reset_control_status(12, -Base.Libc.EAGAIN)],
    )
        runtime = graph([[stopped, prior], reply])
        @test_throws ArgumentError node_operation!(runtime, job(runtime), handle, :reset)
        @test runtime.mutations == 1
    end
    runtime = graph([[stopped, prior], [stopped, draining], [running, done]])
    @test_throws ArgumentError node_operation!(runtime, job(runtime), handle, :reset)
    @test runtime.mutations == 2
    runtime = graph([
        [stopped], [PipeWireAO.run_control_status(11, -Base.Libc.EAGAIN, :stopped)]
    ])
    @test_throws ArgumentError node_operation!(runtime, job(runtime), handle, :run, true)
    @test runtime.mutations == 1
end
@testset "finite source operations return one correlated status" begin
    previous = source_control_snapshot(named_values(source_control_pod()), Int64(17))
    running = source_control_pod(;
        kind = SourceControl.RUN, token = Int64(1), running = true
    )
    records = control_records([running], Int64(17))
    @test matching_source_control_record(records, :run, Int64(1), "running", previous).running
    @test_throws ArgumentError matching_source_control_record(
        records, :run, Int64(1), "stopped", previous
    )
    properties = Dict(
        "pipewireao.source-control.instance" => "17",
        "pipewireao.source-control.owner-pid" => "19",
    )
    for (kind, receipt, expected_generation) in (
        (:run, running, 1),
        (:run, source_control_pod(; kind = SourceControl.RUN, token = Int64(1)), 1),
        (
            :reset,
            source_control_pod(;
                kind = SourceControl.RESET, token = Int64(1), generation = Int64(2)
            ),
            2,
        ),
    )
        runtime = Runtime([[source_control_pod()], [receipt]]; properties)
        source = SourceControlBinding(UInt64(1), UInt32(19), Int64(17), nothing)
        status = source_operation!(
            runtime, job(runtime), source, kind; running = receipt === running
        )
        @test status.generation == expected_generation
        @test status.details.token == 1
        @test runtime.mutations == 1 && runtime.queries == 0
    end
    incomplete = control_records(
        [
            source_control_pod(;
                kind = SourceControl.QUERY,
                token = Int64(1),
                sequence = Int64(4),
                completed = true,
                report_sequence = Int64(3),
            ),
        ],
        Int64(17),
    )
    @test_throws ArgumentError matching_source_control_record(
        incomplete, :query, Int64(1), "", previous
    )
    @test_throws ArgumentError source_control_snapshot(
        named_values(source_control_pod(; running = true, completed = true)), Int64(17)
    )
    @test_throws ArgumentError source_control_snapshot(
        named_values(source_control_pod()), Int64(18)
    )
    @test control_state(true) == "running"
    @test control_state(1) == "stopped"
    runtime = Runtime(
        [
            [source_control_pod()],
            [source_control_pod(; kind = SourceControl.QUERY, token = Int64(1))],
        ];
        properties = Dict(
            "pipewireao.source-control.instance" => "17",
            "pipewireao.source-control.owner-pid" => "19",
        ),
    )
    source = SourceControlBinding(UInt64(1), UInt32(19), Int64(17), nothing)
    @test source_operation!(runtime, job(runtime), source, :query).generation == 1
    @test length(runtime.submitted) == 1
    @test runtime.mutations == 0 && runtime.queries == 1
end
@testset "explicit source revocation and its two cursors" begin
    function ack(; token = 1, instance = 17, generation = 1, acquired = 2, adopted = 1)
        values = (
            SourceControl.VERSION,
            Int64(instance),
            Int64(token),
            Int64(generation),
            Int64(acquired),
            Int64(adopted),
        )
        return PropsBuffer(SourceControl.REVOKE_ACK_NAMES, values).pod
    end
    properties = Dict(
        "pipewireao.source-control.instance" => "17",
        "pipewireao.source-control.owner-pid" => "19",
    )
    receipt = source_control_pod(;
        kind = SourceControl.REVOKE, token = Int64(1), sequence = Int64(1)
    )
    baseline = source_control_pod()
    source = SourceControlBinding(UInt64(1), UInt32(19), Int64(17), nothing)
    runtime = Runtime([[baseline], [receipt, ack()]]; properties)
    @test !supports_revocation(runtime, source)
    @test_throws ArgumentError source_operation!(runtime, job(runtime), source, :revoke)
    @test isempty(runtime.submitted)
    properties[SourceControl.REVOCATION_PROPERTY] = "1"
    @test supports_revocation(runtime, source)
    stopped = source_operation!(runtime, job(runtime), source, :revoke)
    @test runtime.mutations == 1 && runtime.queries == 0
    @test Tuple(first.(SPA.Props(only(runtime.submitted)).values)) ==
        SourceControl.REVOKE_NAMES
    @test !stopped.running && !stopped.completed
    @test stopped.sequence == 1 && stopped.details.acquired_sequence == 2
    prior = source_control_snapshot(named_values(baseline), Int64(17))
    for invalid in (
        [receipt],
        [receipt, ack(; token = 2)],
        [receipt, ack(; generation = 2)],
        [receipt, ack(; adopted = 0)],
    )
        records = control_records(invalid, Int64(17))
        @test_throws ArgumentError matching_source_control_record(
            records, :revoke, Int64(1), "", prior
        )
    end
    completed = source_control_pod(;
        kind = SourceControl.REVOKE, token = Int64(1), sequence = Int64(1), completed = true
    )
    @test_throws ArgumentError matching_source_control_record(
        control_records([completed, ack()], Int64(17)), :revoke, Int64(1), "", prior
    )
    @test_throws ArgumentError control_records([receipt, ack(; instance = 18)], Int64(17))
    @test_throws ArgumentError control_records([receipt, ack(; acquired = 0)], Int64(17))
end

@testset "revocation arriving during an outstanding source request" begin
    legacy = SourceControl.Mailbox(Int64(17))
    @test !haskey(
        SourceControl.source_properties(legacy), SourceControl.REVOCATION_PROPERTY
    )
    SourceControl.stage!(legacy, SourceControl.REVOKE, Int64(1))
    @test SourceControl.resolve_pending!(legacy)[1] == SourceControl.INITIAL
    @test legacy.rejected_result == -Base.Libc.EOPNOTSUPP

    inbox = SourceControl.Mailbox(Int64(17); revocation = true)
    SourceControl.stage!(inbox, SourceControl.RUN, Int64(1), false)
    @test SourceControl.resolve_pending!(inbox) == (SourceControl.RUN, 1, false)
    SourceControl.stage!(inbox, SourceControl.REVOKE, Int64(2))
    SourceControl.stage!(inbox, SourceControl.REVOKE, Int64(2))
    @test inbox.rejected_kind == SourceControl.INITIAL
    @test SourceControl.resolve_pending!(inbox) == (SourceControl.REVOKE, 2, false)
    @test (inbox.rejected_kind, inbox.rejected_token, inbox.rejected_result) ==
        (SourceControl.RUN, 1, -Base.Libc.ECANCELED)
end

@testset "read-only owner queries never mark a scientific mutation" begin
    status_reply = ControlClient.encode_completion(
        BC.PROFILE,
        CC.ReplyHeader(IDENTITY, Int64(17), Int64(1), UInt32(1), Int32(0)),
        BC.Prepared,
        "",
    )
    runtime = Runtime([[capability()], [capability(), status_reply]])
    owner = capture_owner(runtime, UInt64(1), BC.PROFILE, 17, 19)
    @test request_owner!(runtime, job(runtime), owner, BC.Command(:status)).lifecycle ==
        BC.Prepared
    @test runtime.mutations == 0 && runtime.queries == 1
    @test length(runtime.submitted) == 1
    runtime = Runtime([[capability()]])
    runtime.send_failure = true
    owner = capture_owner(runtime, UInt64(1), BC.PROFILE, 17, 19)
    @test_throws ErrorException request_owner!(
        runtime, job(runtime), owner, BC.Command(:status)
    )
    @test runtime.mutations == 0 && runtime.queries == 1
    @test length(runtime.submitted) == 1
    # Each public status command selects the same read-only native send boundary.
    for command in (
        BC.Command(:status),
        AC.LifecycleCommand(:status),
        RunnerCodec.RunnerCommand(:status),
    )
        runtime = Runtime(Vector{Pod}[])
        send_owner_request!(runtime, job(runtime), owner, command, Pod(nothing))
        @test runtime.mutations == 0 && runtime.queries == 1
    end
    runtime = Runtime(
        [[source_control_pod()]];
        properties = Dict(
            "pipewireao.source-control.instance" => "17",
            "pipewireao.source-control.owner-pid" => "19",
        ),
    )
    runtime.send_failure = true
    source = SourceControlBinding(UInt64(1), UInt32(19), Int64(17), nothing)
    @test_throws ErrorException source_operation!(runtime, job(runtime), source, :query)
    @test runtime.mutations == 0 && runtime.queries == 1
    @test length(runtime.submitted) == 1
end
@testset "correction and protective recovery admission" begin
    config = Dict(
        "node.pids" => Dict("graph" => 19),
        "owners" => [
            Dict(
                "pid" => 19,
                "bootstrap-node" => "bootstrap",
                "bootstrap-instance" => "17",
            ),
        ],
    )
    runtime = Runtime(Vector{Pod}[]; configuration = config)
    prefix = CORRECTION_PREFIX * "controller:closed"
    values = Dict(
        "pipewireao.correction-control.version" => Pod(Int32(1)),
        "pipewireao.correction-control.owner-instance" => Pod(Int64(17)),
        "pipewireao.run-control.actual-state" => Pod("running"),
        prefix * ".state" => Pod("Open"),
        prefix * ".fault" => Pod(""),
        prefix * ".requested" => Pod(false),
        "controller:closed" => Pod(false),
        "controller:requested-generation" => Pod(Int64(2)),
        "controller:active-generation" => Pod(Int64(2)),
    )
    updates = Dict("controller:closed" => Pod(true))
    declarations = Dict{String,PropertyDeclaration}()
    @test check_correction!(
        runtime, RunningOrigin(), "graph", values, updates, declarations
    ) === nothing
    primed = prefix * ".primed"
    @test correction_status_field(primed)
    declarations[primed] = PropertyDeclaration(SPA.POD_BOOL, false)
    @test_throws ArgumentError check_correction!(
        runtime, RunningOrigin(), "graph", values, updates, declarations
    )
    values[primed] = Pod(false)
    @test_throws ArgumentError check_correction!(
        runtime, RunningOrigin(), "graph", values, updates, declarations
    )
    values[primed] = Pod(true)
    # A legacy-only owner cannot attest to the health of its frame callback.
    @test_throws ArgumentError check_correction!(
        runtime, RunningOrigin(), "graph", values, updates, declarations
    )
    canonical = "controller:closed.primed"
    values[canonical] = Pod(true)
    declarations[canonical] = PropertyDeclaration(SPA.POD_BOOL, false)
    @test check_correction!(
        runtime, RunningOrigin(), "graph", values, updates, declarations
    ) === nothing
    @test check_correction!(
        runtime,
        RunningOrigin(),
        "graph",
        values,
        Dict("controller:closed" => Pod(false)),
        declarations,
    ) === nothing
    for field in (primed, canonical)
        delete!(declarations, field)
        delete!(values, field)
    end
    @test_throws ArgumentError check_correction!(
        runtime, ReadyOrigin(), "graph", values, updates, declarations
    )
    runtime.machine = (lifecycle = RunnerCodec.Ready,)
    @test check_correction!(
        runtime, RunningOrigin(), "graph", values, updates, declarations
    ) === nothing
    runtime.groups["loop"] = Group(["graph"], String[], false)
    @test_throws ArgumentError check_correction!(
        runtime, RunningOrigin(), "graph", values, updates, declarations
    )
    runtime.groups["loop"] = Group(["graph"], String[], true)
    values["pipewireao.run-control.actual-state"] = Pod("stopped")
    @test_throws ArgumentError check_correction!(
        runtime, RunningOrigin(), "graph", values, updates, declarations
    )
    values["pipewireao.run-control.actual-state"] = Pod("running")
    values[CORRECTION_PREFIX*"owner-instance"] = Pod(Int64(18))
    @test_throws ArgumentError check_correction!(
        runtime, RunningOrigin(), "graph", values, updates, declarations
    )
    values[CORRECTION_PREFIX*"owner-instance"] = Pod(Int64(17))
    values[prefix*".fault"] = Pod("latched")
    @test_throws ArgumentError check_correction!(
        runtime, RunningOrigin(), "graph", values, updates, declarations
    )
    values[prefix*".fault"] = Pod("")
    runtime.machine = (lifecycle = RunnerCodec.Ready,)
    @test_throws ArgumentError check_correction!(
        runtime, ReadyOrigin(), "graph", values, updates, declarations
    )
    runtime.machine = (lifecycle = RunnerCodec.Running,)
    values[RECOVERY_PREFIX*"version"] = Pod(Int32(1))
    values[RECOVERY_PREFIX*"closure-inhibited"] = Pod(true)
    @test_throws ArgumentError check_parameter_correction(values)
    @test_throws ArgumentError check_correction!(
        runtime, RunningOrigin(), "graph", values, updates, declarations
    )
    values[RECOVERY_PREFIX*"closure-inhibited"] = Pod(false)
    values[RECOVERY_PREFIX*"controller"] = Pod("controller")
    values[RECOVERY_PREFIX*"requested-generation"] = Pod(Int64(2))
    values[RECOVERY_PREFIX*"active-generation"] = Pod(Int64(2))
    values[RECOVERY_PREFIX*"request-token"] = Pod(Int64(0))
    recovery = Dict(RECOVERY_PREFIX * "request-token" => Pod(Int64(1)))
    runtime.machine = (lifecycle = RunnerCodec.Ready,)
    @test check_correction!(
        runtime, RunningOrigin(), "graph", values, recovery, declarations
    ) === nothing
    runtime.machine = (lifecycle = RunnerCodec.Running,)
    @test_throws ArgumentError check_correction!(
        runtime, ReadyOrigin(), "graph", values, recovery, declarations
    )
    values[RECOVERY_PREFIX*"observation-monotonic-nanoseconds"] = Pod(Int64(1_000_000_000))
    values[RECOVERY_PREFIX*"reference-timeout-ms"] = Pod(Int32(100))
    @test recovery_reference_fresh(values, Int64(1_099_999_999))
    @test !recovery_reference_fresh(values, Int64(1_100_000_000))
    @test !recovery_reference_fresh(values, Int64(990_000_000))
    @test !recovery_reference_fresh(values, Int64(-1))
    @test_throws MethodError recovery_reference_fresh(values, 1.099999)
    @test correction_status_field(prefix * ".state")
    @test !correction_status_field(prefix * ".unsupported")
end
@testset "Close uses the selected controller's read-only primed status" begin
    control = "scc:closed"
    primed = control * ".primed"
    alias = CORRECTION_PREFIX * primed
    config = Dict(
        "session" => Dict(
            "graphs" => [Dict("node.name" => "graph", "primed-controls" => [control])]
        ),
    )
    runtime = Runtime(Vector{Pod}[]; configuration = config)
    values = Dict(
        control => Pod(false),
        "scc:requested-generation" => Pod(Int64(0)),
        "scc:active-generation" => Pod(Int64(0)),
        "pipewireao.run-control.actual-state" => Pod("running"),
        "llowfs:closed.primed" => Pod(true),
    )
    declarations = Dict{String,PropertyDeclaration}()
    check(desired; origin = RunningOrigin()) = check_correction!(
        runtime, origin, "graph", values, Dict(control => Pod(desired)), declarations
    )
    @test_throws ArgumentError check(true)
    @test check(false) === nothing
    declarations[primed] = PropertyDeclaration(SPA.POD_BOOL, false)
    @test_throws ArgumentError check(true)
    for value in (Pod(false), Pod(Int32(1)))
        values[primed] = value
        @test_throws ArgumentError check(true)
    end
    values[primed] = Pod(true)
    for info in
        (PropertyDeclaration(SPA.POD_BOOL, true), PropertyDeclaration(SPA.POD_INT, false))
        declarations[primed] = info
        @test_throws ArgumentError check(true)
    end
    declarations[primed] = PropertyDeclaration(SPA.POD_BOOL, false)
    @test check(true) === nothing
    @test_throws ArgumentError check(true; origin = ReadyOrigin())
    values["scc:active-generation"] = Pod(Int64(1))
    @test_throws ArgumentError check(true)
    values["scc:active-generation"] = Pod(Int64(0))
    runtime.groups["loop"] = Group(["graph"], String[], false)
    @test_throws ArgumentError check(true)
    runtime.groups["loop"] = Group(["graph"], String[], true)
    values["pipewireao.run-control.actual-state"] = Pod("stopped")
    @test_throws ArgumentError check(true)
    values["pipewireao.run-control.actual-state"] = Pod("running")
    # Incomplete versioned profiles must still be rejected.
    values[alias] = Pod(false)
    declarations[alias] = PropertyDeclaration(SPA.POD_BOOL, false)
    @test_throws ArgumentError check(true)
end
@testset "coupled recovery admission follows the indexed controller proof" begin
    config = Dict(
        "node.pids" => Dict("graph" => 19),
        "owners" => [
            Dict(
                "pid" => 19,
                "bootstrap-node" => "bootstrap",
                "bootstrap-instance" => "17",
            ),
        ],
    )
    runtime = Runtime(Vector{Pod}[]; configuration = config)
    p = RECOVERY_PREFIX
    values = Dict(
        CORRECTION_PREFIX * "version" => Pod(Int32(1)),
        CORRECTION_PREFIX * "owner-instance" => Pod(Int64(17)),
        "pipewireao.run-control.actual-state" => Pod("running"),
        p * "version" => Pod(Int32(2)),
        p * "controller-count" => Pod(Int32(2)),
        p * "state" => Pod("idle"),
        p * "closure-inhibited" => Pod(false),
        p * "request-token" => Pod(Int64(0)),
        p * "requested-generation" => Pod(Int64(0)),
        p * "active-generation" => Pod(Int64(0)),
        p * "recovery-generation" => Pod(Int64(0)),
        p * "release-token" => Pod(Int64(0)),
        p * "reference-reached" => Pod(false),
        p * "reference-timeout-ms" => Pod(Int32(100)),
        p * "observation-sequence" => Pod(Int64(50)),
        p * "observation-monotonic-nanoseconds" => Pod(now(runtime)),
    )
    for (index, name) in enumerate(("correction", "llowfs-correction"))
        field = p * "controller-$index"
        values[field] = Pod(name)
        values[field*"-ready"] = Pod(false)
        values[field*"-close-guarded"] = Pod(false)
        values[field*"-observation-sequence"] = Pod(Int64(51))
        values[field*"-observation-monotonic-nanoseconds"] = Pod(now(runtime))
        target = name * ":closed"
        key = CORRECTION_PREFIX * target
        values[target] = Pod(false)
        values[key*".state"] = Pod("Open")
        values[key*".fault"] = Pod("")
        values[key*".requested"] = Pod(false)
        values[name*":requested-generation"] = Pod(Int64(0))
        values[name*":active-generation"] = Pod(Int64(0))
    end
    check(updates, expected = nothing; origin = RunningOrigin()) =
        check_correction!(runtime, origin, "graph", values, updates, Dict(), expected)
    close_scc = Dict("correction:closed" => Pod(true))
    close_llowfs = Dict("llowfs-correction:closed" => Pod(true))
    @test check(close_scc) === nothing
    @test check(close_llowfs) === nothing
    @test_throws ArgumentError check(close_scc; origin = ReadyOrigin())
    @test check(Dict(p * "request-token" => Pod(Int64(1)))) === nothing

    release = Dict(p * "release-token" => Pod(Int64(1)))
    values[p*"state"] = Pod("applied")
    values[p*"closure-inhibited"] = Pod(true)
    values[p*"recovery-generation"] = Pod(Int64(1))
    @test_throws ArgumentError check(release)
    @test_throws ArgumentError check(close_llowfs)
    values[p*"reference-reached"] = Pod(true)
    @test check(release) === nothing

    values[p*"state"] = Pod("released")
    values[p*"request-token"] = Pod(Int64(7))
    values[p*"requested-generation"] = Pod(Int64(9))
    values[p*"active-generation"] = Pod(Int64(9))
    values[p*"closure-inhibited"] = Pod(false)
    values[p*"release-token"] = Pod(Int64(1))
    values[p*"controller-1-close-guarded"] = Pod(true)
    values[p*"controller-2-close-guarded"] = Pod(true)
    values[p*"controller-2-ready"] = Pod(true)
    guard = RunnerCodec.RecoveryClose(17, 7, 1, 9, ("correction" => 0, "llowfs-correction" => 0))
    @test_throws ArgumentError check(close_llowfs)
    @test_throws ArgumentError check(close_scc, guard)
    @test check(close_llowfs, guard) === nothing
    @test_throws ArgumentError check(merge(close_scc, close_llowfs), guard)
    @test_throws ArgumentError check(
        close_llowfs, RunnerCodec.RecoveryClose(17, 7, 1, 9, ("llowfs-correction" => 0,))
    )
    # The selection does not narrow the generation check.
    for name in ("correction", "llowfs-correction")
        values[name*":requested-generation"] = Pod(Int64(1))
        values[name*":active-generation"] = Pod(Int64(1))
        @test_throws ArgumentError check(close_llowfs, guard)
        values[name*":requested-generation"] = Pod(Int64(0))
        values[name*":active-generation"] = Pod(Int64(0))
    end

    values[p*"controller-2-close-guarded"] = Pod(false)
    values[p*"controller-2-ready"] = Pod(false)
    values[p*"controller-1-ready"] = Pod(true)
    @test check(merge(close_scc, close_llowfs), guard) === nothing
    @test check(close_llowfs) === nothing
    values["llowfs-correction:closed"] = Pod(true)
    values[CORRECTION_PREFIX*"llowfs-correction:closed.state"] = Pod("Closed")
    values[CORRECTION_PREFIX*"llowfs-correction:closed.requested"] = Pod(true)
    values[p*"reference-reached"] = Pod(false)
    values["llowfs-correction:requested-generation"] = Pod(Int64(1))
    values["llowfs-correction:active-generation"] = Pod(Int64(1))
    @test_throws ArgumentError check(close_scc, guard)
    partial = RunnerCodec.RecoveryClose(17, 7, 1, 9, ("correction" => 0, "llowfs-correction" => 1))
    @test check(close_scc, partial) === nothing
    @test_throws ArgumentError check(close_llowfs, partial)
    values[p*"controller-1-observation-monotonic-nanoseconds"] = Pod(
        now(runtime) - Int64(100_000_000)
    )
    @test_throws ArgumentError check(close_scc, partial)
    values[p*"controller-2"] = Pod("correction")
    @test_throws ArgumentError check(close_llowfs)
end
@testset "A native recovery close compares the last observed generation before writing" begin
    transport = ScriptedTransport()
    deadline = Int64(2_000_000_000)
    operation = CR.protective_open!(transport, "graph"; deadline)
    generation = Int64(operation.coordinator.loop_generation)
    CR.resume!(operation; deadline)
    command = something(transport.last_close)
    header = CC.RequestHeader(IDENTITY, transport.instance, Int64(1), UInt32(13), deadline)
    decoded = Runner.decode_request(CC.decode_request(Runner.encode_request(header, command))...)
    config = Dict(
        "node.pids" => Dict("graph" => 19),
        "owners" => [Dict(
            "pid" => 19, "bootstrap-node" => "bootstrap",
            "bootstrap-instance" => string(transport.owner),
        )],
    )
    info = Pod(PipeWireAO.prop_info_param(SPA.PropInfo("correction:closed", Pod(false))))
    p = RECOVERY_PREFIX
    control = CORRECTION_PREFIX * "correction:closed"
    values = Dict(
        CORRECTION_PREFIX * "version" => Pod(Int32(1)),
        CORRECTION_PREFIX * "owner-instance" => Pod(transport.owner),
        "pipewireao.run-control.actual-state" => Pod("running"),
        control * ".state" => Pod("Open"),
        control * ".fault" => Pod(""),
        control * ".requested" => Pod(false),
        "correction:closed" => Pod(false),
        p * "version" => Pod(Int32(1)),
        p * "controller" => Pod("correction"),
        p * "state" => Pod("released"),
        p * "closure-inhibited" => Pod(false),
        p * "close-guarded" => Pod(true),
        p * "request-token" => Pod(transport.recovery_token),
        p * "recovery-generation" => Pod(transport.recovery_generation),
        p * "release-token" => Pod(transport.release_token),
        p * "requested-generation" => Pod(transport.virtual_requested),
        p * "active-generation" => Pod(transport.virtual_active),
        p * "reference-reached" => Pod(true),
        p * "reference-timeout-ms" => Pod(Int32(100)),
        p * "observation-sequence" => Pod(transport.source_sequence),
        p * "observation-monotonic-nanoseconds" => Pod(transport.source_ns),
    )
    function admission(current)
        snapshot = merge(values, Dict(
            "correction:requested-generation" => Pod(current),
            "correction:active-generation" => Pod(current),
        ))
        after = Dict(
            "correction:requested-generation" => Pod(current + 1),
            "correction:active-generation" => Pod(current + 1),
            "correction:closed" => Pod(true),
        )
        props(fields) = Pod(PipeWireAO.props_param(SPA.Props(collect(fields))))
        return Runtime(
            [[info], [props(snapshot)], [props(after)]];
            configuration = config, clock = transport.clock,
        )
    end

    # Another writer adopted Open after the client's last read and before admission.
    changed = admission(generation + 1)
    @test_throws ArgumentError update_properties!(changed, job(changed), decoded)
    @test isempty(changed.submitted)
    unguarded = Runner.RunnerCommand(:properties_set, decoded.args[1:2]...)
    old = admission(generation)
    @test_throws ArgumentError update_properties!(old, job(old), unguarded)
    @test isempty(old.submitted)
    for field in ("request-token", "recovery-generation", "release-token",
                  "requested-generation", "active-generation")
        saved = values[p*field]
        values[p*field] = Pod(policy_long(saved) + 1)
        stale = admission(generation)
        @test_throws ArgumentError update_properties!(stale, job(stale), decoded)
        @test isempty(stale.submitted)
        values[p*field] = saved
    end
    current = admission(generation)
    update_properties!(current, job(current), decoded)
    @test only(keys(named_values(only(current.submitted)))) == "correction:closed"
end

@testset "typed scalar admission and bitwise adoption" begin
    info = Pod(
        PipeWireAO.prop_info_param(
            SPA.PropInfo(
                "controller:gain", Pod(SPA.Choice(SPA.CHOICE_RANGE, Float32[1, 0, 2]))
            ),
        ),
    )
    @test property_declarations([info])["controller:gain"].kind == SPA.POD_FLOAT
    readonly = Pod(
        PipeWireAO.prop_info_param(
            SPA.PropInfo("controller:gain", Pod(Float32(1)); flags = 1)
        ),
    )
    @test !property_declarations([readonly])["controller:gain"].writable
    @test_throws ArgumentError property_declarations([info, info])
    before = Dict("controller" => Int64(2))
    after = Dict(
        "controller:requested-generation" => Pod(Int64(3)),
        "controller:active-generation" => Pod(Int64(3)),
        "controller:gain" => Pod(-0.0f0),
    )
    @test !properties_adopted(after, before, Dict("controller:gain" => Pod(0.0f0)))
    @test properties_adopted(after, before, Dict("controller:gain" => Pod(-0.0f0)))
    @test_throws ArgumentError RunnerCodec._scalar_pod(
        RunnerCodec.RunnerScalar(:float, reinterpret(UInt32, NaN32)); finite = true
    )
end
@testset "property transactions submit once and prove active generations" begin
    info = Pod(PipeWireAO.prop_info_param(SPA.PropInfo("controller:gain", Pod(Float32(1)))))
    props(generation, gain) = Pod(
        PipeWireAO.props_param(
            SPA.Props([
                "controller:requested-generation" => Pod(Int64(generation)),
                "controller:active-generation" => Pod(Int64(generation)),
                "controller:gain" => Pod(Float32(gain)),
            ]),
        ),
    )
    command = RunnerCodec.RunnerCommand(
        :properties_set,
        "graph",
        Dict(
            "controller:gain" =>
                RunnerCodec.RunnerScalar(:float, reinterpret(UInt32, 2.0f0)),
        ),
    )
    runtime = Runtime([[info], [props(2, 1)], [props(2, 1)], [props(3, 2)]])
    result = update_properties!(runtime, job(runtime), command)
    @test policy_text(result.values[1]) == "graph"
    @test policy_bool(result.values[3])
    @test length(runtime.submitted) == 1
    @test PipeWireAO.pod_value(
        Float32, named_values(only(runtime.submitted))["controller:gain"]
    ) == 2.0f0
    runtime = Runtime([[info], [props(2, 1)]]; lifecycle = RunnerCodec.Ready)
    result = update_properties!(runtime, job(runtime; origin = ReadyOrigin()), command)
    @test !policy_bool(result.values[3])
    @test length(runtime.submitted) == 1
    readonly = Pod(
        PipeWireAO.prop_info_param(
            SPA.PropInfo("controller:gain", Pod(Float32(1)); flags = 1)
        ),
    )
    runtime = Runtime([[readonly], [props(2, 1)]])
    @test_throws ArgumentError update_properties!(runtime, job(runtime), command)
    @test isempty(runtime.submitted)
    runtime = Runtime([[info], [props(2, 1)]])
    @test_throws ControlClient.UnknownOutcome update_properties!(
        runtime,
        (ticket = (deadline = now(runtime) + Int64(2_000_000), origin = RunningOrigin()),),
        command,
    )
    @test length(runtime.submitted) == 1
end
@testset "SRTC scalar computation uses the admitted native property writer" begin
    profile = ParameterSource.PROFILE
    original = CC.ControllerIdentity(UInt32(12), UInt64(13), Int64(14))
    target = "controller:gain"
    recipe = ParameterSource.SRTCRequest("graph", target, "select", 2, original; property = true)
    declaration = Dict("graph" => "graph", "property" => target, "type" => "Float32",
        "minimum" => 0.01, "maximum" => 0.5, "srtc" => Dict("provider" => "TestSRTCProvider"))
    info = Pod(PipeWireAO.prop_info_param(SPA.PropInfo(target, Pod(Float32(1)))))
    props(generation, gain) = Pod(PipeWireAO.props_param(SPA.Props([
        "controller:requested-generation" => Pod(Int64(generation)),
        "controller:active-generation" => Pod(Int64(generation)),
        target => Pod(Float32(gain)),
    ])))
    function service(initial, current; kind = "Float32", polarity = nothing, sign = 1)
        binding = merge(declaration, Dict("type" => kind))
        isnothing(polarity) || (binding["polarity"] = polarity)
        owner = Owner(profile, ControlClient.Observation(profile, Int64(17), UInt32(19)),
            UInt64(1), UInt32(19), Int64(17), false)
        completion = ControlClient.encode_completion(profile,
            CC.ReplyHeader(IDENTITY, Int64(17), Int64(1), UInt32(19), Int32(0)),
            "graph", target, Int64(0), false, false, "", 0.3f0)
        return Runtime([[props(initial, sign * 0.1)], [capability(profile)],
                [capability(profile), completion], [info], [props(current, sign * 0.1)],
                [props(3, sign * 0.3)]];
            configuration = Dict("session" => Dict("srtc-properties" => [binding],
                "links" => [])), parameters = owner,
            properties = Dict("pipewireao.rtc-control.protocol" => ControlClient.PROTOCOL,
                "pipewireao.rtc-control.profile" => ControlClient.profile_name(profile),
                "pipewireao.rtc-control.instance" => "17",
                "pipewireao.rtc-control.owner-pid" => "19"))
    end
    runtime = service(2, 2)
    @test submit_parameter!(runtime, job(runtime; origin = ReadyOrigin()), recipe) isa ParameterRefusal
    @test isempty(runtime.submitted)
    receipt = submit_parameter!(runtime, job(runtime), recipe)
    @test policy_bool(receipt.values[3])
    @test length(runtime.submitted) == 2
    @test last(ControlClient.decode_request(profile, first(runtime.submitted))) == recipe
    @test PipeWireAO.pod_value(Float32, named_values(last(runtime.submitted))[target]) === 0.3f0
    for polarity in (-1, 1)
        calibrated = service(2, 2; polarity, sign = polarity)
        reply = submit_parameter!(calibrated, job(calibrated), recipe)
        @test policy_bool(reply.values[3])
        written = named_values(last(calibrated.submitted))[target]
        @test PipeWireAO.pod_value(Float32, written) === polarity * 0.3f0
    end
    conflict = service(2, 2; polarity = -1)
    @test submit_parameter!(conflict, job(conflict), recipe) isa ParameterRefusal
    @test isempty(conflict.submitted)
    mismatch = service(2, 2; kind = "Float64")
    @test submit_parameter!(mismatch, job(mismatch), recipe) isa ParameterRefusal
    @test isempty(mismatch.submitted)
    for (initial, current, count) in ((3, 3, 0), (2, 3, 1))
        runtime = service(initial, current)
        @test submit_parameter!(runtime, job(runtime), recipe) isa ParameterRefusal
        @test length(runtime.submitted) == count
    end
end
@testset "property admission follows the effect ticket origin" begin
    info = Pod(PipeWireAO.prop_info_param(SPA.PropInfo("controller:gain", Pod(Float32(1)))))
    props(generation, gain) = Pod(
        PipeWireAO.props_param(
            SPA.Props([
                "controller:requested-generation" => Pod(Int64(generation)),
                "controller:active-generation" => Pod(Int64(generation)),
                "controller:gain" => Pod(Float32(gain)),
            ]),
        ),
    )
    command = RunnerCodec.RunnerCommand(
        :properties_set,
        "graph",
        Dict(
            "controller:gain" =>
                RunnerCodec.RunnerScalar(:float, reinterpret(UInt32, 2.0f0)),
        ),
    )
    # A mutable wire status cannot replace the immutable Hsm admission origin.
    runtime = Runtime(
        [[info], [props(2, 1)], [props(3, 2)]]; lifecycle = RunnerCodec.Running
    )
    result = update_properties!(runtime, job(runtime; origin = ReadyOrigin()), command)
    @test !policy_bool(result.values[3])
    @test runtime.index == 2
    @test runtime.mutations == 1

    runtime = Runtime([[info], [props(2, 1)], [props(3, 2)]]; lifecycle = RunnerCodec.Ready)
    result = update_properties!(runtime, job(runtime; origin = RunningOrigin()), command)
    @test policy_bool(result.values[3])
    @test runtime.index == 3
    @test runtime.mutations == 1
end

@testset "typed acquisition state acknowledgements" begin
    profile = AC.CALIBRATION_PROFILE
    function cold_reply(;
        running = false,
        completed = false,
        sequence = UInt64(0),
        token = Int64(1),
        operation = UInt32(2),
        state = AC.Connected,
    )
        cursor = AC.AcquisitionCursor(UInt64(1), UInt64(1), sequence, UInt64(0))
        snapshot = AC.Snapshot(
            AC.Instrument(1),
            cursor,
            cursor,
            running,
            completed,
            "initial",
            false,
            false,
            nothing,
        )
        ControlClient.encode_completion(
            profile,
            CC.ReplyHeader(IDENTITY, Int64(17), token, operation, Int32(0)),
            state,
            snapshot,
            "",
        )
    end
    metadata = Dict(
        "pipewireao.rtc-control.protocol" => ControlClient.PROTOCOL,
        "pipewireao.rtc-control.profile" => ControlClient.profile_name(profile),
        "pipewireao.rtc-control.instance" => "17",
        "pipewireao.rtc-control.owner-pid" => "19",
    )
    runtime = Runtime(
        [
            [capability(profile; state = UInt32(3))],
            [capability(profile; state = UInt32(3)), cold_reply(; operation = UInt32(1))],
            [capability(profile; state = UInt32(3)), cold_reply(; operation = UInt32(1))],
            [capability(profile; state = UInt32(3)), cold_reply(; token = Int64(2))],
        ];
        properties = metadata,
    )
    owner = capture_owner(runtime, UInt64(1), profile, 17, 19)
    acquisition = AcquisitionBinding(owner, AC.Instrument(1), nothing)
    snapshot = source_operation!(runtime, job(runtime), acquisition, :run; running = false)
    @test !snapshot.running && snapshot.generation == 1
    @test acquisition.previous !== nothing
    @test length(runtime.submitted) == 2
    @test runtime.mutations == 1 && runtime.queries == 1
    @test [CC.decode_request(pod)[1].operation for pod in runtime.submitted] == UInt32[1, 2]
    mismatched = ControlClient.decode_completion(profile, cold_reply())
    acquisition.instrument = AC.Instrument(2)
    @test_throws ArgumentError source_snapshot!(acquisition, mismatched)
    snapshot = SourceSnapshot(
        false,
        false,
        UInt64(2),
        UInt64(1),
        UInt64(2),
        UInt64(1),
        SourceControlDetails(Int32(2), Int64(1), Int32(0)),
    )
    @test_throws ArgumentError validate_source_operation(snapshot, :reset, false)
end

@testset "fresh pre-Connect acquisition status proves initial Hold without Pause" begin
    for profile in (AC.CALIBRATION_PROFILE, AC.CORRECTION_PROFILE),
        state in (AC.Preparing, AC.Prepared)

        metadata = Dict(
            "pipewireao.rtc-control.protocol" => ControlClient.PROTOCOL,
            "pipewireao.rtc-control.profile" => ControlClient.profile_name(profile),
            "pipewireao.rtc-control.instance" => "17",
            "pipewireao.rtc-control.owner-pid" => "19",
        )
        initial = AC.Snapshot(
            AC.Instrument(1),
            nothing,
            nothing,
            false,
            false,
            "initial",
            false,
            false,
            nothing,
        )
        status = ControlClient.encode_completion(
            profile,
            CC.ReplyHeader(
                IDENTITY,
                Int64(17),
                Int64(1),
                ControlClient.operation_id(profile, AC.LifecycleCommand(:status)),
                Int32(0),
            ),
            state,
            initial,
            "",
        )
        runtime = Runtime(
            [
                [capability(profile; state = UInt32(state))],
                [capability(profile; state = UInt32(state)), status],
            ];
            properties = metadata,
        )
        owner = capture_owner(runtime, UInt64(1), profile, 17, 19)
        acquisition = AcquisitionBinding(owner, AC.Instrument(1), nothing)
        proof = source_operation!(runtime, job(runtime), acquisition, :run; running = false)
        @test proof.completion.lifecycle === state
        @test proof.completion.snapshot.cursor === nothing &&
            proof.completion.snapshot.report_cursor === nothing
        @test !proof.completion.snapshot.held && !proof.completion.snapshot.restored
        @test acquisition.previous === nothing && !owner.retired
        @test runtime.mutations == 0 && runtime.queries == 1
        header, payload = CC.decode_request(only(runtime.submitted))
        @test header.operation ==
              ControlClient.operation_id(profile, AC.LifecycleCommand(:status)) &&
            isempty(payload.values)
    end
end
@testset "initial Hold refuses incomplete, changed and regressed acquisition evidence" begin
    profile = AC.CALIBRATION_PROFILE
    metadata = Dict(
        "pipewireao.rtc-control.protocol" => ControlClient.PROTOCOL,
        "pipewireao.rtc-control.profile" => ControlClient.profile_name(profile),
        "pipewireao.rtc-control.instance" => "17",
        "pipewireao.rtc-control.owner-pid" => "19",
    )
    initial(;
        instrument = AC.Instrument(1),
        cursor = nothing,
        report = nothing,
        running = false,
        completed = false,
        phase = "initial",
        held = false,
        restored = false,
        window = nothing,
    ) = AC.Snapshot(
        instrument, cursor, report, running, completed, phase, held, restored, window
    )
    cursor = AC.AcquisitionCursor(UInt64(1), UInt64(2), UInt64(3), UInt64(4))
    function hold_runtime(
        snapshot;
        state = AC.Prepared,
        message = "",
        controller = IDENTITY,
        token = Int64(1),
        instance = Int64(17),
        result = Int32(0),
    )
        reply = ControlClient.encode_completion(
            profile,
            CC.ReplyHeader(controller, instance, token, UInt32(1), result),
            state,
            snapshot,
            message,
        )
        runtime = Runtime(
            [
                [capability(profile; state = UInt32(state))],
                [capability(profile; state = UInt32(state)), reply],
            ];
            properties = metadata,
        )
        owner = capture_owner(runtime, UInt64(1), profile, 17, 19)
        return runtime, AcquisitionBinding(owner, AC.Instrument(1), nothing)
    end
    for snapshot in (
        initial(; running = true),
        initial(; completed = true),
        initial(; phase = "held"),
        initial(; cursor),
        initial(; report = cursor),
        initial(; held = true),
        initial(; restored = true),
        initial(; instrument = AC.Instrument(2)),
    )
        runtime, acquisition = hold_runtime(snapshot)
        @test_throws ArgumentError source_operation!(
            runtime, job(runtime), acquisition, :run; running = false
        )
        @test runtime.mutations == 0 && runtime.queries == 1
        @test !acquisition.owner.retired && acquisition.previous === nothing
    end
    for state in (AC.Fault, AC.Stopped)
        runtime, acquisition = hold_runtime(initial(); state)
        @test_throws ArgumentError source_operation!(
            runtime, job(runtime), acquisition, :run; running = false
        )
        @test runtime.mutations == 0 && runtime.queries == 1
    end
    runtime, acquisition = hold_runtime(initial(); message = "preparation failed")
    @test_throws ArgumentError source_operation!(
        runtime, job(runtime), acquisition, :run; running = false
    )
    @test runtime.mutations == 0 && runtime.queries == 1
    runtime, acquisition = hold_runtime(initial())
    acquisition.previous = cursor
    @test_throws ArgumentError source_operation!(
        runtime, job(runtime), acquisition, :run; running = false
    )
    @test acquisition.previous === cursor && runtime.mutations == 0
    # A query without a current cursor cannot erase acknowledged Connect history.
    reply = ControlClient.decode_completion(profile, runtime.records[2][2])
    source_snapshot!(acquisition, reply)
    @test acquisition.previous === cursor
    # Capability observations are retained even when no Connected cursor was
    # acknowledged before an invalid rollback to Prepared.
    runtime, acquisition = hold_runtime(initial())
    runtime.records = [
        [capability(profile; state = UInt32(AC.Connected))], runtime.records...
    ]
    observe_owner!(runtime, job(runtime), acquisition.owner)
    @test acquisition.owner.connected_observed && acquisition.previous === nothing
    @test_throws ArgumentError source_operation!(
        runtime, job(runtime), acquisition, :run; running = false
    )
    @test acquisition.owner.connected_observed && runtime.mutations == 0
    for kwargs in (
        (token = Int64(2),),
        (controller = CC.ControllerIdentity(UInt32(8), UInt64(11), Int64(13)),),
    )
        runtime, acquisition = hold_runtime(initial(); kwargs...)
        short_job = (ticket = (deadline = now(runtime) + Int64(2_000_000),),)
        @test_throws ControlClient.UnknownOutcome source_operation!(
            runtime, short_job, acquisition, :run; running = false
        )
        @test runtime.mutations == 0 && runtime.queries == 1
    end
    runtime, acquisition = hold_runtime(initial(); instance = Int64(18))
    @test_throws ArgumentError source_operation!(
        runtime, job(runtime), acquisition, :run; running = false
    )
    @test runtime.mutations == 0 && runtime.queries == 1
    runtime, acquisition = hold_runtime(nothing; result = Int32(-95))
    @test_throws ArgumentError source_operation!(
        runtime, job(runtime), acquisition, :run; running = false
    )
    @test runtime.mutations == 0 && runtime.queries == 1
    runtime = Runtime(
        [[capability(profile; state = UInt32(AC.Prepared))]]; properties = metadata
    )
    owner = capture_owner(runtime, UInt64(1), profile, 17, 19)
    acquisition = AcquisitionBinding(owner, AC.Instrument(1), nothing)
    @test_throws ControlClient.UnknownOutcome source_operation!(
        runtime,
        (ticket = (deadline = now(runtime) + Int64(2_000_000),),),
        acquisition,
        :run;
        running = false,
    )
    @test runtime.mutations == 0 && runtime.queries == 1
    # Connected Status alone is never a Hold acknowledgement: Pause must finish
    # Connected and actually report non-running ingress.
    connected = initial(; cursor, report = cursor)
    for (state, snapshot) in (
        (AC.Prepared, initial()),
        (AC.Connected, initial(; cursor, report = cursor, running = true)),
    )
        status = ControlClient.encode_completion(
            profile,
            CC.ReplyHeader(IDENTITY, Int64(17), Int64(1), UInt32(1), Int32(0)),
            AC.Connected,
            connected,
            "",
        )
        pause = ControlClient.encode_completion(
            profile,
            CC.ReplyHeader(IDENTITY, Int64(17), Int64(2), UInt32(2), Int32(0)),
            state,
            snapshot,
            "",
        )
        runtime = Runtime(
            [
                [capability(profile; state = UInt32(AC.Connected))],
                [capability(profile; state = UInt32(AC.Connected)), status],
                [capability(profile; state = UInt32(AC.Connected)), status],
                [capability(profile; state = UInt32(state)), pause],
            ];
            properties = metadata,
        )
        owner = capture_owner(runtime, UInt64(1), profile, 17, 19)
        acquisition = AcquisitionBinding(owner, AC.Instrument(1), nothing)
        @test_throws ArgumentError source_operation!(
            runtime, job(runtime), acquisition, :run; running = false
        )
        @test runtime.queries == 1 && runtime.mutations == 1
        @test acquisition.previous === cursor || acquisition.previous == cursor
    end
end
@testset "typed sparse parameter publisher admission" begin
    profile = ParameterSource.PROFILE
    owner = Owner(
        profile,
        ControlClient.Observation(profile, Int64(17), UInt32(19)),
        UInt64(1),
        UInt32(19),
        Int64(17),
        false,
    )
    config = Dict(
        "session" => Dict(
            "sources" => [
                Dict(
                    "factory" => "pipewireao.runtime-parameter",
                    "node.name" => "publisher",
                    "ports" => [
                        Dict(
                            "element-type" => "F32_LE",
                            "shape" => [2, 2],
                            "schema" => "schema",
                        ),
                    ],
                ),
            ],
            "links" =>
                [Dict("output" => "publisher:output_1", "input" => "graph:matrix")],
        ),
    )
    metadata = Dict(
        "pipewireao.rtc-control.protocol" => ControlClient.PROTOCOL,
        "pipewireao.rtc-control.profile" => ControlClient.profile_name(profile),
        "pipewireao.rtc-control.instance" => "17",
        "pipewireao.rtc-control.owner-pid" => "19",
    )
    completion = ControlClient.encode_completion(
        profile,
        CC.ReplyHeader(IDENTITY, Int64(17), Int64(1), UInt32(14), Int32(0)),
        "graph",
        "matrix",
        Int64(3),
        true,
        false,
        "",
    )
    runtime = Runtime(
        [Pod[], [capability(profile)], [capability(profile), completion]];
        configuration = config,
        parameters = owner,
        properties = metadata,
    )
    command = RunnerCodec.RunnerCommand(
        :parameter, "graph", "matrix", "F32_LE", UInt32[2, 2], "schema", "/tmp/parameter"
    )
    result = submit_parameter!(runtime, job(runtime), command)
    @test policy_text(result.values[1]) == "graph"
    @test !policy_bool(result.values[4])
    @test PipeWireAO.pod_type(result.values[3]) == SPA.POD_NONE
    @test length(runtime.submitted) == 1
    runtime = Runtime([Pod[]]; configuration = config)
    @test_throws ArgumentError submit_parameter!(runtime, job(runtime), command)
    @test isempty(runtime.submitted)

    original = CC.ControllerIdentity(UInt32(23), UInt64(29), Int64(31))
    format = NdArrayFormat(NdArray.F32_LE, (2, 2); layout = NdArray.ROW_MAJOR)
    ndarray = ParameterSource.NdArrayParameter(
        "graph",
        "matrix",
        RunnerCodec.ParameterNdArray(format, "schema", Float32[1, 2, 3, 4]),
        original,
    )
    completion = ControlClient.encode_completion(
        profile,
        CC.ReplyHeader(IDENTITY, Int64(17), Int64(1), UInt32(17), Int32(0)),
        "graph",
        "matrix",
        Int64(5),
        true,
        false,
        "",
    )
    ndarray_owner = Owner(
        profile,
        ControlClient.Observation(profile, Int64(17), UInt32(19)),
        UInt64(1),
        UInt32(19),
        Int64(17),
        false,
    )
    runtime = Runtime(
        [Pod[], [capability(profile)], [capability(profile), completion]];
        configuration = config,
        parameters = ndarray_owner,
        properties = metadata,
    )
    result = submit_parameter!(runtime, job(runtime), ndarray)
    @test !policy_bool(result.values[4])
    header, forwarded = ControlClient.decode_request(profile, only(runtime.submitted))
    @test header.controller == IDENTITY
    @test forwarded.controller == original
    @test forwarded.parameter.data == Float32[1, 2, 3, 4]

    recipe = ParameterSource.SRTCRequest("graph", "matrix", "nominal", 0, original)
    @test_throws ArgumentError submit_parameter!(runtime, job(runtime), recipe)
    worker_config = deepcopy(config)
    only(worker_config["session"]["sources"])["srtc"] = Dict("provider" => "TestSRTCProvider")
    for result_code in (Int32(0), Int32(-Base.Libc.EINVAL))
        submitted = iszero(result_code)
        completion = ControlClient.encode_completion(profile,
            CC.ReplyHeader(IDENTITY, Int64(17), Int64(1), UInt32(18), result_code),
            "graph", "matrix", Int64(submitted), submitted, false, submitted ? "" : "stale")
        worker_owner = Owner(profile,
            ControlClient.Observation(profile, Int64(17), UInt32(19)),
            UInt64(1), UInt32(19), Int64(17), false)
        service = Runtime([Pod[], [capability(profile)], [capability(profile), completion]];
            configuration = worker_config, parameters = worker_owner, properties = metadata)
        @test_throws ArgumentError submit_parameter!(service, job(service), ndarray)
        @test isempty(service.submitted)
        result = submit_parameter!(service, job(service), recipe)
        if submitted
            @test policy_long(result.values[3]) == 1
            @test !policy_bool(result.values[4])
        else
            @test result isa ParameterRefusal && result.reason == "stale"
        end
        header, forwarded = ControlClient.decode_request(profile, only(service.submitted))
        @test header.controller == IDENTITY && forwarded == recipe
    end

    owner = Owner(
        profile,
        ControlClient.Observation(profile, Int64(17), UInt32(19)),
        UInt64(1),
        UInt32(19),
        Int64(17),
        false,
    )
    runtime = Runtime(
        [Pod[], [capability(profile)], [capability(profile), completion]];
        configuration = config,
        parameters = owner,
        properties = metadata,
    )
    wrong_layout = NdArrayFormat(NdArray.F32_LE, (2, 2); layout = NdArray.COLUMN_MAJOR)
    mismatched = ParameterSource.NdArrayParameter(
        "graph",
        "matrix",
        RunnerCodec.ParameterNdArray(wrong_layout, "schema", Float32[1, 2, 3, 4]),
        original,
    )
    @test_throws ArgumentError submit_parameter!(runtime, job(runtime), mismatched)
    @test isempty(runtime.submitted)

    for (operation, result, submitted, graph, refused) in (
        (17, -Base.Libc.EINVAL, false, "graph", true),
        (17, -Base.Libc.EINVAL, false, "other-graph", false),
        (17, -Base.Libc.EINVAL, true, "graph", false),
        (17, -Base.Libc.ETIMEDOUT, false, "graph", false),
        (14, -Base.Libc.EINVAL, false, "graph", false),
    )
        rejected = ControlClient.encode_completion(
            profile,
            CC.ReplyHeader(IDENTITY, Int64(17), Int64(1), UInt32(operation), Int32(result)),
            graph,
            "matrix",
            Int64(submitted),
            submitted,
            false,
            "parameter rejected",
        )
        owner = Owner(
            profile,
            ControlClient.Observation(profile, Int64(17), UInt32(19)),
            UInt64(1),
            UInt32(19),
            Int64(17),
            false,
        )
        runtime = Runtime(
            [Pod[], [capability(profile)], [capability(profile), rejected]];
            configuration = config,
            parameters = owner,
            properties = metadata,
        )
        request = operation == 17 ? ndarray : command
        if refused
            refusal = submit_parameter!(runtime, job(runtime), request)
            @test refusal isa ParameterRefusal && refusal.reason == "parameter rejected"
        else
            @test_throws ArgumentError submit_parameter!(runtime, job(runtime), request)
        end
        @test length(runtime.submitted) == 1
    end
end
@testset "shared codecs and unsupported owner discovery" begin
    runtime = Runtime(Vector{Pod}[])
    @test_throws ArgumentError capture_owner(
        runtime, UInt64(1), "org.example.instrument-owner", 17, 19
    )
    @test isempty(runtime.submitted)
    @test runtime.index == 0
    @test control_request(:run, Int64(7), "running", nothing) ==
        PipeWireAO.run_control_request(7, :running)
    @test control_request(:reset, Int64(8), nothing, nothing) ==
        PipeWireAO.reset_control_request(8)
    run = control_status(PipeWireAO.run_control_status(9, 0, :running), Val(:run))
    @test run.token == 9 && run.result == 0 && run.state == "running"
    reset = control_status(PipeWireAO.reset_control_status(10, 0), Val(:reset))
    @test reset.token == 10 && reset.result == 0
    @test_throws ArgumentError control_status(
        PipeWireAO.run_control_status(11, 1, :running), Val(:run)
    )
    @test_throws ArgumentError control_status(
        PipeWireAO.reset_control_status(12, 1), Val(:reset)
    )
    query = SPA.Props(control_request(:query, Int64(13), nothing, Int64(17)))
    @test Tuple(first.(query.values)) == SourceControl.QUERY_NAMES
end
@testset "signed nanosecond owner deadlines" begin
    clock = Clocks.CachedNanoClock(Int64(-60_000_000_000))
    runtime = Runtime([[capability()], [capability(), bootstrap_reply()]]; clock)
    owner = capture_owner(runtime, UInt64(1), BC.PROFILE, 17, 19)
    @test control_deadline(runtime, job(runtime)) === Int64(-55_000_000_000)
    @test request_owner!(runtime, job(runtime), owner, BC.Command(:connect)).lifecycle ==
        BC.Connected
    header, _ = CC.decode_request(only(runtime.submitted))
    @test header.budget_ns === Int64(5_000_000_000)
    @test runtime.mutations == 1 && runtime.queries == 0
    long_job = (ticket = (deadline = typemax(Int64),),)
    @test control_deadline(runtime, long_job) === now(runtime) + CONTROL_REQUEST_TIMEOUT_NS
    @test_throws TypeError control_deadline(runtime, (ticket = (deadline = 5.0,),))
    Clocks.update!(clock, typemax(Int64))
    @test_throws OverflowError control_deadline(runtime, long_job)
end
end

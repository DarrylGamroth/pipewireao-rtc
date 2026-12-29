# Optional native host selector: use the source cohort and --threads=1,0.
module MediaSessionHostTests
using Test, PipeWireAORTC, PipeWireAO
const S = PipeWireAORTC.MediaSession
const C = PipeWireAORTC.ControlCodec
const Client = PipeWireAORTC.ControlClient
const R = PipeWireAORTC.RunnerCodec
const Clocks = S.Clocks
const SECOND = Int64(1_000_000_000)
include("control_private_core.jl")
include("media_session_acquisition_private_core.jl")

function host_session(socket, directory, daemon; clock = Clocks.CachedNanoClock(Int64(0)))
    policy = Dict{String,Any}(
        "instance" => "101",
        "controller.instance" => "102",
        "admission.controller-instance" => "103",
        "node.name" => "host-session",
        "controller.node.name" => "pipewireao.rtc.controller.host-session",
        "startup.timeout-ms" => 300000,
        "session.uuid" => "23af16ce-86f6-4d06-b8fc-eb03c6c63776",
        "properties" => Dict(
            "pipewireao.rtc.session.session-uuid" => "23af16ce-86f6-4d06-b8fc-eb03c6c63776"
        ),
        "core.owner" => Dict("pid" => getpid(daemon), "nodes" => String[]),
        "owners" => [],
        "node.pids" => Dict{String,Int}(),
        "source" => Dict(
            "role" => "missing-source",
            "control-node" => "missing-source",
            "pid" => getpid(),
        ),
        "session" => Dict(
            "sources" => [],
            "graphs" => [],
            "sinks" => [],
            "links" => [
                Dict("output" => "missing-source:output", "input" => "missing-sink:input"),
            ],
        ),
    )
    config = Dict(
        "context.properties" => Dict(
            "remote.name" => socket,
            "library.use-fallback" => false,
            "support.dbus" => false,
        ),
        "context.modules" => [
            Dict("name" => "libpipewire-module-protocol-native"),
            Dict("name" => "libpipewire-module-client-node"),
        ],
        "pipewireao.session" => policy,
    )
    path = joinpath(directory, "host.conf")
    PipeWireAORTC.ScienceExport.write_spa_config(path, config)
    return S.Session(path; clock)
end

function wait_host(predicate, session)
    clock = Clocks.SystemNanoClock()
    deadline = Base.Checked.checked_add(Clocks.time_nanos(clock), 60 * SECOND)
    while true
        S.Agent.do_work(session)
        predicate() && return nothing
        Clocks.time_nanos(clock) < deadline || error("native host observation timed out")
        sleep(0.001)
    end
end

function stop_effect_task!(session)
    session.active_job === nothing || S.cancel_job!(session.active_job)
    session.active_task === nothing || wait(session.active_task)
    session.active_job = nothing
    session.active_task = nothing
    session.effect_result = nothing
    return nothing
end

function prepare_host!(session)
    wait_host(session) do
        session.controller === nothing && return false
        # The test sends commands through a client proxy for the session endpoint.
        endpoint = S.bind_object!(session, node_id(session.endpoint), "PipeWire:Interface:Node")
        return endpoint !== nothing && endpoint.info !== nothing
    end
    stop_effect_task!(session)
    # These receipts prepare only the policy test. No scientific owner exists.
    for _ in 1:16
        ticket = session.machine.effect
        ticket === nothing && break
        S.complete!(session.machine, ticket)
    end
    id = something(session.controller)
    launcher = S.Identity(id.global_id, id.serial, UInt64(id.instance), UInt32(getpid()))
    S.submit!(session.machine, S.Request(S.InspectWarmup(); controller = launcher))
    S.take_replies!(session.machine)
    S.submit!(session.machine, S.Request(S.Admit(); controller = launcher))
    S.take_replies!(session.machine)
    @test session.machine.lifecycle == R.Ready
    S.drain!(session)
    return nothing
end

function send_pending!(session, command)
    header = C.RequestHeader(
        something(session.controller),
        Int64(101),
        Int64(1),
        R.operation_id(command),
        60 * SECOND,
    )
    request = R.encode_request(header, command)
    endpoint = session.objects[node_id(session.endpoint)]
    set_param!(endpoint.proxy, PipeWireAO.SPA.PARAM_PROPS, request)
    wait_host(() -> length(session.requests) == 1, session)
    @test session.ingress.pending !== nothing
    return only(values(session.requests))
end

function disconnect_pending!(session, operation)
    stop_effect_task!(session)
    S.fail!(
        session.machine,
        something(session.machine.effect),
        "injected operation failure";
        submitted = true,
    )
    S.drain!(session)
    if operation === :properties_set
        hold = something(session.machine.effect)
        @test hold.effect === S.HoldSources()
        S.fail!(session.machine, hold, "injected source Hold failure"; submitted = true)
        S.drain!(session)
    end
    ticket = something(session.machine.effect)
    @test ticket.effect === S.Disconnect()
    S.perform!(session, S.Job(ticket, false), ticket.effect)
    @test !isopen(session.endpoint) && !isopen(session.core) && !session.done
    S.update!(session, S.EffectCompleted(ticket, nothing, Clocks.time_nanos(session.clock)))
    @test session.done && session.exitcode == 1
    return nothing
end

function drain_failure(session)
    try
        S.drain!(session)
        return nothing
    catch error
        return error
    end
end

function connect_host(socket; timeout = 60)
    return Client.connect(
        PipeWireAORTC.SessionProfile.Profile(), socket, "host-session", getpid(), 101;
        deadline = Client.monotonic() + timeout,
    )
end

function await_host(session, task)
    wait_host(() -> istaskdone(task), session)
    return fetch(task)
end

host_request(client, operation, args...) = Client.request!(
    client, R.RunnerCommand(operation, args...); deadline = Client.monotonic() + 60
)

function with_peer_core(f, socket, name)
    loop = ThreadLoop(name)
    context = core = nothing
    try
        with_thread_loop_lock(loop) do _
            context = Context(loop)
            core = CoreConnection(context; properties = Dict("remote.name" => socket))
        end
        start!(loop)
        return f(core)
    finally
        with_thread_loop_lock(loop) do _
            core === nothing || close(core)
            context === nothing || close(context)
        end
        close(loop)
    end
end

function with_independent_detector(f, socket)
    with_peer_core(socket, "independent-detector") do core
        loop = main_loop(core)
        registry = with_thread_loop_lock(_ -> Registry(core), loop)
        source = sink = link = nothing
        try
            schema = "org.pipewireao.test.independent-detector/1"
            format = NdArrayFormat(
                NdArray.F32_LE, (2,); layout = NdArray.ROW_MAJOR, rate = PipeWireAO.SPA.Fraction(100, 1)
            )
            source = NdArraySource(core, "independent-detector", zeros(Float32, 2), format; schema)
            sink = NdArraySink(core, "independent-sink", zeros(Float32, 2), format; schema)
            ports(endpoint) = find_globals(
                registry; interface = "PipeWire:Interface:Port",
                properties = ("node.id" => string(node_id(endpoint)),),
            )
            wait_proof(10, "independent detector ports") do
                roundtrip(registry)
                return length(ports(source)) == 1 && length(ports(sink)) == 1
            end
            link = with_thread_loop_lock(loop) do _
                create_object(
                    core, "link-factory", PipeWireAO.Link; properties = Dict(
                        "link.output.node" => string(node_id(source)),
                        "link.output.port" => string(only(ports(source)).id),
                        "link.input.node" => string(node_id(sink)),
                        "link.input.port" => string(only(ports(sink)).id),
                        "object.linger" => "false",
                    ),
                )
            end
            roundtrip(core)
            start!(sink)
            start!(source)
            return f(source, sink)
        finally
            with_thread_loop_lock(loop) do _
                for resource in (link, sink, source, registry)
                    resource === nothing || close(resource)
                end
            end
        end
    end
end

function check_detection!(source, sink, sequence::UInt64)
    values = Float32[sequence, -Float32(sequence)]
    arm_array_sink!(sink, sequence)
    header = BufferHeader(UInt32(0), UInt32(0), Int64(sequence), Int64(0), sequence)
    token = submit_array!(source, values, header)
    wait_array_source!(source, token; timeout_ns = 5 * SECOND)
    wait_array_sink!(sink; timeout_ns = 5 * SECOND)
    @test array_values(sink) == values
end

function add_controllers!(markers, core, count)
    for _ in 1:count
        instance = Client.next_instance()
        name = Client.CONTROLLER_NODE_PREFIX * "capacity.$instance"
        properties = S.endpoint_properties(Client.CONTROLLER_PROFILE, instance, name)
        marker = Filter(core, name; properties)
        push!(markers, marker)
        connect!(marker; flags = PipeWireAO.FILTER_INACTIVE | PipeWireAO.FILTER_ASYNC)
    end
end

@testset "RTC admits its own controller on a crowded core" begin
    with_control_private_core() do socket, directory, daemon
        with_peer_core(socket, "existing-controllers") do core
            loop = main_loop(core)
            markers = Filter[]
            try
                with_thread_loop_lock(loop) do _
                    add_controllers!(markers, core, S.Ingress.MAX_CONTROLLERS)
                end
                roundtrip(core)
                session = host_session(socket, directory, daemon)
                try
                    prepare_host!(session)
                    wait_host(session) do
                        length(session.controller_facts) == S.Ingress.MAX_CONTROLLERS + 1
                    end
                    @test length(session.ingress.controllers) == S.Ingress.MAX_CONTROLLERS
                    @test all(marker -> node_id(marker) < session.controller.global_id, markers)
                    @test S.local_controller(session, session.controller.global_id) ==
                        session.controller
                finally
                    close(session)
                end
            finally
                with_thread_loop_lock(_ -> foreach(close, markers), loop)
            end
        end
    end
end

function supersede_group!(
    session, operator, stop_client, operation, submitted; while_pending = () -> nothing
)
    started = await_host(session, @async host_request(operator, :session_start))
    @test started.lifecycle == R.Running && started.result.outcome == R.Completed
    @test session.groups["science"].running
    # Suspend execution at the effect boundary to control whether the group
    # command has been submitted when the public Stop reaches the owner.
    release = Base.Event()
    worker = @async wait(release)
    session.active_task = worker
    group_request = @async host_request(operator, operation, "science")
    try
        group_operation = R.operation_id(R.RunnerCommand(operation))
        wait_host(session) do
            pending = session.ingress.pending
            return pending !== nothing && pending.header.operation == group_operation
        end
        ticket = something(session.machine.effect)
        job = S.Job(ticket, false)
        session.active_job = job
        submitted && S.submitted!(session.machine, ticket)
        while_pending()
        wait_host(session) do
            with_thread_loop_lock(stop_client.loop) do _
                return stop_client.observation.max_accepted == session.ingress.last_token
            end
        end
        stop_request = @async host_request(stop_client, :session_stop)
        wait_host(session) do
            effect = session.machine.effect
            return effect !== nothing && effect.effect isa S.HoldSources
        end
        @test job.cancelled && session.ingress.retired === nothing
        cancelled = await_host(session, group_request)
        @test cancelled.header.operation == group_operation
        @test cancelled.header.controller == operator.identity
        @test cancelled.header.result != 0
        @test startswith(cancelled.error.message, "Cancelled by session Stop")
        @test occursin("effect outcome unknown", cancelled.error.message) == submitted
        hold = session.machine.effect
        S.update!(session, S.EffectCompleted(ticket, nothing, Clocks.time_nanos(session.clock)))
        S.update!(session, S.EffectFailed(ticket, "late group failure", true))
        @test session.machine.effect === hold && session.machine.failure === nothing
        notify(release)
        stopped = await_host(session, stop_request)
        @test stopped.lifecycle == R.Ready && stopped.result.outcome == R.Completed
        @test stopped.header.controller == stop_client.identity
        @test !session.groups["science"].running
    finally
        notify(release)
        wait(worker)
    end
end

idle_drain_bytes(session) = @allocated S.drain!(session)

@testset "A disconnected observer leaves the running session available" begin
    with_control_private_core() do socket, directory, daemon
        chmod(dirname(socket), 0o700)
        session = host_session(socket, directory, daemon)
        operator = observer = nothing
        release = Base.Event()
        try
            prepare_host!(session)
            session.groups["science"] = S.Group(String[], String[], false)
            operator = await_host(session, @async connect_host(socket))
            observer = await_host(session, @async connect_host(socket))
            started = await_host(session, @async host_request(operator, :session_start))
            @test started.lifecycle == R.Running

            # Hold the query at dispatch and close its native connection without
            # waiting for a reply. The surviving client owns a separate controller.
            session.active_task = @async wait(release)
            command = R.RunnerCommand(:groups)
            header = C.RequestHeader(
                observer.identity, Int64(101), started.header.token + 1,
                R.operation_id(command), 60 * SECOND,
            )
            pod = R.encode_request(header, command)
            with_thread_loop_lock(observer.loop) do _
                set_param!(observer.node, PipeWireAO.SPA.PARAM_PROPS, pod)
            end
            wait_host(() -> session.ingress.pending !== nothing, session)
            query = session.machine.effect
            @test query.effect isa S.QueryGroups
            close(observer)
            wait_host(() -> session.ingress.pending === nothing, session)
            failed = R.decode_completion(session.ingress.completion)
            @test failed.header.controller == header.controller
            @test failed.header.token == header.token && failed.header.result == -5
            @test session.machine.effect === query
            @test session.machine.lifecycle == R.Running && session.machine.failure === nothing

            notify(release)
            wait_host(() -> isempty(session.requests), session)
            @test R.decode_completion(session.ingress.completion).header == failed.header
            groups = await_host(session, @async host_request(operator, :groups))
            @test groups.lifecycle == R.Running && groups.result.outcome == R.Observed
            @test groups.result.details.groups["science"] == R.GroupRunning
        finally
            notify(release)
            for resource in (observer, operator, session)
                resource === nothing || close(resource)
            end
        end
    end
end

@testset "Native Stop and controller capacity preserve external detector publication" begin
    with_control_private_core() do socket, directory, daemon
        chmod(dirname(socket), 0o700)
        session = host_session(socket, directory, daemon)
        operator = stop_client = replacement = extra = nothing
        markers = Filter[]
        try
            prepare_host!(session)
            idle_drain_bytes(session)
            @test idle_drain_bytes(session) == 0
            session.groups["science"] = S.Group(String[], String[], false)
            operator = await_host(session, @async connect_host(socket))
            stop_client = await_host(session, @async connect_host(socket))
            count = S.Ingress.MAX_CONTROLLERS - length(session.ingress.controllers)
            add_controllers!(markers, session.core, count)
            wait_host(
                () -> length(session.ingress.controllers) == S.Ingress.MAX_CONTROLLERS, session
            )
            with_independent_detector(socket) do source, sink
                function open_excess_controller()
                    extra = @async connect_host(socket; timeout = 180)
                    wait_host(session) do
                        length(session.controller_facts) == S.Ingress.MAX_CONTROLLERS + 1
                    end
                    @test length(session.ingress.controllers) == S.Ingress.MAX_CONTROLLERS
                    @test !istaskdone(extra)
                    check_detection!(source, sink, UInt64(1))
                    return nothing
                end
                supersede_group!(
                    session, operator, stop_client, :start_group, false;
                    while_pending = open_excess_controller,
                )
                @test !istaskdone(extra)
                retired = pop!(markers)
                retired_id = node_id(retired)
                close(retired)
                # The registry can omit the marker before the session has
                # consumed its queued removal. Only that event reclaims capacity.
                wait_proof(10, "controller removal in the registry") do
                    PipeWireAO.iterate!(session.loop; max_dispatches = 1)
                    return find_global(session.registry, retired_id) === nothing
                end
                S.observe_controllers!(session)
                S.drain!(session)
                @test S.Ingress.admitted_controller(session.ingress, retired_id) === nothing
                @test length(session.ingress.controllers) == S.Ingress.MAX_CONTROLLERS
                @test length(session.controller_facts) == S.Ingress.MAX_CONTROLLERS
                waiting = only(
                    fact for fact in session.controller_facts if
                    S.Ingress.admitted_controller(session.ingress, fact.identity.global_id) ===
                    nothing
                )
                wait_host(session) do
                    S.Ingress.admitted_controller(session.ingress, waiting.identity.global_id) ==
                        waiting
                end
                replacement = await_host(session, extra)
                @test replacement.identity.global_id == waiting.identity.global_id
                @test replacement.identity.serial == waiting.identity.serial
                groups = await_host(session, @async host_request(replacement, :groups))
                @test groups.lifecycle == R.Ready && groups.result.outcome == R.Observed
                @test groups.result.details.groups["science"] == R.Stopped
                for (operation, submitted) in (
                    (:start_group, true), (:stop_group, false), (:stop_group, true),
                )
                    supersede_group!(session, operator, stop_client, operation, submitted)
                end
                check_detection!(source, sink, UInt64(2))
            end
        finally
            for resource in (replacement, stop_client, operator, reverse(markers)..., session)
                resource === nothing || close(resource)
            end
        end
    end
end

mutable struct ControllerDeadlineClock <: Clocks.AbstractNanoClock
    now::Int64
    advance::Int64
end

function Clocks.time_nanos(clock::ControllerDeadlineClock)
    now = clock.now
    clock.now += clock.advance
    clock.advance = 0
    return now
end

function queue_command!(session, controller, operation, token, budget)
    command = R.RunnerCommand(operation)
    header = C.RequestHeader(controller, 101, token, R.operation_id(command), budget)
    received = Clocks.time_nanos(session.source_clock)
    @test S.stage!(session.queue, S.RequestReceived(R.encode_request(header, command), received))
    S.Agent.do_work(session)
end

function installed_host!(session, directory, socket)
    paths = PipeWireAORTC.SessionLaunch
    launch = paths.Request(
        "/package", "/prefix", "pipewireao-session@fixture.service", "/launcher", directory,
    )
    deployment = PipeWireAORTC.SessionAdmission.InstalledAdmission(
        launch, "a"^32, "/runtime/rtc/rtc.conf", Dict("version" => paths.LEDGER_VERSION),
        (getpid(), UInt64(1), "/cgroup"), nothing, nothing,
    )
    session.admission = S.Admission(deployment, socket, true, false)
end

function stop_quit_boundary!(session, controller, time, scenario)
    m = session.machine
    S.submit!(m, S.Request(S.Start(); token = 99))
    for _ in 1:2
        S.complete!(m, S.current_effect(m))
    end
    S.take_replies!(m)
    S.drain!(session)
    @test m.lifecycle === R.Running

    # No yield between turns. The Stop job exists but cannot write on its own.
    budget = Int64(1_000_000)
    queue_command!(session, controller, :session_stop, 1, budget)
    stop = S.current_effect(m)
    job = something(session.active_job)
    @test stop.effect === S.HoldSources() && stop.deadline == budget
    submitted = scenario === :submitted
    submitted && S.submitted!(m, stop)
    Clocks.update!(session.source_clock, time)
    # Force fresh controller facts in the dispatch turn, as after native removal.
    empty!(session.controller_facts)
    if session.admission === nothing
        queue_command!(session, controller, :quit, 2, 5 * SECOND)
        @test session.ingress.last_token == 2
    else
        @test S.stage!(session.queue, S.ShutdownRequested(true))
        S.Agent.do_work(session)
        @test session.admission.systemd_stop
    end
    quit = S.current_effect(m)
    @test job.cancelled && quit.epoch > stop.epoch && quit.operation == S.QUIT_OPERATION
    @test m.quit_admitted_at == time && m.deadline == time + 5 * SECOND
    @test m.quit_failure === nothing && session.ingress.retired === nothing
    result = R.decode_completion(session.ingress.completion)
    @test result.header.operation == stop.operation && result.header.token == 1
    @test result.header.controller == controller && result.header.result < 0
    @test occursin("expired", result.error.message) == (time >= budget)
    @test occursin("effect outcome unknown", result.error.message) == submitted

    S.submitted!(m, stop)
    S.update!(session, S.EffectCompleted(stop, nothing, time))
    S.update!(session, S.EffectFailed(stop, "late Stop failure", true))
    @test S.current_effect(m) === quit && !m.mutated && length(m.replies) == 0
    if submitted
        @test quit.effect === S.Disconnect() && m.fault_unknown
        @test m.failure == result.error.message
        @test occursin("ticket=$(stop.serial)", m.failure)
    else
        @test quit.effect === S.HoldSources() && m.failure === nothing
        @test m.lifecycle === R.Running && quit.deadline == time + 5 * SECOND
    end
    if scenario === :cleanup
        S.update!(session, S.EffectFailed(quit, "injected Quit Hold failure", false))
        S.drain!(session)
        failure = something(m.quit_failure)
        @test failure.ticket === quit && !failure.submitted && failure.failed_at == time
        @test failure.reason == "injected Quit Hold failure" && m.lifecycle === R.Fault
        @test S.current_effect(m).effect === S.HoldSources()
        @test_logs (:error, "Session Quit effect failed") match_mode=:any wait_host(
            () -> S.fault_settled(m), session
        )
        # Only one compensating source Hold, graph Hold and Link withdrawal.
        # Local shutdown additionally disconnects to return control to systemd.
        local_quit = session.admission !== nothing
        @test m.serial == quit.serial + 3 + local_quit
        @test session.done == local_quit && m.quit_failure === failure
        if local_quit
            @test session.exitcode == 1 && !isopen(session.core)
        else
            reply = R.decode_completion(session.ingress.completion)
            @test reply.header.token == 2 && occursin(failure.reason, reply.error.message)
        end
    elseif scenario in (:controller, :required)
        S.submitted!(m, quit)
        if scenario === :controller
            S.Ingress.controller_removed!(session.ingress, controller.global_id, controller.serial)
        else
            S.required_lost!(m, "Required Link removed")
        end
        S.drain!(session)
        failure = something(m.quit_failure)
        @test failure.ticket === quit && failure.submitted && failure.failed_at == time
        cause = scenario === :controller ? "controller disappeared" : "Required Link removed"
        @test occursin(cause, failure.reason)
        @test S.current_effect(m).effect === S.Disconnect()
    end
    if scenario === :success
        wait_host(() -> session.done, session)
        @test m.lifecycle === R.Offline && session.exitcode == 0
        @test !isopen(session.controller_endpoint) && m.quit_failure === nothing
        if session.admission === nothing
            reply = R.decode_completion(session.ingress.completion)
            @test reply.header.token == 2 && reply.header.result == 0
        end
    elseif scenario !== :cleanup
        @test m.lifecycle === R.Fault
        disconnect = S.current_effect(m)
        @test_logs (:error, "Session disconnected during cleanup") match_mode=:any wait_host(
            () -> session.done, session
        )
        @test m.serial == disconnect.serial && session.exitcode == 1 && !isopen(session.core)
        @test submitted == (m.quit_failure === nothing)
        @test m.effect_submitted
    end
    @test !S.effect_pending(m) && isempty(session.requests)
    @test session.ingress.pending === nothing && Clocks.time_nanos(session.clock) < m.deadline
end

@testset "Stop superseded at its deadline" begin
    for systemd in (false, true), time in (999_999, 1_000_000, 1_000_001),
        scenario in (:success, :submitted, :required, :controller, :cleanup)
        systemd && scenario === :controller && continue
        @testset "systemd=$systemd time=$time scenario=$scenario" begin
            with_control_private_core() do socket, directory, daemon
                chmod(dirname(socket), 0o700)
                session = host_session(socket, directory, daemon)
                operator = nothing
                try
                    prepare_host!(session)
                    operator = await_host(session, @async connect_host(socket))
                    systemd && installed_host!(session, directory, socket)
                    stop_quit_boundary!(session, operator.identity, time, scenario)
                finally
                    operator === nothing || close(operator)
                    close(session)
                end
            end
        end
    end
end

@testset "Native host terminal paths" begin
    @testset "Controller close is refused at the pending Quit deadline" begin
        clock = ControllerDeadlineClock(0, 0)
        with_control_private_core() do socket, directory, daemon
            session = host_session(socket, directory, daemon; clock)
            try
                prepare_host!(session)
                machine = session.machine
                deadline = Int64(4321)
                S.submit!(session, S.Request(S.Quit(); deadline))
                for _ in 1:8
                    ticket = S.current_effect(machine)
                    ticket.effect isa S.RemoveControls && break
                    S.complete!(machine, ticket)
                end
                ticket = S.current_effect(machine)
                @test ticket.effect isa S.RemoveControls && ticket.deadline == deadline
                id = something(session.controller)
                @test isopen(session.controller_endpoint) && !haskey(session.retired, id.global_id)
                job = session.active_job = S.Job(ticket, false, session.effect_requests)
                worker = session.active_task = @async S.execute_effect!(session, job)
                yield()
                @test S.service_effect_request!(session, true) == 1
                yield()

                # The first deadline check passes. The check before close must
                # sample again after recording the controller incarnation.
                clock.now = deadline - 1
                clock.advance = 1
                @test S.service_effect_request!(session) == 1
                wait_proof(() -> istaskdone(worker), 5, "controller retirement worker")
                failure = session.effect_result
                @test failure isa S.EffectFailed
                @test failure.reason == "ArgumentError: session effect expired"
                @test clock.now == deadline && Clocks.time_nanos(session.clock) < deadline
                @test session.retired[id.global_id] == id.serial
                @test isopen(session.controller_endpoint)
                target = only(machine.quit_targets)
                @test !machine.effect_submitted && !target.submitted && !target.acknowledged
            finally
                close(session)
            end
        end
    end

    @testset "Native acquisition acknowledges shutdown before Connect" begin
        with_control_private_core() do socket, directory, daemon
            chmod(dirname(socket), 0o700)
            # The standalone acquisition selector measures the cold deadline.
            # This check holds time fixed while proving the native receipts.
            acquisition = MediaSessionAcquisitionPrivateCoreTests
            acquisition.check_initial_quit(
                socket, directory, daemon, acquisition.Acquisition.Preparing;
                clock = Clocks.CachedNanoClock(Int64(0)), observation_timeout = 60.0,
            )
        end
    end
    @testset "Queued shutdown withdraws discovery before installed admission" begin
        paths = PipeWireAORTC.SessionLaunch
        admission = PipeWireAORTC.SessionAdmission
        discovery = PipeWireAORTC.SessionDiscovery
        with_control_private_core() do socket, directory, daemon
            session = host_session(socket, directory, daemon)
            mktempdir() do runtime
                withenv("XDG_RUNTIME_DIR" => runtime) do
                    try
                        machine = session.machine = S.Machine(101; clock = session.clock, installed = true)
                        for _ in 1:9
                            S.complete!(machine, S.current_effect(machine))
                        end
                        ticket = S.current_effect(machine)
                        @test ticket.effect === S.VerifyAdmission()
                        uuid = "23af16ce-86f6-4d06-b8fc-eb03c6c63776"
                        locator = discovery.SessionRecord(
                            "fixture", uuid, UInt32(getpid()), Int64(101), socket,
                            "pipewireao.rtc.session.fixture",
                        )
                        ledger = Dict{String,Any}(
                            "version" => paths.LEDGER_VERSION, "session_uuid" => uuid,
                            "session_pid" => getpid(), "session_control_instance" => 101,
                        )
                        path = admission._verified_discovery!(ledger, locator)
                        launch = paths.Request(
                            "/package", "/prefix", "pipewireao-session@fixture.service",
                            "/launcher", runtime,
                        )
                        deployment = admission.InstalledAdmission(
                            launch, "a"^32, "/runtime/rtc/rtc.conf", ledger,
                            (getpid(), UInt64(1), "/cgroup"), path, nothing,
                        )
                        session.admission = S.Admission(deployment, socket, false, false)
                        session.effect_result = S.EffectCompleted(ticket, nothing, Int64(0))
                        @test isfile(path)
                        @test S.stage!(session.queue, S.ShutdownRequested())
                        S.Agent.do_work(session)
                        @test S._retiring(machine)
                        @test machine.lifecycle === R.Configuring
                        @test !session.admission.notified
                        @test !ispath(path) && deployment.discovery === nothing
                    finally
                        close(session)
                    end
                end
            end
        end
    end

    @testset "Quit and close wake the native write waiting for its owner" begin
        for shutdown in (:quit, :close)
            with_control_private_core() do socket, directory, daemon
                session = host_session(socket, directory, daemon)
                try
                    prepare_host!(session)
                    machine = session.machine
                    foreign = @async for access in (
                        () -> S.submit!(session, S.Request(S.Quit())),
                        () -> session.ingress,
                    )
                        @test_throws "session state machines belong to the owner task" access()
                    end
                    fetch(foreign)
                    @test machine.lifecycle === R.Ready && !S.effect_pending(machine)
                    S.submit!(session, S.Request(S.SetProperties(); token = 17, payload = "graph"))
                    job = session.active_job = S.Job(S.current_effect(machine), false, session.effect_requests)
                    handle = UInt64(node_id(session.endpoint))
                    S.capture!(session, handle)
                    write = Pod(nothing)
                    worker = session.active_task = @async try
                        S.setparam!(session, job, handle, "Props", write)
                    catch err
                        err
                    end
                    yield()
                    @test !istaskdone(worker) && !machine.mutated
                    if shutdown === :quit
                        @test S.stage!(session.queue, S.ShutdownRequested())
                        S.Agent.do_work(session)
                        @test S._retiring(machine)
                    else
                        close(session)
                        @test session.done
                    end
                    timedwait(() -> istaskdone(worker), 5) === :ok ||
                        error("native write did not wake after shutdown")
                    @test fetch(worker) isa S.Cancelled && job.cancelled
                    @test !machine.mutated
                finally
                    session.done || close(session)
                end
            end
        end
    end

    @testset "A quiet deadline schedules fault compensation as work" begin
        with_control_private_core() do socket, directory, daemon
            session = host_session(socket, directory, daemon)
            try
                prepare_host!(session)
                wait_proof(() -> iszero(S.Agent.do_work(session)), 10, "idle owner turn")
                S.submit!(session.machine, S.Request(S.SetProperties(); payload = "graph"))
                ticket = something(session.machine.effect)
                S.submitted!(session.machine, ticket)
                Clocks.update!(session.source_clock, ticket.deadline)
                @test S.Agent.do_work(session) > 0
                @test something(session.active_job).ticket.effect === S.HoldSources()
                @test S.start_effect!(session) == 0
            finally
                close(session)
            end
        end
    end

    for operation in (:quit, :properties_set)
        @testset "Disconnect with mapped ingress, operation=$operation" begin
            with_control_private_core() do socket, directory, daemon
                session = host_session(socket, directory, daemon)
                try
                    prepare_host!(session)
                    command =
                        operation === :properties_set ?
                        R.RunnerCommand(
                            :properties_set,
                            "graph",
                            Dict("controller:gain" => R.RunnerScalar(:int, Int32(1))),
                        ) : R.RunnerCommand(:quit)
                    ticket = send_pending!(session, command)
                    disconnect_pending!(session, operation)
                    @test drain_failure(session) === nothing
                    @test isempty(session.requests)
                    completion = R.decode_completion(session.ingress.completion)
                    @test completion.header.token == ticket.header.token
                    @test completion.header.result == -5
                    @test occursin("outcome unknown", something(completion.error).message)
                    @test session.ingress.pending === nothing
                    @test session.done && session.exitcode == 1
                finally
                    close(session)
                end
            end
        end
    end

    for disposition in (:fail, :expire)
        @testset "Accepted Quit publication fence $disposition" begin
            with_control_private_core() do socket, directory, daemon
                session = host_session(socket, directory, daemon)
                try
                    prepare_host!(session)
                    S.submit!(session.machine, S.Request(S.Quit()))
                    S.drain!(session)
                    for _ in 1:16
                        pending = something(session.machine.effect)
                        pending.effect isa S.PublishQuit && break
                        S.complete!(session.machine, pending)
                    end
                    ticket = something(session.machine.effect)
                    @test ticket.effect === S.PublishQuit()
                    @test !session.done
                    if disposition === :fail
                        S.update!(
                            session, S.EffectFailed(ticket, "publication failed", false)
                        )
                    else
                        Clocks.update!(session.source_clock, ticket.deadline)
                        Clocks.update!(session.clock, ticket.deadline)
                        S.tick!(session.machine)
                    end
                    S.drain!(session)
                    @test session.done && session.exitcode == 0
                    @test session.machine.lifecycle == R.Offline
                    @test session.machine.effect === nothing
                    @test session.machine.cleanup_failure !== nothing
                    S.update!(session, S.EffectCompleted(ticket, nothing, ticket.deadline))
                    S.update!(session, S.EffectFailed(ticket, "late failure", false))
                    @test session.done && session.exitcode == 0
                    @test isempty(S.take_replies!(session.machine))
                finally
                    close(session)
                end
            end
        end
    end
end
end

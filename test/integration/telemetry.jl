# Included by managed_links.jl --telemetry. Use an unrestricted private core
# for fault injection and the same Stream payload and viewer as the managed tests.
const Export = PipeWireAORTC.InstrumentExport
const Source = PipeWireAORTC.SourceControl

function telemetry_modules()
    modules = Any[]
    for (name, storage, overflow, capacity) in (
        ("command", "copy", "drop-oldest", 1),
        ("detector", "copy", "drop-oldest", 1),
        ("retained", "lease", "drop-oldest", 1),
        ("blocked", "copy", "backpressure", 1),
        ("history", "copy", "drop-oldest", 3),
    )
        args = Dict{String,Any}(
            "node.name" => name,
            "queue.media" => "application/ndarray",
            "queue.storage" => storage,
            "queue.overflow" => overflow,
            "queue.max-buffers" => capacity,
            "capture.props" => Dict(
                "node.name" => name * "-in",
                "node.loop.name" => "data-loop",
                "node.group" => "data",
                "node.sync-group" => "sync.data",
            ),
            "playback.props" => Dict(
                "node.name" => name * "-out",
                "media.name" => name,
                "node.loop.name" => "telemetry-loop",
                "node.sync-group" => "sync.pipewireao-telemetry",
            ),
        )
        push!(modules, Dict("name" => "libpipewire-module-queue", "args" => args))
    end
    # Compose the mode's template with raw core declarations, then use the
    # serialized export for both the native daemon and the analysis validator.
    return mktempdir() do dir
        template = Dict("template" => "telemetry", "args" => popfirst!(modules)["args"])
        template["args"]["queue.max-buffers"] = "@CAPACITY@"
        spec = Dict("core" => "core.conf", "session" => "session.conf")
        mode = Dict("core" => Dict("context.modules" => [template]))
        core = Dict(
            "context.modules" => modules,
            "context.objects" => [
                Dict(
                    "factory" => "spa-node-factory",
                    "args" => Dict(
                        "factory.name" => "support.node.driver",
                        "node.group" => "pipewireao-telemetry",
                    ),
                ),
            ],
        )
        path = joinpath(dir, spec["core"])
        PipeWireAORTC.ScienceExport.write_spa_config(path, core)
        PipeWireAORTC.ScienceExport.write_spa_config(joinpath(dir, spec["session"]), Dict())
        inputs = Export.prepare_mode!(
            dir, spec, mode, Dict(), Dict("CAPACITY" => "1"), PREFIX
        )
        @test only(inputs).node == "command-in"
        Export.D.decode(path, PREFIX)["context.modules"]
    end
end

function bound_properties(s, endpoint)
    name = endpoint["node.name"]
    pid = s.configuration["core.owner"]["pid"]
    until(() -> RTC.find_object(s, name, pid) !== nothing, s, "bind $name")
    return RTC.object_properties(RTC.find_object(s, name, pid))
end

function check_playback!(s, modules)
    sources, sinks = Set{String}(), Set{String}()
    playbacks = Dict{String,String}()
    for item in modules
        PipeWireAORTC.Analysis.observation_queue!(sources, sinks, playbacks, item)
        args = item["args"]
        playback = args["playback.props"]
        capture = args["capture.props"]
        @test capture["node.sync-group"] == "sync.data"
        @test playback["node.sync-group"] == "sync.pipewireao-telemetry"
        props = bound_properties(s, playback)
        @test props["node.sync-group"] == playback["node.sync-group"]
        @test bound_properties(s, capture)["node.sync-group"] == capture["node.sync-group"]
        for key in ("queue.storage", "queue.overflow", "queue.max-buffers")
            @test props[key] == playback[key] == string(args[key])
        end
    end
    @test playbacks == Dict("command-in" => "command-out", "detector-in" => "detector-out")
end

function telemetry_session(socket, dir, daemon)
    path, fixture = attachment_fixture(socket, dir, getpid(daemon), PREFIX)
    config = fixture.config["pipewireao.session"]
    source = Dict(
        "role" => "simulator",
        "pid" => getpid(),
        "control-node" => "control",
        "control-protocol" => "pipewireao.source-control/1",
    )
    config["source"] = source
    config["owners"] = [source]
    config["node.pids"] = Dict(
        "commands" => getpid(),
        "actuator" => getpid(),
        "camera" => getpid(),
        "command-in" => getpid(daemon),
        "detector-in" => getpid(daemon),
    )
    function endpoint_spec(name, port, direction)
        contract = Dict(
            "name" => port,
            "direction" => direction,
            "shape" => [8192],
            "element-type" => "F32_LE",
            "layout" => "ROW_MAJOR",
            "schema" => "test/observations/1",
        )
        return Dict("node.name" => name, "ownership" => "external", "ports" => [contract])
    end
    config["session"] = Dict(
        "sources" => [
            endpoint_spec("commands", "output_1", "output"),
            endpoint_spec("camera", "output_1", "output"),
        ],
        "sinks" => [
            endpoint_spec("actuator", "input_1", "input"),
            endpoint_spec("command-in", "playback_1", "input"),
            endpoint_spec("detector-in", "playback_1", "input"),
        ],
        "links" => [
            Dict("output" => "commands:output_1", "input" => "actuator:input_1"),
            Dict("output" => "commands:output_1", "input" => "command-in:playback_1"),
            Dict("output" => "camera:output_1", "input" => "detector-in:playback_1"),
        ],
    )
    PipeWireAORTC.ScienceExport.write_spa_config(path, fixture.config)
    return RTC.Session(path)
end

function telemetry_run!(resources, s, socket, modules, loss)
    sender = peer!(resources, s, socket)
    peer = peer!(resources, s, socket)
    mailbox = Source.Mailbox(Int64(59); revocation = true)
    control = Filter(
        sender.core,
        "control";
        properties = merge(
            Source.source_properties(mailbox), Dict("node.name" => "control")
        ),
        on_param_changed = Source.ParameterChanged(mailbox),
    )
    push!(resources, control)
    connect!(control; flags = FILTER_INACTIVE, params = mailbox.parameters.params)
    camera = data_stream!(
        resources, sender, "camera", :output; telemetry = true, group = "data"
    )
    commands = data_stream!(
        resources, sender, "commands", :output; telemetry = true, group = "data"
    )
    actuator = data_stream!(
        resources, peer, "actuator", :input; telemetry = true, group = "data"
    )

    # The software owner commits requests on the same MainLoop as the test peers.
    generation, sequence, running = Int64(1), UInt64(0), false
    history = Tuple{Int32,Bool}[]
    m = s.machine
    function pump(predicate, label; fault = false)
        until(s, label) do
            fault || m.failure === nothing || error(m.failure)
            if mailbox.ready[]
                kind, token, requested = Source.resolve_pending!(mailbox)
                if kind == Source.RESET
                    generation += 1
                    sequence = UInt64(0)
                    Source.report_ready!(mailbox, generation, sequence)
                end
                if kind == Source.REVOKE
                    # MediaSession must hold the source before withdrawing survivors.
                    @test !isempty(ids(s.registry))
                end
                kind == Source.QUERY || (running = requested)
                push!(history, (kind, running))
                state = (;
                    running, sequence, acquired_sequence = sequence, completed = false
                )
                Source.publish!(mailbox, control, kind, token, Int32(0), state, generation)
            end
            predicate()
        end
    end
    pump(() -> !RTC.effect_pending(m), "held admission")
    RTC.verify_held_links!(s)
    @test length(s.links) == 3
    check_playback!(s, modules)
    controller = RTC.Identity(11, 12, 13, 14)
    for command in (RTC.InspectWarmup(), RTC.Admit())
        RTC.submit!(m, RTC.Request(command; controller))
        RTC.drain!(s)
    end
    @test m.lifecycle == Runner.Ready
    function perform(command, lifecycle)
        RTC.submit!(m, RTC.Request(command))
        pump(() -> !RTC.effect_pending(m), string(command))
        @test m.lifecycle == lifecycle
    end

    base = ids(s.registry)
    function send(seq)
        @test running && m.lifecycle == Runner.Running
        sequence = UInt64(seq)
        frame = 8 * (generation - 1) + seq
        camera.pending[] = frame
        until(() -> camera.pending[] == 0, s, "detector frame $frame")
        deliver!(s, commands, actuator, frame)
        @test running && m.lifecycle == Runner.Running && m.failure === nothing
    end
    playback = loss === :detector ? "detector-out" : "command-out"
    function viewer()
        sink = data_stream!(resources, peer, "observer", :input; telemetry = true)
        proxy = attach!(resources, s, playback, "observer")
        return (; sink, proxy, identity = only(setdiff(ids(s.registry), base)))
    end
    for epoch in 1:2
        perform(RTC.Start(), Runner.Running)
        @test generation == epoch
        send(1)
        if loss === :control
            foreach(send, 2:8)
        else
            stalled = viewer()
            stalled.sink.hold[] = true
            send(2)
            until(() -> !isempty(stalled.sink.held), s, "viewer holds a playback buffer")
            foreach(send, 3:6)
            @test 1 <= length(stalled.sink.held) <= 3
            detach!(s, stalled)
            close(stalled.proxy)
            send(7)
            fresh = viewer()
            @test fresh.identity != stalled.identity
            send(8)
            samples = fresh.sink.samples
            until(
                () -> !isempty(samples) && last(samples)[1] == 8 * epoch,
                s,
                "fresh playback",
            )
            @test last(samples) == (UInt64(8 * epoch), payload(8 * epoch))
            detach!(s, fresh)
            close(fresh.proxy)
            @test ids(s.registry) == base
        end
        if epoch == 1
            perform(RTC.Stop(), Runner.Ready)
            @test !running
            perform(RTC.Reset(), Runner.Ready)
            @test !running && sequence == 0 && generation == 2
            RTC.verify_held_links!(s)
        end
    end
    @test length(actuator.samples) == 16
    evidence = (; samples = copy(actuator.samples), history = copy(history))
    if loss === :control
        perform(RTC.Stop(), Runner.Ready)
    else
        target = if loss === :command
            "actuator"
        elseif loss === :detector
            "detector-in"
        else
            "command-in"
        end
        node = first(endpoint(s.registry, target, "in"))
        link = only(record for record in s.links if record.input.node == node.id)
        if loss === :queue
            destroy_global!(peer.registry, node.id)
        else
            destroy_global!(peer.registry, link.id)
        end
        @test_logs (:error, "Session fault handling settled") pump(
            () -> RTC.fault_settled(m), "required loss"; fault = true
        )
        if loss === :queue
            @test endpoint(s.registry, "command-in", "in") === nothing
        else
            @test occursin("Required Link", m.failure)
        end
        @test m.lifecycle == Runner.Fault && m.cleanup_failure === nothing
        @test isempty(peer.errors) && isempty(sender.errors)
        @test last(history) == (Source.REVOKE, false)
        @test only(s.sources).previous.details.kind == Source.REVOKE
        @test !running && only(s.sources).previous.sequence == 8
        @test isempty(s.links) && isempty(ids(s.registry))
        RTC.submit!(m, RTC.Request(RTC.Reset()))
        @test only(RTC.take_replies!(m)).outcome == :Failed
        @test m.lifecycle == Runner.Fault
    end
    RTC.submit!(s, RTC.Request(RTC.Quit()))
    pump(() -> s.done, "offline"; fault = loss !== :control)
    @test m.lifecycle == Runner.Offline && isempty(ids(s.registry))
    return evidence
end

@testset "Telemetry policy, command fan-out and required loss" begin
    modules = telemetry_modules()
    native =
        "{ name = libpipewire-module-spa-node-factory } " *
        join(Common.metadata_json.(modules), " ")
    function run_case(loss)
        result = Ref{Any}()
        with_control_private_core(;
            telemetry_loop = true, modules = native, objects = DRIVERS
        ) do socket, dir, daemon
            s = telemetry_session(socket, dir, daemon)
            resources = Any[s]
            try
                result[] = telemetry_run!(resources, s, socket, modules, loss)
            finally
                foreach(close, reverse(resources))
            end
        end
        return result[]
    end
    baseline = run_case(:control)
    for loss in (:detector, :capture, :command, :queue)
        @testset "$loss" begin
            observed = run_case(loss)
            @test observed.history == baseline.history
            @test observed.samples == baseline.samples
        end
    end
    @test run_case(:control) == baseline
end

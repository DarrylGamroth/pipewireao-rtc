# Private managed-core contract check. The test submits the authorized controls
# on MediaSession's connection. It never gives a peer access to link-factory.
module ManagedLinks
using PipeWireAO, PipeWireAORTC, Test
import Clocks
include("../control_private_core.jl")
include("attachment_fixture.jl")

const Common = PipeWireAORTC.Common
const PREFIX = get(
    ENV, "PIPEWIREAO_PREFIX", String(PipeWireAO.LibPipeWire.PipeWireAO_jll.artifact_dir)
)
const FORMAT = NdArrayFormat(NdArray.F32_LE, (8192,); layout = NdArray.ROW_MAJOR)
const EXTENT = 8192 * sizeof(Float32)
const INPUT = "capture"
const OUTPUT = "playback"

function manager(socket, dir, daemon, unit, direct)
    path, snapshot = attachment_fixture(
        socket,
        dir,
        getpid(daemon),
        PREFIX;
        unit = direct ? nothing :
               something(unit, "pipewireao-session@links-$(getpid()).service"),
    )
    # Script cold startup below. Only the transport and on-demand effects are live.
    snapshot.config["pipewireao.session"]["node.pids"]["graph"] = getpid(daemon)
    PipeWireAORTC.ScienceExport.write_spa_config(path, snapshot.config)
    direct && return RTC.Session(path)
    unit === nothing && return RTC.Session(path; manager = Launch.claim_manager(socket))
    clock = Clocks.SystemNanoClock()
    return RTC.Session(
        path;
        clock,
        attachment = (; snapshot..., deadline = Clocks.time_nanos(clock) + 30_000_000_000),
    )
end

function until(f, s, label)
    wait_proof(15, label) do
        RTC.Agent.do_work(s)
        f()
    end
end

function barrier(s)
    seq = PipeWireAO.sync!(s.core)
    b = RTC.Barrier(false, nothing)
    s.barriers[seq] = b
    try
        until(() -> b.done || b.error !== nothing, s, "manager Core sync")
        @test b.error === nothing
    finally
        delete!(s.barriers, seq)
    end
end

function endpoint(registry, name, direction)
    nodes = find_globals(
        registry; interface = PipeWireAO.NODE_INTERFACE, properties = ("node.name" => name,)
    )
    isempty(nodes) && return nothing
    node = only(nodes)
    ports = find_globals(
        registry;
        interface = PipeWireAO.PORT_INTERFACE,
        properties = ("node.id" => string(node.id), "port.direction" => direction),
    )
    isempty(ports) && return nothing
    return (node, only(ports))
end

function peer!(resources, s, socket)
    errors = Cint[]
    core = CoreConnection(
        s.context;
        properties = Dict("remote.name" => socket),
        on_error = (_, _, _, error) -> push!(errors, error.code),
    )
    push!(resources, core)
    registry = Registry(core)
    push!(resources, registry)
    return (; core, registry, errors)
end

function data_stream!(
    resources,
    peer,
    name,
    direction;
    telemetry = false,
    request = nothing,
    group = telemetry ? "pipewireao-telemetry" : "data",
)
    params = (
        Pod(buffers_param(buffers = telemetry ? 3 : 2, blocks = 1, size = EXTENT)),
        Pod(header_metadata_param()),
    )
    pending = Ref(0)
    samples = Tuple{UInt64,Vector{UInt8}}[]
    hold = Ref(false)
    held = StreamBuffer[]
    properties = Dict(
        "node.name" => name,
        "media.type" => "Application",
        "node.want-driver" => "true",
        "node.group" => group,
    )
    negotiated = Ref(false)
    if request !== nothing
        properties["pipewireao.observe.v1"] = request
        properties["media.class"] = "Stream/Input/Application"
    end
    stream = Stream(
        peer.core,
        name;
        properties,
        on_param_changed = (st, id, pod) -> begin
            id == SPA.PARAM_FORMAT || return nothing
            negotiated[] = false
            if pod !== nothing
                P._validate_format(pod, FORMAT, telemetry ? "test/observations/1" : "")
                update_params!(st, params)
                negotiated[] = true
            end
            nothing
        end,
        on_process = st -> begin
            direction === :output && pending[] == 0 && return nothing
            buffer = dequeue_buffer(st)
            buffer === nothing && return nothing
            plane = buffer_data(buffer)
            if direction === :output
                sequence = pending[]
                copyto!(buffer_memory(plane, EXTENT), payload(sequence))
                set_chunk!(plane; size = EXTENT, stride = EXTENT)
                set_buffer_size!(buffer, 8192)
                set_buffer_header!(buffer, BufferHeader(0, 0, 0, 0, UInt64(sequence)))
                pending[] = 0
            elseif length(samples) < 16
                push!(
                    samples,
                    (buffer_header(buffer).sequence, copy(buffer_memory(plane, EXTENT))),
                )
            end
            hold[] ? push!(held, buffer) : queue_buffer!(buffer, st)
            nothing
        end,
    )
    push!(resources, stream)
    connect!(
        stream,
        direction;
        flags = STREAM_MAP_BUFFERS | STREAM_NO_CONVERT | STREAM_DONT_RECONNECT,
        params = (
            ndarray_format(FORMAT; schema = telemetry ? "test/observations/1" : nothing),
            params...,
        ),
    )
    return (; stream, pending, samples, hold, held, negotiated)
end

payload(seq) = reinterpret(UInt8, Float32[mod(i + seq, 293) for i in 1:8192])
links(reg) = find_globals(reg; interface = PipeWireAO.LINK_INTERFACE)
serial(g) = parse(UInt64, g.properties["object.serial"])
ids(reg) = Set((g.id, serial(g)) for g in links(reg))

function endpoints(s, reg, from, to)
    until(s, "$from to $to ports") do
        endpoint(reg, from, "out") !== nothing && endpoint(reg, to, "in") !== nothing
    end
    return endpoint(reg, from, "out"), endpoint(reg, to, "in")
end

function attach!(resources, s, from, to)
    out, input = endpoints(s, s.registry, from, to)
    state = Ref{Any}(nothing)
    failure = Ref{Any}(nothing)
    proxy = Common.selected_link(
        s.registry,
        out,
        input;
        properties = ("object.path" => "test.$from",),
        on_info = (_, info) -> (state[] = PipeWireAO.merge_info(state[], info); nothing),
        on_error = (_, _, err) -> (failure[] = err; nothing),
    )
    push!(resources, proxy)
    until(s, "$from to $to negotiated") do
        failure[] === nothing || throw(failure[])
        state[] !== nothing &&
            state[].state == PipeWireAO.LINK_STATE_ACTIVE &&
            find_global(s.registry, bound_id(proxy)) !== nothing
    end
    info = state[]
    @test (
        info.output_node_id, info.output_port_id, info.input_node_id, info.input_port_id
    ) == (out[1].id, out[2].id, input[1].id, input[2].id)
    @test info.properties["client.id"] == string(s.client_id)
    @test info.format !== nothing
    return proxy
end

function denied!(s, peer, from, to)
    out, input = endpoints(s, peer.registry, from, to)
    before = ids(s.registry)
    empty!(peer.errors)
    proxy = Common.selected_link(peer.registry, out, input)
    try
        until(() -> !isempty(peer.errors), s, "refused peer Link")
        @test only(peer.errors) == -Base.Libc.ENOENT
        barrier(s)
        @test ids(s.registry) == before
    finally
        close(proxy)
    end
end

function deliver!(s, source, sink, seq)
    n = length(sink.samples)
    source.pending[] = seq
    until(() -> source.pending[] == 0, s, "produce $seq")
    until(() -> length(sink.samples) > n, s, "sample $seq")
    @test last(sink.samples) == (UInt64(seq), payload(seq))
end

const P = PipeWireAORTC.ParameterSource
const Runner = PipeWireAORTC.RunnerCodec
const Codec = PipeWireAORTC.ControlCodec

const Bootstrap = PipeWireAORTC.OwnerBootstrapCodec
const Client = PipeWireAORTC.ControlClient

function owner!(resources, s, socket, dir)
    path = joinpath(dir, "parameters.json")
    Common.write_json(
        path,
        Dict(
            "version" => 2,
            "sources" => [
                Dict(
                    "node_name" => "parameter",
                    "graph" => "graph",
                    "inlet" => "inlet",
                    "element_type" => "F32_LE",
                    "shape" => [8192],
                    "layout" => "row-major",
                    "schema" => "",
                ),
            ],
        ),
    )
    project = dirname(Base.active_project())
    code = "using PipeWireAORTC; PipeWireAORTC.ParameterSource.main(ARGS)"
    command = `$(Base.julia_cmd()) --startup-file=no --threads=2,0 --project=$project
            -e $code -- --config $path --remote $socket --bootstrap-node bootstrap --bootstrap-instance 41
            --control-node parameters --control-instance 43`
    child = run(command; wait = false)
    push!(resources, Child(child, "parameter owner"))
    pid = getpid(child)
    wait_proof(90, "bootstrap owner") do
        RTC.Agent.do_work(s)
        process_exited(child) && error("parameter owner exited")
        RTC.find_object(s, "bootstrap", pid) !== nothing && s.controller !== nothing
    end
    object = RTC.find_object(s, "bootstrap", pid)
    owner = RTC.capture_owner(s, UInt64(object.id), Bootstrap.PROFILE, 41, pid)
    ticket = RTC.EffectTicket(
        101,
        1,
        1,
        17,
        RTC.ConfiguringOrigin(),
        RTC.now(s) + 90_000_000_000,
        RTC.ConnectOwners(),
        nothing,
    )
    job = RTC.Job(ticket, false)
    prepared = @async RTC.wait_prepared!(s, job, owner)
    wait_proof(90, "prepared") do
        RTC.Agent.do_work(s)
        istaskdone(prepared)
    end
    fetch(prepared)
    header = Codec.RequestHeader(
        s.controller,
        Int64(41),
        RTC.next_control_token!(s, 0),
        UInt32(2),
        Int64(30_000_000_000),
    )
    set_param!(
        object.proxy,
        SPA.PARAM_PROPS,
        Client.encode_request(Bootstrap.PROFILE, header, Bootstrap.Command(:connect)),
    )
    until(s, "parameter source") do
        process_exited(child) && error("parameter owner exited")
        RTC.find_object(s, "parameters", pid) !== nothing
    end
    declaration = Dict(
        "control-protocol" => RTC.PARAMETER_SOURCE_PROFILE,
        "control-node" => "parameters",
        "control-instance" => 43,
        "pid" => pid,
    )
    s.configuration["owners"] = Any[s.configuration["owners"]..., declaration]
    capture = @async RTC.perform!(s, job, RTC.CaptureParameters())
    until(() -> istaskdone(capture), s, "publish parameter identity")
    fetch(capture)
    return child
end
struct Child
    process::Base.Process
    label::String
end
Base.close(child::Child) = stop_proof_child!(child.process, child.label)

function ready!(s, installed)
    machine = s.machine
    complete(ticket) = RTC.complete!(
        machine, RTC.EffectCompleted(ticket, nothing, Clocks.time_nanos(machine.clock))
    )
    for _ in 1:9
        ticket = RTC.current_effect(machine)
        RTC.submitted!(machine, ticket)
        complete(ticket)
    end
    if installed
        ticket = RTC.current_effect(machine)
        @assert ticket.effect isa RTC.VerifyAdmission
        complete(ticket)
    else
        controller = RTC.Identity(11, 12, 13, 14)
        RTC.submit!(machine, RTC.Request(RTC.InspectWarmup(); token = 1, controller))
        RTC.foreach_reply!(identity, machine)
        RTC.submit!(machine, RTC.Request(RTC.Admit(); token = 2, controller))
        RTC.foreach_reply!(identity, machine)
    end
    @test machine.lifecycle === Runner.Ready
    RTC.drain!(s)
end

function required!(s)
    out, input = endpoints(s, s.registry, "commands", "actuator")
    function pin(pair)
        node, port = pair
        parent = parse(UInt32, node.properties["client.id"])
        for g in (node, port, s.registry[parent])
            obj = RTC.bind_object!(s, g)
            until(() -> obj.info !== nothing, s, "required object")
            RTC.capture!(s, UInt64(g.id))
        end
        contract = RTC.PortContract(
            Dict("shape" => [8192], "element-type" => "F32_LE", "layout" => "ROW_MAJOR")
        )
        return RTC.Endpoint(node.id, port.id, parent, contract)
    end
    ticket = RTC.EffectTicket(
        101,
        1,
        2,
        0,
        RTC.ConfiguringOrigin(),
        RTC.now(s) + 15_000_000_000,
        RTC.ConnectLinks(),
        nothing,
    )
    record = RTC.request_link!(
        s, RTC.Job(ticket, false), "test.command.", 1, (pin(out), pin(input), false)
    )
    until(() -> RTC.link_negotiated!(s, record), s, "required command Link")
    return record
end

function request_view!(resources, s, viewer)
    node, port = endpoint(viewer.registry, OUTPUT, "out")
    request = join((node.id, serial(node), port.id, serial(port)), ':')
    @test RTC.viewer_output(s, request) !== nothing
    @test RTC.viewer_output(s, request * "1") === nothing
    @test RTC.viewer_output(s, "bad") === nothing
    return data_stream!(
        resources,
        viewer,
        RTC.VIEWER_PREFIX * string(node.id),
        :input;
        telemetry = true,
        request,
    )
end

function observe!(resources, s, viewer)
    sink = request_view!(resources, s, viewer)
    _, port = endpoint(viewer.registry, OUTPUT, "out")
    until(s, "managed viewer Link") do
        v = get(s.access.viewers, node_id(sink.stream), nothing)
        v !== nothing && v.active && find_global(s.registry, bound_id(v.proxy)) !== nothing
    end
    v = s.access.viewers[node_id(sink.stream)]
    link = s.registry[bound_id(v.proxy)]
    @test link.properties["client.id"] == string(s.client_id)
    @test link.properties["link.output.port"] == string(port.id)
    return (; sink, identity = (link.id, serial(link)))
end

function detach!(s, view)
    for buffer in view.sink.held
        queue_buffer!(buffer, view.sink.stream)
    end
    empty!(view.sink.held)
    close(view.sink.stream)
    until(() -> view.identity ∉ ids(s.registry), s, "viewer removal")
    barrier(s)
    @test view.identity ∉ ids(s.registry)
end

function receipt(s, token)
    header, _ = Codec.decode_completion(s.ingress.completion; endpoint = :lifecycle)
    return header.token == token ? Runner.decode_completion(s.ingress.completion) : nothing
end

function submit!(s, sender, proxy, origin, token; budget = 30_000_000_000, stale = false)
    node, port = endpoint(sender.registry, "producer", "out")
    output = Runner.ParameterStream(
        node.id, serial(node), port.id, serial(port) + UInt64(stale)
    )
    header = Codec.RequestHeader(
        origin, Int64(101), Int64(token), UInt32(17), Int64(budget)
    )
    command = Runner.RunnerCommand(
        :parameter_ndarray,
        "graph",
        "inlet",
        Runner.ParameterNdArray(FORMAT, nothing, output),
    )
    set_param!(proxy, SPA.PARAM_PROPS, Runner.encode_request(header, command))
    return output
end

function pending!(s, sender, producer, output, token)
    path = P.parameter_prefix(s.parameters.instance)
    is_transfer(g) = startswith(get(g.properties, "object.path", ""), path)
    until(s, "authorized parameter Link") do
        s.machine.failure === nothing || error(string(s.machine.failure))
        reply = receipt(s, token)
        reply === nothing || error(string(reply))
        any(is_transfer, links(sender.registry)) &&
            stream_state(producer.stream) ==
            PipeWireAO.LibPipeWire.PW_STREAM_STATE_STREAMING
    end
    link = only(filter(is_transfer, links(sender.registry)))
    @test link.properties["client.id"] == string(s.client_id)
    @test get(link.properties, "object.linger", "false") != "true"
    @test link.properties["link.output.node"] == string(output.node)
    @test link.properties["link.output.port"] == string(output.port)
    @test serial(sender.registry[output.node]) == output.node_serial
    @test serial(sender.registry[output.port]) == output.port_serial
    owner = sender.registry[UInt32(s.parameters.handle)]
    input = sender.registry[parse(UInt32, link.properties["link.input.node"])]
    @test owner.properties["client.id"] == input.properties["client.id"]
    @test serial(owner) == s.captured[owner.id].serial
    @test input.properties["node.name"] == link.properties["object.path"]
    @test producer.negotiated[]
    @test get(link.properties, "link.input.port", "") == string(
        only(
            find_globals(
                sender.registry;
                interface = PipeWireAO.PORT_INTERFACE,
                properties = ("node.id" => string(input.id), "port.direction" => "in"),
            ),
        ).id,
    )
    return (link.id, serial(link))
end

function complete!(s, producer, consumer, token, seq)
    n = length(consumer.samples)
    producer.pending[] = seq
    until(s, "publication") do
        s.machine.failure === nothing || error(string(s.machine.failure))
        receipt(s, token) !== nothing && length(consumer.samples) > n
    end
    barrier(s)
    reply = receipt(s, token)
    @test reply.result.outcome == Runner.Submitted
    @test !reply.result.details.active_adoption_observed
    @test length(consumer.samples) == n + 1
    @test last(consumer.samples) == (UInt64(n + 1), payload(seq))
    @test !any(
        g -> startswith(
            get(g.properties, "object.path", ""),
            P.parameter_prefix(s.parameters.instance),
        ),
        links(s.registry),
    )
end

function receive!(resources, s, socket, sender, producer, viewer, source, owner, ending)
    name = "pipewireao.rtc.controller.managed-links"
    marker = Filter(
        sender.core,
        name;
        properties = RTC.endpoint_properties(
            PipeWireAORTC.ControlClient.CONTROLLER_PROFILE, Int64(89), name
        ),
    )
    push!(resources, marker)
    connect!(marker; flags = FILTER_INACTIVE)
    child = owner!(resources, s, socket, dirname(socket))
    consumer = data_stream!(resources, sender, "consumer", :input)
    attach!(resources, s, "parameter", "consumer")
    m = s.registry[node_id(marker)]
    origin = Codec.ControllerIdentity(m.id, serial(m), Int64(89))
    @test EXTENT > Codec._MAX_REQUEST
    graph = Filter(sender.core, "graph"; properties = Dict("node.name" => "graph"))
    push!(resources, graph)
    connect!(
        graph;
        flags = FILTER_INACTIVE | FILTER_ASYNC,
        params = [Pod(PipeWireAO.props_param(SPA.Props(["test" => Pod(true)])))],
    )
    until(s, "graph") do
        RTC.find_object(s, "graph", getpid()) !== nothing &&
            find_global(sender.registry, node_id(s.endpoint)) !== nothing
    end
    s.graphs["graph"] = UInt64(node_id(graph))
    RTC.capture!(s, UInt64(node_id(graph)))
    spec = s.configuration["session"]
    spec["sources"] = Any[
        spec["sources"]...,
        Dict(
            "node.name" => "parameter",
            "factory" => "pipewireao.runtime-parameter",
            "ports" => [
                Dict(
                    "element-type" => "F32_LE",
                    "shape" => [8192],
                    "layout" => "ROW_MAJOR",
                ),
            ],
        ),
    ]
    push!(
        s.declared_links,
        only(
            PipeWireAORTC.DeploymentConfiguration.session_links(
                Dict(
                    "links" =>
                        [Dict("output" => "parameter:output_1", "input" => "graph:inlet")],
                ),
            ),
        ),
    )
    advertised = Ref{Any}(nothing)
    proxy = PipeWireAO.bind(
        sender.registry,
        sender.registry[node_id(s.endpoint)],
        Node;
        on_info = (_, info) ->
            (advertised[] = PipeWireAO.merge_info(advertised[], info); nothing),
    )
    push!(resources, proxy)
    until(() -> advertised[] !== nothing, s, "session advertisement")
    props = advertised[].properties
    @test props["pipewireao.rtc-control.parameter-ndarray"] == "true"
    @test props["pipewireao.rtc-control.parameter-source.id"] == string(s.parameters.handle)
    @test props["pipewireao.rtc-control.parameter-source.serial"] ==
        string(s.captured[UInt32(s.parameters.handle)].serial)
    commands = data_stream!(resources, sender, "commands", :output)
    actuator = data_stream!(resources, owner, "actuator", :input)
    required = required!(s)
    base = ids(s.registry)
    submit(token; kwargs...) = submit!(s, sender, proxy, origin, token; kwargs...)
    output = submit(1)
    pending!(s, sender, producer, output, 1)
    complete!(s, producer, consumer, 1, 42)
    deliver!(s, commands, actuator, 1)
    @test ids(s.registry) == base
    if ending === :control
        for (token, seq) in ((2, 43), (4, 44))
            output = submit(token)
            pending!(s, sender, producer, output, token)
            token == 2 && deliver!(s, commands, actuator, 2)
            complete!(s, producer, consumer, token, seq)
            token == 4 && deliver!(s, commands, actuator, 3)
        end
        return (; commands = actuator.samples, parameters = consumer.samples)
    end
    view = observe!(resources, s, viewer)
    view.sink.hold[] = true
    for seq in 10:17
        source.pending[] = seq
        until(() -> source.pending[] == 0, s, "bounded telemetry")
    end
    @test 1 <= length(view.sink.held) <= 3
    output = submit(2)
    transfer = pending!(s, sender, producer, output, 2)
    @test ids(s.registry) == union(base, [view.identity, transfer])
    deliver!(s, commands, actuator, 2)
    old_serial = serial(s.registry[node_id(view.sink.stream)])

    detach!(s, view)
    replacement = observe!(resources, s, viewer)
    @test replacement.identity != view.identity
    @test transfer in ids(s.registry)
    # The old callback must not retire the successor, even after numeric ID reuse.
    RTC.update!(s, RTC.ViewerChanged(node_id(replacement.sink.stream), old_serial, false, 0))
    complete!(s, producer, consumer, 2, 43)
    @test ids(s.registry) == union(base, [replacement.identity])
    output = submit(3)
    transfer = pending!(s, sender, producer, output, 3)
    close(producer.stream)
    until(() -> receipt(s, 3) !== nothing, s, "producer loss")
    @test receipt(s, 3).header.result < 0
    barrier(s)
    @test ids(s.registry) == union(base, [replacement.identity])
    @test length(consumer.samples) == 2
    @test s.machine.failure === nothing
    producer = data_stream!(resources, sender, "producer", :output)
    until(
        () -> endpoint(sender.registry, "producer", "out") !== nothing,
        s,
        "producer replacement",
    )
    fresh = submit(4)
    @test fresh.node_serial != output.node_serial
    pending!(s, sender, producer, fresh, 4)
    complete!(s, producer, consumer, 4, 44)
    deliver!(s, commands, actuator, 3)
    source.pending[] = 20
    until(
        () ->
            !isempty(replacement.sink.samples) &&
            first(last(replacement.sink.samples)) == 20,
        s,
        "fresh viewer frame",
    )
    @test last(replacement.sink.samples) == (UInt64(20), payload(20))
    @test RTC.link_negotiated!(s, required)
    @test s.machine.failure === nothing
    @test node_id(s.endpoint) ∉ (g.id for g in globals(viewer.registry))
    submit(5; stale = true)
    until(() -> receipt(s, 5) !== nothing, s, "stale producer refusal")
    @test receipt(s, 5).header.result < 0
    @test length(consumer.samples) == 3
    @test ids(s.registry) == union(base, [replacement.identity])
    if ending === :required
        detach!(s, replacement)
        @test ids(s.registry) == base
        close(required.proxy)
        until(() -> s.machine.failure !== nothing, s, "required Link fault")
        @test occursin("Required Link", s.machine.failure)
    else
        last_output = submit(6; budget = ending === :expire ? 800_000_000 : 10_000_000_000)
        last_link = pending!(s, sender, producer, last_output, 6)
        @test ids(s.registry) == union(base, [replacement.identity, last_link])
        if ending === :owner
            kill(child)
        elseif ending === :shutdown
            # Stop after local submission and before dispatching the factory reply.
            delayed = request_view!(resources, s, viewer)
            until(s, "unacknowledged viewer proxy") do
                pending = get(s.access.viewers, node_id(delayed.stream), nothing)
                pending !== nothing && pending.proxy !== nothing
            end
            pending = s.access.viewers[node_id(delayed.stream)]
            @test !pending.active
            RTC.update!(s, RTC.ShutdownRequested())
            RTC.drain!(s)
        end
        until(s, "overlap cleanup") do
            last_link ∉ ids(sender.registry) && replacement.identity ∉ ids(sender.registry)
        end
        @test isempty(s.access.viewers)
        @test length(consumer.samples) == 3
        @test producer.pending[] == 0
        if ending === :shutdown
            barrier(s)
            @test !any(
                g -> startswith(get(g.properties, "object.path", ""), RTC.VIEWER_PREFIX),
                links(s.registry),
            )
            @test s.machine.failure === nothing
        else
            @test s.machine.fault_unknown
            @test s.machine.failure !== nothing
        end
    end
    return (; commands = actuator.samples, parameters = consumer.samples)
end

function gui!(resources, s, socket, source)
    base = ids(s.registry)
    proc = run(
        pipeline(
            addenv(
                `$(ENV["RTC_TEST_GUI_READER"]) managed_queue_reader --ignored --nocapture`,
                "PIPEWIREAO_REMOTE" => socket,
            );
            stdout,
            stderr,
        );
        wait = false,
    )
    push!(resources, Child(proc, "GUI reader"))
    seq = 100
    until(s, "GUI") do
        if source.pending[] == 0
            source.pending[] = seq
            seq += 1
        end
        process_exited(proc)
    end
    @test success(proc)
    until(
        () ->
            (s.access === nothing || isempty(s.access.viewers)) && ids(s.registry) == base,
        s,
        "viewer teardown",
    )
    source.pending[] = 0

end

function exercise!(resources, s, socket, ending)
    sender = peer!(resources, s, socket)
    viewer = peer!(resources, s, socket)
    owner = peer!(resources, s, socket)
    source = data_stream!(resources, sender, "source", :output; telemetry = true)
    data_stream!(resources, viewer, "viewer", :input; telemetry = true)
    producer = data_stream!(resources, sender, "producer", :output)
    data_stream!(resources, owner, "receiver", :input)
    attach!(resources, s, "source", INPUT)
    if ending === :direct
        @test s.access === nothing
        return gui!(resources, s, socket, source)
    end
    reg = viewer.registry
    out, _ = endpoints(s, reg, OUTPUT, "viewer")
    @test !any(
        g -> get(g.properties, "factory.name", "") == PipeWireAO.LINK_FACTORY, globals(reg)
    )
    @test all(g -> g.permissions == RTC.PERM_READ, out)
    port = PipeWireAO.bind(reg, out[2], Port)
    node = PipeWireAO.bind(reg, out[1], Node)
    try
        enum_params!(port, SPA.PARAM_ENUM_FORMAT)
        subscribe_params!(node, (SPA.PARAM_PROPS,))
        until(() -> length(viewer.errors) >= 2, s, "viewer method refusals")
        @test viewer.errors == fill(-Base.Libc.EACCES, 2)
    finally
        close(port)
        close(node)
    end
    denied!(s, viewer, OUTPUT, "viewer")
    denied!(s, owner, "producer", "receiver")
    base = ids(s.registry)
    @assert s.machine.failure === nothing
    @test RTC.viewer_output(
        s, join((out[1].id, serial(out[1]), out[2].id, serial(out[2])), ':')
    ) !== nothing
    daemon = s.registry[parse(UInt32, out[1].properties["client.id"])]
    pid = s.configuration["core.owner"]["pid"]
    @test RTC.internal_core_client(s.access, daemon.properties, pid)
    @test !RTC.internal_core_client(s.access, daemon.properties, pid + 1)
    @test !RTC.internal_core_client(
        s.access, merge(daemon.properties, Dict("pipewire.sec.socket" => "peer")), pid
    )
    if ending !== :control && haskey(ENV, "RTC_TEST_GUI_READER")
        gui!(resources, s, socket, source)
    end
    @test ids(s.registry) == base
    receive!(resources, s, socket, sender, producer, viewer, source, owner, ending)
end

const DRIVERS = """
      { factory = spa-node-factory args = {
          factory.name = support.node.driver node.name = driver node.loop.name = telemetry-loop
          priority.driver = 200000 node.group = pipewireao-telemetry } }
      { factory = spa-node-factory args = {
          factory.name = support.node.driver node.name = data-driver node.loop.name = data-loop
          priority.driver = 100 node.group = data } }
      """

function check(unit, ending)
    metadata = join(
        (
            "{ type = $(r.type) size = $(r.size) required = false }" for
            r in PipeWireAORTC.Common.TELEMETRY_METADATA
        ),
        ' ',
    )
    queue = """
    { name = libpipewire-module-spa-node-factory }
    { name = libpipewire-module-queue args = {
        node.name = test.intensity-queue
        queue.max-buffers = 1
        queue.storage = copy
        queue.overflow = drop-oldest
        queue.media = application/ndarray
        metadata = [ $metadata ]
        capture.props = { node.name = capture node.loop.name = telemetry-loop
            node.group = pipewireao-telemetry }
        playback.props = { node.name = playback node.loop.name = telemetry-loop
            media.class = Data/Source media.name = mean-pupil-intensity
            node.group = pipewireao-telemetry device.api = pipewireao.queue queue.max-buffers = 1 queue.storage = copy queue.overflow = drop-oldest }
    } }
    """
    objects = DRIVERS
    site_access =
        unit === nothing ? nothing : (; unit, directory = ENV["RTC_TEST_ACCESS_DIR"])
    result = Ref{Any}()
    with_control_private_core(;
        telemetry_loop = true,
        managed = unit === nothing && ending !== :direct,
        site_access,
        remote_name = "links",
        modules = queue,
        objects,
    ) do socket, dir, daemon
        s = manager(socket, dir, daemon, unit, ending === :direct)
        resources = Any[s]
        try
            ready!(s, unit !== nothing)
            result[] = exercise!(resources, s, socket, ending)
        finally
            foreach(close, reverse(resources))
        end
    end
    return result[]
end
if ARGS == ["--telemetry"]
    include("telemetry.jl")
else
    @testset "Managed Links" begin
        unit = get(ENV, "RTC_TEST_MANAGER_UNIT", nothing)
        unit === nothing && haskey(ENV, "RTC_TEST_GUI_READER") && check(nothing, :direct)
        control = check(unit, :control)
        for ending in (:required, :expire, :owner, :shutdown)
            @testset "$ending" begin
                result = check(unit, ending)
                @test result == control
            end
        end
    end
end
end

# An observation is a request on the consumer Stream itself. The peer cannot
# name another input. Never put these optional Links in the required cohort.
const VIEWER_PREFIX = "pipewireao.observe.v1."
const MAX_VIEWERS = 32
const VIEWER_SETUP_NS = Int64(5_000_000_000)

mutable struct Viewer
    stream::Global
    deadline::Int64
    selection::Union{Nothing,NTuple{4,Global}}
    proxy::Union{Nothing,PipeWireAO.Link}
    active::Bool
    retired::Bool
end

# Native callbacks only stage observations. A later Stream may reuse this
# numeric ID before a delayed removal or negotiation error is dispatched.
struct ViewerChanged <: AbstractEvent
    id::UInt32
    serial::UInt64
    active::Bool
    received::Int64
end

function update!(session, event::ViewerChanged)
    viewer = get(session.access.viewers, event.id, nothing)
    viewer !== nothing && _serial(viewer.stream.properties) == event.serial ||
        return nothing
    selected = viewer.selection
    if event.active && !viewer.retired &&
        (viewer.active || event.received < viewer.deadline) &&
        selected !== nothing &&
        all(g -> Common.current_global(session.registry, g), selected)
        viewer.active = true
    else
        viewer.retired = true
    end
    return nothing
end

function request_viewer!(session, access, stream)
    startswith(get(stream.properties, "node.name", ""), VIEWER_PREFIX) || return nothing
    client = tryparse(UInt32, get(stream.properties, "client.id", ""))
    client === nothing && return nothing
    haskey(access.clients, client) &&
    access.clients[client] == registry_serial(session, client) || return nothing
    length(access.viewers) < MAX_VIEWERS || return nothing
    bind_object!(session, stream)
    retire_viewer!(access, stream.id)
    access.viewers[stream.id] = Viewer(
        stream, now(session) + VIEWER_SETUP_NS, nothing, nothing, false, false
    )
    return nothing
end

function viewer_output(session, request)
    ncodeunits(request) <= 63 || return nothing
    fields = split(request, ':'; limit = 5)
    length(fields) == 4 || return nothing
    node_id = tryparse(UInt32, fields[1])
    port_id = tryparse(UInt32, fields[3])
    (node_id === nothing || port_id === nothing) && return nothing
    node = find_global(session.registry, node_id)
    port = find_global(session.registry, port_id)
    node !== nothing &&
    node.type == PipeWireAO.NODE_INTERFACE &&
    get(node.properties, "object.serial", "") == fields[2] &&
    port !== nothing &&
    port.type == PipeWireAO.PORT_INTERFACE &&
    get(port.properties, "object.serial", "") == fields[4] &&
    get(port.properties, "node.id", "") == string(node_id) &&
    get(port.properties, "port.direction", "") == "out" || return nothing
    core = session.configuration["core.owner"]
    # Optional playback Nodes need not appear in the required graph mapping.
    # Require a native queue in this daemon, never a peer claiming its name.
    client = tryparse(UInt32, get(node.properties, "client.id", ""))
    client === nothing && return nothing
    peer = find_global(session.registry, client)
    peer !== nothing &&
    peer.type == PipeWireAO.CLIENT_INTERFACE &&
    internal_core_client(session.access, peer.properties, core["pid"]) || return nothing
    return (node, port)
end

function attach_viewer!(session, viewer)
    stream = viewer.stream
    consumer = find_object(session, stream.id)
    consumer === nothing && return false
    consumer.info === nothing && return true
    properties = object_properties(consumer)
    startswith(get(properties, "media.class", ""), "Stream/Input/") || return false
    request = get(properties, "pipewireao.observe.v1", "")
    output = viewer_output(session, request)
    output === nothing && return false
    queue = bind_object!(session, first(output))
    queue.info === nothing && return true
    props = object_properties(queue)
    get(props, "device.api", "") == "pipewireao.queue" &&
    get(props, "pipewireao.graph.group.class", "") == "Queue" &&
    something(tryparse(UInt32, get(props, "queue.max-buffers", "")), 0) > 0 &&
    endswith(get(props, "media.class", ""), "/Source") &&
    get(props, "queue.storage", "") == "copy" &&
    get(props, "queue.overflow", "") == "drop-oldest" &&
    !isempty(get(props, "pipewireao.queue.id", "")) || return false
    inputs = find_globals(
        session.registry;
        interface = PipeWireAO.PORT_INTERFACE,
        properties = ("node.id" => string(stream.id),),
    )
    isempty(inputs) && return true
    length(inputs) == 1 || return false
    input = only(inputs)
    get(input.properties, "port.direction", "") == "in" &&
    isempty(ParameterSource.parameter_input_links(session.registry, input.id)) ||
        return false
    viewer.selection = (output..., stream, input)
    expected = (output[1].id, output[2].id, stream.id, input.id)
    queue_events = session.queue
    # Native iteration can straddle setup expiry. Capture receipt before owner dispatch.
    clock = session.source_clock
    id, serial = stream.id, _serial(stream.properties)
    retired = ViewerChanged(id, serial, false, 0)
    viewer.proxy = Common.selected_link(
        session.registry,
        output,
        (stream, input);
        properties = ("object.path" => VIEWER_PREFIX * stream.properties["object.serial"],),
        on_info = (_, info) -> begin
            actual = (
                info.output_node_id,
                info.output_port_id,
                info.input_node_id,
                info.input_port_id,
            )
            if actual != expected || info.state in
               (PipeWireAO.LINK_STATE_ERROR, PipeWireAO.LINK_STATE_UNLINKED)
                stage!(queue_events, retired)
            elseif info.state == PipeWireAO.LINK_STATE_ACTIVE
                stage!(queue_events, ViewerChanged(id, serial, true, Clocks.time_nanos(clock)))
            end
            nothing
        end,
        on_error = (_, _, _) -> stage!(queue_events, retired),
        on_removed = _ -> stage!(queue_events, retired),
    )
    return true
end

function retire_viewer!(access, id)
    viewer = pop!(access.viewers, id, nothing)
    viewer === nothing || viewer.proxy === nothing || close(viewer.proxy)
    return nothing
end

function viewer_global_removed!(access, removed)
    for (id, viewer) in access.viewers
        selected = viewer.selection
        if id == removed || (selected !== nothing && any(g -> g.id == removed, selected))
            retire_viewer!(access, id)
        end
    end
    return nothing
end

function service_viewers!(session)
    viewers = session.access.viewers
    for (id, viewer) in viewers
        keep =
            !session.done &&
            !_is_quit(session.machine.request) &&
            session.machine.failure === nothing &&
            !viewer.retired &&
            (
                viewer.active || (
                    now(session) < viewer.deadline &&
                    Common.current_global(session.registry, viewer.stream)
                )
            )
        if keep && viewer.proxy === nothing
            keep = attach_viewer!(session, viewer)
        end
        if !keep
            retire_viewer!(session.access, id)
        end
    end
end

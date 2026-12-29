# Opt-in SDK 5 comparison for RTC #112. Run with the pinned PipeWireAO.jl
# test checkout described in docs/validation/media-session-events-20261229.md.
using PipeWireAO, PipeWireAORTC, Test
const S = PipeWireAORTC.MediaSession
const PW = PipeWireAO.LibPipeWire

# Reuse the binding's native callback fixtures, including its copy failure,
# reentrancy and teardown checks. These test helpers are not a runtime API.
module Fixtures
using PipeWireAO
include(joinpath(pkgdir(PipeWireAO), "test", "current_info.jl"))
end
const F = Fixtures

function compare_events(tracker, updates, exceptions)
    queue = S.EventQueue()
    callback =
        first(updates) isa LinkInfo ?
        (_, info) -> S.stage!(queue, S.LinkUpdated(UInt64(1), info)) :
        S.object_callbacks(queue, first(updates).id, UInt64(101)).on_info
    listener = F.tracker_raw_listener(tracker, callback)
    snapshots = try
        values = map(updates) do update
            F.invoke_tracker_info(tracker, update; raw_listener = listener)
        end
        @test all(_ -> current_info(tracker) === last(values), updates)
        if first(updates) isa LinkInfo
            # A failed state conversion cannot enqueue a partial update.
            bad = Ref(
                PW.pw_link_info(
                    13, 1, 2, 3, 4, LINK_CHANGE_STATE, 123456, C_NULL, C_NULL, C_NULL
                ),
            )
            F.invoke_tracker_native(listener, bad)
            @test listener.owner.callback_error[] isa ArgumentError
        end
        values
    finally
        close(listener)
        close(tracker)
    end
    @test queue.count == length(updates) && queue.overflow === nothing
    current = nothing
    for (index, (update, snapshot)) in enumerate(zip(updates, snapshots))
        raw = S.next_event!(queue).info
        @test all(k -> getfield(raw, k) == getfield(update, k), fieldnames(typeof(raw)))
        current = S._merge_info(current, raw)
        differences = filter(fieldnames(typeof(current))) do key
            getfield(current, key) != getfield(snapshot, key)
        end
        @test differences == exceptions[index]
    end
    @test queue.count == queue.bytes == 0
    return snapshots
end

function compare_trackers(node)
    props = Dict("node.name" => "event-test")
    parameters = [ParamInfo(3, 1, 99, 41)]
    changed = [ParamInfo(3, 7, 88, 51)]
    tracker = F.tracker_fixture(
        node, NodeInfo, PW.pw_node_events, PipeWireAO._listener_node_events
    )
    delta(
        mask; params = parameters, state = PipeWireAO.NODE_STATE_RUNNING, properties = props
    ) = NodeInfo(7, 8, 9, mask, 2, 3, state, nothing, properties, params)
    updates = (
        delta(NODE_CHANGE_PROPERTIES),
        delta(NODE_CHANGE_STATE; state = PipeWireAO.NODE_STATE_ERROR),
        delta(NODE_CHANGE_STATE),
        delta(NODE_CHANGE_INPUT_PORTS),
        delta(NODE_CHANGE_OUTPUT_PORTS),
        delta(NODE_CHANGE_PROPERTIES; properties = Dict{String,String}()),
        delta(NODE_CHANGE_PARAMS),
        delta(NODE_CHANGE_PARAMS; params = changed),
    )
    # Do not clear a populated native parameter list here. Both SDK 5
    # trackers abort on that transition. See the separate validation record.
    nodes = compare_events(
        tracker, updates, ((), (), (), (), (), (), (:params,), (:params,))
    )
    @test nodes[2].state == PipeWireAO.NODE_STATE_ERROR
    @test nodes[3].state == PipeWireAO.NODE_STATE_RUNNING
    @test (nodes[4].n_input_ports, nodes[4].n_output_ports) == (2, 0)
    @test (nodes[5].n_input_ports, nodes[5].n_output_ports) == (2, 3)
    @test isempty(nodes[6].properties)
    @test nodes[7].params == [ParamInfo(3, 1, 1, 0)]
    @test nodes[8].params == [ParamInfo(3, 7, 2, 0)]

    port = F.tracker_test_object(Port, node, PW.pw_port_events)
    tracker = F.tracker_fixture(
        port, PortInfo, PW.pw_port_events, PipeWireAO._listener_port_events
    )
    ports = compare_events(
        tracker,
        (
            PortInfo(
                8, PipeWireAO.DIRECTION_OUTPUT, PORT_CHANGE_PROPERTIES, props, ParamInfo[]
            ),
            PortInfo(8, PipeWireAO.DIRECTION_OUTPUT, PORT_CHANGE_PARAMS, props, parameters),
            PortInfo(8, PipeWireAO.DIRECTION_INPUT, PORT_CHANGE_PARAMS, props, changed),
            PortInfo(
                8,
                PipeWireAO.DIRECTION_INPUT,
                PORT_CHANGE_PROPERTIES,
                Dict{String,String}(),
                ParamInfo[],
            ),
        ),
        ((), (:params,), (:direction, :params), (:direction, :params)),
    )
    @test ports[3].direction == PipeWireAO.DIRECTION_OUTPUT
    @test ports[3].params == [ParamInfo(3, 7, 2, 0)]
    @test isempty(ports[4].properties) && ports[4].direction == PipeWireAO.DIRECTION_OUTPUT

    link = F.tracker_test_object(Link, node, PW.pw_link_events)
    tracker = F.tracker_fixture(
        link, LinkInfo, PW.pw_link_events, PipeWireAO._listener_link_events
    )
    format = Pod(Int32(44))
    info(mask, state; output = 1, pod = nothing) =
        LinkInfo(13, output, 2, 3, 4, mask, state, nothing, pod, props)
    updates = (
        info(LINK_CHANGE_PROPERTIES, PipeWireAO.LINK_STATE_ACTIVE),
        info(LINK_CHANGE_FORMAT, PipeWireAO.LINK_STATE_ACTIVE; pod = format),
        info(LINK_CHANGE_STATE, PipeWireAO.LINK_STATE_PAUSED),
        info(LINK_CHANGE_STATE, PipeWireAO.LINK_STATE_ERROR),
        info(LINK_CHANGE_STATE, PipeWireAO.LINK_STATE_ACTIVE; output = 99),
        info(LINK_CHANGE_FORMAT, PipeWireAO.LINK_STATE_INIT),
    )
    # The RTC merger and tracker both retain the first endpoint. Only raw
    # validation before merging can see the fourth-to-fifth event mismatch.
    links = compare_events(tracker, updates, map(_ -> (), updates))
    @test links[3].state == PipeWireAO.LINK_STATE_PAUSED
    @test links[4].state == PipeWireAO.LINK_STATE_ERROR
    @test links[5].output_node_id == 1 && updates[5].output_node_id == 99
    @test links[6].format === nothing
    @test links[2].format.data !== format.data
    @test !hasmethod(track_info!, Tuple{Client})
    @test !hasmethod(track_info!, Tuple{Factory})
    return nodes, links
end

function measure_burst(label, deliver, queue)
    n = length(queue.records)
    samples = Float64[]
    for trial in 0:21
        measurement = @timed for _ in 1:n
            deliver()
        end
        @assert queue.count == n && queue.overflow === nothing
        if trial == 0
            deliver()
            @assert queue.overflow !== nothing
            println(
                label,
                " events=",
                n,
                " charged_bytes=",
                queue.bytes,
                " retained_queue_bytes=",
                Base.summarysize(queue),
            )
            queue.overflow = nothing
        else
            push!(samples, measurement.time * 1e9 / n)
        end
        while S.next_event!(queue) !== nothing
        end
        @assert queue.bytes == 0
        if trial == 21
            println(
                label,
                " median_batch_ns_per_event=",
                sort!(samples)[11],
                " final_batch_julia_bytes_per_event=",
                measurement.bytes / n,
            )
        end
    end
end

function measure_callbacks(node)
    queue = S.EventQueue()
    tracker = F.tracker_fixture(
        node, NodeInfo, PW.pw_node_events, PipeWireAO._listener_node_events
    )
    callbacks = S.object_callbacks(queue, UInt32(7), UInt64(101))
    raw = F.tracker_raw_listener(tracker, callbacks.on_info)
    try
        initial = NodeInfo(
            7,
            8,
            9,
            NODE_CHANGE_PROPERTIES | NODE_CHANGE_PARAMS,
            0,
            0,
            PipeWireAO.NODE_STATE_CREATING,
            nothing,
            Dict("node.name" => "event-test", "client.id" => "2", "object.serial" => "101"),
            [ParamInfo(3, 1, 0, 0)],
        )
        F.invoke_tracker_info(tracker, initial)
        native = Ref(
            PW.pw_node_info(
                7,
                8,
                9,
                NODE_CHANGE_STATE,
                0,
                0,
                Int32(PipeWireAO.NODE_STATE_RUNNING),
                C_NULL,
                C_NULL,
                C_NULL,
                0,
            ),
        )
        measure_burst("raw", () -> F.invoke_tracker_native(raw, native), queue)
        # Optimistic lower-work comparison. This models a snapshot available
        # immediately after native merging, without a second raw validation.
        measure_burst(
            "snapshot", () -> begin
                F.invoke_tracker_native(tracker.listener, native)
                callbacks.on_info(node, current_info(tracker))
            end, queue
        )
    finally
        close(raw)
        close(tracker)
    end
end

@testset "SDK 5 callback and MediaSession event comparison" begin
    context = Context()
    core = CoreConnection(context; self = true)
    node = create_object(
        core,
        "adapter",
        Node;
        properties = Dict(
            "factory.name" => "support.null-audio-sink", "node.name" => "event-test"
        ),
    )
    nodes, links = try
        snapshots = compare_trackers(node)
        measure_callbacks(node)
        snapshots
    finally
        destroy_object!(core, node)
        close(core)
        close(context)
    end
    @test nodes[1].properties["node.name"] == "event-test"
    @test nodes[7].params == [ParamInfo(3, 1, 1, 0)]
    @test pod_value(Int32, links[2].format) == 44
end

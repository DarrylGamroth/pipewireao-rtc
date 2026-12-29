# Included by media_session_objects.jl. Queue the whole burst first, then
# check every owner decision. A final snapshot would miss the transient loss.
function queue_object!(runtime, object, updates...)
    callbacks = object_callbacks(runtime.queue, object.id, object.serial)
    for info in updates
        callbacks.on_info(object.proxy, info)
    end
end
drain_one!(runtime) = update!(runtime, popfirst!(runtime.queue))

function observed_object!(runtime, ::Type{I}, serial = UInt64(101)) where {I}
    properties = Dict("object.serial" => string(serial))
    object = Object{TestProxy,I}(11, serial, properties, TestProxy(false), nothing, false)
    runtime.objects[object.id] = object
    return object
end

@testset "Queued Node deltas preserve the event that lost admission" begin
    runtime = TestRuntime()
    object = observed_object!(runtime, NodeInfo)
    props = Dict("node.name" => "science")
    params = [ParamInfo(3, 1, 99, 41)]
    node(
        mask;
        state = PipeWireAO.NODE_STATE_RUNNING,
        error = nothing,
        values = params,
        properties = props,
    ) = NodeInfo(11, 8, 9, mask, 3, 4, state, error, properties, values)
    properties = PipeWireAO.NODE_CHANGE_PROPERTIES
    state = PipeWireAO.NODE_CHANGE_STATE
    parameters = PipeWireAO.NODE_CHANGE_PARAMS
    initial = node(properties; state = PipeWireAO.NODE_STATE_ERROR, error = "ignored")
    changed = [ParamInfo(3, 7, 88, 51)]
    queue_object!(
        runtime,
        object,
        initial,
        node(parameters),
        node(state; state = PipeWireAO.NODE_STATE_ERROR, error = "lost"),
        node(state),
        node(parameters; values = changed),
        node(parameters; values = ParamInfo[]),
        node(properties; properties = Dict{String,String}()),
    )
    @test object.info === nothing && isempty(runtime.machine.losses)
    drain_one!(runtime)
    first = object.info
    @test first.change_mask == properties && first.properties == props
    @test first.state == PipeWireAO.NODE_STATE_CREATING && first.error === nothing
    @test (first.max_input_ports, first.max_output_ports) == (8, 9)
    @test (first.n_input_ports, first.n_output_ports) == (0, 0) && isempty(first.params)
    capture!(runtime, UInt64(11))
    drain_one!(runtime)
    second = object.info
    @test second.change_mask == properties | parameters
    @test second.params == params && second.properties == props
    @test isempty(runtime.machine.losses)
    drain_one!(runtime)
    @test object.info.change_mask == properties | parameters | state
    @test object.info.error == "lost" && object.info.state == PipeWireAO.NODE_STATE_ERROR
    @test occursin("error state", only(runtime.machine.losses))
    drain_one!(runtime)
    @test object.info.error === nothing &&
        object.info.state == PipeWireAO.NODE_STATE_RUNNING
    @test length(runtime.machine.losses) == 1
    drain_one!(runtime)
    @test object.info.params == changed && second.params == params
    drain_one!(runtime)
    @test isempty(object.info.params) && object.info.properties == props
    drain_one!(runtime)
    @test isempty(object.info.properties) && first.properties == props
    @test length(runtime.machine.losses) == 2
    @test isempty(runtime.queue)
end

@testset "Port direction, partial masks and ID reuse are per incarnation" begin
    runtime = TestRuntime()
    object = observed_object!(runtime, PortInfo)
    props = Dict("port.name" => "out")
    params = [ParamInfo(3, 1, 99, 41)]
    output, input = PipeWireAO.DIRECTION_OUTPUT, PipeWireAO.DIRECTION_INPUT
    initial = PortInfo(11, output, PipeWireAO.PORT_CHANGE_PARAMS, props, params)
    clear = PortInfo(11, output, PipeWireAO.PORT_CHANGE_PARAMS, props, ParamInfo[])
    changed = PortInfo(
        11, input, PipeWireAO.PORT_CHANGE_PROPERTIES, Dict{String,String}(), ParamInfo[]
    )
    queue_object!(runtime, object, initial, clear, initial, changed)
    drain_one!(runtime)
    original = object.info
    @test original.change_mask == initial.change_mask && isempty(original.properties)
    @test original.direction == output && original.params == params
    capture!(runtime, UInt64(11))
    drain_one!(runtime)
    @test isempty(object.info.params) && original.params == params
    @test isempty(runtime.machine.losses)
    drain_one!(runtime)
    @test object.info.params == params && isempty(runtime.machine.losses)
    drain_one!(runtime)
    @test object.info.change_mask == initial.change_mask | changed.change_mask
    @test object.info.direction == input && object.info.params == params
    @test isempty(object.info.properties) && length(runtime.machine.losses) == 1

    stage!(runtime.queue, Removed(object.id))
    queue_object!(runtime, object, initial)
    drain_one!(runtime)
    @test object.proxy.closed && isempty(runtime.captured)
    @test occursin("removed", last(runtime.machine.losses))
    replacement = observed_object!(runtime, PortInfo, object.serial + UInt64(1))
    queue_object!(runtime, replacement, changed)
    drain_one!(runtime)
    @test replacement.info === nothing
    drain_one!(runtime)
    @test replacement.info.direction == input && isempty(replacement.info.params)
    @test replacement.info.change_mask == changed.change_mask
    @test original.direction == output && original.params == params
    @test length(runtime.machine.losses) == 2
end

@testset "Client and Factory properties replace only on their mask" begin
    for I in (ClientInfo, FactoryInfo)
        runtime = TestRuntime()
        object = observed_object!(runtime, I)
        props = Dict("application.process.id" => "407")
        info(mask, values, name) =
            I === ClientInfo ? ClientInfo(11, mask, values) :
            FactoryInfo(11, name, "type", 3, mask, values)
        empty = Dict{String,String}()
        queue_object!(
            runtime,
            object,
            info(0, props, "a"),
            info(1, props, "a"),
            info(0, empty, "b"),
            info(1, empty, "b"),
        )
        drain_one!(runtime)
        @test isempty(object.info.properties) && object.info.change_mask == 0
        drain_one!(runtime)
        @test object.info.properties == props && object.info.change_mask == 1
        capture!(runtime, UInt64(11))
        drain_one!(runtime)
        @test object.info.properties == props && object.info.change_mask == 1
        if I === FactoryInfo
            @test object.info.name == "b" && length(runtime.machine.losses) == 1
        else
            @test isempty(runtime.machine.losses)
        end
        drain_one!(runtime)
        @test isempty(object.info.properties) && object.info.change_mask == 1
        @test length(runtime.machine.losses) == (I === FactoryInfo ? 2 : 1)
    end
end

@testset "Queued Link updates validate raw endpoints and preserve first failure" begin
    for fault in (:state, :endpoint, :clear, :invalid)
        runtime = TestRuntime()
        runtime.client_id = UInt32(7)
        record = link_record()
        push!(runtime.links, record)
        initial = link_info(record; mask = PipeWireAO.LINK_CHANGE_PROPERTIES)
        format = link_info(record; mask = PipeWireAO.LINK_CHANGE_FORMAT)
        paused = link_info(record; mask = PipeWireAO.LINK_CHANGE_STATE, format = nothing)
        bad = if fault === :endpoint
            LinkInfo(
                31,
                99,
                12,
                21,
                22,
                paused.change_mask,
                paused.state,
                nothing,
                nothing,
                paused.properties,
            )
        elseif fault === :state
            link_info(record; state = PipeWireAO.LINK_STATE_ERROR, mask = paused.change_mask)
        else
            pod = fault === :clear ? nothing : Pod(Int32(1))
            link_info(record; mask = format.change_mask, format = pod)
        end
        for delta in (initial, format, paused, bad, link_info(record))
            stage!(runtime.queue, LinkUpdated(record.sequence, delta))
        end
        drain_one!(runtime)
        @test record.info.change_mask == initial.change_mask
        @test record.info.format === nothing &&
            record.info.state == PipeWireAO.LINK_STATE_INIT
        @test !record.negotiated && record.failure === nothing
        drain_one!(runtime)
        @test record.info.change_mask == initial.change_mask | format.change_mask
        @test record.info.format === format.format && !record.negotiated
        drain_one!(runtime)
        admitted = record.info
        @test admitted.change_mask == 7 && record.negotiated && record.failure === nothing
        @test admitted.format === format.format && admitted.properties == initial.properties
        drain_one!(runtime)
        failure = only(runtime.machine.losses)
        @test failure == record.failure
        if fault === :endpoint
            @test occursin("endpoints", failure) && record.info === admitted
        elseif fault === :state
            @test record.info.state == PipeWireAO.LINK_STATE_ERROR
        elseif fault === :clear
            @test record.info.format === nothing
        else
            @test record.info.format === bad.format
        end
        drain_one!(runtime)
        @test record.info.state == paused.state && record.failure == failure
        @test only(runtime.machine.losses) == failure
        record.retiring = true
        stage!(runtime.queue, LinkUpdated(record.sequence, bad))
        stage!(runtime.queue, LinkDestroyed(record.sequence))
        drain_one!(runtime)
        drain_one!(runtime)
        @test record.destroyed && !record.pending && only(runtime.machine.losses) == failure
        @test validate_format(admitted.format, CONTRACT) === nothing
    end
end

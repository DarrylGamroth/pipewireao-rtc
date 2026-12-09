const CorrectionLoops = PipeWireAORTC.CorrectionLoops

struct CorrectionPriming{Port,Camera,Validity,Pyramid,Controller,Sensor}
    controller::Controller
    sensor::Sensor
    property::String
    ready::Threads.Atomic{Bool}
end

function prepare_priming(options, graph)
    selected = get(options, :prime_on_output, nothing)
    selected === nothing && return nothing
    options.session_run_control && options.capture_backend === nothing &&
        options.execution == "complete-frame" &&
        graph isa Union{FilterGraphs.PreparedGraph,FilterGraphs.PreparedComposition} ||
        throw(ArgumentError("correction priming requires a session-controlled complete-frame CPU graph"))
    rules = selected isa Symbol ? (only(options.correction_properties) => selected,) : selected
    return map(rules) do (property, output)
        prepare_priming(graph, options, property, output)
    end
end

prepare_priming(graph, options, property, output::Symbol) =
    prepare_priming(graph, options, property, (output, nothing))

function prepare_priming(graph, options, property, ports::Tuple)
    output, validity = ports
    formats = FilterGraphs.output_formats(graph)
    output_format = priming_format(options, formats, output)
    output_format.element_type <: AbstractFloat ||
        throw(ArgumentError("correction priming requires a floating-point graph output"))
    validity_format = validity === nothing ? nothing : priming_format(options, formats, validity)
    if validity_format !== nothing && validity_format.element_type !== Bool
        throw(ArgumentError("correction priming validity requires a Boolean graph output"))
    end
    checked = graph isa FilterGraphs.PreparedComposition ? graph.graph : graph
    name = Symbol(first(split(property, ':'; limit = 2)))
    index = findfirst(node -> node.name === name, checked.nodes)
    index === nothing && throw(ArgumentError("correction priming controller '$name' is absent"))
    controller = checked.nodes[index].prepared
    get(FilterGraphAlgorithms.property_values(controller.plan), :closed, nothing) === false ||
        throw(ArgumentError("correction priming requires an initially open correction loop"))
    camera = priming_camera(graph, options, index, output, validity)
    sensor = if validity_format !== nothing &&
            validity_format.schema == FilterGraphAlgorithms.SHACK_HARTMANN_VALIDITY_V1
        route = checked.output_routes[findfirst(==(validity), keys(checked.output_formats))]
        shack_hartmann_sensor(checked, route, validity_format)
    else
        nothing
    end
    pyramid = output_format.schema == FilterGraphAlgorithms.PYRAMID_RECONSTRUCTION_PIXELS_V1
    return CorrectionPriming{output,camera,validity,pyramid,typeof(controller),typeof(sensor)}(
        controller, sensor, property * ".primed", Threads.Atomic{Bool}(false),
    )
end

function shack_hartmann_sensor(graph, route, format)
    throw(ArgumentError("Shack–Hartmann priming validity must come from the sensing algorithm"))
end
function shack_hartmann_sensor(graph, ::FilterGraphs.NodeOutput{Node}, format) where {Node}
    sensor = graph.nodes[Node].prepared
    plan = sensor.plan
    plan isa FilterGraphAlgorithms.ShackHartmannImagePlan && size(plan.active) == format.shape &&
        any(plan.active) || throw(ArgumentError("Shack–Hartmann priming requires an active lenslet mask"))
    return sensor
end

function priming_format(options, formats, output)
    local_output = get(options, :local_output, nothing)
    feedback = get(options, :feedback, nothing)
    ((local_output !== nothing && local_output.port === output) ||
     (feedback !== nothing && last(feedback) === output)) &&
        throw(ArgumentError("the correction priming output must be published by the graph owner"))
    format = get(formats, output, nothing)
    format === nothing && throw(ArgumentError("correction priming output '$output' is absent"))
    return format
end

function priming_inputs!(inputs, visited, graph, ::FilterGraphs.ExternalInput{Index}) where {Index}
    push!(inputs, Index)
    return nothing
end
function priming_inputs!(inputs, visited, graph, ::FilterGraphs.NodeOutput{Node}) where {Node}
    Node in visited && return nothing
    push!(visited, Node)
    for route in graph.input_routes[Node]
        priming_inputs!(inputs, visited, graph, route)
    end
    return nothing
end

function priming_inputs(graph, routes, feedback)
    inputs, visited = BitSet(), BitSet()
    for route in routes
        priming_inputs!(inputs, visited, graph, route)
    end
    feedback === nothing || delete!(inputs, feedback)
    return inputs
end

function priming_camera(graph::FilterGraphs.PreparedGraph, options, index, output, validity)
    names = keys(FilterGraphs.input_formats(graph))
    feedback = get(options, :feedback, nothing)
    feedback_index = feedback === nothing ? nothing : findfirst(==(first(feedback)), names)
    # Graph-local delayed feedback does not represent an acquisition.
    inputs = priming_inputs(graph, graph.input_routes[index], feedback_index)
    length(inputs) == 1 || throw(
        ArgumentError("correction priming requires one acquisition input for its controller"),
    )
    camera = only(inputs)
    sources = FilterGraphs.output_metadata_source_inputs(graph)
    for port in (output, validity)
        port === nothing && continue
        output_index = findfirst(==(port), keys(FilterGraphs.output_formats(graph)))
        sources[output_index] == camera &&
            priming_inputs(graph, (graph.output_routes[output_index],), feedback_index) == inputs ||
            throw(ArgumentError("correction priming output '$port' must come from its controller's camera"))
    end
    return names[camera]
end

function priming_camera(graph::FilterGraphs.PreparedComposition, options, index, output, validity)
    output_index = findfirst(==(output), keys(FilterGraphs.output_formats(graph)))
    sources = FilterGraphs.output_metadata_source_inputs(graph)
    source = sources[output_index]
    branch = findfirst(candidate -> candidate.controller_index == index, graph.branches)
    source != 0 && branch !== nothing ||
        throw(ArgumentError("correction priming output must belong to its controller's camera branch"))
    camera = keys(FilterGraphs.input_formats(graph))[source]
    graph.branches[branch].camera === camera ||
        throw(ArgumentError("correction priming output must belong to its controller's camera branch"))
    if validity !== nothing
        validity_index = findfirst(==(validity), keys(FilterGraphs.output_formats(graph)))
        sources[validity_index] == source ||
            throw(ArgumentError("correction priming validity must come from the selected camera"))
    end
    return camera
end

function (observer::CorrectionPriming{Port,Camera,Validity,Pyramid})(::Val{:frame}, outputs,
                                                                    metadata) where {Port,Camera,Validity,Pyramid}
    receipt = getproperty(metadata, Port)
    identity = receipt.present && !receipt.value.corrupted ?
        FilterGraphAlgorithms.sample_acquisition_identity(receipt.value) : nothing
    duration = receipt.present ?
        FilterGraphAlgorithms.sample_exposure_duration_nanoseconds(receipt.value) : nothing
    # The graph's data thread adopts Plans before processing and owns this read.
    open = !FilterGraphAlgorithms.property_values(observer.controller.plan).closed
    observer.ready[] = open && identity !== nothing && identity.sequence > 0 &&
        duration !== nothing && duration > 0 && priming_measurement(getproperty(outputs, Port), Val(Pyramid)) &&
        priming_validity(observer.sensor, outputs, metadata, identity, Val(Validity))
    return nothing
end

priming_measurement(values, ::Val{false}) = all(isfinite, values)
function priming_measurement(values, ::Val{true})
    # Pyramid reconstruction pixels use the previous exposure's gain. A
    # positive sum needs both that positive gain and positive current pupil flux.
    total = 0.0
    for value in values
        isfinite(value) || return false
        total += Float64(value)
    end
    return total > 0
end

priming_validity(sensor, outputs, metadata, identity, ::Val{nothing}) = true
function priming_validity(sensor, outputs, metadata, identity, ::Val{Validity}) where {Validity}
    receipt = getproperty(metadata, Validity)
    return receipt.present && !receipt.value.corrupted &&
        FilterGraphAlgorithms.sample_acquisition_identity(receipt.value) === identity &&
        validity_accepted(sensor, getproperty(outputs, Validity))
end

validity_accepted(::Nothing, values) = all(values)
validity_accepted(sensor, values) = active_subaperture_valid(sensor.plan.active, values)

function active_subaperture_valid(active, validity)
    # The reconstructor already accepts invalid slopes as zeros. Require one
    # measured lenslet from the current calibrated active set.
    for index in eachindex(active, validity)
        active[index] && validity[index] && return true
    end
    return false
end

function (observer::CorrectionPriming{Port,Camera,Validity})(phase::Val{:frame}, outputs, metadata,
                                                             arrivals, availability) where {Port,Camera,Validity}
    if !getproperty(arrivals, Camera)
        FilterGraphAlgorithms.property_values(observer.controller.plan).closed &&
            (observer.ready[] = false)
    elseif getproperty(availability, Port) &&
        (Validity === nothing || getproperty(availability, Validity))
        observer(phase, outputs, metadata)
    else
        observer.ready[] = false
    end
    return nothing
end

function (observer::CorrectionPriming)(::Union{Val{:invalidated},Val{:reset}})
    observer.ready[] = false
    return nothing
end

correction_observation(loops, supervision, ::Nothing) = correction_observation(loops, supervision)
function correction_observation(loops, supervision,
                                priming::Tuple{CorrectionPriming,Vararg{CorrectionPriming}})
    observation = correction_observation(loops, supervision)
    # Keep the version-1 alias for installed clients that use it to guard Close.
    fields = [name for observer in priming for name in
        (observer.property, CorrectionLoops.STATUS_PREFIX * observer.property)]
    info = map(fields) do name
        PipeWireAO.SPA.PropInfo(
            name, PipeWireAO.Pod(false);
            display_name = "Primed by live data", group = "Correction control",
            params = true, flags = PipeWireAO.SPA.PROPERTY_READONLY,
        )
    end
    controls = map(observer -> String(chop(observer.property; tail=length(".primed"))), priming)
    function observe_properties(phase, props)
        loops(phase, props)
        if phase === Val(:observed)
            for (observer, control) in zip(priming, controls)
                # Adoption can occur on the data loop while both cameras are
                # silent. The authoritative closed readback retires the evidence.
                CorrectionLoops.prop_value(Bool, props, control) && (observer.ready[] = false)
            end
        end
        return nothing
    end
    function status(props, available)
        result = observation.property_getter(props, available)
        # A failed frame callback may leave its last measurement in ready.
        # The adapter supplies its latched health alongside this Props snapshot.
        observing = available && any(props.values) do (name, value)
            name == "pipewireao.frame-observer.state" && PipeWireAO.pod_value(String, value) == "active"
        end
        for observer in priming
            value = PipeWireAO.Pod(observing && observer.ready[])
            push!(result.values, observer.property => value,
                CorrectionLoops.STATUS_PREFIX * observer.property => value)
        end
        return result
    end
    function observe(phase, args...)
        supervision === nothing || supervision(phase, args...)
        foreach(observer -> observer(phase, args...), priming)
        return nothing
    end
    return (;
        property_observer = observe_properties,
        property_info = [observation.property_info; info],
        property_getter = status,
        frame_observer = observe,
    )
end

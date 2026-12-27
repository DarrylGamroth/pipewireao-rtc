# Admission for published correction/recovery controls; no scientific mutations.
const CORRECTION_PREFIX = "pipewireao.correction-control."
const RECOVERY_PREFIX = "pipewireao-recovery:"
function correction_status_field(name::AbstractString)
    startswith(name, CORRECTION_PREFIX) || return false
    suffix = chopprefix(name, CORRECTION_PREFIX)
    suffix in ("version", "owner-instance") ||
        occursin(r"^[^:]+:[^:]+\.(state|fault|requested|primed)$", suffix)
end
required_value(values, name) = get(values, name) do
    throw(ArgumentError("missing correction status: $name"))
end
correction_long(values, name) = policy_long(required_value(values, name))
correction_int(values, name) = policy_int(required_value(values, name))
correction_bool(values, name) = policy_bool(required_value(values, name))
correction_text(values, name) = policy_text(required_value(values, name))
function correction_owner_instance(configuration, name)
    pid = get(configuration["node.pids"], name, nothing)
    pid !== nothing && pid > 0 || throw(ArgumentError("correction graph owner PID missing"))
    instance = nothing
    for declaration in configuration["owners"]
        if haskey(declaration, "bootstrap-node") && declaration["pid"] == pid
            instance === nothing || throw(ArgumentError("ambiguous correction graph owner"))
            instance = tryparse(Int64, string(declaration["bootstrap-instance"]))
            instance !== nothing && instance > 0 ||
                throw(ArgumentError("correction graph owner incarnation missing"))
        end
    end
    instance !== nothing ||
        throw(ArgumentError("correction graph has no declared bootstrap owner"))
    return instance
end
"""Validate native correction evidence under the Hsm's admitted origin.

Ready-origin transactions may update ordinary scalars, but cannot toggle
correction or request/release protective recovery. Running-origin transactions
still require the exact owner incarnation, running group and native Run proof.
"""
function correction_running!(runtime, origin, name, values)
    require_running_graph!(runtime, origin, name, values)
    correction_long(values, CORRECTION_PREFIX * "owner-instance") ==
    correction_owner_instance(runtime.configuration, name) ||
        throw(ArgumentError("correction graph owner incarnation changed"))
    return nothing
end
require_running_graph!(runtime, ::ReadyOrigin, name, values) =
    throw(ArgumentError("correction control requires a running session"))
function require_running_graph!(runtime, ::RunningOrigin, name, values)
    admitted = false
    for group in Base.values(runtime.groups)
        if name in group.nodes
            group.running || throw(ArgumentError("correction execution group is stopped"))
            admitted = true
        end
    end
    admitted || throw(ArgumentError("correction graph has no running execution group"))
    correction_text(values, "pipewireao.run-control.actual-state") == "running" ||
        throw(ArgumentError("correction graph owner is stopped"))
    return nothing
end
function recovery_reference_fresh(values, current_ns::Int64)
    timestamp = correction_long(
        values, RECOVERY_PREFIX * "observation-monotonic-nanoseconds"
    )
    timeout_ms = correction_int(values, RECOVERY_PREFIX * "reference-timeout-ms")
    return 1 <= timeout_ms <= 60000 &&
           timestamp > 0 &&
           timestamp <= current_ns &&
           current_ns - timestamp < Int64(timeout_ms) * 1_000_000
end
function recovery_reference_confirmed(values, current_ns::Int64)
    correction_bool(values, RECOVERY_PREFIX * "reference-reached") &&
        correction_long(values, RECOVERY_PREFIX * "observation-sequence") > 0 &&
        recovery_reference_fresh(values, current_ns)
end
function coupled_recovery_controllers(values)
    count = correction_int(values, RECOVERY_PREFIX * "controller-count")
    1 <= count <= 16 || throw(ArgumentError("invalid recovery controller count"))
    controllers = map(1:Int(count)) do index
        field = RECOVERY_PREFIX * "controller-$index"
        name = correction_text(values, field)
        occursin(r"^[a-zA-Z0-9_.-]{1,128}$", name) ||
            throw(ArgumentError("invalid recovery controller"))
        guarded = correction_bool(values, field * "-close-guarded")
        ready = correction_bool(values, field * "-ready")
        sequence = correction_long(values, field * "-observation-sequence")
        timestamp = correction_long(values, field * "-observation-monotonic-nanoseconds")
        sequence >= 0 && timestamp >= 0 ||
            throw(ArgumentError("invalid recovery controller observation"))
        (; name, guarded, ready, sequence, timestamp)
    end
    allunique(controller -> controller.name, controllers) ||
        throw(ArgumentError("duplicate recovery controllers"))
    return controllers
end

function require_coherent_controller(values, controller)
    target = controller * ":closed"
    key = CORRECTION_PREFIX * target
    current = correction_text(values, key * ".state")
    current in ("Open", "Closed") || throw(ArgumentError("correction state is not ready"))
    isempty(correction_text(values, key * ".fault")) ||
        throw(ArgumentError("correction fault is latched"))
    requested = correction_long(values, controller * ":requested-generation")
    requested >= 0 &&
    requested == correction_long(values, controller * ":active-generation") ||
        throw(ArgumentError("correction property adoption is pending"))
    active = correction_bool(values, target)
    (current == "Closed") == active && correction_bool(values, key * ".requested") == active ||
        throw(ArgumentError("inconsistent correction state"))
    return active
end

# Validate the client's adoption against the same snapshot used for submission.
# The serialized session ticket excludes other RTC writers through setparam!.
function require_recovery_close(runtime, origin, graph, values, updates, names, expected)
    expected isa RunnerCodec.RecoveryClose ||
        throw(ArgumentError("guarded recovery close requires expected generations"))
    correction_running!(runtime, origin, graph, values)
    p = RECOVERY_PREFIX
    correction_long(values, CORRECTION_PREFIX * "owner-instance") == expected.owner_instance &&
    correction_long(values, p * "request-token") == expected.request_token &&
    correction_text(values, p * "state") == "released" &&
    correction_long(values, p * "recovery-generation") ==
        correction_long(values, p * "release-token") == expected.recovery_generation &&
    correction_long(values, p * "requested-generation") ==
        correction_long(values, p * "active-generation") == expected.release_generation ||
        throw(ArgumentError("recovery close owner or release changed"))
    length(names) == length(expected.controllers) ||
        throw(ArgumentError("recovery controller scope changed"))
    for (name, (controller, generation)) in zip(names, expected.controllers)
        name == controller &&
        correction_long(values, name * ":requested-generation") == generation ||
            throw(ArgumentError("recovery controller identity or generation changed"))
        closed = require_coherent_controller(values, name)
        closed && haskey(updates, name * ":closed") &&
            throw(ArgumentError("recovery controller already closed"))
    end
    return nothing
end

function check_coupled_recovery!(
    runtime, origin, name, values, updates, request, release, expected
)
    controllers = coupled_recovery_controllers(values)
    state = correction_text(values, RECOVERY_PREFIX * "state")
    inhibited = correction_bool(values, RECOVERY_PREFIX * "closure-inhibited")
    state in ("idle", "pending", "applied", "release_pending", "release_refused", "released") ||
        throw(ArgumentError("unknown recovery state"))
    inhibited == (state in ("pending", "applied", "release_pending", "release_refused")) ||
        throw(ArgumentError("inconsistent recovery inhibition"))
    if request === nothing && release === nothing
        !inhibited ||
            throw(ArgumentError("protective recovery inhibits scientific updates"))
        closes = filter(controllers) do controller
            close = get(updates, controller.name * ":closed", nothing)
            controller.guarded && close !== nothing && policy_bool(close)
        end
        isempty(closes) && expected === nothing && return nothing
        isempty(closes) && throw(ArgumentError("recovery close guard no longer active"))
        # In a mixed batch only first closes require readiness. Every update
        # must still close a scoped controller under the same generation check.
        all(updates) do (property, value)
            any(c -> property == c.name * ":closed", controllers) && policy_bool(value)
        end || throw(ArgumentError("recovery close cannot mix other control requests"))
        require_recovery_close(
            runtime, origin, name, values, updates, map(c -> c.name, controllers), expected
        )
        timeout = correction_int(values, RECOVERY_PREFIX * "reference-timeout-ms")
        current_ns = now(runtime)
        1 <= timeout <= 60000 && all(closes) do controller
            controller.ready && controller.sequence > 0 &&
            0 < controller.timestamp <= current_ns &&
            current_ns - controller.timestamp < Int64(timeout) * 1_000_000
        end || throw(ArgumentError("selected controller recovery reference is not confirmed"))
        return nothing
    end

    length(updates) == 1 && !(request !== nothing && release !== nothing) ||
        throw(ArgumentError("recovery requires one unmixed control request"))
    correction_running!(runtime, origin, name, values)
    correction_int(values, CORRECTION_PREFIX * "version") == 1 ||
        throw(ArgumentError("unsupported correction-control version"))
    closed = map(controller -> require_coherent_controller(values, controller.name), controllers)
    correction_long(values, RECOVERY_PREFIX * "requested-generation") ==
    correction_long(values, RECOVERY_PREFIX * "active-generation") ||
        throw(ArgumentError("recovery adoption is pending"))
    if request !== nothing
        !inhibited || throw(ArgumentError("protective recovery is already inhibited"))
        token = policy_long(request)
        token > 0 && token > correction_long(values, RECOVERY_PREFIX * "request-token") ||
            throw(ArgumentError("recovery request token must advance"))
    else
        inhibited && !any(closed) ||
            throw(ArgumentError("recovery release requires inhibited open controllers"))
        generation = correction_long(values, RECOVERY_PREFIX * "recovery-generation")
        generation > 0 && policy_long(release) == generation ||
            throw(ArgumentError("recovery release generation mismatch"))
        state in ("applied", "release_refused") && recovery_reference_confirmed(values, now(runtime)) ||
            throw(ArgumentError("recovery command reference is not confirmed"))
    end
    return nothing
end

function check_recovery!(
    runtime, origin::AbstractOrigin, name, values, updates, declarations, expected = nothing
)
    request = get(updates, RECOVERY_PREFIX * "request-token", nothing)
    release = get(updates, RECOVERY_PREFIX * "release-token", nothing)
    version = get(values, RECOVERY_PREFIX * "version", nothing)
    expected === nothing || (request === nothing && release === nothing) ||
        throw(ArgumentError("recovery close cannot request or release recovery"))
    version !== nothing ||
        expected !== nothing ||
        haskey(declarations, RECOVERY_PREFIX * "version") ||
        request !== nothing ||
        release !== nothing ||
        return nothing
    version === nothing && throw(ArgumentError("missing recovery-control version"))
    schema = policy_int(version)
    schema == 2 && return check_coupled_recovery!(
        runtime, origin, name, values, updates, request, release, expected
    )
    schema == 1 || throw(ArgumentError("unsupported recovery-control version"))
    inhibited = correction_bool(values, RECOVERY_PREFIX * "closure-inhibited")
    if request === nothing && release === nothing
        !inhibited ||
            throw(ArgumentError("protective recovery inhibits scientific updates"))
        controller = correction_text(values, RECOVERY_PREFIX * "controller")
        close = get(updates, controller * ":closed", nothing)
        guarded = close !== nothing && policy_bool(close) &&
            correction_bool(values, RECOVERY_PREFIX * "close-guarded")
        !guarded && expected === nothing && return nothing
        guarded && length(updates) == 1 ||
            throw(ArgumentError("recovery close requires one guarded controller"))
        require_recovery_close(runtime, origin, name, values, updates, (controller,), expected)
        recovery_reference_confirmed(values, now(runtime)) ||
            throw(ArgumentError("recovery command reference is not confirmed"))
        return nothing
    end
    length(updates) == 1 && !(request !== nothing && release !== nothing) ||
        throw(ArgumentError("recovery requires one unmixed control request"))
    correction_running!(runtime, origin, name, values)
    correction_int(values, CORRECTION_PREFIX * "version") == 1 ||
        throw(ArgumentError("unsupported correction-control version"))
    controller = correction_text(values, RECOVERY_PREFIX * "controller")
    occursin(r"^[A-Za-z0-9_.-]+$", controller) ||
        throw(ArgumentError("invalid recovery controller"))
    target = controller * ":closed"
    key = CORRECTION_PREFIX * target
    current = correction_text(values, key * ".state")
    current in ("Open", "Closed") || throw(ArgumentError("correction state is not ready"))
    isempty(correction_text(values, key * ".fault")) ||
        throw(ArgumentError("correction fault is latched"))
    correction_long(values, RECOVERY_PREFIX * "requested-generation") ==
    correction_long(values, RECOVERY_PREFIX * "active-generation") ||
        throw(ArgumentError("recovery adoption is pending"))
    correction_long(values, controller * ":requested-generation") ==
    correction_long(values, controller * ":active-generation") ||
        throw(ArgumentError("correction property adoption is pending"))
    active = correction_bool(values, target)
    (current == "Closed") == active &&
    correction_bool(values, key * ".requested") == active ||
        throw(ArgumentError("inconsistent correction state"))
    if request !== nothing
        !inhibited || throw(ArgumentError("protective recovery is already inhibited"))
        token = policy_long(request)
        token > 0 && token > correction_long(values, RECOVERY_PREFIX * "request-token") ||
            throw(ArgumentError("recovery request token must advance"))
    else
        inhibited && !active ||
            throw(ArgumentError("recovery release requires an inhibited open controller"))
        generation = correction_long(values, RECOVERY_PREFIX * "recovery-generation")
        generation > 0 && policy_long(release) == generation ||
            throw(ArgumentError("recovery release generation mismatch"))
        correction_text(values, RECOVERY_PREFIX * "state") in
        ("applied", "release_refused") &&
        recovery_reference_confirmed(values, now(runtime)) ||
            throw(ArgumentError("recovery command reference is not confirmed"))
    end
    return nothing
end
function check_parameter_correction(values)
    if haskey(values, RECOVERY_PREFIX * "version")
        correction_int(values, RECOVERY_PREFIX * "version") in (1, 2) ||
            throw(ArgumentError("unsupported recovery-control version"))
        !correction_bool(values, RECOVERY_PREFIX * "closure-inhibited") ||
            throw(ArgumentError("protective recovery inhibits scientific updates"))
    end
    return nothing
end
function require_primed!(values, declarations, field)
    info = get(declarations, field, nothing)
    info !== nothing && !info.writable && info.kind == PolicySPA.POD_BOOL &&
        correction_bool(values, field) ||
        throw(ArgumentError("correction closure requires a valid live open-loop measurement"))
    return nothing
end

function check_correction!(
    runtime, origin::AbstractOrigin, name, values, updates, declarations, expected = nothing
)
    check_recovery!(runtime, origin, name, values, updates, declarations, expected)
    version = get(values, CORRECTION_PREFIX * "version", nothing)
    if version !== nothing || haskey(declarations, CORRECTION_PREFIX * "version")
        version !== nothing && policy_int(version) == 1 ||
            throw(ArgumentError("unsupported or missing correction-control version"))
    end
    session = get(runtime.configuration, "session", nothing)
    graphs = isnothing(session) ? () : get(session, "graphs", ())
    for (property, update) in updates
        key = CORRECTION_PREFIX * property
        primed = property * ".primed"
        published(field) = haskey(values, field) || haskey(declarations, field)
        versioned = any(field -> published(key * field), (".state", ".fault", ".requested", ".primed"))
        # A versioned priming marker requires proof from the live frame callback.
        guarded = published(primed) || published(key * ".primed") || any(graphs) do graph
            graph["node.name"] == name && property in get(graph, "primed-controls", ())
        end
        versioned || guarded || continue
        active = correction_bool(values, property)
        desired = policy_bool(update)
        if versioned
            version !== nothing || throw(ArgumentError("correction-control version missing"))
            correction_running!(runtime, origin, name, values)
            current = correction_text(values, key * ".state")
            current in ("Open", "Closed") ||
                throw(ArgumentError("correction state is not ready"))
            isempty(correction_text(values, key * ".fault")) ||
                throw(ArgumentError("correction fault is latched"))
            correction_bool(values, key * ".requested") == active &&
            (current == "Closed") == active ||
                throw(ArgumentError("inconsistent correction state"))
        else
            require_running_graph!(runtime, origin, name, values)
        end
        if guarded && desired && !active
            require_primed!(values, declarations, primed)
        end
        algorithm = first(split(property, ':'; limit = 2))
        requested = correction_long(values, algorithm * ":requested-generation")
        requested >= 0 &&
        requested == correction_long(values, algorithm * ":active-generation") ||
            throw(ArgumentError("correction property adoption is pending"))
    end
    return nothing
end

struct PropertyDeclaration
    kind::UInt32
    writable::Bool
end
function property_declarations(records)
    length(records) <= 4096 ||
        throw(ArgumentError("property declaration count exceeds bound"))
    declarations = Dict{String,PropertyDeclaration}()
    for pod in records
        object = PipeWireAO.pod_value(PolicySPA.Parameter, pod).object
        length(unique(item.key for item in object.properties)) ==
        length(object.properties) ||
            throw(ArgumentError("duplicate property declaration field"))
        declaration = PolicySPA.PropInfo(pod)
        haskey(declarations, declaration.name) &&
            throw(ArgumentError("duplicate property declaration"))
        kind = PipeWireAO.pod_type(declaration.type)
        if kind == PolicySPA.POD_CHOICE
            choice = PipeWireAO.pod_value(PolicySPA.Choice, declaration.type)
            kind = PipeWireAO.pod_type(PolicyPod(first(choice.values)))
        end
        declarations[declaration.name] = PropertyDeclaration(
            kind, (declaration.flags & UInt32(1)) == 0
        )
    end
    return declarations
end
function properties_adopted(after, baseline, updates)
    for (algorithm, generation) in baseline
        requested = correction_long(after, algorithm * ":requested-generation")
        requested > generation &&
        requested == correction_long(after, algorithm * ":active-generation") ||
            return false
    end
    for (name, expected) in updates
        observed = get(after, name, nothing)
        observed !== nothing && same_property_scalar(observed, expected) || return false
    end
    return true
end
function same_property_scalar(observed::PolicyPod, expected::PolicyPod)
    kind = PipeWireAO.pod_type(expected)
    kind == PipeWireAO.pod_type(observed) || return false
    kind == PolicySPA.POD_BOOL && return policy_bool(observed) == policy_bool(expected)
    kind == PolicySPA.POD_STRING && return policy_text(observed; limit = 16 * 1024) ==
           policy_text(expected; limit = 16 * 1024)
    # Numeric scalars retain their exact representation, including signed zero.
    return observed.data == expected.data
end
property_baseline(::ReadyOrigin, before, names) = Dict{String,Int64}()
property_baseline(::RunningOrigin, before, names) = Dict(
    algorithm => correction_long(before, algorithm * ":requested-generation") for
    algorithm in names
)

"""Submit one property transaction using the Hsm's recorded admission origin.

The supported origins are ReadyOrigin (synchronize submission, report no active
adoption) and RunningOrigin (observe exact values and advancing active generations).
The ticket-based entry extracts `job.ticket.origin`; effect adapters may pass
that origin explicitly. Native declarations and correction guards remain required.
"""
update_properties!(runtime, job, payload::Tuple) =
    update_properties!(runtime, job, job.ticket.origin, payload)
function set_conditions!(runtime, job, origin, properties)
    lab = get(properties, "calibration:lab", nothing)
    length(properties) == 1 && lab !== nothing && lab.kind === :bool &&
        origin isa RunningOrigin || throw(ArgumentError("invalid source conditions"))
    source = only(runtime.sources)
    source isa SourceControlBinding &&
        property(runtime, source.handle, SourceControl.CONDITIONS_PROPERTY) == "1" ||
        throw(ArgumentError("source does not support calibration conditions"))
    if lab.value
        found = false
        for (name, handle) in runtime.graphs
            properties = named_properties!(runtime, job, handle)
            check_parameter_correction(properties)
            for field in keys(properties)
                startswith(field, CORRECTION_PREFIX) && endswith(field, ":closed.state") || continue
                controller = chopsuffix(chopprefix(field, CORRECTION_PREFIX), ":closed.state")
                correction_running!(runtime, origin, name, properties)
                require_coherent_controller(properties, controller) &&
                    throw(ArgumentError("open correction before calibration"))
                found = true
            end
        end
        found || throw(ArgumentError("no running correction controller"))
    end
    snapshot = source_control_operation!(runtime, job, source, lab.value ? :lab : :production)
    snapshot.running || throw(ArgumentError("source stopped during conditions change"))
    cursor = PolicyPod(Int64(snapshot.sequence))
    row = PolicyPod(policy_struct(PolicyPod("calibration"), cursor, cursor))
    return policy_struct(PolicyPod("@source"), PolicyPod(policy_struct(row)), PolicyPod(true))
end

function update_properties!(runtime, job, origin::AbstractOrigin, payload::Tuple;
    generation = nothing,
)
    name, properties = payload
    expected = get(payload, 3, nothing)
    name == "@source" && return set_conditions!(runtime, job, origin, properties)
    1 <= length(properties) <= RunnerCodec.MAX_PROPERTIES ||
        throw(ArgumentError("invalid property transaction size"))
    updates = Dict{String,PolicyPod}()
    algorithms = Set{String}()
    for (key, value) in properties
        matched = match(r"^([^:]+):(.+)$", key)
        matched !== nothing || throw(ArgumentError("invalid qualified property"))
        updates[key] = RunnerCodec._scalar_pod(value; finite = true)
        push!(algorithms, matched.captures[1])
    end
    names = sort!(collect(algorithms))
    handle = get(runtime.graphs, name, UInt64(0))
    handle != 0 || throw(ArgumentError("undeclared scientific graph"))
    declarations = property_declarations(enumerate!(runtime, job, handle, "PropInfo"))
    for (key, value) in updates
        declaration = get(declarations, key, nothing)
        declaration !== nothing &&
        declaration.writable &&
        declaration.kind == PipeWireAO.pod_type(value) ||
            throw(ArgumentError("undeclared, read-only or incompatible property: $key"))
    end
    before = named_properties!(runtime, job, handle)
    if generation !== nothing
        current_property_generation(before, only(names), generation) ||
            return ParameterRefusal("SRTC property generation changed during computation")
        check_parameter_correction(before)
    end
    check_correction!(runtime, origin, name, before, updates, declarations, expected)
    baseline = property_baseline(origin, before, names)
    setparam!(
        runtime,
        job,
        handle,
        "Props",
        PolicyPod(
            PipeWireAO.props_param(PolicySPA.Props(sort!(collect(updates); by = first)))
        ),
    )
    return finish_properties!(runtime, job, origin, handle, name, names, updates, baseline)
end
function finish_properties!(
    runtime, job, ::ReadyOrigin, handle, name, names, updates, baseline
)
    synchronize!(runtime, job)
    generations = PolicyPod[
        PolicyPod(
            policy_struct(PolicyPod(algorithm), PolicyPod(nothing), PolicyPod(nothing))
        ) for algorithm in names
    ]
    return policy_struct(
        PolicyPod(name), PolicyPod(PolicySPA.Struct(generations)), PolicyPod(false)
    )
end
function finish_properties!(
    runtime, job, ::RunningOrigin, handle, name, names, updates, baseline
)
    return await_condition!(runtime, job) do
        after = named_properties!(runtime, job, handle)
        properties_adopted(after, baseline, updates) || return nothing
        generations = PolicyPod[
            PolicyPod(
                policy_struct(
                    PolicyPod(algorithm),
                    PolicyPod(correction_long(after, algorithm * ":requested-generation")),
                    PolicyPod(correction_long(after, algorithm * ":active-generation")),
                ),
            ) for algorithm in names
        ]
        policy_struct(
            PolicyPod(name), PolicyPod(PolicySPA.Struct(generations)), PolicyPod(true)
        )
    end
end
update_properties!(runtime, job, command::RunnerCodec.RunnerCommand{:properties_set}) =
    update_properties!(runtime, job, job.ticket.origin, command.args)
submit_parameter!(runtime, job, payload::Tuple) =
    submit_parameter!(runtime, job, RunnerCodec.RunnerCommand(:parameter, payload...))

function current_property_generation(values, node, generation)
    return correction_long(values, node * ":requested-generation") == generation &&
           correction_long(values, node * ":active-generation") == generation
end

# The worker never sees a graph handle. A proposal is still reversible until
# update_properties! applies the ordinary session policy and writes Props.
function submit_property!(runtime, job, command::ParameterSource.SRTCRequest)
    job.ticket.origin isa RunningOrigin ||
        return ParameterRefusal("SRTC property requires Running")
    name, property = ParameterSource.parameter_address(command)
    session = runtime.configuration["session"]
    slots = ParameterSource.property_slots(get(session, "srtc-properties", []))
    index = findfirst(s -> s.graph == name && s.property == property, slots)
    index === nothing && return ParameterRefusal("undeclared SRTC property")
    slot = slots[index]
    handle = get(runtime.graphs, name, UInt64(0))
    handle != 0 && runtime.parameters !== nothing ||
        return ParameterRefusal("missing graph or SRTC owner")
    node = first(split(property, ':'))
    before = named_properties!(runtime, job, handle)
    haskey(before, property) &&
        PipeWireAO.pod_type(before[property]) == PipeWireAO.pod_type(PolicyPod(slot.lower)) ||
        return ParameterRefusal("missing or incompatible SRTC property")
    if !isnothing(slot.polarity)
        active = PipeWireAO.pod_value(typeof(slot.lower), before[property])
        isfinite(active) && (iszero(active) || sign(active) == slot.polarity) ||
            return ParameterRefusal("active property conflicts with calibration polarity")
    end
    current_property_generation(before, node, command.previous) ||
        return ParameterRefusal("stale or pending SRTC property generation")
    check_parameter_correction(before)
    reply = request_owner!(runtime, job, runtime.parameters, command)
    reply.graph == name && reply.inlet == property && !reply.submitted &&
        !reply.active_adoption_observed && iszero(reply.sequence) ||
        throw(ArgumentError("invalid SRTC property reply"))
    reply.header.result == 0 || return ParameterRefusal(reply.message)
    value = ParameterSource.property_value(slot, reply.proposal)
    scalar = RunnerCodec._scalar_value(PolicyPod(value); finite = true)
    return update_properties!(runtime, job, job.ticket.origin,
        (name, Dict(property => scalar)); generation = command.previous)
end

function submit_parameter!(runtime, job, command::Union{
    RunnerCodec.RunnerCommand{:parameter},ParameterSource.NdArrayParameter,ParameterSource.SRTCRequest,
})
    command isa ParameterSource.SRTCRequest && command.property &&
        return submit_property!(runtime, job, command)
    name, inlet = ParameterSource.parameter_address(command)
    handle = get(runtime.graphs, name, UInt64(0))
    handle != 0 || throw(ArgumentError("undeclared scientific graph"))
    declaration = nothing
    # The session schema remains the authority for sparse parameter publishers.
    spec = runtime.configuration["session"]
    for publisher in spec["sources"]
        if get(publisher, "factory", nothing) == "pipewireao.runtime-parameter"
            for link in runtime.declared_links
                if link.output.node == publisher["node.name"] &&
                    link.output.port == "output_1" &&
                    link.input.node == name && link.input.port == inlet
                    declaration === nothing ||
                        throw(ArgumentError("ambiguous parameter source"))
                    declaration = publisher
                end
            end
        end
    end
    declaration !== nothing && runtime.parameters !== nothing ||
        throw(ArgumentError("parameter inlet has no captured publisher"))
    haskey(declaration, "srtc") == (command isa ParameterSource.SRTCRequest) ||
        throw(ArgumentError("parameter producer differs from declared service"))
    if command isa ParameterSource.NdArrayParameter
        port = only(declaration["ports"])
        parameter = command.parameter
        string(parameter.format.element_type) == port["element-type"] &&
            parameter.format.shape == Tuple(port["shape"]) &&
            string(parameter.format.layout) == get(port, "layout", "ROW_MAJOR") &&
            something(parameter.schema, "") == get(port, "schema", "") ||
            throw(ArgumentError("parameter ndarray differs from its declared format"))
    end
    check_parameter_correction(named_properties!(runtime, job, handle))
    reply = request_owner!(runtime, job, runtime.parameters, command)
    reply.graph == name && reply.inlet == inlet && !reply.active_adoption_observed ||
        throw(ArgumentError("parameter submission identity or result differs"))
    if reply.header.result < 0
        return ParameterRefusal(reply.message)
    end
    reply.sequence > 0 && reply.submitted ||
        throw(ArgumentError("parameter submission identity or result differs"))
    sequence = if command isa ParameterSource.SRTCRequest
        reply.sequence == command.previous + 1 ||
            throw(ArgumentError("unexpected SRTC submission sequence"))
        reply.sequence
    end
    return policy_struct(
        PolicyPod(name), PolicyPod(inlet), PolicyPod(sequence), PolicyPod(false)
    )
end

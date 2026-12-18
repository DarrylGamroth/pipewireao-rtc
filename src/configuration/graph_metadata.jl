# Topology and selected startup parameters are separate. Never forward the
# full configuration, plugin arguments, calibration payloads or command line.
const GRAPH_PROPERTY = "pipewireao.rtc.session.graphs"
const GRAPH_LIMIT = 64 * 1024

const PARAMETER_PROPERTY = GRAPH_PROPERTY * ".parameters"
const PUBLIC_CONFIGURATION = (
    "image_size", "subaperture_size", "subaperture_count", "coordinate_scale",
    "flux_threshold", "pixel_threshold", "reconstructed_count", "state_length",
    "hidden_mode_count", "active_vdm_count", "full_vdm_count", "controller_command_count",
    "physical_actuator_count", "actuator_count", "command_limits", "quantization_step",
    "quantization_origin", "slew_limit",
)

function stage_parameters(node)
    config = get(node, "config", nothing)
    props = get(node, "props", nothing)
    configuration = Dict{String,Any}()
    properties = Dict{String,Any}()
    if config isa AbstractDict
        for key in PUBLIC_CONFIGURATION
            value = get(config, key, nothing)
            if value isa Real && isfinite(value)
                configuration[key] = value
            elseif key in ("image_size", "subaperture_size", "command_limits") &&
                value isa AbstractVector && length(value) == 2 &&
                all(x -> x isa Real && isfinite(x), value)
                configuration[key] = value
            end
        end
    end
    if props isa AbstractDict
        for (key, value) in props
            key isa AbstractString && occursin(r"^[A-Za-z_][A-Za-z0-9_.-]{0,127}\z", key) ||
                continue
            value isa Real && isfinite(value) && (properties[key] = value)
        end
    end
    return (; configuration, properties)
end

function collect_parameters!(parameters, document)
    stages = Dict{String,Any}()
    for node in document["filter.graph"]["nodes"]
        values = stage_parameters(node)
        isempty(values.configuration) && isempty(values.properties) && continue
        stages[node["name"]] = values
    end
    isempty(stages) || (parameters[document["node.name"]] = stages)
    return nothing
end

function graph_text(value)
    value isa AbstractString && !isempty(strip(value)) && ncodeunits(value) <= 256 &&
        !any(iscntrl, value) || throw(ArgumentError("invalid graph metadata label"))
    return String(value)
end

function graph_boundary(row)
    endpoint = graph_text(row isa AbstractString ? row : row["endpoint"])
    port = last(split(endpoint, ':'; limit = 2))
    name = row isa AbstractString ? port : get(row, "name", port)
    return (; name = graph_text(name), endpoint)
end

function describe_graph(document, backend)
    name = graph_text(document["node.name"])
    body = document["filter.graph"]
    nodes = [
        (; name = graph_text(node["name"]), label = graph_text(node["label"]))
        for node in body["nodes"]
    ]
    links = [
        (; output = graph_text(link["output"]), input = graph_text(link["input"]))
        for link in get(body, "links", ())
    ]
    inputs = [graph_boundary(row) for row in get(body, "inputs", ())]
    outputs = [graph_boundary(row) for row in get(body, "outputs", ())]
    names = Set(node.name for node in nodes)
    !isempty(nodes) && length(nodes) == length(names) ||
        throw(ArgumentError("graph metadata requires unique named nodes"))
    for endpoint in Iterators.flatten((
        (link.output for link in links), (link.input for link in links),
        (row.endpoint for row in inputs), (row.endpoint for row in outputs),
    ))
        parts = split(endpoint, ':'; limit = 2)
        first(parts) in names && !isempty(last(parts)) ||
            throw(ArgumentError("unresolved graph metadata endpoint"))
    end
    return (; name, backend, nodes, links, inputs, outputs)
end

# The host binds one private pair by boundary name, including any aliases.
# Resolve it against the same graph selected by the owner invocation.
function bind_graph_feedback(graph, args)
    positions = findall(==("--feedback"), args)
    isempty(positions) && return graph
    length(positions) == 1 && only(positions) + 2 <= length(args) ||
        throw(ArgumentError("expected one feedback input and output"))
    index = only(positions)
    function resolve(ports, name)
        matches = findall(port -> port.name == name, ports)
        length(matches) == 1 || throw(ArgumentError("unresolved feedback port"))
        return only(matches)
    end
    i = resolve(graph.inputs, args[index + 1])
    j = resolve(graph.outputs, args[index + 2])
    input = graph.inputs[i].endpoint
    output = graph.outputs[j].endpoint
    feedback = [(; output, input, delay_frames = 1)]
    inputs = [port for (k, port) in pairs(graph.inputs) if k != i]
    outputs = [port for (k, port) in pairs(graph.outputs) if k != j]
    return (; graph..., inputs, outputs, feedback)
end

function owner_graph_path(args, package)
    for (index, arg) in pairs(args)
        parts = split(arg, '='; limit = 2)
        first(parts) == "--graph" || continue
        path = length(parts) == 2 ? last(parts) : args[index + 1]
        resolved = D.substitute(String(path), Dict("PACKAGE" => package))
        relative = isabspath(resolved) ? relpath(resolved, package) : resolved
        return D.relative_asset(package, relative)
    end
    return nothing
end

# Use only files selected by this invocation. Reading the rendered FGN host
# also handles multiple modules and configuration substitutions.
function graph_publication(spec, session, bindings, ownership)
    graphs = NamedTuple[]
    parameters = Dict{String,Any}()
    names = Set(entry["node.name"] for entry in get(session, "graphs", ()))
    isempty(names) && return Dict{String,String}()
    package = bindings["PACKAGE"]
    prefix = bindings["PREFIX"]
    for owner in spec["owners"]
        role = owner["role"]
        any(name -> get(ownership, name, nothing) == role, names) || continue
        haskey(owner, "argv") || continue
        args = PipeWireAORTC.GraphStartup.owner_arguments(owner)
        isnothing(args) && continue
        path = owner_graph_path(args, package)
        isnothing(path) && continue
        document = D.decode(path, prefix)
        name = get(document, "node.name", nothing)
        name in names && ownership[name] == role || continue
        push!(graphs, bind_graph_feedback(describe_graph(document, "Julia"), args))
        collect_parameters!(parameters, document)
    end
    if any(name -> get(ownership, name, nothing) == "fgn", names)
        path = D.relative_asset(bindings["RUNTIME"], "fgn/client-host.conf")
        for item in D.decode(path, prefix)["context.modules"]
            get(item, "name", nothing) == "libpipewire-module-ndarray-filter-chain" ||
                continue
            document = item["args"]
            name = get(document, "node.name", nothing)
            name in names && ownership[name] == "fgn" || continue
            push!(graphs, describe_graph(document, "FGN"))
            collect_parameters!(parameters, document)
        end
    end
    isempty(graphs) && return Dict{String,String}()
    sort!(graphs; by = graph -> graph.name)
    allunique(graph.name for graph in graphs) ||
        throw(ArgumentError("duplicate graph metadata"))
    schema_version = any(graph -> hasproperty(graph, :feedback), graphs) ? 2 : 1
    json = JSON.json((; schema_version, graphs))
    ncodeunits(json) <= GRAPH_LIMIT || throw(ArgumentError("graph metadata exceeds 64 KiB"))
    digest = bytes2hex(SHA.sha256(json))
    properties = Dict(GRAPH_PROPERTY => json, GRAPH_PROPERTY * ".sha256" => digest)
    if !isempty(parameters)
        data = JSON.json((; schema_version = 1, topology_sha256 = digest, graphs = parameters))
        if ncodeunits(json) + ncodeunits(data) <= GRAPH_LIMIT
            properties[PARAMETER_PROPERTY] = data
            properties[PARAMETER_PROPERTY * ".sha256"] = bytes2hex(SHA.sha256(data))
        end
    end
    return properties
end

function session_properties(spec, session, bindings, ownership)
    properties = PipeWireAORTC.InstrumentDefinition.publication(spec, bindings)
    # Older deployments may have no graph assets. Optional inspection must
    # never change session admission, owner readiness or control policy.
    if haskey(bindings, "PACKAGE") && haskey(bindings, "PREFIX")
        try
            merge!(properties, graph_publication(spec, session, bindings, ownership))
        catch err
            err isa InterruptException && rethrow()
            @warn "RTC graph metadata unavailable" reason = typeof(err)
        end
    end
    return properties
end

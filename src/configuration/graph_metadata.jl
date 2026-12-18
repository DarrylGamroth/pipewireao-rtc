# Only topology is public. Never forward a graph configuration, properties,
# plugin arguments, calibration values or the owner's command line.
const GRAPH_PROPERTY = "pipewireao.rtc.session.graphs"
const GRAPH_LIMIT = 64 * 1024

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

function owner_graph_path(owner, package)
    haskey(owner, "argv") || return nothing
    args = PipeWireAORTC.GraphStartup.owner_arguments(owner)
    isnothing(args) && return nothing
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
    names = Set(entry["node.name"] for entry in get(session, "graphs", ()))
    isempty(names) && return Dict{String,String}()
    package = bindings["PACKAGE"]
    prefix = bindings["PREFIX"]
    for owner in spec["owners"]
        role = owner["role"]
        any(name -> get(ownership, name, nothing) == role, names) || continue
        path = owner_graph_path(owner, package)
        isnothing(path) && continue
        document = D.decode(path, prefix)
        name = get(document, "node.name", nothing)
        name in names && ownership[name] == role || continue
        push!(graphs, describe_graph(document, "Julia"))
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
        end
    end
    isempty(graphs) && return Dict{String,String}()
    sort!(graphs; by = graph -> graph.name)
    allunique(graph.name for graph in graphs) ||
        throw(ArgumentError("duplicate graph metadata"))
    json = JSON.json((; schema_version = 1, graphs))
    ncodeunits(json) <= GRAPH_LIMIT || throw(ArgumentError("graph metadata exceeds 64 KiB"))
    digest = bytes2hex(SHA.sha256(json))
    return Dict(GRAPH_PROPERTY => json, GRAPH_PROPERTY * ".sha256" => digest)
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

function Calibration.prepare_bundle_graph(calibration::AbstractString)
    return prepare_bundle_graph(Calibration._read_bundle(calibration))
end

function prepare_bundle_graph(
    verified, document = FilterGraphs._parse_spa_json(verified.graph_text)
)
    bundle = verified.bundle
    haskey(document, "filter.composition") && throw(
        ArgumentError(
            "calibration bundle requires a self-contained graph; composition files are outside its manifest",
        ),
    )
    graph = FilterGraphs.prepare_graph(document; algorithms = FGA.algorithms())
    try
        formats = FilterGraphs.parameter_formats(graph)
        Set(string.(keys(formats))) == Set(bundle.parameter_names) || throw(
            ArgumentError("calibration runtime parameter manifest differs from graph")
        )
        entries = [
            Owner.FITSBinding(
                name,
                PipeWireAORTC.Artifacts.FITSArtifact(
                    bundle.artifacts[bundle.parameter_files[string(name)]];
                    axes = length(format.shape) > 1 ?
                           Tuple(reverse(eachindex(format.shape))) : nothing,
                ),
            ) for (name, format) in pairs(formats)
        ]
        prepared = Owner.prepare_artifacts(entries, formats)
        manifest = bundle.report["artifact_sha256"]
        for (port, artifact) in prepared
            name = bundle.parameter_files[string(port)]
            artifact.provenance["original_sha256"] == manifest[name] ||
                throw(ArgumentError("calibration artifact hash mismatch: $name"))
        end
        if get(bundle.report, "method", nothing) == Calibration.MODAL_METHOD
            validate_modal_bindings(bundle.report, document, prepared)
        end
        isempty(prepared) || FilterGraphs.replace_parameters!(
            graph, (port => artifact.data for (port, artifact) in prepared)...
        )
        return graph
    catch
        FilterGraphPipeWire.close_execution(graph)
        rethrow()
    end
end

function PipeWireAORTC.InstrumentExport.modal_graph_export(
    application, destination, template, declaration, dimensions, prefix
)
    D = PipeWireAORTC.DeploymentConfiguration
    E = PipeWireAORTC.InstrumentExport
    fields = (
        "policy",
        "result",
        "result_sha256",
        "bindings",
        "source_prescription_identity",
        "source_graph_sha256",
    )
    IC.fields(declaration, fields, fields, "modal-control")
    template_fields = ("node.name", "graph.rate")
    IC.fields(template, template_fields, template_fields, "modal graph template")
    IC._declaration_text(template["node.name"], "modal graph name")
    result = D.relative_asset(application, declaration["result"])
    basename(result) == "result.yaml" || throw(ArgumentError("expected modal result.yaml"))
    root = dirname(result)
    path = D.relative_asset(application, declaration["bindings"])
    E.outside(relpath(destination, root)) && E.outside(relpath(path, root)) ||
        throw(ArgumentError("modal export would overwrite calibration inputs"))
    isempty(Owner.bindings(path, D.decode(path, prefix))) ||
        throw(ArgumentError("modal export requires empty binding slots"))
    digest = Calibration._bundle_hash(declaration["result_sha256"], "modal result")
    verified = Calibration._read_bundle(root; result_sha256 = digest)
    bundle = verified.bundle
    policy = IC.bounded_yaml(D.relative_asset(application, declaration["policy"]))
    haskey(bundle.context, "modal_control") &&
    E.exact_graph_value(bundle.context["modal_control"], policy) ||
        throw(ArgumentError("declared modal policy differs from the calibration"))
    for key in ("source_graph_sha256", "source_prescription_identity")
        declaration[key] == bundle.report[key] ||
            throw(ArgumentError("modal calibration differs from declared $key"))
    end
    count = get(dimensions, "controller_command_count", nothing)
    IC.ispositive_integer(count) && count == bundle.report["command_count"] ||
        throw(DimensionMismatch("controller and modal calibration command counts differ"))
    rate = PipeWireAORTC.SessionLaunch.graph_rate(template["graph.rate"])
    numerator, denominator = parse.(Int, split(rate, '/'))
    denominator / numerator == Float64(policy["frame_period_s"]) ||
        throw(ArgumentError("graph rate differs from modal policy"))

    # Validate the exact graph and typed FITS snapshots before publishing either file.
    document = FilterGraphs._parse_spa_json(verified.graph_text)
    graph = prepare_bundle_graph(verified, document)
    try
        formats = FilterGraphs.parameter_formats(graph)
        entries = map(bundle.parameter_names) do name
            shape = getproperty(formats, Symbol(name)).shape
            file = bundle.artifacts[bundle.parameter_files[name]]
            return Dict(
                "port" => name,
                "path" => relpath(file, dirname(path)),
                "sha256" => bundle.report["artifact_sha256"][bundle.parameter_files[name]],
                "axes" => reverse(collect(eachindex(shape))),
            )
        end
        return (;
            path,
            graph = merge(template, document),
            bindings = Dict("parameters" => entries),
        )
    finally
        FilterGraphPipeWire.close_execution(graph)
    end
end

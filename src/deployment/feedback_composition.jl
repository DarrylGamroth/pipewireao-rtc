function validate_feedback end

"Check the detector producer against its reference calibration's qualified backend."
function validate_reference_backend(reference, upstream)
    if get(reference, "method", "held-frame") == "host-expectation"
        get(reference, "reference_backend", nothing) ==
        get(reference, "source_backend_qualification", nothing) ==
        "host" || throw(
            ArgumentError(
                "Host expectation requires an explicit Host detector qualification"
            ),
        )
        upstream["backend"] == "cpu" || throw(
            ArgumentError(
                "Host expected-response calibration does not qualify an accelerator detector producer",
            ),
        )
    end
    return nothing
end

composition_source(configuration, path) =
    throw(ArgumentError("composition authoring paths must be relative"))
function composition_source(configuration, path::String)
    !isabspath(path) || throw(ArgumentError("composition authoring paths must be relative"))
    return D.relative_asset(dirname(configuration), path)
end

function component_asset(component, namespace, destination, relative)
    resolved = normpath(joinpath(dirname(destination), relative))
    prefix = "components/" * namespace * "/"
    startswith(resolved, prefix) || throw(
        ArgumentError("feedback calibration asset must belong to the selected component"),
    )
    return D.relative_asset(component, String(chopprefix(resolved, prefix)))
end

# Retain the same backward dependency closure used by the calibrated frontend.
# The raw endpoint is an explicit input cut, and the residual is an internal output.
function feedback_frontend(document, raw_endpoint, residual_endpoint)
    graph = document["filter.graph"]
    node_name(endpoint) = begin
        terms = split(endpoint, ':'; keepempty = true)
        length(terms) == 2 && all(!isempty, terms) ||
            throw(ArgumentError("invalid frontend endpoint"))
        String(first(terms))
    end
    nodes = Dict(node["name"] => node for node in graph["nodes"])
    length(nodes) == length(graph["nodes"]) ||
        throw(ArgumentError("duplicate frontend node names"))
    links = get(graph, "links", [])
    selected = Set{String}()
    function visit(name)
        name in selected && return nothing
        haskey(nodes, name) ||
            throw(ArgumentError("frontend endpoint names an absent node"))
        push!(selected, name)
        for link in links
            node_name(link["input"]) == name &&
                link["input"] != raw_endpoint &&
                visit(node_name(link["output"]))
        end
    end
    visit(node_name(residual_endpoint))
    node_name(raw_endpoint) in selected ||
        throw(ArgumentError("raw input does not reach calibrated residual"))
    incoming = Dict(
        link["input"] => link for link in links if node_name(link["input"]) in selected
    )
    inputs = Dict(
        composition_input_endpoint(port) => port for
        port in graph["inputs"] if node_name(composition_input_endpoint(port)) in selected
    )
    return (;
        nodes = Dict(name => nodes[name] for name in selected), links = incoming, inputs
    )
end

# Receiver methods declare their branch bound and FITS factors, then validate
# and publish their own endpoint using the common, verified calibration.
struct GraphFeedback end
struct PupilFeedback end

branch_limit(::GraphFeedback) = 16
branch_limit(::PupilFeedback) = 8
const PHYSICAL_FACTORS = (("projection", "command-projection"), ("inverse", "physical-to-modes"))
feedback_factors(::PupilFeedback) = PHYSICAL_FACTORS
feedback_factors(::GraphFeedback) = (PHYSICAL_FACTORS..., ("reference", "modes-to-reference"))

function feedback_receiver(receiver::AbstractDict)
    common = ("owner", "mirror", "rtc_configuration", "simulation_configuration",
              "template", "configuration")
    if get(receiver, "kind", nothing) == "pupil-source"
        required = (common..., "kind")
        InstrumentConfiguration.fields(receiver, required, required, "pupil receiver")
        return PupilFeedback()
    end
    required = (common..., "graph_template", "graph", "parameters_append", "parameters")
    InstrumentConfiguration.fields(receiver, required, required, "graph receiver")
    return GraphFeedback()
end
feedback_receiver(receiver) = throw(ArgumentError("invalid feedback receiver"))

function feedback_profile(path)
    profile = Common.read_yaml(path)
    required = ("version", "backend", "device", "pacing_rate_hz", "silence_ns")
    InstrumentConfiguration.fields(profile, (required..., "upstream"), required, "feedback profile")
    profile["version"] === 1 || throw(ArgumentError("invalid feedback profile version"))
    AOSOwner.backend_device(profile)
    if haskey(profile, "upstream")
        fields = ("backend", "device")
        upstream = InstrumentConfiguration.fields(profile["upstream"], fields, fields, "upstream")
        AOSOwner.backend_device(upstream)
    end
    return profile
end

function feedback_arguments(owner, receiver, arguments)
    fields = ("role", "threads", "append")
    InstrumentConfiguration.fields(arguments, fields, fields, "feedback owner arguments")
    arguments["role"] == receiver["owner"] || throw(ArgumentError("feedback owner mismatch"))
    threads = AOSOwner.text(arguments["threads"], "threads")
    something(tryparse(Int, first(split(threads, ','))), 0) >= 3 ||
        throw(ArgumentError("feedback requires at least three default Julia threads"))
    expected = ["--physical-offsets", "@PACKAGE@/" * receiver["configuration"]]
    arguments["append"] == expected ||
        throw(ArgumentError("physical offsets argument must name the receiver contract"))
    argv = copy(owner["argv"])
    "--physical-offsets" ∉ argv || throw(ArgumentError("owner already selects a receiver"))
    argv[only(findall(arg -> startswith(arg, "--threads="), argv))] = "--threads=" * threads
    return append!(argv, expected)
end

"""
    prepare_feedback(base, component, fresh_output, recipe; prefix)

Prepare explicitly authored receiving graph, FITS bindings and physical-offset
contract, then compose two sealed built applications. The recipe supplies the
owner role/thread count and complete additional arguments, cross-application
links, component role map and every selected template/output path. The component
must already contain an accepted generated calibration selection and zero command.
No process is launched or installed.
"""
function prepare_feedback(
    base::AbstractString,
    component::AbstractString,
    destination::AbstractString,
    recipe::AbstractString;
    prefix::AbstractString,
    profile::Union{Nothing,AbstractString} = nothing,
)
    recipe = checked_path(recipe)
    document = Common.read_yaml(recipe)
    required = Set([
        "version",
        "namespace",
        "roles",
        "links",
        "calibration",
        "receiver",
        "owner_arguments",
        "profile",
    ])
    InstrumentConfiguration.fields(document, required, required, "feedback recipe")
    document["version"] === 1 || throw(ArgumentError("invalid feedback recipe version"))
    receiver = document["receiver"]
    kind = feedback_receiver(receiver)
    mainroot, main = sealed_application(base, prefix)
    componentroot, _ = sealed_application(component, prefix)
    namespace = document["namespace"]
    profilepath =
        profile === nothing ? composition_source(recipe, document["profile"]) :
        checked_path(profile)
    selected_profile = feedback_profile(profilepath)
    upstream_profile = get(selected_profile, "upstream", selected_profile)
    role = receiver["owner"]
    owner = only(filter(owner -> owner["role"] == role, main["owners"]))
    rtc = InstrumentConfiguration.load_rtc(
        D.relative_asset(mainroot, receiver["rtc_configuration"])
    )
    upstream = D.decode(
        D.relative_asset(mainroot, receiver["simulation_configuration"]), prefix
    )
    upstream["backend"] == upstream_profile["backend"] &&
    upstream["device"] == upstream_profile["device"] || throw(
        ArgumentError(
            "receiving source backend differs from selected feedback preparation profile",
        ),
    )
    paced = deepcopy(upstream)
    AOSOwner.pacing_period(selected_profile["pacing_rate_hz"], upstream["rate"])
    paced["pacing_rate_hz"] = selected_profile["pacing_rate_hz"]
    calibration = document["calibration"]
    index, selection, reports = feedback_reports(
        kind, componentroot, calibration, selected_profile, prefix
    )
    physical = InstrumentConfiguration.json_value(
        InstrumentConfiguration.physical_definition(rtc.instrument)
    )
    mirror = physical["deformable_mirrors"][receiver["mirror"]]
    command_order = InstrumentConfiguration.command_order_identity(
        rtc.instrument, receiver["mirror"], mirror["layout"]
    )
    context = graph_context(
        physical;
        dimensions = rtc.document["dimensions"],
        mirror_controls = rtc.controls["deformable_mirrors"],
        calibration = rtc.calibration,
    )
    shared = index["physical_projection"]
    identities = Dict("calibration_identity" => index["calibration_identity"],
                      "command_order" => command_order)
    for (field, key) in feedback_factors(kind)
        identities[field * "_sha256"] = shared[key]["sha256"]
    end
    context["calibration"][namespace] = identities
    contract = Common.configuration_value(
        Common.read_yaml(composition_source(recipe, receiver["template"])), context
    )
    Set(keys(contract["branches"])) == Set(keys(reports)) ==
        Set(keys(selected_profile["silence_ns"])) ||
        throw(ArgumentError("receiver and silence limits must name every calibrated branch"))
    for (name, row) in contract["branches"]
        row["silence_ns"] = selected_profile["silence_ns"][name]
    end
    matrices = Dict{String,Matrix{Float32}}()
    for (field, key) in feedback_factors(kind)
        descriptor = contract[field]
        path = component_asset(
            componentroot, namespace, receiver["configuration"], descriptor["path"]
        )
        path == D.relative_asset(componentroot, calibration * "/" * shared[key]["path"]) &&
        descriptor["sha256"] == Common.sha256_file(path) || throw(
            ArgumentError("physical receiver mapping differs from accepted projection")
        )
        matrices[field] = Artifacts.prepare(
            Artifacts.FITSArtifact(path; axes = descriptor["axes"]),
            Float32,
            Tuple(descriptor["shape"]),
        ).data
    end
    command_count = length(mirror["layout"]["command_positions"])
    size(matrices["projection"], 1) == command_count || throw(
        DimensionMismatch("projection does not match declared physical command order")
    )
    argv = feedback_arguments(owner, receiver, document["owner_arguments"])
    sinks = [
        Dict(
            "node.name" => branch["node_name"],
            "ownership" => "external",
            "ports" => [
                Dict(
                    "name" => "input_1",
                    "direction" => "input",
                    "shape" => [command_count],
                    "element-type" => "F32_LE",
                    "schema" => branch["schema"],
                    "layout" => "ROW_MAJOR",
                ),
            ],
        ) for branch in values(contract["branches"])
    ]
    plan = (; mainroot, componentroot, destination, recipe, profilepath, document, prefix,
            namespace, receiver, role, argv, sinks)
    source = (; main, owner, rtc, upstream, paced, context)
    mapping = (; index, selection, reports, command_order, command_count, contract, matrices)
    return finish_feedback(kind, plan, source, mapping)
end

function finish_feedback(::GraphFeedback, plan, source, mapping)
    (; mainroot, componentroot, recipe, document, prefix, namespace, receiver) = plan
    (; upstream, paced, context) = source
    (; selection, reports, command_order, command_count, contract, matrices) = mapping
    report = reports[minimum(keys(reports))]
    reference = report["upstream_reference"]
    for branch in values(reports)
        branch["upstream_prescription_identity"] == upstream["prescription_identity"] ||
            throw(ArgumentError("calibration upstream prescription differs from application"))
        branch["upstream_reference"] == reference ||
            throw(ArgumentError("selected branches do not share the same calibrated frontend"))
    end
    parameters = verify_feedback_receiver(mainroot, receiver, upstream, reference, prefix)
    graphpath = composition_source(recipe, receiver["graph_template"])
    graph = resolve_graph_configuration(D.decode(graphpath, prefix), context)
    original = D.decode(D.relative_asset(mainroot, receiver["graph"]), prefix)
    feedback_frontend(
        original, reference["raw_endpoint"], reference["residual_endpoint"]
    ) ==
    feedback_frontend(graph, reference["raw_endpoint"], reference["residual_endpoint"]) ||
        throw(
            ArgumentError(
                "receiving graph changes the calibrated frontend dependency closure"
            ),
        )
    contract["reference_sign"] == reference["reference_sign"] ||
        throw(ArgumentError("receiving reference sign differs from calibration"))
    Offsets = getfield(parentmodule(@__MODULE__), :PhysicalOffsets)
    calibrations = map(sort!(collect(keys(contract["branches"])))) do name
        branch = contract["branches"][name]
        branch["modes"] == report["recipe"]["branch_modes"][name] ||
            throw(ArgumentError("branch mode authority differs from calibration"))
        Offsets.Calibration(;
            identity = contract["calibration_identity"],
            schema = branch["schema"],
            command_order,
            projection = matrices["projection"],
            inverse = matrices["inverse"],
            modes = branch["modes"],
            command_limit_m = branch["command_limit_m"],
            coefficient_limit_m = branch["coefficient_limit_m"],
            max_age_ns = branch["max_age_ns"],
            silence_ns = branch["silence_ns"],
        )
    end
    names = Tuple(Symbol.(sort!(collect(keys(contract["branches"])))))
    Offsets.Receiver(
        NamedTuple{names}(Tuple(calibrations));
        command_limit_m = contract["command_limit_m"],
    )
    additions = Common.read_yaml(composition_source(recipe, receiver["parameters_append"]))
    Set(keys(additions)) == Set(["parameters"]) || throw(
        ArgumentError("parameter additions require the standard FITS bindings document")
    )
    append!(parameters["parameters"], additions["parameters"])
    ports = [row["port"] for row in parameters["parameters"]]
    length(unique(ports)) == length(ports) ||
        throw(ArgumentError("feedback FITS parameter names collide"))
    zero = selection["zero_command"]
    zeropath = D.relative_asset(componentroot, document["calibration"] * "/" * zero["path"])
    Common.sha256_file(zeropath) == zero["sha256"] && zero["shape"] == [command_count] ||
        throw(ArgumentError("zero physical command differs from selected calibration"))
    zerorow = only(
        filter(row -> row["port"] == contract["parameter"], additions["parameters"])
    )
    component_asset(componentroot, namespace, receiver["parameters"], zerorow["path"]) ==
    zeropath ||
        throw(ArgumentError("zero offset FITS binding differs from calibration selection"))
    all(
        iszero,
        Artifacts.prepare(Artifacts.FITSArtifact(zeropath), Float32, (command_count,)).data,
    ) || throw(ArgumentError("startup physical offset must be exactly zero"))
    for (field, endpoint) in
        (("inverse", "physical-to-modes"), ("reference", "modes-to-reference"))
        input = only(
            filter(
                input -> input["endpoint"] == contract["algorithm"] * ":" * endpoint,
                graph["filter.graph"]["inputs"],
            ),
        )
        row = only(filter(row -> row["port"] == input["name"], additions["parameters"]))
        component_asset(componentroot, namespace, receiver["parameters"], row["path"]) ==
        component_asset(
            componentroot, namespace, receiver["configuration"], contract[field]["path"]
        ) || throw(ArgumentError("receiving graph factor differs from accepted contract"))
    end
    return publish_feedback(plan, graph, parameters, contract, paced)
end

function feedback_reports(kind, componentroot, calibration, selected_profile, prefix)
    component_simulation = D.decode(
        D.relative_asset(componentroot, "simulation.conf"), prefix
    )
    component_simulation["backend"] == selected_profile["backend"] &&
    component_simulation["device"] == selected_profile["device"] ||
        throw(ArgumentError("component backend differs from explicit preparation profile"))
    indexpath = D.relative_asset(componentroot, calibration * "/calibration.yaml")
    index = Common.read_yaml(indexpath)
    get(index, "version", nothing) === 1 &&
    get(index, "kind", nothing) == "optical-calibration-index" ||
        throw(ArgumentError("feedback requires optical calibration index version 1"))
    selection = Common.read_yaml(
        D.relative_asset(componentroot, calibration * "/selection.yaml")
    )
    selection["calibration_index_sha256"] == Common.sha256_file(indexpath) &&
    selection["calibration_identity"] == index["calibration_identity"] ||
        throw(ArgumentError("component calibration selection mismatch"))
    validate_selected_rtc(
        componentroot, calibration, selection, index, component_simulation
    )
    branches = index["branches"]
    branches isa AbstractDict && 1 <= length(branches) <= branch_limit(kind) ||
        throw(ArgumentError("invalid number of indexed feedback branches"))
    for (name, entry) in branches
        name isa String && occursin(r"^[a-z][a-z0-9-]{0,31}$", name) &&
            entry isa AbstractDict && get(entry, "path", nothing) == name ||
            throw(ArgumentError("indexed branch requires its own bundle directory"))
    end
    Calibration = getfield(parentmodule(@__MODULE__), :InstrumentCalibration)
    reports = Dict{String,Any}()
    for name in sort!(collect(keys(branches)))
        path = D.relative_asset(componentroot, calibration * "/" * name * "/result.yaml")
        Common.sha256_file(path) == branches[name]["result_sha256"] ||
            throw(ArgumentError("indexed branch result hash mismatch"))
        report = Calibration.read_bundle(dirname(path)).report
        validate_chopped_calibration(report, component_simulation)
        get(report, "status", nothing) == "accepted" &&
        get(report, "built_application_calibration", false) === true &&
        get(report, "diagnostic", true) === false &&
        get(report, "deployable", false) === true &&
        get(get(report, "held_out", Dict()), "accepted", false) === true &&
        report["branch"] == name &&
        report["calibration_identity"] == index["calibration_identity"] &&
        report["branches"][name]["accepted"] === true || throw(
            ArgumentError(
                "selected branch is not an accepted deployable physical calibration"
            ),
        )
        for key in projection_keys(kind, index["physical_projection"])
            descriptor = index["physical_projection"][key]
            report["artifact_sha256"][key*".fits"] == descriptor["sha256"] || throw(
                ArgumentError("selected branches differ from shared physical calibration"),
            )
        end
        reports[name] = report
    end
    return index, selection, reports
end

projection_keys(::GraphFeedback, projection) = keys(projection)
projection_keys(::PupilFeedback, projection) = ("command-projection", "physical-to-modes")

function verify_feedback_receiver(mainroot, receiver, upstream, reference, prefix)
    validate_reference_backend(reference, upstream)
    executed = InstrumentConfiguration.load_simulation(
        D.relative_asset(mainroot, upstream["plant"]["definition"])
    )
    effective = InstrumentConfiguration.settings(
        executed, get(upstream["plant"], "settings", Dict())
    )
    InstrumentDefinition.scientific_identity(
        InstrumentConfiguration.canonical(effective)
    ) == reference["effective_settings_identity"] || throw(
        ArgumentError(
            "receiving effective simulation settings differ from reference calibration"
        ),
    )
    get(effective, "adc", Dict()) == reference["adc_settings"] ||
        throw(ArgumentError("receiving ADC settings differ from reference calibration"))
    execution_graph = get(upstream["plant"], "graph", "production")
    execution_graph == reference["execution_graph"] ||
        throw(ArgumentError("receiving simulator graph selection differs from calibration"))
    if InstrumentConfiguration.graph_requires_proper(
        executed, effective; simulation_graph = execution_graph
    )
        Base.require(Main, :AdaptiveOpticsSim)
        Base.require(Main, :AdaptiveOpticsSimPipeWireHIL)
        Base.require(Main, :Proper)
    end
    for (key, keywords) in (
        ("execution_graph_identity", (; simulation_graph = execution_graph)),
        ("calibration_graph_identity", (; calibration = true)),
    )
        graph = Base.invokelatest(
            InstrumentConfiguration.graph_document, executed, effective; keywords...
        )
        InstrumentDefinition.scientific_identity(
            InstrumentConfiguration.canonical(graph)
        ) == reference[key] || throw(
            ArgumentError("receiving simulator graph differs from reference calibration"),
        )
    end
    reference["source_graph_sha256"] ==
    Common.sha256_file(D.relative_asset(mainroot, receiver["graph"])) ||
        throw(ArgumentError("calibration reference frontend differs from receiving graph"))
    parameters = D.decode(D.relative_asset(mainroot, receiver["parameters"]), prefix)
    for (name, hash) in
        merge(reference["parameter_sha256"], reference["baseline_parameter_sha256"])
        row = only(filter(row -> row["port"] == name, parameters["parameters"]))
        Common.sha256_file(
            D.relative_asset(
                mainroot, normpath(joinpath(dirname(receiver["parameters"]), row["path"]))
            ),
        ) == hash || throw(ArgumentError("receiving reference parameter changed: $name"))
    end
    return parameters
end

function compose_feedback(plan, base, temporary, overrides)
    (; componentroot, recipe, profilepath, document, prefix, namespace, role, argv, sinks) = plan
    overrides["rtc/feedback-composition.yaml"] = recipe
    overrides["rtc/feedback-profile.yaml"] = profilepath
    return compose(
        base,
        componentroot,
        joinpath(temporary, "application");
        namespace,
        roles = document["roles"],
        links = document["links"],
        overrides,
        prefix,
        owner_arguments = Dict(role => argv),
        sinks,
        node_owners = Dict(sink["node.name"] => role for sink in sinks),
    )
end

function publish_feedback(plan, graph, parameters, contract, paced)
    receiver = plan.receiver
    output = checked_path(plan.destination)
    !ispath(output) || throw(ArgumentError("feedback output must be fresh"))
    mkpath(dirname(output))
    mktempdir(dirname(output); prefix = ".feedback-") do temporary
        graphfile = joinpath(temporary, "graph.conf")
        ScienceExport.write_spa_config(graphfile, graph)
        parameterfile = joinpath(temporary, "parameters.conf")
        Common.write_json(parameterfile, parameters)
        receiverfile = joinpath(temporary, "receiver.yaml")
        Common.write_yaml(
            receiverfile,
            contract;
            header = "Generated from explicit receiving contract and accepted optical calibration.",
        )
        simulationfile = joinpath(temporary, "simulation.conf")
        Common.write_json(simulationfile, paced)
        overrides = Dict(
            receiver["graph"] => graphfile,
            receiver["parameters"] => parameterfile,
            receiver["configuration"] => receiverfile,
            receiver["simulation_configuration"] => simulationfile,
        )
        staged = compose_feedback(plan, plan.mainroot, temporary, overrides)
        Base.require(Main, :FilterGraphPipeWire)
        Base.require(Main, :AdaptiveOpticsSimPipeWireHIL)
        Base.invokelatest(
            validate_feedback,
            staged,
            receiver["graph"],
            receiver["parameters"],
            receiver["configuration"],
        )
        mv(staged, output)
        return output
    end
end

include("pupil_feedback_composition.jl")

composition_input_endpoint(port::String) = port
composition_input_endpoint(port) = port["endpoint"]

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

"""
A receiver declares its branch limit, required FITS factors and projection
keys. A finish_feedback method validates the target-specific evidence before
publishing the composed application. No receiver starts the application.
"""
abstract type AbstractFeedbackReceiver end

struct GraphFeedback <: AbstractFeedbackReceiver
    graph_template::String
    graph::String
    parameters_append::String
    parameters::String
end
struct PupilFeedback <: AbstractFeedbackReceiver end

branch_limit(::GraphFeedback) = 16
branch_limit(::PupilFeedback) = 8
const PHYSICAL_FACTORS = (
    ("projection", "command-projection"), ("inverse", "physical-to-modes")
)
feedback_factors(::PupilFeedback) = PHYSICAL_FACTORS
feedback_factors(::GraphFeedback) = (
    PHYSICAL_FACTORS..., ("reference", "modes-to-reference")
)

# Retain only the composition fields needed after resolving the authored recipe.
struct FeedbackPlan{R<:AbstractFeedbackReceiver}
    receiver::R
    namespace::String
    calibration::String
    role::String
    mirror::String
    rtc_configuration::String
    simulation_configuration::String
    template::String
    configuration::String
    roles::Dict{String,Any}
    links::Vector{Any}
end

function FeedbackPlan(document)
    fields = (
        "version", "namespace", "roles", "links", "calibration", "receiver",
        "owner_arguments", "profile",
    )
    InstrumentConfiguration.fields(document, fields, fields, "feedback recipe")
    document["version"] === 1 || throw(ArgumentError("invalid feedback recipe version"))
    declaration = document["receiver"]
    declaration isa AbstractDict || throw(ArgumentError("invalid feedback receiver"))
    common = (
        "owner", "mirror", "rtc_configuration", "simulation_configuration",
        "template", "configuration",
    )
    receiver = if get(declaration, "kind", nothing) == "pupil-source"
        required = (common..., "kind")
        InstrumentConfiguration.fields(declaration, required, required, "pupil receiver")
        PupilFeedback()
    else
        paths = ("graph_template", "graph", "parameters_append", "parameters")
        required = (common..., paths...)
        InstrumentConfiguration.fields(declaration, required, required, "graph receiver")
        GraphFeedback(map(key -> AOSOwner.text(declaration[key], key), paths)...)
    end
    document["roles"] isa AbstractDict && document["links"] isa AbstractVector ||
        throw(ArgumentError("feedback requires a role mapping and link list"))
    return FeedbackPlan(
        receiver,
        AOSOwner.text(document["namespace"], "namespace"),
        AOSOwner.text(document["calibration"], "calibration"),
        map(key -> AOSOwner.text(declaration[key], key), common)...,
        document["roles"],
        document["links"],
    )
end

# Only the forward and inverse factors enter the physical command mapping.
# A graph's reference factor is validated separately for its parameter port.
struct FeedbackMapping
    command_order::String
    projection::Matrix{Float32}
    inverse::Matrix{Float32}

    function FeedbackMapping(contract, identity, order, count, projection, inverse)
        contract["calibration_identity"] == identity && contract["command_order"] == order ||
            throw(ArgumentError("physical receiver identity differs from its calibration"))
        size(projection, 1) == count && size(inverse) == reverse(size(projection)) ||
            throw(DimensionMismatch("projection pair does not match physical command order"))
        return new(order, projection, inverse)
    end
end

# Publication uses the same checked command mapping, owner arguments and
# component roots for either receiver. The authored files remain untouched.
struct FeedbackApplication{R<:AbstractFeedbackReceiver}
    plan::FeedbackPlan{R}
    mapping::FeedbackMapping
    contract::Dict{String,Any}
    argv::Vector{String}
    mainroot::String
    componentroot::String
    destination::String
    recipe::String
    profilepath::String
    prefix::String
end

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

function feedback_arguments(owner, plan::FeedbackPlan, arguments)
    fields = ("role", "threads", "append")
    InstrumentConfiguration.fields(arguments, fields, fields, "feedback owner arguments")
    arguments["role"] == plan.role || throw(ArgumentError("feedback owner mismatch"))
    threads = AOSOwner.text(arguments["threads"], "threads")
    something(tryparse(Int, first(split(threads, ','))), 0) >= 3 ||
        throw(ArgumentError("feedback requires at least three default Julia threads"))
    expected = ["--physical-offsets", "@PACKAGE@/" * plan.configuration]
    arguments["append"] == expected ||
        throw(ArgumentError("physical offsets argument must name the receiver contract"))
    argv = String[argument for argument in owner["argv"]]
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
    plan = FeedbackPlan(document)
    (; receiver, role, namespace, calibration) = plan
    mainroot, main = sealed_application(base, prefix)
    componentroot, _ = sealed_application(component, prefix)
    profilepath =
        profile === nothing ? composition_source(recipe, document["profile"]) :
        checked_path(profile)
    selected_profile = feedback_profile(profilepath)
    upstream_profile = get(selected_profile, "upstream", selected_profile)
    owner = only(filter(owner -> owner["role"] == role, main["owners"]))
    rtc = InstrumentConfiguration.load_rtc(
        D.relative_asset(mainroot, plan.rtc_configuration)
    )
    upstream = D.decode(
        D.relative_asset(mainroot, plan.simulation_configuration), prefix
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
    index, selection, reports = feedback_reports(
        receiver, componentroot, calibration, selected_profile, prefix
    )
    physical = InstrumentConfiguration.json_value(
        InstrumentConfiguration.physical_definition(rtc.instrument)
    )
    mirror = physical["deformable_mirrors"][plan.mirror]
    command_order = InstrumentConfiguration.command_order_identity(
        rtc.instrument, plan.mirror, mirror["layout"]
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
    for (field, key) in feedback_factors(receiver)
        identities[field * "_sha256"] = shared[key]["sha256"]
    end
    context["calibration"][namespace] = identities
    contract = Common.configuration_value(
        Common.read_yaml(composition_source(recipe, plan.template)), context
    )
    Set(keys(contract["branches"])) == Set(keys(reports)) ==
        Set(keys(selected_profile["silence_ns"])) ||
        throw(ArgumentError("receiver and silence limits must name every calibrated branch"))
    for (name, row) in contract["branches"]
        row["silence_ns"] = selected_profile["silence_ns"][name]
    end
    # Validate every factor, including the graph-only reference matrix.
    projection, inverse = map(feedback_factors(receiver)) do (field, key)
        descriptor = contract[field]
        path = component_asset(
            componentroot, namespace, plan.configuration, descriptor["path"]
        )
        expected = shared[key]
        path == D.relative_asset(componentroot, calibration * "/" * expected["path"]) &&
        descriptor["sha256"] == expected["sha256"] || throw(
            ArgumentError("physical receiver mapping differs from accepted projection")
        )
        artifact = Artifacts.FITSArtifact(
            path; axes = descriptor["axes"], sha256 = expected["sha256"]
        )
        Artifacts.prepare(artifact, Float32, Tuple(descriptor["shape"])).data
    end
    command_count = length(mirror["layout"]["command_positions"])
    mapping = FeedbackMapping(
        contract, index["calibration_identity"], command_order, command_count,
        projection, inverse,
    )
    argv = feedback_arguments(owner, plan, document["owner_arguments"])
    application = FeedbackApplication(
        plan, mapping, contract, argv, mainroot, componentroot, String(destination),
        recipe, profilepath, String(prefix),
    )
    source = (; main, owner, rtc, upstream, paced, context)
    return finish_feedback(application, source, selection, reports)
end

function feedback_sinks(contract, command_count)
    return [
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
end

function finish_feedback(
    application::FeedbackApplication{GraphFeedback}, source, selection, reports
)
    (; plan, mapping, contract, mainroot, componentroot, recipe, prefix) = application
    (; receiver, namespace) = plan
    (; upstream, paced, context) = source
    (; command_order, projection, inverse) = mapping
    command_count = size(projection, 1)
    report = reports[minimum(keys(reports))]
    reference = report["upstream_reference"]
    for branch in values(reports)
        branch["upstream_prescription_identity"] == upstream["prescription_identity"] ||
            throw(ArgumentError("calibration upstream prescription differs from application"))
        branch["upstream_reference"] == reference ||
            throw(ArgumentError("selected branches do not share the same calibrated frontend"))
    end
    parameters = verify_feedback_receiver(mainroot, receiver, upstream, reference, prefix)
    graphpath = composition_source(recipe, receiver.graph_template)
    graph = resolve_graph_configuration(D.decode(graphpath, prefix), context)
    original = D.decode(D.relative_asset(mainroot, receiver.graph), prefix)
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
    calibrations = map(sort!(collect(keys(contract["branches"])))) do name
        branch = contract["branches"][name]
        branch["modes"] == report["recipe"]["branch_modes"][name] ||
            throw(ArgumentError("branch mode authority differs from calibration"))
        Offsets.Calibration(;
            identity = contract["calibration_identity"],
            schema = branch["schema"],
            command_order,
            projection,
            inverse,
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
    additions = Common.read_yaml(composition_source(recipe, receiver.parameters_append))
    Set(keys(additions)) == Set(["parameters"]) || throw(
        ArgumentError("parameter additions require the standard FITS bindings document")
    )
    append!(parameters["parameters"], additions["parameters"])
    ports = [row["port"] for row in parameters["parameters"]]
    length(unique(ports)) == length(ports) ||
        throw(ArgumentError("feedback FITS parameter names collide"))
    zero = selection["zero_command"]
    zeropath = D.relative_asset(componentroot, plan.calibration * "/" * zero["path"])
    zero["sha256"] isa String && zero["shape"] == [command_count] ||
        throw(ArgumentError("zero physical command differs from selected calibration"))
    zerorow = only(
        filter(row -> row["port"] == contract["parameter"], additions["parameters"])
    )
    component_asset(componentroot, namespace, receiver.parameters, zerorow["path"]) ==
    zeropath ||
        throw(ArgumentError("zero offset FITS binding differs from calibration selection"))
    artifact = Artifacts.FITSArtifact(zeropath; sha256 = zero["sha256"])
    all(iszero, Artifacts.prepare(artifact, Float32, (command_count,)).data) ||
        throw(ArgumentError("startup physical offset must be exactly zero"))
    for (field, endpoint) in
        (("inverse", "physical-to-modes"), ("reference", "modes-to-reference"))
        input = only(
            filter(
                input -> input["endpoint"] == contract["algorithm"] * ":" * endpoint,
                graph["filter.graph"]["inputs"],
            ),
        )
        row = only(filter(row -> row["port"] == input["name"], additions["parameters"]))
        component_asset(componentroot, namespace, receiver.parameters, row["path"]) ==
        component_asset(
            componentroot, namespace, plan.configuration, contract[field]["path"]
        ) || throw(ArgumentError("receiving graph factor differs from accepted contract"))
    end
    return publish_feedback(application, graph, parameters, paced)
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
    reports = Dict{String,Any}()
    for name in sort!(collect(keys(branches)))
        bundle = physical_branch(dirname(indexpath), index, name, component_simulation)
        report = bundle.report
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
projection_keys(::PupilFeedback, projection) = map(last, PHYSICAL_FACTORS)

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
    Common.sha256_file(D.relative_asset(mainroot, receiver.graph)) ||
        throw(ArgumentError("calibration reference frontend differs from receiving graph"))
    parameters = D.decode(D.relative_asset(mainroot, receiver.parameters), prefix)
    for (name, hash) in
        merge(reference["parameter_sha256"], reference["baseline_parameter_sha256"])
        row = only(filter(row -> row["port"] == name, parameters["parameters"]))
        Common.sha256_file(
            D.relative_asset(
                mainroot, normpath(joinpath(dirname(receiver.parameters), row["path"]))
            ),
        ) == hash || throw(ArgumentError("receiving reference parameter changed: $name"))
    end
    return parameters
end

function compose_feedback(application::FeedbackApplication, base, temporary, overrides)
    (; plan, mapping, contract, argv, componentroot, recipe, profilepath, prefix) = application
    (; role, namespace, roles, links) = plan
    sinks = feedback_sinks(contract, size(mapping.projection, 1))
    overrides["rtc/feedback-composition.yaml"] = recipe
    overrides["rtc/feedback-profile.yaml"] = profilepath
    return compose(
        base,
        componentroot,
        joinpath(temporary, "application");
        namespace,
        roles,
        links,
        overrides,
        prefix,
        owner_arguments = Dict(role => argv),
        sinks,
        node_owners = Dict(sink["node.name"] => role for sink in sinks),
    )
end

function publish_feedback(
    application::FeedbackApplication{GraphFeedback}, graph, parameters, paced
)
    (; plan, contract, mainroot) = application
    receiver = plan.receiver
    output = checked_path(application.destination)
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
            receiver.graph => graphfile,
            receiver.parameters => parameterfile,
            plan.configuration => receiverfile,
            plan.simulation_configuration => simulationfile,
        )
        staged = compose_feedback(application, mainroot, temporary, overrides)
        Base.require(Main, :FilterGraphPipeWire)
        Base.require(Main, :AdaptiveOpticsSimPipeWireHIL)
        Base.invokelatest(
            validate_feedback,
            staged,
            receiver.graph,
            receiver.parameters,
            plan.configuration,
        )
        mv(staged, output)
        return output
    end
end

include("pupil_feedback_composition.jl")

composition_input_endpoint(port::String) = port
composition_input_endpoint(port) = port["endpoint"]

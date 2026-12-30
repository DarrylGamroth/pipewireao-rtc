"""Declarative instrument preparation shared by independent RTC applications.

YAML selects settings and artifacts for existing AOS YAML graphs. Only cold
preparation runs here; numerical execution remains in the prepared AOS graph.
"""
module InstrumentConfiguration

import JSON, SHA, FITSIO
import ..Schemas
import ..InstrumentDefinition:
    _instrument_seal, _mirror_axis_count, _pupil_registration, _require_pupil_geometry
import ..Common, ..DeploymentConfiguration, ..InstrumentDefinition, ..Artifacts

public SIMULATOR_PREPARATION

public load,
    load_simulation,
    load_simulation_source,
    load_rtc,
    settings,
    graph_document,
    pupil_output,
    scientific_definition,
    prepare_system,
    export_simulation,
    prepare_external_pupil,
    prepare_publication,
    prepare_simulation_configuration!,
    read_simulator_preparation,
    mirror,
    read_mirror_description,
    actuator_coordinates,
    actuator_grid_indices,
    actuator_index_map,
    source_grid_coordinates,
    configuration_context,
    calibration_context,
    fields,
    prescription_identity,
    bounded_yaml,
    publication,
    prepare_mirror_response,
    graph_node_types,
    binding_values,
    canonical,
    json_value,
    merge_settings,
    isfinite_real,
    limit_values,
    validate_artifact_values

const D = DeploymentConfiguration

"""
    prepare_mirror_response(declaration, configured, mirror; simulation_graph, target)

Prepare the declared mirror component with its original bindings. Return the
mirror geometry, node declaration, prepared graph and command-to-OPD callback.
"""
function prepare_mirror_response end

"""
    graph_node_types()

Return the registered AOS graph factories for in-memory instrument projections.
Load AdaptiveOpticsSim and any packages that register the selected node factories.
"""
function graph_node_types end

"""
    prepare_system(path; settings=NamedTuple(), calibration=false,
        simulation_graph=calibration ? "calibration" : "production", kwargs...)

Prepare the selected AOS graph and its bindings from a simulation declaration.
The result retains the prepared `graph`, `declaration` and `configured` settings.
A declared in-memory frame/command boundary also supplies a model-time driver.
Load AdaptiveOpticsSim and any packages required by the selected graph. The
loaded extension documents compute-target and execution-policy keywords.
"""
function prepare_system end

"""
    export_simulation(path, destination; configuration, settings=NamedTuple(),
        simulation_graph="production", chopping=NamedTuple())

Resolve an authored simulation into a portable HIL simulation directory. The
directory contains a standard AOS graph, exact typed FITS bindings and HIL's
configuration, with no RTC runtime dependency. A HIL `PipeWireHILConfiguration`
selects a schema-1 lockstep product; its schemas and units must match the declared
wire contracts. A mapping or YAML filename with `mode`, `pipewire` and optional
`source`/`chopping` selects schema-2 external-pupil or clocked-optical composition.
Compiled optical models and their declared arrays are copied with unchanged
hashes. The destination must not exist. Requires AOS/HIL and the declared optional
scientific packages. Export opens no core and creates no links or services.
"""
function export_simulation end

"""
    prepare_external_pupil(path; settings=NamedTuple(), kwargs...)

Prepare standalone optical paths and optional post-exposure response graphs
from a standalone simulation declaration. Load AdaptiveOpticsSim and any
packages required by the selected optical graphs. Declarations containing a
`hil` key are rejected. AOS owns exposure accumulation and numerical execution.
The loaded extension documents compute-target options.
"""
function prepare_external_pupil end
function optical_graph_document(declaration, configured, mode)
    throw(
        ArgumentError("Zemax graph replanning requires AdaptiveOpticsSim, Proper and YAML")
    )
end
function prepare_optical_components!(graph, declaration, configured)
    any(node -> haskey(node, "preparation"), graph["nodes"]) &&
        throw(ArgumentError("Zemax component preparation requires AdaptiveOpticsSim"))
    return graph
end
function validate_prepared_optics(declaration)
    throw(ArgumentError("generated Zemax component validation requires AdaptiveOpticsSim"))
end

function controlled_actuators end

include("settings.jl")
include("geometry.jl")
include("influence_functions.jl")
include("schema.jl")
include("catalogs.jl")
include("spectra.jl")
include("dimensions.jl")
include("components.jl")
include("responses.jl")
include("masks.jl")
include("observations.jl")

"""
    fields(value, allowed, required, label)

Return the configuration mapping after checking its allowed and required fields.
Use `label` to identify invalid input.
"""
function fields(value::AbstractDict, allowed, required, label)
    all(key -> key in allowed, keys(value)) && all(key -> haskey(value, key), required) ||
        throw(ArgumentError("invalid $label fields"))
    return value
end
fields(value, allowed, required, label) = throw(ArgumentError("$label must be an object"))

include("calibration.jl")

"""
    bounded_yaml(path)

Read authored YAML, resolve schema references and enforce declaration size limits.
"""
function bounded_yaml(path)
    document = Schemas.resolve(Common.read_yaml(path))
    InstrumentDefinition.bounded(document, Ref(131072))
    return document
end

# Published metadata, FITS units and calibration identities use these labels.
const MIRROR_UNIT_LABELS = Dict("opd_m" => "m OPD", "native" => "native command")
mirror_unit_label(units) = get(MIRROR_UNIT_LABELS, units, units)

"""
    load(path)

Read a physical instrument declaration without loading simulation or RTC configuration.
Validate optical prescription and catalog paths and the syntax of their declared
SHA-256 values. `prescription_identity` hashes the current bytes of both files.
"""
function load(path::AbstractString)
    document = bounded_yaml(path)
    declaration = (; path = abspath(path), directory = dirname(abspath(path)), document)
    validate_declaration(document, declaration.directory)
    for mirror in values(document["deformable_mirrors"])
        mirror["units"] = mirror_unit_label(mirror["units"])
    end
    return declaration
end

physical(declaration) = get(declaration, :instrument, declaration)

function referenced_instrument(path, reference)
    InstrumentDefinition.nonempty_text(reference) &&
    !isabspath(reference) &&
    !occursin('\0', reference) ||
        throw(ArgumentError("instrument reference must be a relative filename"))
    instrument = load(normpath(joinpath(dirname(abspath(path)), reference)))
    D.relative_asset(instrument.directory, relpath(abspath(path), instrument.directory))
    return instrument
end

function simulation_documents(path)
    authoring = bounded_yaml(path)
    document = deepcopy(authoring)
    fields(
        document,
        (
            "schema_version",
            "id",
            "instrument",
            "defaults",
            "settings_schema",
            "wire_contracts",
            "graphs",
            "preparation",
            "profiles",
            "bindings",
            "binding_files",
            "settings_bindings",
            "frame_period_s",
            "hil",
            "sensors",
            "sources",
            "components",
            "responses",
            "imaging",
            "observations",
            "optical_model",
            "pupil_output",
        ),
        (
            "schema_version",
            "id",
            "instrument",
            "defaults",
            "settings_schema",
            "profiles",
            "frame_period_s",
        ),
        "simulation definition",
    )
    haskey(document, "graphs") != haskey(document, "preparation") || throw(
        ArgumentError(
            "simulation definition must declare exactly one of graphs or preparation"
        ),
    )
    haskey(document, "hil") == haskey(document, "wire_contracts") ||
        throw(ArgumentError("simulation hil and wire_contracts must be declared together"))
    _declaration_object(
        get!(document, "components", Dict{String,Any}()), "simulation components"
    )
    _declaration_array(get!(document, "settings_bindings", Any[]), "settings_bindings")
    for profile in values(_declaration_object(document["profiles"], "simulation profiles"))
        _declaration_object(profile, "simulation profile")
        haskey(profile, "template") && continue
        for key in ("nodes", "parameters")
            _declaration_array(get!(profile, key, Any[]), "profile $key")
        end
    end
    for source in
        values(_declaration_object(get(document, "sources", Dict()), "simulation sources"))
        _declaration_object(source, "simulation source")
        get!(source, "source_separation_arcsec", 0.0)
        get!(source, "source_position_angle_deg", 0.0)
    end
    instrument = referenced_instrument(path, document["instrument"])
    # Generated binding descriptors stay separate from authored model settings.
    # Each referenced artifact retains its own type, axes, shape and SHA-256.
    files = get(document, "binding_files", String[])
    binding_files(files)
    length(unique(files)) == length(files) ||
        throw(ArgumentError("duplicate simulation binding file"))
    bindings = get!(document, "bindings", Dict{String,Any}())
    binding_mapping(bindings)
    for file in files
        binding_filename(file)
        entries = bounded_yaml(D.relative_asset(instrument.directory, file))
        for (name, entry) in entries
            haskey(bindings, name) &&
                throw(ArgumentError("duplicate simulation binding: $name"))
            bindings[name] = entry
        end
    end
    if haskey(document, "optical_model")
        model = fields(
            document["optical_model"],
            ("format", "source", "variants"),
            ("format", "source"),
            "prepared optical model",
        )
        model["format"] == "zemax" &&
        haskey(document, "graphs") &&
        get(get(instrument.document, "optical_prescription", Dict()), "format", nothing) ==
        "zemax" ||
            throw(ArgumentError("prepared optical model requires Zemax execution graphs"))
        source = model["source"]
        optical_model_source(source)
        resolved = D.relative_asset(
            instrument.directory,
            relpath(
                normpath(joinpath(dirname(abspath(path)), source)), instrument.directory
            ),
        )
        resolved == D.relative_asset(instrument.directory, "simulation/definition.yaml") ||
            throw(
                ArgumentError(
                    "optical model must identify its authored simulation/definition.yaml"
                ),
            )
        authored = bounded_yaml(resolved)
        abspath(path) == joinpath(instrument.directory, "generated", "simulation.yaml") ||
            throw(
                ArgumentError(
                    "prepared optical model must execute generated/simulation.yaml"
                ),
            )
        !haskey(authored, "optical_model") ||
            throw(ArgumentError("optical model source must be authored"))
        standalone = get(get(authored, "preparation", Dict()), "kind", nothing) == "zemax"
        components = get(authored, "components", Dict())
        imported =
            haskey(authored, "graphs") && any(
                component ->
                    get(get(component, "preparation", Dict()), "kind", nothing) == "zemax",
                values(components),
            )
        standalone ||
            imported ||
            throw(
                ArgumentError("optical model requires an authored Zemax preparation source")
            )
        variants = _declaration_object(
            get(model, "variants", Dict()), "prepared optical variants"
        )
        authored_variants = get(get(authored, "preparation", Dict()), "variants", Dict())
        Set(keys(variants)) == Set(keys(authored_variants)) || throw(
            ArgumentError("prepared optical variants differ from authored preparation")
        )
        for (name, entry) in variants
            fields(entry, ("branch",), ("branch",), "prepared optical variant")
            entry["branch"] == authored_variants[name]["branch"] &&
            haskey(document["graphs"], name) &&
            haskey(get(instrument.document, "optical_paths", Dict()), entry["branch"]) ||
                throw(
                    ArgumentError(
                        "prepared optical variant differs from its authored physical branch"
                    ),
                )
        end
    end
    return (; authoring, document, instrument)
end

function resolve_simulation_settings!(document, authoring, instrument)
    document["settings_schema"] = resolve_settings_schema(document["settings_schema"])
    profiles = _declaration_object(document["profiles"], "simulation profiles")
    1 <= length(profiles) <= 16 || throw(ArgumentError("simulation requires 1:16 profiles"))
    if shared_settings_schema(authoring["settings_schema"]) &&
        haskey(document["settings_schema"]["properties"], "profile")
        document["settings_schema"]["properties"]["profile"]["enum"] = sort!(
            collect(keys(profiles))
        )
    end
    for profile in values(profiles)
        _declaration_object(profile, "simulation profile")
        if haskey(profile, "settings_schema")
            profile["settings_schema"] = resolve_profile_settings_schema(
                profile["settings_schema"]
            )
        end
    end
    selection = authoring["settings_schema"]
    template = settings_template(selection)
    if template == "proper_optical_train"
        resolve_optical_settings_schema!(
            document,
            instrument.document;
            editable = haskey(document, "preparation") || haskey(document, "optical_model"),
        )
    end
    return nothing
end

"""
    load_simulation(path; validate_optics=true)

Read an executable simulation definition and its shared physical instrument.

`validate_optics=false` reads metadata before optional science packages load.
It retains structural validation; execution must use the default full validation
of generated optical provenance after loading the scientific owner.
"""
function load_simulation(path::AbstractString; validate_optics::Bool = true)
    (; authoring, document, instrument) = simulation_documents(path)
    if haskey(document, "preparation")
        load_simulation_source(path)
        throw(
            ArgumentError(
                "authored simulation source requires preparation first; execute generated/simulation.yaml",
            ),
        )
    end
    expanded = expand_simulation_components!(
        document, instrument.document, instrument.directory
    )
    validate_observations(
        document, instrument.document, instrument.directory, expanded.graphs
    )
    expand_optical_mask_bindings!(document, instrument.document, expanded.graphs)
    resolve_simulation_settings!(document, authoring, instrument)
    validate_simulation(
        document, instrument.document, instrument.directory, expanded.graphs
    )
    declaration = (;
        path = abspath(path),
        directory = instrument.directory,
        document,
        instrument,
        authoring,
        graphs = expanded.graphs,
        templates = expanded.templates,
    )
    validate_optics &&
        haskey(document, "optical_model") &&
        haskey(document, "hil") &&
        validate_prepared_optics(declaration)
    return declaration
end

"""
    load_simulation_source(path)

Read authored simulation metadata before any generated optical model exists.

Prepared optical sources support settings profiles and bindings. Components,
profile nodes/parameters and settings bindings require declared authored response
graphs in `observations`; responses, sensors and sources remain empty. Imaging is
unsupported. Zemax conversion and execution belong to the scientific preparation
tool and generated/simulation.yaml. Expanded authored responses are returned as
`observation_graphs`, independently of the generated optical graphs.
Graph-bearing authored definitions retain the ordinary executable loader contract.
"""
function load_simulation_source(path::AbstractString)
    (; authoring, document, instrument) = simulation_documents(path)
    haskey(document, "preparation") || return load_simulation(path)
    preparation = _declaration_fields(
        document["preparation"],
        ("kind", "recipe", "variants"),
        ("kind", "recipe"),
        "simulation preparation",
    )
    preparation["kind"] == "zemax" ||
        throw(ArgumentError("unsupported simulation preparation kind"))
    prescription = get(instrument.document, "optical_prescription", Dict())
    get(prescription, "format", nothing) == preparation["kind"] || throw(
        ArgumentError(
            "simulation preparation must match the physical optical prescription format"
        ),
    )
    paths = _declaration_object(
        get(instrument.document, "optical_paths", Dict()), "physical optical paths"
    )
    isempty(paths) &&
        throw(ArgumentError("prepared optical source requires physical optical_paths"))
    variants = _declaration_object(
        get(preparation, "variants", Dict()), "optical graph variants"
    )
    length(variants) <= 16 ||
        throw(ArgumentError("optical graph variants exceed 16 entries"))
    for (name, selection) in variants
        _declaration_identifier(name, "optical variant name")
        haskey(paths, name) &&
            throw(ArgumentError("optical variant cannot replace a physical path"))
        fields(selection, ("branch", "settings"), ("branch", "settings"), "optical variant")
        optical_variant_branch(selection["branch"], paths)
        _declaration_object(selection["settings"], "optical variant settings")
    end
    recipe = _declaration_text(preparation["recipe"], "simulation preparation recipe")
    !isabspath(recipe) && !occursin('\0', recipe) ||
        throw(ArgumentError("simulation preparation recipe must be a relative filename"))
    recipe_candidate = joinpath(dirname(abspath(path)), recipe)
    isfile(recipe_candidate) ||
        throw(ArgumentError("simulation preparation recipe must be an existing file"))
    preparation_path = D.relative_asset(
        instrument.directory, relpath(recipe_candidate, instrument.directory)
    )
    relative_recipe = relpath(preparation_path, realpath(instrument.directory))
    "generated" in splitpath(relative_recipe) && throw(
        ArgumentError(
            "simulation preparation recipe must be an authored asset outside generated"
        ),
    )
    haskey(document, "hil") &&
        throw(ArgumentError("prepared optical source does not support HIL execution"))
    for key in ("responses", "sensors", "sources")
        isempty(_declaration_object(get(document, key, Dict()), "simulation $key")) ||
            throw(
                ArgumentError(
                    "prepared optical source requires empty $key; declare execution graphs after preparation",
                ),
            )
    end
    haskey(document, "imaging") &&
        throw(ArgumentError("prepared optical source does not support imaging"))
    bindings = _declaration_object(
        get!(document, "bindings", Dict{String,Any}()), "simulation bindings"
    )
    entries = _declaration_array(
        get!(document, "settings_bindings", Any[]), "settings_bindings"
    )
    resolve_simulation_settings!(document, authoring, instrument)
    validate_simulation_common(document, instrument.document)
    response_sources = observation_sources(
        document, instrument.document, instrument.directory
    )
    observation_graphs, templates = Dict{String,Any}(), ()
    if isempty(response_sources)
        isempty(
            _declaration_object(
                get(document, "components", Dict()), "simulation components"
            ),
        ) || throw(
            ArgumentError(
                "prepared optical source components require declared observations"
            ),
        )
        isempty(entries) || throw(
            ArgumentError(
                "prepared optical source requires empty settings_bindings without observations",
            ),
        )
        for (name, profile) in document["profiles"]
            _declaration_object(profile, "simulation profile")
            for key in ("nodes", "parameters")
                isempty(
                    _declaration_array(get(profile, key, nothing), "profile $name $key")
                ) || throw(
                    ArgumentError(
                        "prepared optical source requires empty profile $key without observations",
                    ),
                )
            end
        end
        _validate_profiles(document["profiles"], bindings, Set{String}())
        _validate_bindings(
            bindings,
            instrument.document["deformable_mirrors"],
            document["defaults"],
            document["settings_schema"],
            document["profiles"],
            instrument.directory,
        )
    else
        response_document = deepcopy(document)
        response_document["graphs"] = response_sources
        expanded = expand_simulation_components!(
            response_document, instrument.document, instrument.directory
        )
        validate_simulation(
            response_document, instrument.document, instrument.directory, expanded.graphs
        )
        validate_observations(
            response_document,
            instrument.document,
            instrument.directory,
            expanded.graphs;
            source = true,
        )
        for key in ("bindings", "settings_bindings", "profiles")
            document[key] = response_document[key]
        end
        observation_graphs, templates = expanded.graphs, expanded.templates
    end
    declaration = (;
        path = abspath(path),
        directory = instrument.directory,
        document,
        instrument,
        authoring,
        preparation_path,
        observation_graphs,
        templates,
    )
    configured = settings(declaration)
    if !isempty(response_sources)
        for binding in values(document["bindings"])
            binding["kind"] == "fits" && binding_values(declaration, configured, binding)
        end
    end
    return declaration
end

"""
    load_rtc(path)

Read RTC dimensions and mirror-control definitions independently of the simulator.
"""
function load_rtc(path::AbstractString)
    authoring = bounded_yaml(path)
    document = deepcopy(authoring)
    fields(
        document,
        (
            "schema_version",
            "instrument",
            "dimensions",
            "controller",
            "mirror_controls",
            "publication",
            "calibration_identity",
            "calibration",
        ),
        (
            "schema_version",
            "instrument",
            "dimensions",
            "mirror_controls",
            "publication",
            "calibration_identity",
        ),
        "RTC configuration",
    )
    document["schema_version"] === 1 ||
        throw(ArgumentError("unsupported RTC configuration schema"))
    _declaration_text(document["publication"], "RTC publication")
    _declaration_text(document["calibration_identity"], "RTC calibration identity")
    instrument = referenced_instrument(path, document["instrument"])
    document["dimensions"] = controller_dimensions(authoring, instrument)
    control_authoring = bounded_yaml(
        D.relative_asset(instrument.directory, document["mirror_controls"])
    )
    controls = deepcopy(control_authoring)
    fields(
        controls,
        ("schema_version", "deformable_mirrors"),
        ("schema_version", "deformable_mirrors"),
        "mirror controls",
    )
    controls["schema_version"] === 1 ||
        throw(ArgumentError("unsupported mirror control schema"))
    mirrors = _declaration_object(controls["deformable_mirrors"], "mirror controls")
    Set(keys(mirrors)) == Set(keys(instrument.document["deformable_mirrors"])) || throw(
        ArgumentError("RTC mirror controls must name each instrument mirror exactly once"),
    )
    for (name, control) in mirrors
        fields(
            control,
            ("limiter", "shape_control"),
            ("limiter", "shape_control"),
            "mirror control $name",
        )
        _validate_limiter(control["limiter"])
        shape = _declaration_fields(
            control["shape_control"],
            ("bases", "controlled_actuators"),
            ("bases",),
            "shape_control",
        )
        bases = _declaration_array(shape["bases"], "bases")
        length(bases) <= 16 ||
            throw(ArgumentError("shape_control requires at most 16 bases"))
        shape["bases"] = [resolve_basis_definition(basis) for basis in bases]
        control["units"] = instrument.document["deformable_mirrors"][name]["units"]
        _validate_shape_control(
            control["shape_control"], control["units"], instrument.directory
        )
    end
    calibration = if haskey(document, "calibration")
        calibration_path = D.relative_asset(instrument.directory, document["calibration"])
        context = bounded_yaml(calibration_path)
        _declaration_object(context, "RTC calibration context")
        calibration_context(context, dirname(calibration_path))
    else
        Dict{String,Any}()
    end
    return (;
        path = abspath(path),
        directory = instrument.directory,
        document,
        instrument,
        controls,
        calibration,
        authoring,
        control_authoring,
    )
end

"""
    settings(declaration, overrides=Dict{String, Any}())

Merge the declared defaults and validate the selected profile's startup settings.
"""
function settings(declaration::NamedTuple, overrides::AbstractDict = Dict{String,Any}())
    document = declaration.document
    profile = get(overrides, "profile", get(document["defaults"], "profile", nothing))
    haskey(document["profiles"], profile) ||
        throw(ArgumentError("unsupported instrument profile $profile"))
    schema = deepcopy(document["settings_schema"])
    merge!(
        schema["properties"], get(document["profiles"][profile], "settings_schema", Dict())
    )
    result = merge_settings(document["defaults"], overrides, schema)
    # Standalone optical prescriptions may contain generated coefficients.
    # Read-only settings must remain tied to the authored defaults and graphs.
    current = haskey(document, "hil") ? result : document["defaults"]
    validate_settings(schema, result, current)
    validate_optical_spectra(result, physical(declaration).document)
    paths =
        haskey(document, "preparation") ?
        keys(physical(declaration).document["optical_paths"]) :
        optical_graph_names(
            document, physical(declaration).document, keys(declaration.graphs)
        )
    selected_optical_mask_responses(document, physical(declaration).document, paths, result)
    return result
end
settings(declaration::NamedTuple, ::NamedTuple{()}) = settings(declaration)
settings(declaration::NamedTuple, overrides::NamedTuple) =
    settings(declaration, json_value(overrides))

function settings_description(declaration, overrides)
    configured = settings(declaration, overrides)
    schema = deepcopy(declaration.document["settings_schema"])
    merge!(
        schema["properties"],
        get(
            declaration.document["profiles"][configured["profile"]],
            "settings_schema",
            Dict(),
        ),
    )
    return Dict(
        "package" => declaration.document["id"],
        "settings" => configured,
        "schema" => schema,
    )
end

function setting(value, path::AbstractString)
    for key in split(path, '.')
        value = value[key]
    end
    return value
end

# Source instruments may share mirror descriptions in a sibling mirrors directory.
# All other assets retain the application-relative boundary.
function mirror_description_path(directory, name::AbstractString)
    if startswith(name, "../mirrors/")
        return D.relative_asset(joinpath(dirname(directory), "mirrors"), name[12:end])
    end
    return D.relative_asset(directory, name)
end
mirror_description_path(directory, name) = D.relative_asset(directory, name)

"""
    mirror(declaration, configured, name)

Return `(description, registration)` for the named physical deformable mirror.
Read its description and validate the authored pupil registration and physical
geometry. `configured` is accepted for the preparation interface; mirror
geometry comes from the instrument declaration.
"""
function mirror(declaration, configured, name)
    instrument = physical(declaration)
    spec = instrument.document["deformable_mirrors"][name]
    description = read_mirror_description(
        mirror_description_path(instrument.directory, spec["description"])
    )
    registration = _pupil_registration(_instrument_seal(spec["pupil_registration"]))
    _require_pupil_geometry(description, registration)
    return (; description, registration)
end

"""
    configuration_context(declaration, configured)

Build the cold reference context from selected settings and physical mirror descriptions.
"""
function configuration_context(declaration, configured)
    instrument = deepcopy(physical(declaration).document)
    for (name, spec) in instrument["deformable_mirrors"]
        geometry = mirror(declaration, configured, name)
        spec["actuator_count"] = command_count(geometry.description)
        spec["actuator_axis_count"] = _mirror_axis_count(geometry.description)
        spec["grid_shape"] = collect(geometry.description.layout.grid_shape)
        spec["description_json"] = InstrumentDefinition.mirror_description_json(
            mirror_description_path(declaration.directory, spec["description"])
        )
    end
    for sensor in values(instrument["wavefront_sensors"])
        if haskey(sensor, "detector_shape")
            rows, columns = sensor["detector_shape"]
            # SPA's packed-video construction property is width x height.
            sensor["video_frame_size"] = string(columns, 'x', rows)
        end
        if haskey(sensor, "acquisition")
            acquisition = sensor["acquisition"]
            seconds = acquisition["exposure_duration_s"]
            acquisition["exposure_ns"] = round(UInt64, seconds * 1e9)
            acquisition["exposure_us"] = seconds * 1e6
        end
    end
    context = Dict("instrument" => instrument, "schemas" => Schemas.CATALOG)
    if haskey(declaration.document, "frame_period_s")
        simulation = deepcopy(declaration.document)
        period_ns = round(UInt64, Float64(Float32(simulation["frame_period_s"])) * 1e9)
        period_ns > 0 ||
            throw(ArgumentError("simulation frame period rounds to zero nanoseconds"))
        rate = round(Int, 1e9 / period_ns)
        1 <= rate <= 1_000_000_000 &&
        UInt64(div(1_000_000_000 + div(rate, 2), rate)) == period_ns || throw(
            ArgumentError(
                "simulation frame period must agree with an integer transport rate"
            ),
        )
        simulation["rate"] = rate
        simulation["frame_period_ns"] = period_ns
        # Source wavelengths are authored once in metres. PROPER's adopted
        # boundary uses micrometres; expose that cold unit conversion to refs.
        for source in values(get(simulation, "sources", Dict()))
            haskey(source, "source_wavelength_m") || continue
            source["source_wavelength_um"] = source["source_wavelength_m"] * 1e6
        end
        context["simulation"] = simulation
        context["settings"] = deepcopy(configured)
    end
    return context
end

transform(value, entry) =
    transform(Val(Symbol(get(entry, "transform", "identity"))), value, entry)
transform(::Val{:identity}, value, entry) = deepcopy(value)
function transform(::Val{:reciprocal}, value::Real, entry)
    isfinite(value) && value > 0 ||
        throw(ArgumentError("reciprocal setting must be finite and positive"))
    number = Float32(value)
    isfinite(number) && number > 0 ||
        throw(ArgumentError("reciprocal setting must be finite and positive as Float32"))
    reciprocal = inv(number)
    isfinite(reciprocal) && reciprocal > 0 ||
        throw(ArgumentError("setting reciprocal must be finite and positive as Float32"))
    return reciprocal
end
transform(::Val{:reciprocal}, ::Bool, entry) =
    throw(ArgumentError("reciprocal setting must not be Bool"))
transform(::Val{:reciprocal}, value, entry) =
    throw(ArgumentError("reciprocal setting must be a real number"))
function transform(::Val{:gaussian_width}, value, entry)
    pitch = _influence_number(value, "Gaussian actuator pitch")
    coupling = _influence_number(entry["coupling"], "Gaussian mechanical coupling")
    pitch > 0 && 0 < coupling < 1 || throw(ArgumentError("invalid Gaussian pitch/coupling"))
    width = pitch / sqrt(-2 * log(coupling))
    isfinite(Float32(width)) && Float32(width) > 0 ||
        throw(ArgumentError("invalid Float32 Gaussian width"))
    return width
end
transform(kind::Val, value, entry) =
    throw(ArgumentError("unknown instrument settings transform $kind"))

function selected_graph(declaration, mode = "production")
    _declaration_identifier(mode, "simulation graph")
    haskey(declaration.graphs, mode) ||
        throw(ArgumentError("simulation graph is not declared"))
    return mode
end

"""
    pupil_output(declaration, configured; simulation_graph="production")

Return `nothing` when no external pupil is declared, otherwise resolve its
named OPD graph output, static Float32 amplitude binding, physical optical
output and selected pupil resolution. This cold inspection does not prepare
optical components or load an accelerator. The runtime checks the actual OPD
buffer's type and shape before publishing it.
"""
function pupil_output(declaration, configured; simulation_graph = "production")
    output = get(declaration.document, "pupil_output", nothing)
    output === nothing && return nothing
    mode = selected_graph(declaration, simulation_graph)
    outputs = get(declaration.graphs[mode], "outputs", ())
    count(entry -> entry["name"] == output["opd"], outputs) == 1 || throw(
        ArgumentError(
            "selected graph must declare exactly one pupil OPD output $(output["opd"])"
        ),
    )
    bindings = declaration.document["bindings"]
    amplitude = output["amplitude"]
    haskey(bindings, amplitude) ||
        throw(ArgumentError("pupil output names an absent amplitude binding $amplitude"))
    binding = bindings[amplitude]
    binding["kind"] == "pupil_amplitude" && binding["type"] == "Float32" || throw(
        ArgumentError("pupil output requires a static Float32 pupil_amplitude binding")
    )
    p = get(configured, "pupil_resolution", nothing)
    ispositive_integer(p) && p <= typemax(Int) ||
        throw(ArgumentError("pupil output requires a positive selected pupil_resolution"))
    resolution = dimension(
        configured,
        Common.configuration_value(
            binding["resolution"], configuration_context(declaration, configured)
        ),
    )
    resolution == p || throw(
        ArgumentError(
            "pupil output amplitude resolution differs from the selected pupil_resolution",
        ),
    )
    return (;
        opd = Symbol(output["opd"]),
        amplitude = Symbol(amplitude),
        optical = deepcopy(declaration.instrument.document["optical_output"]),
        pupil_resolution = Int(p),
    )
end

"Inspect the selected native node types without loading optional scientific packages."
function graph_requires_proper(declaration, configured; simulation_graph = "production")
    mode = selected_graph(declaration, simulation_graph)
    profile = declaration.document["profiles"][configured["profile"]]
    replacements = Dict(node["name"] => node for node in profile["nodes"])
    return any(declaration.graphs[mode]["nodes"]) do node
        selected = get(replacements, node["name"], node)
        type = get(selected, "type", nothing)
        resolved = graph_node_type(type, declaration, configured)
        resolved in (
            "proper_optical_train_f32",
            "proper_optical_train_f64",
            "compiled_optical_paths_f32",
            "compiled_optical_paths_f64",
        )
    end
end

"Resolve an existing graph's profiles and settings without scientific preparation."
function resolve_graph_document(graph, declaration, configured, mode)
    graph = deepcopy(graph)
    profile_name = configured["profile"]
    profile = declaration.document["profiles"][profile_name]
    nodes = graph["nodes"]
    names = [node["name"] for node in nodes]
    length(unique(names)) == length(names) ||
        throw(ArgumentError("duplicate instrument graph node"))
    replaced = Set{String}()
    for replacement in profile["nodes"]
        name = replacement["name"]
        index = findfirst(==(name), names)
        index === nothing && throw(ArgumentError("profile names absent node $name"))
        name in replaced && throw(ArgumentError("profile repeats node $name"))
        nodes[index] = deepcopy(replacement)
        push!(replaced, name)
    end
    parameters = filter(
        entry -> first(split(entry["destination"], '.')) ∉ replaced,
        get(graph, "parameters", []),
    )
    graph["parameters"] = vcat(parameters, deepcopy(profile["parameters"]))
    all_names = Set(names)
    # A binding may target a production-only node (e.g. atmosphere). Validate
    # against both declared modes so a misspelled target cannot disappear.
    for root in values(declaration.graphs)
        union!(all_names, (node["name"] for node in root["nodes"]))
    end
    for entry in declaration.document["settings_bindings"]
        fields(
            entry,
            ("setting", "value", "nodes", "config", "profiles", "transform", "coupling"),
            ("nodes",),
            "settings binding",
        )
        all(name -> name in all_names, entry["nodes"]) ||
            throw(ArgumentError("settings binding names an absent graph node"))
        profile_name in get(entry, "profiles", [profile_name]) || continue
        input =
            haskey(entry, "setting") ? setting(configured, entry["setting"]) :
            Common.configuration_value(
                entry["value"], configuration_context(declaration, configured)
            )
        value = transform(input, entry)
        for node in nodes
            node["name"] in entry["nodes"] || continue
            if haskey(entry, "config")
                node["config"][entry["config"]] = deepcopy(value)
            else
                InstrumentDefinition.object_value(value) ||
                    throw(ArgumentError("configuration merge requires an object"))
                merge!(node["config"], deepcopy(value))
            end
        end
    end
    hil = haskey(declaration.document, "hil")
    ideal = hil && mode == "calibration"
    graph["name"] = ideal ? graph["name"] : graph["name"] * "_" * profile_name
    return Common.configuration_value(graph, configuration_context(declaration, configured))
end

"""
    graph_document(declaration, configured; calibration=false, simulation_graph=...)

Resolve profile and scalar settings into a declared AOS graph. The default is
`production`, or the ideal diagnostic `calibration` graph when `calibration=true`.
Explicitly declared `internal-source` and `dark` graphs retain normal component
settings. A dark graph must feed each detector's photon-rate input from an
explicit zero binding, without an optical link to that input. Unknown selections
reject before preparation.
"""
function graph_document(
    declaration,
    configured;
    calibration = false,
    simulation_graph = calibration ? "calibration" : "production",
)
    mode = selected_graph(declaration, simulation_graph)
    calibration &&
        mode != "calibration" &&
        throw(ArgumentError("conflicting calibration graph selection"))
    model = get(declaration.document, "optical_model", Dict())
    graph =
        haskey(declaration.document, "optical_model") && (
            haskey(get(declaration.instrument.document, "optical_paths", Dict()), mode) ||
            haskey(get(model, "variants", Dict()), mode)
        ) ? optical_graph_document(declaration, configured, mode) : declaration.graphs[mode]
    resolved = resolve_graph_document(graph, declaration, configured, mode)
    hil = haskey(declaration.document, "hil")
    ideal = hil && mode == "calibration"
    prepare_optical_components!(resolved, declaration, configured)
    ideal || apply_responses!(resolved, declaration, configured)
    hil && mode == "dark" && validate_dark_graph(resolved, declaration.document["bindings"])
    return resolved
end

function validate_dark_graph(graph, bindings)
    detectors = filter(node -> node["type"] == "detector", graph["nodes"])
    isempty(detectors) && throw(ArgumentError("dark graph requires a detector"))
    for detector in detectors
        destination = detector["name"] * ".photon_rate"
        any(link -> link["destination"] == destination, get(graph, "links", ())) &&
            throw(ArgumentError("dark detector cannot receive an optical photon-rate link"))
        inputs = filter(input -> input["destination"] == destination, graph["inputs"])
        length(inputs) == 1 ||
            throw(ArgumentError("dark detector requires one blocked photon-rate input"))
        binding = bindings[only(inputs)["binding"]]
        binding["kind"] == "zeros" && binding["type"] == "Float32" || throw(
            ArgumentError("dark photon rate requires an explicit Float32 zero binding")
        )
    end
    return nothing
end

"""
    binding_values(declaration, configured, binding)

Prepare the array selected by an authored instrument binding.
"""
function binding_values(declaration, configured, binding::AbstractDict)
    kind = Val(Symbol(binding["kind"]))
    return binding_values(kind, declaration, configured, binding)
end
function binding_values(::Val{:zeros}, declaration, configured, binding)
    T = get(Dict(string(T) => T for T in Artifacts.TARGET_TYPES), binding["type"], nothing)
    T === nothing && throw(ArgumentError("unsupported zero binding element type"))
    context = configuration_context(declaration, configured)
    shape = map(Common.configuration_value(binding["shape"], context)) do extent
        dimension(configured, extent)
    end
    dims = Artifacts.checked_shape(shape, sizeof(T))
    return zeros(T, dims)
end
dimension(configured, extent::AbstractString) = setting(configured, extent)
dimension(configured, extent::Integer) = extent
dimension(configured, extent) = throw(ArgumentError("invalid binding dimension"))
function binding_values(::Val{:mirror_coordinates}, declaration, configured, binding)
    values = mirror(declaration, configured, binding["mirror"])
    return actuator_coordinates(
        values.description; pupil_registration = values.registration
    )
end
function binding_values(::Val{:mirror_grid_indices}, declaration, configured, binding)
    values = mirror(declaration, configured, binding["mirror"])
    haskey(values.registration, :rotation_deg) && throw(
        ArgumentError(
            "nonidentity pupil registration is unsupported by grid_gaussian grid-index bindings",
        ),
    )
    return actuator_grid_indices(values.description)
end
function measured_influences(declaration, configured, binding)
    values = mirror(declaration, configured, binding["mirror"])
    input = deepcopy(setting(configured, binding["setting"]))
    input["path"] = D.relative_asset(declaration.directory, input["path"])
    return _load_influence_functions(
        _instrument_seal(input),
        values.description,
        configured["pupil_resolution"],
        values.registration,
    )
end
binding_values(::Val{:measured_influences}, declaration, configured, binding) =
    measured_influences(declaration, configured, binding).modes
function binding_values(::Val{:fits}, declaration, configured, binding)
    T = get(Dict(string(T) => T for T in Artifacts.TARGET_TYPES), binding["type"], nothing)
    T === nothing && throw(ArgumentError("unsupported FITS binding element type"))
    source = Artifacts.FITSArtifact(
        D.relative_asset(declaration.directory, binding["path"]);
        hdu = binding["hdu"],
        axes = binding["axes"],
    )
    return Artifacts.read_fits_data(source, T, binding["shape"])
end
binding_values(kind::Val, declaration, configured, binding) =
    throw(ArgumentError("unknown instrument binding kind $kind"))

include("metadata.jl")

binding_files(value) = throw(
    ArgumentError("simulation binding_files requires at most eight relative filenames")
)
function binding_files(value::AbstractVector)
    length(value) <= 8 || return binding_files(nothing)
    return value
end

binding_mapping(value::AbstractDict) = value
binding_mapping(value) = throw(ArgumentError("simulation bindings must be a mapping"))

binding_filename(value) = throw(ArgumentError("simulation binding file must be relative"))
function binding_filename(value::AbstractString)
    !isabspath(value) &&
    !occursin('\0', value) &&
    all(part -> part != "..", splitpath(value)) || return binding_filename(nothing)
    return value
end

optical_model_source(value) = throw(ArgumentError("optical model source must be relative"))
function optical_model_source(value::AbstractString)
    !isabspath(value) || return optical_model_source(nothing)
    return value
end

settings_template(selection::AbstractString) = selection
settings_template(selection) = get(selection, "template", nothing)

optical_variant_branch(value, paths) =
    throw(ArgumentError("optical variant must select a physical branch"))
function optical_variant_branch(value::String, paths)
    haskey(paths, value) || return optical_variant_branch(nothing, paths)
    return value
end

graph_node_type(type, declaration, configured) = type
graph_node_type(type::AbstractDict, declaration, configured) =
    Common.configuration_value(type, configuration_context(declaration, configured))

end

# Scientific metadata and provenance are resolved from the same declaration
# used to prepare the plant; operator views contain only references to it.
"""
    canonical(value)

Canonicalize nested mappings in sorted key order for scientific identity calculation.
"""
canonical(value::AbstractDict) = NamedTuple{Tuple(Symbol.(sort!(collect(keys(value)))))}(
    Tuple(canonical(value[key]) for key in sort!(collect(keys(value))))
)
# Keep array length out of the type: detector masks can contain millions of values.
# JSON arrays retain the same byte representation as the former tuples.
canonical(value::AbstractVector) = map(canonical, value)
canonical(value) = value

function selected_binding_names(declaration, configured)
    names = Set{String}()
    modes =
        haskey(declaration.document, "hil") ? ("production", "calibration") :
        keys(declaration.graphs)
    for mode in modes
        graph = graph_document(
            declaration,
            configured;
            calibration = mode == "calibration",
            simulation_graph = mode,
        )
        for entry in graph["nodes"]
            union!(
                names,
                values(
                    node_configuration_bindings(entry, declaration.document["bindings"])
                ),
            )
        end
        for (section, field) in
            (("inputs", "binding"), ("parameters", "binding"), ("delayed_links", "initial"))
            for entry in get(graph, section, [])
                push!(names, entry[field])
            end
        end
    end
    return names
end

function artifact_paths(declaration, configured)
    paths = Set{String}()
    union!(paths, get(declaration.document, "binding_files", String[]))
    for graph_name in keys(declaration.graphs)
        graph = resolve_graph_document(
            declaration.graphs[graph_name], declaration, configured, graph_name
        )
        for node in graph["nodes"]
            if get(node, "type", nothing) in
                ("compiled_optical_paths_f32", "compiled_optical_paths_f64")
                push!(paths, node["config"]["model_path"])
            end
        end
    end
    for selection in values(get(declaration.document, "components", Dict()))
        haskey(selection, "preparation") && push!(paths, selection["preparation"]["recipe"])
    end
    for mask in values(get(declaration.instrument.document, "optical_masks", Dict())),
        response in values(mask),
        field in ("amplitude", "phase")

        haskey(response, field) && push!(paths, response[field]["path"])
    end
    if haskey(declaration.instrument.document, "optical_prescription")
        prescription = declaration.instrument.document["optical_prescription"]
        push!(paths, prescription["path"])
        haskey(prescription, "catalog_archive") &&
            push!(paths, prescription["catalog_archive"]["path"])
    end
    for spec in values(declaration.instrument.document["deformable_mirrors"])
        push!(paths, spec["description"])
    end
    for spec in values(declaration.instrument.document["wavefront_sensors"])
        union!(paths, sensor_artifact_paths(sensor_kind(spec), spec))
    end
    for name in selected_binding_names(declaration, configured)
        binding = declaration.document["bindings"][name]
        get(binding, "kind", nothing) == "fits" && push!(paths, binding["path"])
        get(binding, "kind", nothing) == "measured_influences" &&
            push!(paths, setting(configured, binding["setting"])["path"])
    end
    return paths
end

sensor_artifact_paths(::Val{:shack_hartmann}, spec) = (spec["subaperture_origins"]["path"],)
sensor_artifact_paths(::Val{:pyramid}, spec) = ()
sensor_artifact_paths(::Union{Val{:scc},Val{:llowfs}}, spec) = ()

graph_source_identity(directory, source::AbstractString) =
    Common.sha256_file(D.relative_asset(directory, source))
graph_source_identity(directory, source::AbstractDict) =
    InstrumentDefinition.scientific_identity(canonical(source))

# Hash selected settings catalogs as well as their resolved declarations. A
# catalog change after loading must also change startup prescription identity.
simulation_catalog_name(value::AbstractString) = String(value)
simulation_catalog_name(value::AbstractDict) =
    simulation_catalog_selector(get(value, "template", nothing))
simulation_catalog_name(value) = nothing
simulation_catalog_selector(value::AbstractString) = String(value)
simulation_catalog_selector(value) = nothing

function simulation_catalog_identities(authoring)
    identities = Dict{String,String}()
    selections = Any[get(authoring, "settings_schema", nothing)]
    append!(
        selections,
        (
            get(profile, "settings_schema", nothing) for
            profile in values(authoring["profiles"])
        ),
    )
    any(
        profile -> get(profile, "template", nothing) == "measured",
        values(authoring["profiles"]),
    ) && push!(selections, "measured_influences")
    for selection in selections
        name = simulation_catalog_name(selection)
        name === nothing && continue
        catalog_document("simulation", name) # validate the bounded catalog name/path
        path = joinpath(@__DIR__, "..", "..", "data", "simulation", name * ".yaml")
        identities[name] = Common.sha256_file(path)
    end
    return identities
end

"""
    prescription_identity(declaration, configured)

Return the scientific identity of the selected simulation prescription,
including its graph sources and structural settings.
"""
function prescription_identity(declaration, configured)
    if haskey(declaration.document, "optical_model") && haskey(declaration.document, "hil")
        # Generated locations are execution details, not a new prescription.
        # Validate the complete receipt before using the unchanged authored identity.
        validate_prepared_optics(declaration)
        source = joinpath(declaration.directory, "simulation", "definition.yaml")
        return prescription_identity(load_simulation(source), configured)
    end
    schema = settings_description(declaration, configured)["schema"]
    structural = Dict(
        key => configured[key] for (key, field) in schema["properties"] if
        get(field, "readOnly", false) && haskey(configured, key)
    )
    # Spectra alter propagation coefficients even when cold replacement permits
    # editing them; their selected values remain part of prescription identity.
    haskey(configured, "spectra") && (structural["spectra"] = configured["spectra"])
    graph_hashes = Dict(
        name => graph_source_identity(declaration.directory, source) for
        (name, source) in declaration.document["graphs"]
    )
    templates = Dict(
        name => Common.sha256_file(component_template_path(name)) for
        name in declaration.templates
    )
    catalogs = simulation_catalog_identities(declaration.authoring)
    assets = Dict{String,String}()
    for path in artifact_paths(declaration, configured)
        file = mirror_description_path(declaration.directory, path)
        filesize(file) <= Artifacts.MAX_FITS_BYTES ||
            throw(ArgumentError("instrument artifact exceeds 512 MiB"))
        assets[path] = Common.sha256_file(file)
    end
    body = (;
        instrument = canonical(declaration.instrument.document),
        simulation = canonical(declaration.document),
        graphs = canonical(graph_hashes),
        resolved_graphs = canonical(declaration.graphs),
        templates = canonical(templates),
        catalogs = canonical(catalogs),
        settings = canonical(structural),
        artifacts = canonical(assets),
    )
    return InstrumentDefinition.scientific_identity(body)
end

sensor_layout(declaration, spec) = sensor_layout(sensor_kind(spec), declaration, spec)
sensor_layout(::Val{:pyramid}, declaration, spec) =
    merge((; kind = "pyramid"), pyramid_geometry(spec))
sensor_layout(::Union{Val{:scc},Val{:llowfs}}, declaration, spec) = _instrument_seal(spec)

function sensor_layout(::Val{:shack_hartmann}, declaration, spec)
    source = spec["subaperture_origins"]
    shape = Tuple(spec["subaperture_shape"])
    detector_shape = Tuple(spec["detector_shape"])
    # The artifact holds ordered [row,column] origins; its axis permutation
    # is explicit and independent of the detector's image-axis convention.
    artifact = Artifacts.FITSArtifact(
        D.relative_asset(declaration.directory, source["path"]);
        hdu = source["hdu"],
        axes = source["axes"],
    )
    T = get(Dict(string(T) => T for T in Artifacts.TARGET_TYPES), source["type"], nothing)
    T === nothing && throw(ArgumentError("unknown subaperture origin element type"))
    source_shape = Tuple(source["shape"])
    origins = Artifacts.prepare(artifact, T, source_shape).data
    size(origins, 2) == 2 ||
        throw(DimensionMismatch("subaperture origins require [row,column] columns"))
    positions = Tuple((Int(origins[i, 1]), Int(origins[i, 2])) for i in axes(origins, 1))
    length(unique(positions)) == length(positions) ||
        throw(ArgumentError("duplicate subaperture origin"))
    all(
        p ->
            all(axis -> 0 <= p[axis] && p[axis] + shape[axis] <= detector_shape[axis], 1:2),
        positions,
    ) || throw(ArgumentError("subaperture region lies outside the detector"))
    return (; detector_shape, subaperture_shape = shape, subaperture_origins = positions)
end

function resolve_basis(declaration, basis, description, source)
    definition = basis["definition"]
    kind = definition["kind"]
    resolved = if kind == "zernike"
        (;
            kind,
            positions = source.zernike_positions,
            modes = _instrument_seal(definition["modes"]),
        )
    elseif kind == "fourier"
        columns, rows = description.layout.grid_shape
        cap = definition["max_frequency"]
        max_x, max_y = min(cap, max(0, (columns - 2) ÷ 2)), min(cap, max(0, (rows - 2) ÷ 2))
        # Bound the descriptor before constructing it; never truncate a basis.
        count = max_x + max_y * (2 * max_x + 1)
        1 <= count <= 256 || throw(
            ArgumentError("Fourier basis requires 1:256 frequencies; reduce max_frequency"),
        )
        frequencies = Tuple(
            (x, y) for y in 0:max_y for x in (-max_x):max_x if y > 0 || x > 0
        )
        (;
            kind,
            positions = source.fourier_positions,
            frequencies,
            axis_units = "cycles / source axis",
        )
    else
        artifact = definition["artifact"]
        shape = Tuple(artifact["shape"])
        shape[1] == length(description.layout.command_positions) || throw(
            DimensionMismatch(
                "sampled basis artifact rows must match mirror command count"
            ),
        )
        T = only(T for T in Artifacts.TARGET_TYPES if string(T) == artifact["type"])
        selected = Artifacts.FITSArtifact(
            D.relative_asset(declaration.directory, artifact["path"]);
            hdu = artifact["hdu"],
            axes = artifact["axes"],
        )
        prepared = Artifacts.prepare(selected, T, shape)
        # Published samples are Float32 and dimensionless. The declared row
        # order is already mirror command order; no remapping or normalization.
        modes = Tuple(
            (; name, values = Tuple(Float32.(view(prepared.data, :, column)))) for
            (column, name) in enumerate(definition["names"])
        )
        (; kind, modes, artifact_sha256 = prepared.provenance["original_sha256"])
    end
    return merge(_instrument_seal(basis), (; definition = resolved))
end

# Bind the actual actuator order and units used by the receiver and its source.
function command_order_identity(instrument, mirror, layout)
    units = instrument.document["deformable_mirrors"][mirror]["units"]
    return InstrumentDefinition.scientific_identity(
        canonical(Dict("mirror" => mirror, "units" => units, "layout" => layout))
    )
end

"Resolve immutable physical geometry without a simulator or RTC control definition."
function physical_definition(declaration)
    document = declaration.document
    mirror_keys = sort!(collect(keys(document["deformable_mirrors"])))
    mirrors = map(mirror_keys) do name
        geometry = mirror(declaration, NamedTuple(), name)
        description, registration = geometry.description, geometry.registration
        coordinates = actuator_coordinates(description; pupil_registration = registration)
        spec = document["deformable_mirrors"][name]
        pupil =
            haskey(spec, "pupil") ? (; pupil = _instrument_seal(spec["pupil"])) :
            NamedTuple()
        return (;
            layout = description.layout,
            pupil_registration = registration,
            pupil...,
            clear_aperture(description, registration)...,
            pupil_coordinates = Tuple(Tuple(column) for column in eachcol(coordinates)),
        )
    end
    sensor_keys = sort!(collect(keys(document["wavefront_sensors"])))
    sensors = Tuple(
        (; layout = sensor_layout(declaration, document["wavefront_sensors"][name])) for
        name in sensor_keys
    )
    telescope =
        haskey(document, "telescope") ?
        (; telescope = _instrument_seal(document["telescope"])) : NamedTuple()
    optical_input =
        haskey(document, "optical_input") ?
        (; optical_input = _instrument_seal(document["optical_input"])) : NamedTuple()
    optical_output =
        haskey(document, "optical_output") ?
        (; optical_output = _instrument_seal(document["optical_output"])) : NamedTuple()
    optical_planes =
        haskey(document, "optical_planes") ?
        (; optical_planes = _instrument_seal(document["optical_planes"])) : NamedTuple()
    optical_prescription =
        haskey(document, "optical_prescription") ?
        (; optical_prescription = _instrument_seal(document["optical_prescription"])) :
        NamedTuple()
    optical_paths =
        haskey(document, "optical_paths") ?
        (; optical_paths = _instrument_seal(document["optical_paths"])) : NamedTuple()
    optical_masks =
        haskey(document, "optical_masks") ?
        (; optical_masks = _instrument_seal(document["optical_masks"])) : NamedTuple()
    optical_filters =
        haskey(document, "optical_filters") ?
        (; optical_filters = _instrument_seal(document["optical_filters"])) : NamedTuple()
    return (;
        telescope...,
        optical_input...,
        optical_output...,
        optical_planes...,
        optical_prescription...,
        optical_paths...,
        optical_masks...,
        optical_filters...,
        schema_version = 1,
        id = document["id"],
        deformable_mirrors = NamedTuple{Tuple(Symbol.(mirror_keys))}(Tuple(mirrors)),
        wavefront_sensors = NamedTuple{Tuple(Symbol.(sensor_keys))}(sensors),
    )
end

"""
    scientific_definition(path, overrides=NamedTuple())

Resolve simulation geometry and prescription identity independently of RTC mirror controls.
"""
function scientific_definition(path::AbstractString, overrides = NamedTuple())
    declaration = load_simulation(path)
    configured = settings(declaration, overrides)
    result = physical_definition(declaration.instrument)
    mirrors = map(keys(result.deformable_mirrors)) do name
        geometry = getproperty(result.deformable_mirrors, name)
        active = selected_binding_names(declaration, configured)
        bindings = [
            binding for (binding_name, binding) in declaration.document["bindings"] if
            binding_name in active &&
                get(binding, "kind", nothing) == "measured_influences" &&
                get(binding, "mirror", nothing) == String(name)
        ]
        length(bindings) <= 1 ||
            throw(ArgumentError("mirror declares multiple selected influence calibrations"))
        return isempty(bindings) ? geometry :
               merge(
            geometry,
            (;
                influence_functions = measured_influences(
                    declaration, configured, only(bindings)
                ).provenance
            ),
        )
    end
    result = merge(
        result,
        (;
            deformable_mirrors = NamedTuple{keys(result.deformable_mirrors)}(Tuple(mirrors))
        ),
    )
    if hasproperty(result, :telescope)
        result = merge(
            result,
            (;
                telescope = merge(
                    result.telescope, (; resolution = configured["pupil_resolution"])
                )
            ),
        )
    end
    haskey(configured, "spectra") &&
        (result = merge(result, (; spectra = _instrument_seal(configured["spectra"]))))
    return merge(
        result, (; prescription_identity = prescription_identity(declaration, configured))
    )
end

"""
    limit_values(value, count)

Return a scalar limit expanded to command extent or validate an existing command-sized vector.
"""
limit_values(value::Real, count) = ntuple(_ -> Float64(value), count)
limit_values(value::AbstractVector, count) =
    length(value) == count ? Tuple(value) :
    throw(DimensionMismatch("mirror limits must be command-sized"))
limit_values(value, count) =
    throw(ArgumentError("mirror limits must be numeric scalars or arrays"))

"""
    publication(path)

Materialize and validate the RTC publication from the authored RTC configuration,
physical geometry and mirror controls.
"""
function publication(path)
    declaration = load_rtc(path)
    calibration_identity = declaration.document["calibration_identity"]
    scientific = physical_definition(declaration.instrument)
    mirrors = NamedTuple{keys(scientific.deformable_mirrors)}(
        Tuple(
            map(keys(scientific.deformable_mirrors)) do name
                spec = declaration.instrument.document["deformable_mirrors"][String(name)]
                control = declaration.controls["deformable_mirrors"][String(name)]
                dm = getproperty(scientific.deformable_mirrors, name)
                description = mirror(declaration, NamedTuple(), String(name)).description
                source = source_grid_coordinates(description)
                bases = Tuple(
                    resolve_basis(declaration, basis, description, source) for
                    basis in control["shape_control"]["bases"]
                )
                n = length(dm.layout.command_positions)
                controlled = if haskey(control["shape_control"], "controlled_actuators")
                    Base.require(Main, :FilterGraphPipeWire)
                    Base.invokelatest(
                        controlled_actuators,
                        declaration,
                        control["shape_control"]["controlled_actuators"],
                        n,
                    )
                else
                    ntuple(_ -> true, n)
                end
                shape_control = (; bases, controlled_actuators = controlled)
                InstrumentDefinition.validate_shape_control(
                    json_value(shape_control), spec["units"], n
                )
                pupil = if hasproperty(dm, :pupil)
                    (; pupil = dm.pupil)
                elseif hasproperty(scientific, :telescope) &&
                    hasproperty(scientific.telescope, :central_obstruction_ratio)
                    (;
                        pupil = (;
                            outer_radius = 1.0,
                            inner_radius = scientific.telescope.central_obstruction_ratio,
                        )
                    )
                else
                    NamedTuple()
                end
                return (;
                    layout = dm.layout,
                    units = spec["units"],
                    command_scale_m = spec["command_scale_m"],
                    pupil_coordinates = dm.pupil_coordinates,
                    (
                        hasproperty(dm.pupil_registration, :rotation_deg) ?
                        (; pupil_registration = dm.pupil_registration) : NamedTuple()
                    )...,
                    pupil...,
                    (
                        hasproperty(dm, :clear_aperture) ?
                        (; clear_aperture = dm.clear_aperture) : NamedTuple()
                    )...,
                    limiter = (;
                        kind = control["limiter"]["kind"],
                        lower = limit_values(control["limiter"]["lower"], n),
                        upper = limit_values(control["limiter"]["upper"], n),
                    ),
                    shape_control,
                )
            end,
        ),
    )
    sensors = NamedTuple{keys(scientific.wavefront_sensors)}(
        Tuple(
            (;
                layout = merge(
                    getproperty(scientific.wavefront_sensors, name).layout,
                    haskey(
                        declaration.instrument.document["wavefront_sensors"][String(name)],
                        "expected_schema",
                    ) ?
                    (;
                        expected_schema = declaration.instrument.document["wavefront_sensors"][String(
                            name
                        )]["expected_schema"]
                    ) : (;),
                )
            ) for name in keys(scientific.wavefront_sensors)
        ),
    )
    identity = InstrumentDefinition.scientific_identity((; physical = scientific, mirrors))
    result = (;
        schema_version = 2,
        id = scientific.id,
        calibration_identity,
        scientific_identity = identity,
        deformable_mirrors = mirrors,
        wavefront_sensors = sensors,
    )
    InstrumentDefinition.validate(json_value(result))
    return result
end

"""
    prepare_simulation_configuration!(application; simulation="simulation.conf", configuration=nothing)

Resolve simulator references in a copied application before its existing parser runs.
"""
function prepare_simulation_configuration!(
    application::AbstractString; simulation = "simulation.conf", configuration = nothing
)
    path = D.relative_asset(application, simulation)
    source = D.decode(path, get(ENV, "PIPEWIREAO_PREFIX", "/opt/pipewireao"))
    source["version"] in (3, 4, 5, 6) || throw(
        ArgumentError(
            "declarative instrument publication requires simulator version 3, 4, 5 or 6"
        ),
    )
    plant = source["plant"]
    declaration = load_simulation(D.relative_asset(application, plant["definition"]))
    configured = settings(declaration, get(plant, "settings", Dict()))
    source["rtc_configuration"] = something(configuration, source["rtc_configuration"])
    rtc = load_rtc(D.relative_asset(application, source["rtc_configuration"]))
    rtc.instrument.path == declaration.instrument.path || throw(
        ArgumentError("simulation and RTC must reference the same physical instrument")
    )
    context = configuration_context(declaration, configured)
    context["rtc"] = rtc.document
    concrete = Common.configuration_value(source, context)
    concrete["instrument"] = rtc.document["publication"]
    concrete["calibration_identity"] = rtc.document["calibration_identity"]
    concrete["prescription_identity"] = prescription_identity(declaration, configured)
    if concrete != source
        temporary, io = mktemp(dirname(path))
        try
            write(
                io,
                "# Generated by PipeWireAORTC from instrument configuration.\n",
                JSON.json(concrete),
                "\n",
            )
            close(io)
            mv(temporary, path; force = true)
        finally
            isopen(io) && close(io)
            ispath(temporary) && rm(temporary)
        end
    end
    return concrete
end

const SIMULATOR_PREPARATION = joinpath("generated", "startup-preparation.json")

function stage_simulator_preparation!(application, prefix)
    path = joinpath(application, "simulation.conf")
    source = D.decode(path, prefix)
    get(source, "version", nothing) == 3 || return nothing
    manifest = joinpath(application, "Manifest.toml")
    isfile(manifest) || return nothing
    owner = getproperty(parentmodule(@__MODULE__), :AOSOwner)
    options = owner.configuration(path, source)
    Base.require(Main, :AdaptiveOpticsSim)
    Base.require(Main, :AdaptiveOpticsSimPipeWireHIL)
    Base.invokelatest(write_simulator_preparation!, application, options, manifest)
    return nothing
end

function write_simulator_preparation!(application, options, manifest)
    InstrumentDefinition.verify_declaration(options)
    declaration = load_simulation(options.plant.definition)
    configured = settings(declaration, options.plant.settings)
    document = graph_document(declaration, configured; simulation_graph = options.plant.graph)
    path = joinpath(application, SIMULATOR_PREPARATION)
    mkpath(dirname(path))
    Common.write_json(path, (;
        version = 1,
        generated_by = "PipeWireAORTC.InstrumentExport",
        manifest_sha256 = Common.sha256_file(manifest),
        configuration_sha256 = Common.sha256_file(options.config_path),
        options.prescription_identity,
        options.calibration_identity,
        graph = options.plant.graph,
        document,
    ); atomic = true)
    return nothing
end

"""
    read_simulator_preparation(options)

Read a sealed export graph after checking its runtime inputs and publication contract.
Return `nothing` for an application without an export receipt.
"""
function read_simulator_preparation(options)
    root = dirname(options.config_path)
    path = joinpath(root, SIMULATOR_PREPARATION)
    ispath(path) || return nothing
    deployment = joinpath(root, "deployment.conf")
    artifacts = Common.read_json(deployment)["artifacts"]
    for file in (path, options.config_path, options.instrument,
                 options.rtc_configuration, options.plant.definition)
        rel = relpath(file, root)
        haskey(artifacts, rel) ||
            throw(ArgumentError("simulator preparation input is not sealed: $rel"))
    end
    D.validate_deployment_artifacts(artifacts, deployment)
    receipt = Common.read_json(path)
    receipt["version"] === 1 &&
    receipt["manifest_sha256"] == Common.sha256_file(joinpath(root, "Manifest.toml")) &&
    receipt["configuration_sha256"] == Common.sha256_file(options.config_path) &&
    receipt["prescription_identity"] == options.prescription_identity &&
    receipt["calibration_identity"] == options.calibration_identity &&
    receipt["graph"] == options.plant.graph ||
        throw(ArgumentError("startup preparation differs from the sealed application"))
    InstrumentDefinition.verify_publication_contract(
        InstrumentDefinition.load(options.instrument).document, options
    )
    declaration = load_simulation(options.plant.definition)
    configured = settings(declaration, options.plant.settings)
    return (; declaration, configured, document = receipt["document"])
end

"""
    prepare_publication(application; configuration="rtc/configuration.yaml")

Validate the built application's RTC and instrument declarations, generate
their bounded JSON publication, and atomically write its declared destination.
Return the output path. The destination must stay inside `application` and
differ from the authoring and calibration inputs protected by this operation.
This publishes saved metadata; it does not contact a live session.
"""
function prepare_publication(
    application::AbstractString; configuration = "rtc/configuration.yaml"
)
    path = D.relative_asset(application, configuration)
    rtc = load_rtc(path)
    name = rtc.document["publication"]
    !isabspath(name) && endswith(name, ".json") || throw(
        ArgumentError(
            "publication must be an application-relative .json file distinct from authoring inputs",
        ),
    )
    output = abspath(joinpath(application, name))
    startswith(output, realpath(application) * "/") && !islink(output) ||
        throw(ArgumentError("publication escapes application"))
    protected = Set([
        path,
        rtc.instrument.path,
        D.relative_asset(application, rtc.document["mirror_controls"]),
    ])
    for mirror in values(rtc.instrument.document["deformable_mirrors"])
        push!(protected, mirror_description_path(application, mirror["description"]))
    end
    for sensor in values(rtc.instrument.document["wavefront_sensors"])
        for asset in sensor_artifact_paths(sensor_kind(sensor), sensor)
            push!(protected, D.relative_asset(application, asset))
        end
    end
    haskey(rtc.document, "calibration") &&
        push!(protected, D.relative_asset(application, rtc.document["calibration"]))
    for control in values(rtc.controls["deformable_mirrors"])
        shape = control["shape_control"]
        haskey(shape, "controlled_actuators") || continue
        for field in ("graph", "bindings")
            push!(
                protected,
                D.relative_asset(application, shape["controlled_actuators"][field]),
            )
        end
    end
    for control in values(rtc.controls["deformable_mirrors"]),
        basis in control["shape_control"]["bases"]

        definition = basis["definition"]
        definition["kind"] == "sampled" &&
            push!(protected, D.relative_asset(application, definition["artifact"]["path"]))
    end
    output in protected &&
        throw(ArgumentError("publication must differ from its authoring inputs"))
    body = Common.metadata_json_value(publication(path))
    ncodeunits(JSON.json(body)) + 1 <= InstrumentDefinition.MAX_BYTES ||
        throw(ArgumentError("instrument publication exceeds 1 MiB"))
    Common.write_json(output, body; atomic = true)
    return output
end

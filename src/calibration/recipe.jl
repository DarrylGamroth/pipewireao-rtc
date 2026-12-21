"""
    read_recipe(application)

Read the canonical `calibration/recipe.yaml` compiled as `recipe.conf` in a
built application. Reject unknown fields and unsupported sensor procedures.
No optical execution or accelerator loading is required.
"""
function read_recipe(application)
    require_prepared_application(application)
    path = DeploymentConfiguration.relative_asset(application, "calibration/recipe.conf")
    recipe = DeploymentConfiguration.decode(
        path, get(ENV, "PIPEWIREAO_PREFIX", "/opt/pipewireao")
    )
    common = (
        "version",
        "simulation",
        "rtc_configuration",
        "graph",
        "graph_source",
        "sensor",
        "poke_m",
        "tsvd_rtol",
    )
    all(key -> haskey(recipe, key), common) ||
        throw(ArgumentError("incomplete calibration recipe"))
    _recipe_version(recipe["version"])
    for key in ("simulation", "rtc_configuration", "graph", "graph_source")
        DeploymentConfiguration.relative_asset(application, recipe[key])
    end
    DeploymentConfiguration.relative_asset(application, recipe["graph_source"]) !=
    DeploymentConfiguration.relative_asset(application, recipe["graph"]) || throw(
        ArgumentError(
            "calibration graph template and execution graph must be distinct files"
        ),
    )
    declaration = InstrumentConfiguration.load_simulation(
        joinpath(application, recipe["simulation"])
    )
    kind = recipe_sensor_kind(recipe, declaration)
    sensor_fields = _sensor_recipe_fields(kind)
    Set(keys(recipe)) ⊆ Set((common..., sensor_fields.extra...)) ||
        throw(ArgumentError("unknown calibration recipe fields"))
    for key in ("poke_m", "tsvd_rtol")
        value = recipe[key]
        InstrumentConfiguration.isfinite_real(value) &&
        value > 0 &&
        isfinite(Float32(value)) &&
        Float32(value) > 0 ||
            throw(ArgumentError("calibration $key must be positive and finite in Float32"))
    end
    recipe["tsvd_rtol"] < 1 ||
        throw(ArgumentError("calibration tsvd_rtol must be below one"))
    all(key -> haskey(recipe, key), sensor_fields.required) ||
        throw(ArgumentError("incomplete sensor calibration recipe"))
    InstrumentConfiguration.settings(declaration, get(recipe, "settings", Dict()))
    _validate_sensor_recipe(kind, application, recipe, declaration)
    rtc = InstrumentConfiguration.load_rtc(
        joinpath(application, recipe["rtc_configuration"])
    )
    context = InstrumentExport.graph_context(
        InstrumentConfiguration.json_value(
            InstrumentConfiguration.physical_definition(rtc.instrument)
        );
        dimensions = rtc.document["dimensions"],
        mirror_controls = rtc.controls["deformable_mirrors"],
        calibration = rtc.calibration,
    )
    prefix = get(ENV, "PIPEWIREAO_PREFIX", "/opt/pipewireao")
    InstrumentExport.resolve_graph_configuration(
        DeploymentConfiguration.decode(
            joinpath(application, recipe["graph_source"]), prefix
        ),
        context,
    ) == DeploymentConfiguration.decode(joinpath(application, recipe["graph"]), prefix) ||
        throw(
            ArgumentError(
                "compiled calibration graph differs from its retained template; rebuild the application",
            ),
        )
    context["graphs"] = InstrumentExport.graph_contract_context(
        application,
        [Dict("path" => recipe["graph"])],
        get(ENV, "PIPEWIREAO_PREFIX", "/opt/pipewireao"),
    )
    authored = InstrumentConfiguration.bounded_yaml(
        joinpath(application, "calibration/recipe.yaml")
    )
    Common.configuration_value(authored, context) == recipe || throw(
        ArgumentError(
            "compiled calibration recipe differs from authoring; rebuild the application",
        ),
    )
    return recipe
end

"""
    recipe_sensor_kind(recipe, declaration)

Return the `Val` sensor kind selected by the calibration recipe and instrument
declaration. Reject a recipe whose named wavefront sensor is absent.
"""
function recipe_sensor_kind(recipe, declaration)
    sensors = declaration.instrument.document["wavefront_sensors"]
    sensor = get(sensors, recipe["sensor"], nothing)
    sensor === nothing && throw(ArgumentError("calibration sensor is not declared"))
    return InstrumentConfiguration.sensor_kind(sensor)
end

_recipe_version(value) = throw(ArgumentError("unsupported calibration recipe version"))
_recipe_version(::Bool) = throw(ArgumentError("unsupported calibration recipe version"))
_recipe_version(value::Integer) =
    value == 1 || throw(ArgumentError("unsupported calibration recipe version"))
_recipe_mirrors(entries) =
    throw(ArgumentError("calibration mirrors must be a nonempty list"))
_recipe_mirrors(entries::AbstractVector) =
    !isempty(entries) || throw(ArgumentError("calibration mirrors must be a nonempty list"))
_recipe_tiptilt_limits(limits) = throw(ArgumentError("tiptilt requires lower/upper limits"))
_recipe_tiptilt_limits(limits::AbstractVector) =
    length(limits) == 2 || throw(ArgumentError("tiptilt requires lower/upper limits"))

_sensor_recipe_fields(::Val{:shack_hartmann}) = (
    extra = ("settings", "mirror", "source_completion", "estimator", "references"),
    required = ("mirror", "source_completion", "estimator"),
)
_sensor_recipe_fields(::Val{:pyramid}) = (
    extra = ("settings", "mirrors", "tiptilt", "temporal", "references"),
    required = ("mirrors", "tiptilt"),
)
_sensor_recipe_fields(::Val{Kind}) where {Kind} =
    throw(ArgumentError("unsupported calibration sensor procedure: $Kind"))

function _validate_sensor_recipe(::Val{:shack_hartmann}, application, recipe, declaration)
    InstrumentConfiguration.fields(
        recipe["source_completion"],
        ("path", "sha256", "shape", "axes"),
        ("path", "sha256", "shape", "axes"),
        "source completion",
    )
    DeploymentConfiguration.relative_asset(application, recipe["source_completion"]["path"])
    estimator_fields = (
        "feedback_input",
        "detector_shape",
        "slopes_output",
        "validity_output",
        "measurement_count",
        "raw_input",
        "flux_output",
    )
    InstrumentConfiguration.fields(
        recipe["estimator"], estimator_fields, estimator_fields, "calibration estimator"
    )
    haskey(declaration.instrument.document["deformable_mirrors"], recipe["mirror"]) ||
        throw(ArgumentError("calibration mirror is not declared"))
    return nothing
end

function _validate_sensor_recipe(::Val{:pyramid}, application, recipe, declaration)
    entries = recipe["mirrors"]
    _recipe_mirrors(entries)
    names = String[]
    for entry in entries
        InstrumentConfiguration.fields(
            entry, ("name", "mode_count", "completion"), ("name",), "calibration mirror"
        )
        haskey(entry, "mode_count") ⊻ haskey(entry, "completion") || throw(
            ArgumentError(
                "calibration mirror requires exactly one mode_count or completion"
            ),
        )
        haskey(entry, "mode_count") &&
            !InstrumentConfiguration.ispositive_integer(entry["mode_count"]) &&
            throw(ArgumentError("calibration mode_count must be a positive integer"))
        haskey(declaration.instrument.document["deformable_mirrors"], entry["name"]) ||
            throw(ArgumentError("calibration mirror is not declared"))
        push!(names, entry["name"])
    end
    length(unique(names)) == length(names) ||
        throw(ArgumentError("calibration mirrors must be distinct"))
    stage_fields = ("command_input", "mirror", "command_limits_m")
    InstrumentConfiguration.fields(
        recipe["tiptilt"], stage_fields, stage_fields, "calibration tiptilt"
    )
    recipe["tiptilt"]["mirror"] in names ||
        throw(ArgumentError("tiptilt mirror must be calibrated"))
    limits = recipe["tiptilt"]["command_limits_m"]
    _recipe_tiptilt_limits(limits)
    checked_command_limits(Float32, limits..., 2)
    tiptilt_temporal(recipe, declaration.document["frame_period_s"])
    return nothing
end

"""
    calibration_settings(application, recipe, declaration)

Resolve the simulation settings used by the recipe's sensor procedure.
Use the optional calibration extension to reproduce its prescription identity.
"""
function calibration_settings end

"""
    apply_calibration_settings!(simulation, recipe, declaration)

Resolve Shack–Hartmann calibration settings and update the simulation plant mapping.
"""
function apply_calibration_settings! end

"""
    prepare_bundle_graph(directory; validate=nothing)

Prepare a self-contained graph from its verified calibration bundle. Check each
FITS parameter against the manifest and the typed graph formats. For a report
with a `method`, supply `validate(bundle, document, prepared)` to check the
instrument contract on these same snapshots. The validator must treat all
arguments as read-only and return `true` to accept the graph. Graph
compositions reference declarations outside the bundle manifest. The caller
owns the returned execution and closes it with `FilterGraphPipeWire.close_execution`.
"""
function prepare_bundle_graph end

"""
    require_fresh_output(inputs, output)

Return the absolute path for a fresh calibration output outside every input
directory. Reject existing paths and symbolic links.
"""
function require_fresh_output(inputs, output)
    destination = InstrumentExport.checked_path(output)
    !ispath(destination) && !islink(destination) ||
        throw(ArgumentError("calibration output must be fresh"))
    all(
        input -> InstrumentExport.outside(
            relpath(destination, InstrumentExport.checked_path(input))
        ),
        inputs,
    ) || throw(ArgumentError("calibration output must be outside its inputs"))
    return destination
end

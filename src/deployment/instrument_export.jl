"""Prepare data-only instrument applications without installing or launching processes."""
module InstrumentExport

# Export runs once per build on heterogeneous, validated declarations.
Base.Experimental.@compiler_options compile=min optimize=0

using TOML
using YAML
using ..Common
using ..RuntimeExport
using ..ScienceExport
using ..InstrumentConfiguration
import PipeWireAO
import ..PipeWireAORTC
import ..GitExport
import ..Schemas
import ..Artifacts
import ..InstrumentDefinition
import ..AOSOwner
import ..GraphStartup
import ..DeploymentConfiguration as D
import ..resource_root
import ..Common:
    configuration_value as graph_configuration_value,
    configuration_pointer as graph_pointer,
    configuration_reference_pointer as graph_reference_pointer,
    configuration_reference as graph_reference

public prepare,
    sealed_application,
    calibrated_centroid_references,
    external_pupil_port_contracts,
    outside,
    checked_path,
    copy_source,
    graph_context,
    resolve_graph_configuration,
    load_profile,
    combine_profile,
    seal!,
    prepare_session_configuration!,
    graph_port_contracts,
    simulator_port_contracts,
    prepare_external_pupil_ports,
    owner_scheduling!,
    julia_threads!,
    compose,
    materialize_calibration,
    prepare_feedback

const PROFILE_FIELDS = Set([
    "placement",
    "bindings",
    "environment",
    "analysis",
    "simulation",
    "application",
    "mode",
    "omit-views",
    "devices",
    "calibration",
    "scheduling",
    "runtime-backends",
])
const RUNTIME_BINDINGS = Set([
    "PACKAGE", "PREFIX", "REMOTE", "RUNTIME", "SOURCE_OWNER_INSTANCE"
])
const TEMPLATE_FILES = (
    "core.conf.in",
    "client-rtc.conf.in",
    "client-julia.conf.in",
    "client-simulator.conf.in",
    "client-analysis.conf.in",
)

include("authoring.jl")
include("host_scheduling.jl")
include("owner_scheduling.jl")
include("pipewire_configuration.jl")
include("instrument_profiles.jl")
include("instrument_modes.jl")
include("queue_configuration.jl")
include("graph_configuration.jl")
include("session_configuration.jl")
include("application_composition.jl")
include("calibration_materialization.jl")
include("feedback_composition.jl")

"""
    outside(path)

Return whether a relative path escapes its root through a parent component.
"""
outside(path) =
    path == ".." || startswith(path, ".." * string(Base.Filesystem.path_separator))

"""
    checked_path(path)

Return an absolute export path, rejecting symbolic links in the path or its parents.
"""
function checked_path(path)
    absolute = abspath(path)
    current = dirname(absolute)
    while true
        islink(current) &&
            throw(ArgumentError("export paths must not traverse symbolic links: $current"))
        parent = dirname(current)
        parent == current && break
        current = parent
    end
    islink(absolute) &&
        throw(ArgumentError("export path must not be a symbolic link: $absolute"))
    return absolute
end

function application_files(root)
    files = String[]
    for (directory, directories, names) in walkdir(root)
        for name in directories
            islink(joinpath(directory, name)) &&
                throw(ArgumentError("linked application directory: $name"))
        end
        for name in names
            path = joinpath(directory, name)
            isfile(path) && !islink(path) ||
                throw(ArgumentError("application assets must be regular files: $path"))
            push!(files, relpath(path, root))
        end
    end
    return sort!(files)
end

# Keep opaque owner inputs in the catalog. The application layout reserves
# Markdown and the named export inputs below for documentation and authoring.
function deployment_input(path)
    parts = splitpath(path)
    first_part = 1
    while length(parts) - first_part >= 2 && parts[first_part] == "components"
        first_part += 2
    end
    relative = joinpath(parts[first_part:end]...)
    name = last(parts)
    D.julia_environment_file(name) && return false
    lowercase(splitext(name)[2]) == ".md" && return false
    startswith(relative, "profiles/") && return false
    occursin(r"^rtc/application(?:-[^/]+)?\.ya?ml$", relative) && return false
    return !(relative in (
        "deployment.conf",
        "rtc/application.conf",
        "rtc/modes.yaml",
        "composition/base-deployment.conf",
        "composition/receipt.yaml",
    ))
end

"""
    seal!(application)

Record the runtime files outside the Julia environment.
"""
function seal!(application::AbstractString)
    root = checked_path(application)
    deployment = joinpath(root, "deployment.conf")
    spec = Common.read_json(deployment)
    spec["artifacts"] = Dict(
        path => nothing for
        path in application_files(root) if deployment_input(path)
    )
    Common.write_json(deployment, spec; atomic = true)
    return deployment
end

binding_value(value::AbstractString) =
    occursin('\0', value) ? throw(ArgumentError("export bindings must not contain NUL")) :
    String(value)
binding_value(value::Integer) = string(value)
binding_value(::Bool) = throw(ArgumentError("export bindings must be strings or integers"))
binding_value(value) = throw(ArgumentError("export bindings must be strings or integers"))

function substitute(value::AbstractString, bindings)
    return replace(
        value,
        r"@([A-Z][A-Z0-9_]*)@" => function (token)
            key = String(token[2:(end-1)])
            haskey(bindings, key) && return bindings[key]
            (key in RUNTIME_BINDINGS || startswith(key, "BOOTSTRAP_INSTANCE_")) &&
                return String(token)
            throw(ArgumentError("missing deployment profile binding: $key"))
        end,
    )
end
function substitute(value::AbstractDict, bindings)
    pairs = [
        substitute(key, bindings) => substitute(item, bindings) for (key, item) in value
    ]
    length(unique(first.(pairs))) == length(pairs) ||
        throw(ArgumentError("duplicate bound configuration key"))
    return Dict{String,Any}(pairs)
end
substitute(value::AbstractVector, bindings) = [substitute(item, bindings) for item in value]
substitute(value, bindings) = value

_export_bindings(raw) = throw(ArgumentError("profile bindings must be an object"))
_export_bindings(raw::AbstractDict) = foreach(_export_binding_name, keys(raw))
_export_binding_name(key) =
    throw(ArgumentError("profile binding names must be uppercase identifiers"))
_export_binding_name(key::String) =
    occursin(r"^[A-Z][A-Z0-9_]*$", key) ||
    throw(ArgumentError("profile binding names must be uppercase identifiers"))
_export_placement(placement, roles) = throw(
    ArgumentError("profile placement must name every application process exactly once")
)
_export_placement(placement::AbstractDict, roles) =
    Set(keys(placement)) == D.deployment_placement_roles(placement, roles) || throw(
        ArgumentError("profile placement must name every application process exactly once")
    )
_export_environments(environments, roles) =
    throw(ArgumentError("profile environment contains an unknown application role"))
_export_environments(environments::AbstractDict, roles) =
    Set(keys(environments)) ⊆ roles ||
    throw(ArgumentError("profile environment contains an unknown application role"))
_export_analysis(overrides) =
    throw(ArgumentError("profile analysis must map declared analysis names to CPU lists"))
_export_analysis(::AbstractDict) = nothing
_backend_compatibility(compatibility, package) = throw(
    ArgumentError(
        "explicit runtime backend requires matching $package UUID and compatibility metadata",
    ),
)
_backend_compatibility(compatibility::AbstractString, package) =
    !isempty(strip(compatibility)) || throw(
        ArgumentError(
            "explicit runtime backend requires matching $package UUID and compatibility metadata",
        ),
    )
_simulation_overrides(overrides) = throw(
    ArgumentError(
        "profile simulation permits only backend, device, pacing_rate_hz, reference_clock",
    ),
)
_simulation_overrides(overrides::AbstractDict) =
    Set(keys(overrides)) ⊆
    Set(["backend", "device", "pacing_rate_hz", "reference_clock"]) || throw(
        ArgumentError(
            "profile simulation permits only backend, device, pacing_rate_hz, reference_clock",
        ),
    )
_simulation_device(device) =
    throw(ArgumentError("simulation device must be a nonnegative integer"))
_simulation_device(device::Int) =
    0 <= device <= typemax(Int32) ||
    throw(ArgumentError("simulation device must be a nonnegative integer"))

function profile_bindings(profile, julia)
    raw = get(profile, "bindings", Dict())
    _export_bindings(raw)
    reserved = union(RUNTIME_BINDINGS, Set(["JULIA"]))
    any(key -> key in reserved || startswith(key, "BOOTSTRAP_INSTANCE_"), keys(raw)) &&
        throw(
            ArgumentError(
                "profile bindings cannot replace runtime or Julia executable bindings"
            ),
        )
    bindings = Dict(String(key) => binding_value(value) for (key, value) in raw)
    bindings["JULIA"] = String(julia)
    any(
        name -> name == "RT_PRIORITY" || endswith(name, "_CPU") || endswith(name, "_CPUS"),
        keys(raw),
    ) && throw(
        ArgumentError("CPU/priority bindings are launcher-owned; use process scheduling"),
    )
    return bindings
end

function profile!(spec, profile, bindings)
    Set(keys(profile)) ⊆ PROFILE_FIELDS && haskey(profile, "placement") ||
        throw(ArgumentError("profile requires placement and only documented fields"))
    runtime_backends(profile)
    roles = Set(["core", "rtc"])
    haskey(spec, "session-runtime") && push!(roles, "session")
    union!(roles, (owner["role"] for owner in spec["owners"]))
    placement = profile["placement"]
    _export_placement(placement, roles)
    D.validate_placements(placement, D.deployment_placement_roles(placement, roles))
    spec["placement"] = deepcopy(placement)
    environments = get(profile, "environment", Dict())
    _export_environments(environments, roles)
    for (role, environment) in environments
        D.validate_environment(environment, role)
        if role == "session"
            merge!(
                spec["session-runtime"]["environment"], substitute(environment, bindings)
            )
        elseif role in (owner["role"] for owner in spec["owners"])
            owner = only(filter(owner -> owner["role"] == role, spec["owners"]))
            D.uses_external_stream(owner) &&
                throw(ArgumentError("independently supervised source owns its environment"))
            merge!(owner["environment"], substitute(environment, bindings))
        else
            throw(
                ArgumentError(
                    "profile environment overrides require an external owner or session role: $role",
                ),
            )
        end
    end
    if haskey(profile, "analysis")
        overrides = profile["analysis"]
        _export_analysis(overrides)
        entries = get(spec, "analysis", [])
        Set(keys(overrides)) ⊆ Set(entry["name"] for entry in entries) || throw(
            ArgumentError(
                "profile analysis names must already be declared by the application"
            ),
        )
        for entry in entries
            haskey(overrides, entry["name"]) || continue
            cpus = overrides[entry["name"]]
            D.valid_cpu_list(cpus)
            entry["cpus"] = deepcopy(cpus)
        end
    end
    for entry in get(spec, "analysis", [])
        haskey(entry, "cpus") || throw(
            ArgumentError(
                "profile must provide CPU placement for each optional analysis process"
            ),
        )
        D.valid_cpu_list(entry["cpus"])
    end
    return spec
end

# Optional accelerator packages become direct dependencies only in the selected
# generated application. Package UUIDs and compatibility remain source metadata.
function prepare_backend_environment!(application, backend; required::Bool = false)
    path = joinpath(application, "Project.toml")
    project = TOML.parsefile(path)
    optional = get(project, "weakdeps", Dict())
    package = if backend == "cuda"
        "CUDA"
    elseif backend == "amdgpu"
        "AMDGPU"
    else
        nothing
    end
    package === nothing && return nothing
    if required
        uuid =
            backend == "cuda" ? "052768ef-5323-5732-b1bb-66c8b64840ba" :
            "21141c5a-9bdb-4563-92ae-f87d6854732e"
        declarations = [
            section[package] for
            section in (get(project, "deps", Dict()), optional) if haskey(section, package)
        ]
        compatibility = get(get(project, "compat", Dict()), package, nothing)
        !isempty(declarations) && all(==(uuid), declarations) || throw(
            ArgumentError(
                "explicit runtime backend requires matching $package UUID and compatibility metadata",
            ),
        )
        _backend_compatibility(compatibility, package)
    end
    haskey(optional, package) || return nothing
    dependencies = get!(project, "deps", Dict{String,Any}())
    haskey(dependencies, package) &&
        dependencies[package] != optional[package] &&
        throw(ArgumentError("conflicting backend package UUID: $package"))
    dependencies[package] = pop!(optional, package)
    isempty(optional) && pop!(project, "weakdeps", nothing)
    open(path, "w") do io
        println(
            io,
            "# Generated from source package metadata and selected runtime backends; regenerate with InstrumentExport.prepare.",
        )
        TOML.print(io, project; sorted = true)
    end
    return nothing
end

function simulation_override!(application, profile)
    overrides = get(profile, "simulation", Dict())
    _simulation_overrides(overrides)
    haskey(overrides, "reference_clock") &&
        Common.reference_clock_configuration(overrides["reference_clock"])
    path = joinpath(application, "simulation.conf")
    simulation = D.decode(path, get(ENV, "PIPEWIREAO_PREFIX", "/opt/pipewireao"))
    if get(simulation, "version", nothing) == 4
        haskey(overrides, "pacing_rate_hz") &&
            throw(ArgumentError("external-pupil timing is owned by the input source"))
        merge!(simulation, overrides)
        AOSOwner.external_pupil_configuration(path, simulation)
        Common.write_json(path, simulation; atomic = true)
        return path
    end
    backend = get(overrides, "backend", simulation["backend"])
    backend in ("cpu", "cuda", "amdgpu") ||
        throw(ArgumentError("unsupported simulation backend"))
    device = get(overrides, "device", simulation["device"])
    _simulation_device(device)
    backend == "cpu" &&
        device != 0 &&
        throw(ArgumentError("CPU simulation backend requires device 0"))
    backend == "amdgpu" &&
        device == 0 &&
        throw(ArgumentError("AMDGPU device identifiers start at 1"))
    pacing_rate_hz = get(overrides, "pacing_rate_hz", simulation["pacing_rate_hz"])
    AOSOwner.pacing_period(pacing_rate_hz, simulation["rate"])
    merge!(simulation, overrides)
    Common.write_json(path, simulation; atomic = true)
    return path
end

has_colormaps(document::AbstractDict) = haskey(document, "colormap_files")
has_colormaps(document) = false
colormap_files(files::AbstractVector) = files
colormap_files(files) =
    throw(ArgumentError("GUI colormap_files must contain relative filenames"))
colormap_reference(reference::AbstractString) = reference
colormap_reference(reference) =
    throw(ArgumentError("GUI colormap_files must contain relative filenames"))

"Localize repository-shared display palettes while preserving authoring files."
function copy_colormaps!(source, destination)
    gui = joinpath(source, "gui")
    isdir(gui) || return nothing
    shared = abspath(joinpath(source, "..", "colormaps"))
    for (directory, _, names) in walkdir(gui), name in names
        endswith(name, ".yaml") || continue
        path = joinpath(directory, name)
        document = Common.read_yaml(path)
        has_colormaps(document) || continue
        files = colormap_files(document["colormap_files"])
        changed = false
        for index in eachindex(files)
            reference = colormap_reference(files[index])
            !isabspath(reference) && !occursin('\0', reference) ||
                throw(ArgumentError("GUI colormap references must be relative filenames"))
            from = checked_path(joinpath(dirname(path), reference))
            isfile(from) ||
                throw(ArgumentError("GUI colormap file does not exist: $reference"))
            !outside(relpath(from, source)) && continue
            outside(relpath(from, shared)) && throw(
                ArgumentError(
                    "external GUI colormaps must come from the shared colormaps directory",
                ),
            )
            local_name = joinpath("gui", "colormaps", relpath(from, shared))
            target = joinpath(destination, local_name)
            if ispath(target)
                read(target) == read(from) || throw(
                    ArgumentError(
                        "shared colormap conflicts with instrument asset: $local_name"
                    ),
                )
            else
                RuntimeExport.copy_file(from, target)
            end
            files[index] = relpath(local_name, dirname(relpath(path, source)))
            changed = true
        end
        changed && Common.write_yaml(
            joinpath(destination, relpath(path, source)),
            document;
            header = "Generated by PipeWireAORTC from GUI authoring; shared colormap references localized.",
        )
    end
    return nothing
end

function localize_optical_preparation!(source, destination)
    throw(
        ArgumentError(
            "localizing generated Zemax optics requires AdaptiveOpticsSim and AdaptiveOpticsSimPipeWireHIL",
        ),
    )
end

"""
    copy_source(source, destination; runtime_configurations=true)

Copy authored source into a fresh directory and localize shared mirror
descriptions and palettes. Set `runtime_configurations=false` to keep the
copy in authored form without generating runtime configuration files.
"""
function copy_source(
    source::AbstractString, destination::AbstractString; runtime_configurations::Bool = true
)
    path = joinpath(source, "instrument.yaml")
    document = isfile(path) ? InstrumentConfiguration.bounded_yaml(path) : nothing
    descriptions = Pair{String,String}[]
    if document !== nothing
        for mirror in values(get(document, "deformable_mirrors", Dict()))
            name = mirror["description"]
            checked_path(joinpath(source, name))
            from = InstrumentConfiguration.mirror_description_path(source, name)
            startswith(name, "../mirrors/") || continue
            local_name = name[4:end]
            !ispath(joinpath(source, local_name)) || throw(
                ArgumentError("shared mirror conflicts with instrument asset: $local_name"),
            )
            push!(descriptions, from => local_name)
            mirror["description"] = local_name
        end
    end
    RuntimeExport.copy_tree(source, destination)
    for (from, name) in unique(descriptions)
        RuntimeExport.copy_file(from, joinpath(destination, name))
    end
    isempty(descriptions) || Common.write_yaml(
        joinpath(destination, "instrument.yaml"),
        document;
        header = "Generated by PipeWireAORTC from instrument source; shared mirror references localized.",
    )
    if !isempty(descriptions) &&
        isfile(joinpath(source, "generated", "optics", "provenance.yaml"))
        localize_optical_preparation!(source, destination)
    end
    copy_colormaps!(source, destination)
    runtime_configurations && prepare_runtime_configurations!(destination)
    return destination
end

function source_project(source, manifest)
    project = joinpath(source, "Project.toml")
    isfile(project) && return project
    manifest === nothing &&
        throw(ArgumentError("instrument without Project.toml requires a site runtime manifest"))
    return checked_path(joinpath(dirname(checked_path(manifest)), "Project.toml"))
end

"""
    prepare(source, destination; profile, manifest=nothing, git_export=false,
            validate_bundle=nothing,
            julia=Base.julia_cmd().exec[1], prefix=get(ENV, "PIPEWIREAO_PREFIX", "/opt/pipewireao"))

Copy an instrument into a fresh application and record the runtime file inventory.

Supply a registered `manifest` to prepare an installable application. If the
instrument omits Project.toml, use the Project.toml beside that Manifest.
Omit it for offline preparation. The installer checks exported runtime inputs
against the deployment inventory. Set `git_export=true` to record a sibling
Git repository for the completed export when Git is available.

For each `calibration-bundle` graph, supply an instrument validator
`validate_bundle(bundle, document, prepared; dimensions, rate)`. It must
inspect the verified snapshots without modifying them and return `true`
to accept the graph. An absent validator or failure aborts export.
"""
function prepare(
    source::AbstractString,
    destination::AbstractString;
    profile::AbstractDict,
    julia = Base.julia_cmd().exec[1],
    manifest = nothing,
    git_export::Bool = false,
    validate_bundle = nothing,
    prefix = get(ENV, "PIPEWIREAO_PREFIX", "/opt/pipewireao"),
)
    source, destination = checked_path(source), checked_path(destination)
    isdir(source) || throw(ArgumentError("instrument source must be a directory"))
    !ispath(destination) && !islink(destination) ||
        throw(ArgumentError("instrument export destination must be fresh"))
    outside(relpath(destination, source)) ||
        throw(ArgumentError("instrument export destination must be outside source"))
    application_files(source)
    resolved = host_scheduling(profile)
    haskey(profile, "placement") &&
        profile["placement"] != resolved["placement"] &&
        throw(ArgumentError("placement must match its authoritative process scheduling"))
    profile = resolved
    bindings = profile_bindings(profile, julia)
    authoring = source_application(source, profile)
    mode = selected_mode(source, profile)
    authoring = merge_configuration(authoring, mode["application"])
    runtime_authoring = application_defaults!(deepcopy(authoring))
    pop!(authoring, "runtime-configurations", nothing)
    latest_outputs = InstrumentConfiguration._declaration_object(
        pop!(authoring, "latest-outputs", Dict()), "latest-outputs"
    )
    if !isempty(latest_outputs) && manifest !== nothing
        validate_latest_output_manifest(checked_path(manifest))
    end
    graph_configurations = pop!(authoring, "graph-configurations", [])
    configurations = pop!(authoring, "configuration-files", [])
    configuration = pop!(authoring, "configuration", nothing)
    append!(authoring["owners"], get(profile, "devices", []))
    application_defaults!(authoring)
    authoring = substitute(authoring, bindings)
    !haskey(authoring, "artifacts") && !haskey(authoring, "placement") || throw(
        ArgumentError(
            "instrument application must not contain generated seals or machine placement",
        ),
    )
    project = source_project(source, manifest)
    metadata = TOML.parsefile(project)
    !haskey(metadata, "sources") ||
        throw(ArgumentError("instrument Project.toml must not override package sources"))
    !haskey(metadata, "workspace") || throw(
        ArgumentError("instrument application must not declare a development workspace")
    )
    get(get(metadata, "deps", Dict()), "PipeWireAORTC", nothing) ==
    string(Base.PkgId(PipeWireAORTC).uuid) ||
        throw(ArgumentError("instrument application must depend on PipeWireAORTC"))
    D.registered_application(authoring) ||
        throw(ArgumentError("instrument application requires a registered RTC dependency"))
    spec = profile!(substitute(authoring, bindings), profile, bindings)
    prepare_owner_scheduling!(spec, profile)
    mkpath(dirname(destination))
    staging = mktempdir(dirname(destination); prefix = "instrument-export-")
    # copy_tree requires a new destination; only this function owns staging.
    application = joinpath(staging, "application")
    try
        copy_source(source, application; runtime_configurations = false)
        if project != joinpath(source, "Project.toml")
            RuntimeExport.copy_file(project, joinpath(application, "Project.toml"))
        end
        prepare_runtime_configurations!(application, runtime_authoring)
        manifest === nothing || RuntimeExport.copy_file(
            checked_path(manifest), joinpath(application, "Manifest.toml")
        )
        render_templates!(application, spec, profile, prefix)
        queue_inputs = prepare_mode!(
            application,
            spec,
            mode,
            profile,
            bindings,
            prefix;
            configuration = something(configuration, "rtc/configuration.yaml"),
        )
        instrument =
            configuration === nothing ?
            InstrumentConfiguration.prepare_publication(application) :
            InstrumentConfiguration.prepare_publication(application; configuration)
        spec["instrument"] = relpath(instrument, application)
        if isfile(joinpath(application, "simulation.conf"))
            simulation = D.decode(joinpath(application, "simulation.conf"), prefix)
            if get(simulation, "version", nothing) in (4, 6)
                # Optical prescription identity needs the selected compiler,
                # while export always prepares contracts on the CPU.
                Base.require(Main, :AdaptiveOpticsSim)
                Base.require(Main, :AdaptiveOpticsSimPipeWireHIL)
                plant = simulation["plant"]
                declaration = InstrumentConfiguration.load_simulation(
                    D.relative_asset(application, plant["definition"])
                )
                configured = InstrumentConfiguration.settings(
                    declaration, get(plant, "settings", Dict())
                )
                any(
                    name -> InstrumentConfiguration.graph_requires_proper(
                        declaration, configured; simulation_graph = name
                    ),
                    keys(declaration.instrument.document["optical_paths"]),
                ) && Base.require(Main, :Proper)
            end
            get(simulation, "version", nothing) in (3, 4, 5, 6) && Base.invokelatest(
                InstrumentConfiguration.prepare_simulation_configuration!,
                application;
                configuration,
            )
            simulation_override!(application, profile)
        end
        for backend in runtime_backends(profile)
            prepare_backend_environment!(application, backend; required = true)
        end
        if isfile(joinpath(application, "simulation.conf"))
            Base.invokelatest(InstrumentConfiguration.stage_simulator_preparation!, application, prefix)
        end
        rtc = InstrumentConfiguration.load_rtc(
            D.relative_asset(
                application, something(configuration, "rtc/configuration.yaml")
            ),
        )
        observation_outputs = prepare_graph_configurations!(
            application,
            graph_configurations,
            relpath(instrument, application),
            prefix;
            dimensions = rtc.document["dimensions"],
            mirror_controls = rtc.controls["deformable_mirrors"],
            calibration = rtc.calibration,
            configuration = something(configuration, "rtc/configuration.yaml"),
            validate_bundle,
        )
        prepare_session_configuration!(
            application,
            spec,
            graph_configurations,
            relpath(instrument, application),
            prefix;
            dimensions = rtc.document["dimensions"],
            mirror_controls = rtc.controls["deformable_mirrors"],
            calibration = rtc.calibration,
            configurations,
            queue_inputs,
            latest_outputs,
            observation_outputs,
        )
        haskey(spec, "session-runtime") && ScienceExport.stage_rtc!(application)
        GraphStartup.stage!(application, spec["owners"])
        Common.write_json(joinpath(application, "deployment.conf"), spec; atomic = true)
        seal!(application)
        D.validate_application(
            Common.read_json(joinpath(application, "deployment.conf")),
            joinpath(application, "deployment.conf"),
            prefix,
        )
        !isfile(joinpath(application, "Manifest.toml")) ||
            D.profile(joinpath(application, "deployment.conf"), prefix)
        mv(application, destination)
        if git_export
            try
                GitExport.snapshot!(destination)
            catch
                rm(destination; recursive = true)
                rethrow()
            end
        end
    finally
        rm(staging; force = true, recursive = true)
    end
    return destination
end

end # module InstrumentExport

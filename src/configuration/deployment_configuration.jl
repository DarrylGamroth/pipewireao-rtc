module DeploymentConfiguration

using JSON, TOML
import Pkg
using .Pkg.Versions: VersionSpec, semver_spec
using ..Common
using ..Placement
import ..PipeWireAORTC
import ..GitExport
import ..ScienceExport
import ..ControlClient
import ..OwnerBootstrapCodec
import ..AcquisitionLifecycleCodec

export DeploymentError,
    fail,
    require,
    digest,
    atomic_record,
    installed_paths,
    decode,
    validate_environment,
    relative_asset,
    valid_cpu_list,
    uses_bootstrap_protocol,
    bootstrap_instance_key,
    uses_source_control_protocol,
    uses_acquisition_protocol,
    validate_acquisition_arguments,
    validate_bootstrap_arguments,
    validate_session_runtime,
    profile,
    substitute,
    selected_julia_executable,
    shell_quote,
    registered_application,
    application_environment

const MAX_EXTERNAL_OWNERS = 8
const MAX_SESSION_LINKS = 64
const MAX_CONFIG_BYTES = 16 * 1024 * 1024
const REQUIRED_KEYS = Set([
    "version",
    "name",
    "session",
    "core",
    "client",
    "placement",
    "owners",
    "environment",
    "artifacts",
    "cpu-latency-us",
])

struct DeploymentError <: Exception
    message::String
end
Base.showerror(io::IO, error::DeploymentError) = print(io, error.message)
"""
    fail(message)

Throw a `DeploymentError` with the given diagnostic message.
"""
fail(message) = throw(DeploymentError(message))
"""
    require(condition, message)

Throw a `DeploymentError` with `message` when `condition` is false.
"""
require(condition, message) = condition || fail(message)
"""
    digest(path)

Return the hexadecimal SHA-256 checksum of the file at `path`.
"""
digest(path::AbstractString) = Common.sha256_file(path)
"""
    atomic_record(path, value)

Write a JSON record by atomically replacing the file at `path`.
"""
atomic_record(path::AbstractString, value) = Common.write_json(path, value; atomic = true)

# Keep the serialized directory keys stable across installation and admission.
const SDK_ABI = "5.0"
sdk_library(directory) = joinpath(directory, "libpipewire-ao-$SDK_ABI.so")
sdk_modules(directory) = joinpath(directory, "pipewire-ao-$SDK_ABI")
sdk_spa(directory) = joinpath(directory, "spa-ao-$SDK_ABI")

"""
    installed_paths(prefix)

Find and validate the PipeWireAO daemon, parser and library directories under `prefix`.
"""
function installed_paths(prefix::AbstractString)
    candidates = [joinpath(prefix, "lib"), joinpath(prefix, "lib64")]
    lib = joinpath(prefix, "lib")
    isdir(lib) && append!(candidates, readdir(lib; join = true))
    libraries = filter(path -> isfile(sdk_library(path)), candidates)
    length(libraries) == 1 ||
        fail("expected one installed PipeWireAO library directory in $prefix")
    library = only(libraries)
    paths = Dict(
        "library" => library,
        "modules" => sdk_modules(library),
        "spa" => sdk_spa(library),
        "daemon" => joinpath(prefix, "bin/pipewire-ao"),
        "parser" => joinpath(prefix, "bin/pwao-spa-json-dump"),
    )
    for (label, path) in paths
        ispath(path) || fail("missing installed $label: $path")
    end
    paths
end

"""
    decode(path, prefix)

Read a bounded deployment document as JSON or relaxed SPA-JSON. Use the parser at `prefix`
for SPA-JSON.
"""
function decode(path::AbstractString, prefix::AbstractString)
    filesize(path) <= MAX_CONFIG_BYTES || fail("deployment configuration exceeds 16 MiB")
    try
        return Common.read_json(path; maximum = MAX_CONFIG_BYTES)
    catch error
        return decode_fallback(error, path, prefix)
    end
end

"""An exact PipeWire Node and Port name from a session Link declaration."""
struct PortAddress
    node::String
    port::String
end

Base.:(==)(a::PortAddress, b::PortAddress) = a.node == b.node && a.port == b.port
Base.hash(address::PortAddress, h::UInt) = hash(address.port, hash(address.node, h))
Base.print(io::IO, address::PortAddress) = print(io, address.node, ':', address.port)

port_address(value) = fail("Link address must be a node:port string")
function port_address(value::AbstractString)
    parts = split(value, ':'; limit = 2, keepempty = true)
    require(
        length(parts) == 2 && all(!isempty, parts) && !occursin('\0', value),
        "invalid Link address: $value",
    )
    return PortAddress(parts...)
end

"""A declared output-to-input Link and its PipeWire passive flag."""
struct LinkDeclaration
    output::PortAddress
    input::PortAddress
    passive::Bool
end

link_declaration(row) = fail("session Link declaration must be a mapping")
function link_declaration(row::AbstractDict)
    return LinkDeclaration(
        port_address(get(row, "output", nothing)),
        port_address(get(row, "input", nothing)),
        link_passive(get(row, "passive", false)),
    )
end
link_passive(value) = fail("Link passive flag must be Boolean")
link_passive(value::Bool) = value

function link_declarations(rows)
    validate_links(rows)
    return LinkDeclaration[link_declaration(row) for row in rows]
end
session_links(session) = link_declarations(get(session, "links", []))

# Offline optical-calibration exports may have no operational connections.
# An actual native session additionally requires at least one connection.
function validate_session_links(session, links = session_links(session))
    schemas = Dict{Tuple{PortAddress,String},String}()
    for role in ("sources", "graphs", "sinks"),
        node in get(session, role, ()),
        port in get(node, "ports", ())

        schema = get(port, "schema", nothing)
        schema === nothing && continue
        schemas[(PortAddress(node["node.name"], port["name"]), port["direction"])] = schema
    end
    isempty(schemas) && return links
    for link in links
        output, input = (link.output, "output"), (link.input, "input")
        haskey(schemas, output) && haskey(schemas, input) || continue
        require(
            schemas[output] == schemas[input],
            "linked port schemas differ: $(link.output) → $(link.input)",
        )
    end
    return links
end

# A declaration contains no live node identity. Each activation resolves its
# own processing nodes, while fences cover every member, including sinks.
struct ExecutionGroup
    name::String
    members::Vector{String}
    processing::Vector{String}
end

function validate_execution_groups(session, links = session_links(session))
    execution_groups(session, links)
    return nothing
end

function execution_groups(session, links = session_links(session))
    controlled = Dict{String,Bool}()
    required = Set{String}()
    processing = Set{String}()
    graphs = Set{String}()
    for role in ("sources", "graphs", "sinks")
        entries = get(session, role, Any[])
        validate_session_role!(controlled, required, processing, graphs, entries, role)
    end
    groups = get(session, "execution-groups", Any[])
    names = Set{String}()
    membership = Dict{String,String}()
    plan = validate_execution_group_memberships!(
        names, membership, groups, graphs, processing, controlled
    )
    if !isempty(graphs)
        for node in sort!(collect(required))
            require(
                haskey(membership, node),
                "eligible graph or nonexternal sink has no execution group: $node",
            )
        end
    end
    for link in links
        output, input = link.output, link.input
        from = get(membership, output.node, nothing)
        to = get(membership, input.node, nothing)
        require(
            from === nothing || to === nothing || from == to,
            "link crosses execution groups: $output → $input",
        )
        boundary = from === nothing && to !== nothing
        require(
            link.passive == boundary,
            "invalid execution-group passive boundary: $output → $input (passive must be $boundary)",
        )
    end
    return plan
end

"""
    validate_environment(value, label)

Require a mapping from valid environment variable names to strings. Use `label` in
validation errors.
"""
validate_environment(value, label) =
    fail("$label environment must map valid names to strings")
function validate_environment(value::AbstractDict, label)
    require(
        all(valid_environment_entry(key, item) for (key, item) in value),
        "$label environment must map valid names to strings",
    )
end
valid_environment_entry(key, item) = false
valid_environment_entry(key::String, item::String) =
    !isempty(key) && !occursin('=', key) && !occursin('\0', key) && !occursin('\0', item)

"""
    relative_asset(package, name)

Resolve a relative asset name to a regular file contained in the application directory.
"""
relative_asset(package::AbstractString, name) =
    fail("installed asset must be a package-relative path")
function relative_asset(package::AbstractString, name::String)
    require(
        !isempty(name) && !occursin('\0', name) && !isabspath(name),
        "installed asset must be a package-relative path",
    )
    candidate = realpath(joinpath(package, name))
    root = realpath(package)
    require(
        startswith(candidate, root * "/") && isfile(candidate),
        "asset escapes package or is not a file: $name",
    )
    candidate
end

"""
    valid_cpu_list(value)

Validate the declared CPU list and return its set of CPU numbers. Reserve CPUs 0 and 1.
"""
valid_cpu_list(value::AbstractVector) = Placement.cpu_set(value)
valid_cpu_list(value) = fail("process CPU envelope must be a list")

"""
    uses_bootstrap_protocol(owner)

Return whether a declaration selects the exact OwnerBootstrap protocol.
"""
uses_bootstrap_protocol(owner) =
    get(owner, "bootstrap-protocol", nothing) ==
    ControlClient.profile_name(OwnerBootstrapCodec.PROFILE)
"""
    bootstrap_instance_key(role)

Return the uppercase bootstrap instance binding name for an owner role.
"""
bootstrap_instance_key(role::AbstractString) =
    "BOOTSTRAP_INSTANCE_" * replace(uppercase(role), "-" => "_")

"""
    uses_source_control_protocol(owner)

Return whether a declaration selects the SourceControl protocol.
"""
uses_source_control_protocol(owner) =
    get(owner, "control-protocol", nothing) == "pipewireao.source-control/1"

"""
    uses_acquisition_protocol(owner)

Return whether a declaration selects a calibration or correction acquisition-lifecycle
protocol.
"""
uses_acquisition_protocol(owner) = get(owner, "control-protocol", nothing) in
("pipewireao.rtc.calibration-lifecycle/1", "pipewireao.rtc.correction-lifecycle/1")

"""
    validate_acquisition_arguments(owner)

Check that the owner arguments agree with its declared acquisition control binding.
"""
function validate_acquisition_arguments(owner)
    argv = owner["argv"]
    for flag in (
        "--prepared-event",
        "--connect-request",
        "--connect-reply",
        "--quit-request",
        "--control-request",
        "--control-reply",
    )
        require(!(flag in argv), "native acquisition cannot use live file controls")
    end
    for (flag, value) in (
        ("--control-node", owner["control-node"]),
        ("--control-instance", "@SOURCE_OWNER_INSTANCE@"),
        ("--profile", string(owner["instrument"])),
        ("--remote", "@RUNTIME@/@REMOTE@"),
    )
        indices = findall(==(flag), argv)
        require(
            length(indices) == 1 &&
                only(indices) < length(argv) &&
                argv[only(indices)+1] == value,
            "native acquisition requires the exact $flag binding",
        )
    end
    return nothing
end

"""
    validate_bootstrap_arguments(owner)

Check that the owner arguments agree with its declared bootstrap binding.
"""
function validate_bootstrap_arguments(owner)
    argv = owner["argv"]
    for flag in (
        "--prepared-event",
        "--connect-request",
        "--connect-reply",
        "--quit-request",
        "--control-request",
        "--control-reply",
    )
        require(
            !any(arg -> first(split(arg, '='; limit = 2)) == flag, argv),
            "native bootstrap cannot use live file controls",
        )
    end
    for (flag, value) in (
        ("--bootstrap-node", owner["bootstrap-node"]),
        ("--bootstrap-instance", "@" * bootstrap_instance_key(owner["role"]) * "@"),
        ("--remote", "@RUNTIME@/@REMOTE@"),
    )
        indices = findall(arg -> first(split(arg, '='; limit = 2)) == flag, argv)
        require(
            length(indices) == 1 &&
                argv[only(indices)] == flag &&
                only(indices) < length(argv) &&
                argv[only(indices)+1] == value,
            "native bootstrap requires the exact $flag binding",
        )
    end
    if uses_source_control_protocol(owner)
        flag = "--control-node"
        indices = findall(arg -> first(split(arg, '='; limit = 2)) == flag, argv)
        require(
            length(indices) == 1 &&
                argv[only(indices)] == flag &&
                only(indices) < length(argv) &&
                argv[only(indices)+1] == owner["control-node"],
            "native source requires the exact --control-node binding",
        )
        require(
            owner["bootstrap-node"] != owner["control-node"],
            "source and bootstrap nodes must differ",
        )
    end
    thread_flags = filter(arg -> startswith(arg, "--threads="), argv)
    require(
        length(thread_flags) == 1 &&
            occursin(r"^--threads=([2-9]|[1-9][0-9]+),0$", only(thread_flags)),
        "native bootstrap requires at least two default Julia threads and zero interactive threads",
    )
    return nothing
end

const EXTERNAL_STREAM = "external-stream"
uses_external_stream(owner) = get(owner, "control-protocol", nothing) == EXTERNAL_STREAM

const SESSION_PRIVATE_ENVIRONMENT = Set([
    "INVOCATION_ID",
    "NOTIFY_SOCKET",
    "SYSTEMD_EXEC_PID",
    "RTC_CONFIG",
    "WIREPLUMBER_CONFIG",
    "WIREPLUMBER_CONFIG_DIR",
    "WIREPLUMBER_MODULE_DIR",
    "WIREPLUMBER_DATA_DIR",
    "LD_LIBRARY_PATH",
    "PIPEWIRE_RUNTIME_DIR",
    "PIPEWIRE_REMOTE",
    "PIPEWIREAO_REMOTE",
    "PIPEWIREAORTC_JULIA",
    "PIPEWIREAORTC_PROJECT",
    "PIPEWIREAORTC_SITE_PROJECT",
    "PIPEWIREAORTC_CORE_UNIT",
    "PIPEWIREAORTC_CORE_SOCKET",
    "PIPEWIREAORTC_SOURCE_UNIT",
    "PIPEWIREAORTC_GRAPH_MANIFEST_SHA256",
    "PIPEWIREAORTC_ACTIVATION_SHA256",
    "PIPEWIREAORTC_INSTALLATION",
    "PIPEWIREAORTC_SYSTEMD_UNIT",
])

"""
    validate_session_runtime(value)

Validate the sole headless RTC executable and its exact invocation.
"""
validate_session_runtime(value) = fail("session-runtime requires argv and environment")
function validate_session_runtime(value::AbstractDict)
    require(
        Set(keys(value)) == Set(["argv", "environment"]),
        "session-runtime requires argv and environment",
    )
    argv = value["argv"]
    validate_session_argv(argv)
    validate_environment(value["environment"], "session-runtime")
    require(
        isempty(intersect(Set(keys(value["environment"])), SESSION_PRIVATE_ENVIRONMENT)),
        "session-runtime environment cannot override private session bindings",
    )
    return nothing
end

"Resolve the generated RTC launcher from the sealed deployment contract."
function session_executable(spec, package, prefix)
    value = spec["session-runtime"]
    validate_session_runtime(value)
    expected = "@PACKAGE@/rtc/bin/pipewireao-rtc"
    require(
        first(value["argv"]) == expected,
        "session-runtime executable does not match its sealed deployment",
    )
    return substitute(expected, Dict("PACKAGE" => package, "PREFIX" => prefix))
end

"Return the pinned Julia process binding used by the generated RTC launcher."
function session_process_binding(
    spec::AbstractDict, package::AbstractString, config::AbstractString
)
    validate_session_runtime(spec["session-runtime"])
    launcher_project = application_environment(spec, package)
    isdir(launcher_project) || fail("selected Julia project environment is unavailable")
    julia = selected_julia_executable(Base.julia_cmd().exec[1])
    return session_process_binding(julia, launcher_project, config)
end

function session_process_binding(
    julia::AbstractString, project::AbstractString, config::AbstractString; sysimage = nothing,
    identity = nothing, installed_cache = false, site_cache = false,
)
    binding = Dict{String,Any}(
        "julia" => julia, "project" => project, "config" => String(config),
        "argv" => ScienceExport.rtc_arguments(julia, project, config; sysimage, installed_cache, site_cache),
    )
    installed_cache && (binding["installed-cache"] = true)
    site_cache && (binding["site-cache"] = true)
    if sysimage !== nothing
        binding["sysimage"] = sysimage
        binding["device"] = identity["device"]
        binding["inode"] = identity["inode"]
    end
    return binding
end

function session_process_binding(activation::AbstractDict, config::AbstractString)
    image = get(activation, "julia-sysimage", nothing)
    identity = image === nothing ? nothing : activation["files"][image]
    return session_process_binding(
        activation["julia"], activation["project"], config; sysimage = image, identity,
        installed_cache = get(activation, "installed-cache", false), site_cache = haskey(activation, "site-runtime"),
    )
end

# Linux /proc/PID/maps identifies a file by its major:minor device and inode.
# An RTC retains the original mapping across an atomic file replacement.
function matches_sysimage_mapping(line, binding)
    fields = split(line; limit = 6)
    length(fields) == 6 || return false
    path = binding["sysimage"]
    lstrip(fields[6]) in (path, path * " (deleted)") || return false
    tryparse(UInt64, fields[5]) == binding["inode"] || return false
    device = UInt64(binding["device"])
    major = ((device >> 8) & 0xfff) | ((device >> 32) & 0xfffff000)
    minor = (device & 0xff) | ((device >> 12) & 0xffffff00)
    parts = split(fields[4], ':')
    return length(parts) == 2 &&
        tryparse(UInt32, parts[1]; base = 16) == major &&
        tryparse(UInt32, parts[2]; base = 16) == minor
end

"Verify the exact Julia executable, project, launcher arguments, config and optional image."
function verify_session_process(pid::Integer, binding::AbstractDict)
    expected_keys = Set(("julia", "project", "config", "argv"))
    if haskey(binding, "site-cache")
        require(binding["site-cache"] === true && !haskey(binding, "installed-cache"),
            "invalid site RTC cache selection")
        push!(expected_keys, "site-cache")
    end
    if haskey(binding, "installed-cache")
        require(binding["installed-cache"] === true, "invalid installed RTC cache selection")
        push!(expected_keys, "installed-cache")
    end
    if haskey(binding, "sysimage")
        image = binding["sysimage"]
        require(image isa AbstractString && isabspath(image), "invalid headless RTC sysimage path")
        require(all(k -> get(binding, k, nothing) isa Integer && binding[k] >= 0,
                    ("device", "inode")), "invalid headless RTC sysimage file identity")
        union!(expected_keys, ("sysimage", "device", "inode"))
    end
    require(
        Set(keys(binding)) == expected_keys,
        "invalid headless RTC process binding",
    )
    julia, project, config, argv = session_process_values(
        binding["julia"], binding["project"], binding["config"], binding["argv"]
    )
    sysimage = get(binding, "sysimage", nothing)
    expected = ScienceExport.rtc_arguments(julia, project, config; sysimage,
        installed_cache = haskey(binding, "installed-cache"), site_cache = haskey(binding, "site-cache"))
    require(argv == expected, "invalid headless RTC process arguments")
    observed = try
        realpath("/proc/$pid/exe") == realpath(julia) &&
            split(read("/proc/$pid/cmdline", String), '\0'; keepempty = false) == expected
    catch
        false
    end
    require(observed, "session MainPID is not the exact prepared headless RTC executable")
    if sysimage !== nothing
        if pid == getpid()
            selected = Base.JLOptions().image_file
            require(selected != C_NULL && unsafe_string(selected) == sysimage,
                    "session MainPID did not select the installed Julia sysimage")
        end
        mapped = try
            open("/proc/$pid/maps") do maps
                any(line -> matches_sysimage_mapping(line, binding), eachline(maps))
            end
        catch
            false
        end
        require(mapped, "session MainPID does not map the installed Julia sysimage")
    end
    return nothing
end

session_process_values(julia, project, config, argv) =
    fail("invalid headless RTC process binding types")
function session_process_values(
    julia::AbstractString,
    project::AbstractString,
    config::AbstractString,
    argv::AbstractVector,
)
    all(isabspath, (julia, project, config)) ||
        fail("headless RTC process paths must be absolute")
    return String(julia),
    String(project), String(config),
    String[session_process_argument(value) for value in argv]
end
session_process_argument(value::AbstractString) = String(value)
session_process_argument(value) = fail("headless RTC process argument must be text")

"Explicit cold startup budget; acquisition and live-control deadlines are separate."
function startup_timeout_ms(spec::AbstractDict)
    value = get(spec, "startup-timeout-ms", 300000)
    validate_startup_timeout(value)
    return Int(value)
end

"""
    registered_application(spec)

Whether this deployment obtains its executable implementation from Julia packages.
"""
registered_application(spec::AbstractDict) = haskey(spec, "runtime")

julia_environment_file(name) =
    name in ("Project.toml", "JuliaProject.toml") ||
    occursin(r"^(?:Julia)?Manifest(?:-v[0-9]+\.[0-9]+)?\.toml$", name)

function validate_application_project(metadata)
    require(
        get(metadata, "manifest", "Manifest.toml") == "Manifest.toml",
        "runtime environment must use Manifest.toml",
    )
    require(
        !haskey(metadata, "workspace"),
        "deployed application must not declare a development workspace",
    )
    require(
        !haskey(metadata, "sources"),
        "registered application must not override package sources",
    )
    return nothing
end

function project_compatibility(compat, name)
    require(compat isa AbstractDict, "application [compat] must be a table")
    bound = get(compat, name, nothing)
    bound === nothing && return VersionSpec()
    require(bound isa String, "invalid compatibility bounds for $name")
    spec = semver_spec(bound; throw = false)
    require(spec !== nothing, "invalid compatibility bounds for $name")
    return spec
end

"""
    application_environment(spec, package)

Validate the registered Julia environment without resolving packages.
"""
function application_environment(spec::AbstractDict, package::AbstractString)
    require(
        registered_application(spec),
        "deployment requires a registered RTC package dependency; copied SDK runtimes are retired",
    )
    runtime = spec["runtime"]
    validate_registered_runtime(runtime)
    project = runtime["project"]
    validate_runtime_project(project)
    root = realpath(package)
    environment = realpath(joinpath(root, project))
    require(
        environment == root || startswith(environment, root * "/"),
        "runtime project escapes the application",
    )
    # Match the files Julia actually uses. A versioned input Manifest is copied
    # to Manifest.toml by the exporter.
    require(
        all(
            name -> name in ("Project.toml", "Manifest.toml") || !julia_environment_file(name),
            readdir(environment),
        ),
        "runtime environment must use Project.toml and Manifest.toml",
    )
    project_path = relative_asset(root, normpath(joinpath(project, "Project.toml")))
    manifest_path = relative_asset(root, normpath(joinpath(project, "Manifest.toml")))
    metadata = TOML.parsefile(project_path)
    validate_application_project(metadata)
    direct = get(metadata, "deps", Dict())
    compat = get(metadata, "compat", Dict())
    require(
        get(direct, "PipeWireAORTC", nothing) == "a3e2c7da-f73f-4284-8482-36ac422b34e6",
        "application must depend on PipeWireAORTC",
    )
    manifest = TOML.parsefile(manifest_path)
    dependencies = get(manifest, "deps", nothing)
    validate_manifest_dependencies(dependencies)
    for (name, uuid) in direct
        entries = get(dependencies, name, Any[])
        validate_direct_dependency(entries, name, uuid)
    end
    for (name, entries) in dependencies
        validate_manifest_entries(entries, name)
        for entry in entries
            validate_manifest_entry(entry, name)
            uuid = get(entry, "uuid", nothing)
            validate_manifest_uuid(uuid, name)
            stdlib = joinpath(Sys.STDLIB, name, "Project.toml")
            stdlib_metadata = isfile(stdlib) ? TOML.parsefile(stdlib) : Dict()
            bundled = get(stdlib_metadata, "uuid", nothing) == uuid
            tree = get(entry, "git-tree-sha1", nothing)
            require(
                bundled || valid_manifest_tree(tree),
                "registered dependency $name requires an immutable tree hash",
            )
            version = get(entry, "version", nothing)
            require(
                bundled || valid_manifest_version(version),
                "registered dependency $name requires a package version",
            )
            if get(direct, name, nothing) == uuid
                allowed = project_compatibility(compat, name)
                if allowed != VersionSpec()
                    if version === nothing && bundled
                        version = get(stdlib_metadata, "version", nothing)
                    end
                    require(
                        valid_manifest_version(version) && VersionNumber(version) in allowed,
                        "locked version $version does not satisfy compatibility bounds for $name",
                    )
                end
            end
            required = get(entry, "deps", String[])
            names = manifest_dependency_names(required, name)
            require(
                all(dependency -> haskey(dependencies, dependency), names),
                "application manifest is missing a dependency of $name",
            )
            for dependency in names
                candidates = dependencies[dependency]
                validate_manifest_candidates(candidates, required, dependency, name)
            end
        end
    end
    return environment
end

# Explicit FGI pins must remain consistent when complete owner argv is replaced.
# This is cold metadata validation; it neither imports FGI nor changes affinity.
function validate_owner_pins(owner, placement)
    argv = owner["argv"]
    option_key(arg) = first(split(arg, '='; limit = 2))
    any(arg -> option_key(arg) == "--pin-cpus", argv) || return nothing
    function option_value(flag)
        positions = findall(arg -> option_key(arg) == flag, argv)
        require(
            length(positions) == 1, "explicit CPU pins require exactly one $flag argument"
        )
        index = only(positions)
        terms = split(argv[index], '='; limit = 2)
        length(terms) == 2 && return last(terms)
        require(index < length(argv), "$flag requires a value")
        return argv[index+1]
    end
    raw_pins = tryparse.(Int, split(option_value("--pin-cpus"), ','; keepempty = true))
    require(
        !isempty(raw_pins) && all(cpu -> cpu !== nothing && cpu >= 2, raw_pins),
        "--pin-cpus requires CPU IDs >= 2 separated by commas",
    )
    pins = Int[cpu for cpu in raw_pins]
    count = tryparse(Int, first(split(option_value("--threads"), ','; keepempty = true)))
    require(
        count !== nothing && count > 0,
        "explicit CPU pins require an explicit positive default Julia thread count",
    )
    require(
        length(pins) == count,
        "owner $(owner["role"]) --pin-cpus must list one CPU per default Julia thread",
    )
    require(
        Set(pins) ⊆ valid_cpu_list(placement["cpus"]),
        "owner $(owner["role"]) CPU pins exceed its declared process envelope",
    )
    require(
        first(pins) == placement["leader-cpu"],
        "owner $(owner["role"]) thread one CPU must equal its declared process leader",
    )
    return nothing
end

is_runtime_parameter(source) = get(source, "factory", nothing) == "pipewireao.runtime-parameter"

# The RTC creates the parameter publisher from its declared parameter sources.
function deployment_placement_roles(placements::AbstractDict, roles)
    if "session" in roles && haskey(placements, "parameters")
        return union(roles, ("parameters",))
    end
    return roles
end

deployment_placement_roles(placements, roles) = roles

"Validate the existing process and thread placement contracts without reading an application."
validate_placements(placements, roles) =
    fail("each owned process requires an explicit placement contract")
function validate_placements(placements::AbstractDict, roles)
    require(
        Set(keys(placements)) == roles,
        "each owned process requires an explicit placement contract",
    )
    for (role, placement) in placements
        validate_process_placement(placement, role)
        envelope = valid_cpu_list(placement["cpus"])
        if haskey(placement, "cuda-worker-cpu")
            cpu = placement["cuda-worker-cpu"]
            require(
                typeof(cpu) === Int && cpu in envelope && cpu != placement["leader-cpu"],
                "cuda-worker-cpu must be a non-leader CPU in the process envelope for $role",
            )
        end
        if haskey(placement, "isolated-cpus")
            require(
                envelope ⊆ valid_cpu_list(placement["isolated-cpus"]),
                "isolated-cpus must contain the process envelope for $role",
            )
        end
        require(
            typeof(placement["leader-cpu"]) === Int && placement["leader-cpu"] in envelope,
            "process leader CPU must belong to its declared envelope",
        )
        priority = placement["rt-priority"]
        require(
            typeof(priority) === Int && 0 <= priority <= 99,
            "RT priority must be an integer in 0..99",
        )
        require(
            typeof(placement["locked-bytes"]) === Int && placement["locked-bytes"] >= 0,
            "locked-bytes must be nonnegative",
        )
        threads = placement["threads"]
        validate_required_threads(threads)
        for thread in threads
            validate_required_thread(thread)
            require(
                required_thread_cpu_set(thread["cpus"]) ⊆ envelope,
                "required thread exceeds process envelope",
            )
            require(
                thread["policy"] in ("fifo", "other") &&
                    typeof(thread["count"]) === Int &&
                    typeof(thread["priority"]) === Int &&
                    1 <= thread["count"] <= 128 &&
                    thread["priority"] == (thread["policy"] == "fifo" ? priority : 0),
                "invalid required thread policy/count",
            )
            require(
                !haskey(thread, "name") || valid_required_thread_name(thread["name"]),
                "required thread name must be a nonempty string",
            )
        end
    end
    return nothing
end

"""
    profile(path, prefix)

Read and validate a deployment description and its registered Julia environment. Return the
validated description.
"""
function profile(path::AbstractString, prefix::AbstractString)
    value = decode(path, prefix)
    result = validate_application(value, path, prefix)
    application_environment(value, dirname(path))
    return result
end

# Both installation and activation require the complete session contract.
session_profile(package::AbstractString, prefix::AbstractString) =
    session_profile(profile(joinpath(package, "deployment.conf"), prefix))

function session_profile(spec)
    haskey(spec, "node-owners") ||
        fail("RTC session requires exact node-owners in deployment.conf")
    haskey(spec, "session-runtime") ||
        fail("RTC session requires a packaged Julia RTC launcher")
    spec["cpu-latency-us"] === nothing ||
        fail("RTC session cannot retain a CPU DMA latency lease")
    source = get(spec, "source-owner", nothing)
    source isa String && count(owner -> owner["role"] == source, spec["owners"]) == 1 ||
        fail("RTC session requires a declared source owner")
    all(cpu -> cpu isa Int && cpu >= 2, spec["placement"]["session"]["cpus"]) ||
        fail("RTC CPU placement must exclude CPU 0 and 1")
    return spec
end

# Shared structural, asset and ownership checks. This does not qualify a
# dependency environment; installation always goes through profile above.
validate_application(value, path, prefix) =
    fail("expected version 1 deployment with the documented fields")
function validate_application(value::AbstractDict, path, prefix)
    require(
        REQUIRED_KEYS ⊆
        Set(keys(value)) ⊆
        union(
            REQUIRED_KEYS,
            Set([
                "source-owner",
                "auxiliary-source-owners",
                "detector-observation",
                "session-runtime",
                "node-owners",
                "startup-timeout-ms",
                "runtime",
                "analysis",
                "instrument",
            ]),
        ) && get(value, "version", nothing) === 1,
        "expected version 1 deployment with the documented fields",
    )
    startup_timeout_ms(value)
    validate_deployment_name(value["name"])
    owners = value["owners"]
    validate_external_owners(owners)
    require(
        !haskey(value, "analysis") || valid_analysis_entries(value["analysis"]),
        "deployment analysis must be a list of at most eight entries",
    )
    validate_environment(value["environment"], "deployment")
    roles = Set(["core", "rtc"])
    if haskey(value, "session-runtime")
        validate_session_runtime(value["session-runtime"])
        push!(roles, "session")
    end
    source_role = get(value, "source-owner", nothing)
    require(
        source_role === nothing || valid_source_role(source_role),
        "source-owner must name an existing external owner",
    )
    auxiliary = get(value, "auxiliary-source-owners", String[])
    validate_auxiliary_sources(auxiliary, source_role)
    for owner in owners
        validate_external_owner!(owner, source_role, auxiliary, roles)
    end
    require(
        source_role === nothing || source_role in (owner["role"] for owner in owners),
        "source-owner must name an existing external owner",
    )
    require(
        all(role -> role in (owner["role"] for owner in owners), auxiliary),
        "auxiliary-source-owners must name declared external owners",
    )
    if !isempty(auxiliary)
        primary = only(filter(owner -> owner["role"] == source_role, owners))
        require(
            uses_source_control_protocol(primary) || uses_acquisition_protocol(primary),
            "auxiliary sources require a native primary source control",
        )
        source_controls = [
            owner["control-node"] for
            owner in owners if owner["role"] in auxiliary || owner["role"] == source_role
        ]
        require(
            length(unique(source_controls)) == length(source_controls),
            "primary and auxiliary sources require distinct control node names",
        )
    end
    haskey(value, "detector-observation") &&
        validate_detector_observation(value["detector-observation"])
    require(
        !get(value, "detector-observation", false) ||
            source_role !== nothing && uses_source_control_protocol(
                only(filter(owner -> owner["role"] == source_role, owners))
            ),
        "detector observation requires an admitted native source owner",
    )
    placements = value["placement"]
    validate_placements(placements, deployment_placement_roles(placements, roles))
    publisher_placement = haskey(placements, "parameters") && !("parameters" in roles)
    for owner in owners
        uses_bootstrap_protocol(owner) &&
            validate_owner_pins(owner, value["placement"][owner["role"]])
    end
    latency = value["cpu-latency-us"]
    require(
        latency === nothing || typeof(latency) === Int && 0 <= latency <= typemax(Int32),
        "cpu-latency-us must be null or a nonnegative Int32",
    )
    client_roles =
        isempty(get(value, "analysis", [])) ? roles : union(roles, Set(["analysis"]))
    validate_client_roles(value["client"], client_roles)
    for name in values(value["client"])
        relative_asset(dirname(path), name)
    end
    relative_asset(dirname(path), value["session"])
    relative_asset(dirname(path), value["core"])
    validate_deployment_artifacts(value["artifacts"], path)
    session = decode(relative_asset(dirname(path), value["session"]), prefix)
    links = validate_session_links(session)
    validate_execution_groups(session, links)
    if publisher_placement
        require(
            any(is_runtime_parameter, get(session, "sources", [])) ||
                haskey(session, "srtc-properties"),
            "parameter placement requires a runtime parameter or SRTC property",
        )
    end
    if haskey(value, "node-owners")
        mapping = value["node-owners"]
        mapping = node_owners(mapping)
        nodes = String[]
        fgn = false
        parameters = false
        for section in ("sources", "graphs", "sinks")
            entries = get(session, section, nothing)
            found_fgn, found_parameters = collect_node_owner_endpoints!(
                nodes, entries, section
            )
            fgn |= found_fgn
            parameters |= found_parameters
        end
        roles = Set(owner["role"] for owner in owners)
        fgn && push!(roles, "fgn")
        parameters && push!(roles, "parameters")
        core = decode(relative_asset(dirname(path), value["core"]), prefix)
        core_nodes = Set{String}()
        for item in get(core, "context.objects", Any[])
            collect_core_object!(core_nodes, item)
        end
        # Queue streams belong to the private core's native client; their names
        # still originate in the sealed core declaration.
        for item in get(core, "context.modules", Any[])
            collect_core_queue!(core_nodes, item)
        end
        !isempty(core_nodes) && push!(roles, "core")
        require(
            length(unique(nodes)) == length(nodes) &&
                Set(keys(mapping)) == Set(nodes) &&
                all(role in roles for role in values(mapping)),
            "node-owners must cover each declared node once with a declared owner role",
        )
        for section in ("sources", "graphs", "sinks"), item in session[section]
            if mapping[item["node.name"]] == "core"
                require(
                    item["node.name"] in core_nodes,
                    "core-mapped node must have an exact private core context object or queue stream",
                )
            end
            if section == "graphs" &&
                get(item, "factory", nothing) == "pipewireao.fgn-native"
                require(
                    mapping[item["node.name"]] == "fgn",
                    "FGN graph must map to its own host",
                )
            elseif section == "sources" &&
                get(item, "factory", nothing) == "pipewireao.runtime-parameter"
                require(
                    mapping[item["node.name"]] == "parameters",
                    "runtime parameter source must map to the parameters owner",
                )
            end
        end
    end
    PipeWireAORTC.Analysis.validate_deployment(value, path, prefix, links)
    if haskey(value, "instrument")
        asset = relative_asset(dirname(path), value["instrument"])
        haskey(value["artifacts"], value["instrument"]) ||
            fail("instrument definition must be sealed")
        PipeWireAORTC.InstrumentDefinition.load(asset)
    end
    Dict{String,Any}(value)
end

"""
    substitute(value, bindings; quoted=false)

Replace deployment binding tokens and reject unresolved tokens. Use `quoted=true` to escape
replacements within JSON strings.
"""
function substitute(value::AbstractString, bindings::AbstractDict; quoted = false)
    result = String(value)
    # Sealed launchers address the managed core as @RUNTIME@/@REMOTE@.
    # A separately supervised core supplies its own absolute private socket.
    if isabspath(get(bindings, "REMOTE", ""))
        result = replace(result, "@RUNTIME@/@REMOTE@" => "@REMOTE@")
    end
    for (name, replacement) in bindings
        escaped = quoted ? String(JSON.json(replacement))[2:(end-1)] : string(replacement)
        result = replace(result, "@$name@" => escaped)
    end
    occursin(r"@[A-Z_]+@", result) &&
        fail("unresolved deployment binding in $(first(result, min(length(result), 200)))")
    result
end

"""
    selected_julia_executable(path)

Probe an absolute Julia executable and return the resolved path of the Julia runtime it
launches.
"""
function selected_julia_executable(path::AbstractString)
    isabspath(path) &&
    !occursin('\0', path) &&
    !occursin('\n', path) &&
    !occursin('\r', path) || fail("--julia-executable must be an absolute executable path")
    isfile(path) && isexecutable(path) ||
        fail("selected Julia executable is missing or not executable: $path")
    executable = realpath(path)
    probe = try
        Common.run_checked(
            [
                executable,
                "--startup-file=no",
                "--history-file=no",
                "-e",
                "print(VERSION, '\\n', Base.julia_cmd().exec[1])",
            ];
            timeout = 15,
            maximum_output_bytes = 4096,
        )
    catch error
        fail("cannot validate selected Julia executable $path: $(sprint(showerror, error))")
    end
    fields = split(strip(probe.stdout), '\n')
    version = tryparse(VersionNumber, first(fields))
    probe.returncode == 0 && version !== nothing && v"1.13" <= version < v"2" ||
        fail("selected Julia executable must run Julia >= 1.13 and < 2: $path")
    length(fields) == 2 &&
    isabspath(fields[2]) &&
    isfile(fields[2]) &&
    isexecutable(fields[2]) || fail(
        "selected Julia executable did not report its absolute runtime executable: $path",
    )
    # Pin the managed runtime itself when selection was through juliaup.
    return realpath(fields[2])
end

"""
    shell_quote(value)

Quote a string for use as one POSIX shell argument.
"""
shell_quote(value::AbstractString) = "'" * replace(value, "'" => "'\"'\"'") * "'"

decode_fallback(error::SystemError, path, prefix) = rethrow()
function decode_fallback(error, path, prefix)
    paths = installed_paths(prefix)
    env = merge(Dict(ENV), Dict("LD_LIBRARY_PATH" => paths["library"]))
    out, _, code = Common.run_checked(
        [paths["parser"], "-N", "-R", path]; env, timeout = 10
    )
    code == 0 || fail("installed SPA-JSON parser rejected $path")
    ncodeunits(out) <= MAX_CONFIG_BYTES ||
        fail("decoded deployment configuration exceeds 16 MiB")
    return Common.parse_json(out)
end

validate_links(links) =
    fail("session links must be a list of at most $MAX_SESSION_LINKS declared connections")
function validate_links(links::AbstractVector)
    require(
        length(links) <= MAX_SESSION_LINKS,
        "session links must be a list of at most $MAX_SESSION_LINKS declared connections",
    )
    return nothing
end

validate_session_node_name(name, controlled) =
    fail("session node names must be nonempty and unique: $name")
function validate_session_node_name(name::String, controlled)
    require(
        !isempty(name) && !haskey(controlled, name),
        "session node names must be nonempty and unique: $name",
    )
    return nothing
end

validate_execution_group_name(name, names) =
    fail("execution group name must be nonempty and unique: $name")
function validate_execution_group_name(name::String, names)
    require(
        !isempty(name) && !occursin('\0', name) && !(name in names),
        "execution group name must be nonempty and unique: $name",
    )
    return nothing
end

validate_execution_group_nodes(nodes, name) = fail("execution group has no members: $name")
function validate_execution_group_nodes(nodes::AbstractVector, name)
    require(!isempty(nodes), "execution group has no members: $name")
    return nothing
end

validate_execution_group_member(node, controlled, membership) =
    fail("unknown or duplicate execution group member: $node")
function validate_execution_group_member(node::String, controlled, membership)
    require(
        haskey(controlled, node) && !haskey(membership, node),
        "unknown or duplicate execution group member: $node",
    )
    return nothing
end

validate_session_argv(argv) =
    fail("session-runtime requires pipewireao-rtc -c @RUNTIME@/rtc/rtc.conf")
function validate_session_argv(argv::AbstractVector)
    require(
        length(argv) == 3 &&
            all(valid_argv_argument, argv) &&
            first(argv) == "@PACKAGE@/rtc/bin/pipewireao-rtc" &&
            argv[2] == "-c" &&
            argv[3] == "@RUNTIME@/rtc/rtc.conf",
        "session-runtime requires the packaged pipewireao-rtc launcher -c @RUNTIME@/rtc/rtc.conf",
    )
    return nothing
end

valid_argv_argument(value::String) = !occursin('\0', value)
valid_argv_argument(value) = false

validate_startup_timeout(value) =
    fail("startup-timeout-ms must be an integer in 1000:3600000")
function validate_startup_timeout(value::Integer)
    require(
        1000 <= value <= 3600000, "startup-timeout-ms must be an integer in 1000:3600000"
    )
    return nothing
end

validate_startup_timeout(value::Bool) =
    fail("startup-timeout-ms must be an integer in 1000:3600000")

validate_registered_runtime(runtime) = fail("runtime requires kind=registered and project")
function validate_registered_runtime(runtime::AbstractDict)
    require(
        Set(keys(runtime)) == Set(["kind", "project"]) && runtime["kind"] == "registered",
        "runtime requires kind=registered and project",
    )
    return nothing
end

validate_runtime_project(project) = fail("runtime project must be a relative directory")
function validate_runtime_project(project::String)
    require(
        !isempty(project) && !isabspath(project) && !occursin('\0', project),
        "runtime project must be a relative directory",
    )
    return nothing
end

validate_manifest_dependencies(dependencies) =
    fail("application manifest must contain its dependency closure")
function validate_manifest_dependencies(dependencies::AbstractDict)
    require(
        !isempty(dependencies), "application manifest must contain its dependency closure"
    )
    return nothing
end

validate_direct_dependency(entries, name, uuid) =
    fail("application manifest must resolve direct dependency $name exactly once")
function validate_direct_dependency(entries::AbstractVector, name, uuid)
    require(
        count(entry -> matches_manifest_uuid(entry, uuid), entries) == 1,
        "application manifest must resolve direct dependency $name exactly once",
    )
    return nothing
end

matches_manifest_uuid(entry::AbstractDict, uuid) = get(entry, "uuid", nothing) == uuid
matches_manifest_uuid(entry, uuid) = false

validate_manifest_entries(entries, name) = fail("invalid manifest dependency $name")
function validate_manifest_entries(entries::AbstractVector, name)
    require(!isempty(entries), "invalid manifest dependency $name")
    return nothing
end

validate_manifest_entry(entry, name) = fail("invalid manifest dependency record $name")
function validate_manifest_entry(entry::AbstractDict, name)
    require(
        !haskey(entry, "path") && !haskey(entry, "repo-url") && !haskey(entry, "repo-rev"),
        "application dependencies must resolve through registries",
    )
    return nothing
end

validate_manifest_uuid(uuid, name) = fail("invalid manifest UUID for $name")
function validate_manifest_uuid(uuid::String, name)
    require(
        occursin(r"^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$", uuid),
        "invalid manifest UUID for $name",
    )
    return nothing
end

valid_manifest_tree(value::String) = occursin(r"^[0-9a-f]{40}$", value)
valid_manifest_tree(value) = false
valid_manifest_version(value::String) = tryparse(VersionNumber, value) !== nothing
valid_manifest_version(value) = false

manifest_dependency_names(required::AbstractVector, name) = required
manifest_dependency_names(required::AbstractDict, name) = keys(required)
manifest_dependency_names(required, name) = fail("invalid dependency list for $name")

validate_manifest_candidates(candidates, required, dependency, name) =
    fail("application manifest has an ambiguous dependency of $name")
function validate_manifest_candidates(
    candidates::AbstractVector, required, dependency, name
)
    require(
        manifest_dependency_matches(candidates, required, dependency),
        "application manifest has an ambiguous dependency of $name",
    )
    return nothing
end

manifest_dependency_matches(candidates, required::AbstractDict, dependency) =
    count(
        candidate -> matches_manifest_uuid(candidate, required[dependency]), candidates
    ) == 1
manifest_dependency_matches(candidates, required::AbstractVector, dependency) =
    length(candidates) == 1

validate_process_placement(placement, role) = fail("invalid placement contract for $role")
function validate_process_placement(placement::AbstractDict, role)
    require(
        setdiff(keys(placement), ("isolated-cpus", "cuda-worker-cpu")) ==
        Set(["cpus", "leader-cpu", "rt-priority", "threads", "locked-bytes"]),
        "invalid placement contract for $role",
    )
    return nothing
end

validate_required_threads(threads) = fail("thread requirements must be a bounded list")
function validate_required_threads(threads::AbstractVector)
    require(length(threads) <= 128, "thread requirements must be a bounded list")
    return nothing
end

validate_required_thread(thread) = fail("invalid required thread fields")
function validate_required_thread(thread::AbstractDict)
    require(
        Set(["cpus", "policy", "priority", "count"]) ⊆
        Set(keys(thread)) ⊆
        Set(["cpus", "policy", "priority", "count", "name"]),
        "invalid required thread fields",
    )
    return nothing
end

valid_required_thread_name(value::String) = !isempty(value) && !occursin('\0', value)
valid_required_thread_name(value) = false

validate_deployment_name(name) =
    fail("deployment name must use 1..40 lowercase letters, digits or hyphens")
function validate_deployment_name(name::String)
    require(
        occursin(r"^[a-z0-9][a-z0-9-]{0,39}$", name),
        "deployment name must use 1..40 lowercase letters, digits or hyphens",
    )
    return nothing
end

validate_external_owners(owners) = fail("deployment permits at most eight external owners")
function validate_external_owners(owners::AbstractVector)
    require(
        length(owners) <= MAX_EXTERNAL_OWNERS,
        "deployment permits at most eight external owners",
    )
    return nothing
end

valid_analysis_entries(value::AbstractVector) = length(value) <= 8
valid_analysis_entries(value) = false

valid_source_role(value::String) = !isempty(value)
valid_source_role(value) = false

validate_auxiliary_sources(auxiliary, source_role) = fail(
    "auxiliary-source-owners must uniquely name at most seven owners distinct from the primary source",
)
function validate_auxiliary_sources(auxiliary::AbstractVector, source_role)
    require(
        length(auxiliary) <= MAX_EXTERNAL_OWNERS - 1 &&
            all(valid_source_role, auxiliary) &&
            length(unique(auxiliary)) == length(auxiliary) &&
            !(source_role in auxiliary) &&
            (isempty(auxiliary) || source_role !== nothing),
        "auxiliary-source-owners must uniquely name at most seven owners distinct from the primary source",
    )
    return nothing
end

valid_owner_node_name(value::String) = occursin(r"^[a-zA-Z0-9_.-]{1,128}$", value)
valid_owner_node_name(value) = false

validate_external_owner_role(role, roles) =
    fail("external owner role must be unique and filesystem-safe")
function validate_external_owner_role(role::String, roles)
    require(
        !(role in roles) && occursin(r"^[a-z][a-z0-9-]{0,31}$", role),
        "external owner role must be unique and filesystem-safe",
    )
    return nothing
end

validate_owner_argv(argv) = fail("owner argv must be a nonempty bounded string list")
function validate_owner_argv(argv::AbstractVector)
    require(
        1 <= length(argv) <= 256 && all(valid_argv_argument, argv) && !isempty(argv[1]),
        "owner argv must be a nonempty bounded string list",
    )
    require(
        !any(arg -> occursin(r"\bAOSOwner\s*\.\s*main\b", arg), argv),
        "AOSOwner.main has been retired. Export the simulation for AdaptiveOpticsSimPipeWireHIL and launch it separately.",
    )
    return nothing
end

validate_detector_observation(value::Bool) = nothing
validate_detector_observation(value) = fail("detector-observation must be a Boolean")

validate_client_roles(clients, client_roles) = fail(
    "each owned process and optional analysis require an explicit client configuration"
)
function validate_client_roles(clients::AbstractDict, client_roles)
    require(
        Set(keys(clients)) == client_roles,
        "each owned process and optional analysis require an explicit client configuration",
    )
    return nothing
end

node_owners(mapping) = fail("node-owners must map exact node names to owner roles")
node_owners(mapping::AbstractDict) =
    Dict{String,String}(node_owner_pair(key, role) for (key, role) in mapping)
node_owner_pair(key::String, role::String) = key => role
node_owner_pair(key, role) = fail("node-owners must map exact node names to owner roles")

node_owner_name(item) = fail("node-owners requires declared node.name for every endpoint")
node_owner_name(item::AbstractDict) = node_owner_name_value(get(item, "node.name", nothing))
node_owner_name_value(value::String) = value
node_owner_name_value(value) =
    fail("node-owners requires declared node.name for every endpoint")

collect_core_object!(nodes, item) = nothing
collect_core_object!(nodes, item::AbstractDict) =
    collect_core_object_args!(nodes, get(item, "args", nothing))
collect_core_node!(nodes, properties) = nothing
collect_core_object_args!(nodes, properties) = nothing
collect_core_object_args!(nodes, properties::AbstractDict) =
    collect_core_node!(nodes, get(properties, "node.name", nothing))
collect_core_node!(nodes, name::String) = push!(nodes, name)
collect_core_queue!(nodes, item) = nothing
function collect_core_queue!(nodes, item::AbstractDict)
    get(item, "name", nothing) == "libpipewire-module-queue" || return nothing
    return collect_core_queue_args!(nodes, get(item, "args", nothing))
end
collect_core_queue_args!(nodes, args) = nothing
function collect_core_queue_args!(nodes, args::AbstractDict)
    for key in ("capture.props", "playback.props")
        properties = get(args, key, nothing)
        collect_core_queue_properties!(nodes, properties)
    end
    return nothing
end
collect_core_queue_properties!(nodes, properties) = nothing
collect_core_queue_properties!(nodes, properties::AbstractDict) =
    collect_core_node!(nodes, get(properties, "node.name", nothing))

validate_external_owner!(owner, source_role, auxiliary, roles) =
    fail("external owner fields do not match the deployment contract")
function validate_external_owner!(owner::AbstractDict, source_role, auxiliary, roles)
    if uses_external_stream(owner)
        role = get(owner, "role", nothing)
        require(Set(keys(owner)) == Set(("role", "control-protocol")) &&
                role == source_role && isempty(auxiliary),
                "external stream requires a primary source role without launch or control fields")
        validate_external_owner_role(role, roles)
        push!(roles, role)
        return nothing
    end
    acquisition = uses_acquisition_protocol(owner)
    require(
        acquisition || uses_bootstrap_protocol(owner),
        "ordinary owner requires native bootstrap; regenerate the deployment from its sealed artifacts",
    )
    fields = if acquisition
        Set(["role", "argv", "environment", "control-protocol", "control-node"])
    else
        Set(["role", "argv", "environment", "bootstrap-protocol", "bootstrap-node"])
    end
    if haskey(owner, "stop-signal")
        require(owner["stop-signal"] in ("SIGINT", "SIGTERM"), "invalid owner stop signal")
        push!(fields, "stop-signal")
    end
    if uses_bootstrap_protocol(owner)
        node = get(owner, "bootstrap-node", nothing)
        require(
            valid_owner_node_name(node),
            "native bootstrap requires a bounded exact node name",
        )
    end
    if acquisition
        push!(fields, "instrument")
        require(
            get(owner, "role", nothing) == source_role,
            "native acquisition lifecycle must be the selected source owner",
        )
        require(
            AcquisitionLifecycleCodec.declared_instrument(get(owner, "instrument", nothing)) !== nothing,
            "native acquisition requires a declared instrument ID",
        )
        node = get(owner, "control-node", nothing)
        require(
            valid_owner_node_name(node),
            "native acquisition requires a bounded exact node name",
        )
    end
    if source_role !== nothing && (
        get(owner, "role", nothing) == source_role ||
        get(owner, "role", nothing) in auxiliary
    )
        if get(owner, "role", nothing) in auxiliary
            require(
                uses_source_control_protocol(owner) && uses_bootstrap_protocol(owner),
                "auxiliary source requires native SourceControl and owner bootstrap",
            )
        end
        require(
            acquisition || uses_source_control_protocol(owner),
            "source owner requires a native source control profile",
        )
        acquisition ||
            union!(fields, ["control-protocol", "control-node"])
        if uses_source_control_protocol(owner)
            node = get(owner, "control-node", nothing)
            require(
                valid_owner_node_name(node),
                "native source requires a bounded exact node name",
            )
        end
    end
    require(
        Set(keys(owner)) == fields,
        "external owner fields do not match the deployment contract",
    )
    role = owner["role"]
    validate_external_owner_role(role, roles)
    push!(roles, role)
    argv = owner["argv"]
    validate_owner_argv(argv)
    uses_acquisition_protocol(owner) && validate_acquisition_arguments(owner)
    uses_bootstrap_protocol(owner) && validate_bootstrap_arguments(owner)
    validate_environment(owner["environment"], "owner $role")
    return nothing
end

validate_session_role!(controlled, required, processing, graphs, entries, role) =
    fail("session $role must be a list")
function validate_session_role!(
    controlled, required, processing, graphs, entries::AbstractVector, role
)
    for entry in entries
        validate_session_node!(controlled, required, processing, graphs, entry, role)
    end
    return nothing
end

validate_primed_controls(value) =
    fail("primed-controls must be a list of exact qualified controls")
function validate_primed_controls(value::AbstractVector)
    require(allunique(value), "primed-controls must be unique")
    require(
        all(control -> control isa AbstractString &&
            occursin(r"^[a-zA-Z0-9_.-]{1,128}:closed$", control), value),
        "primed-controls requires exact NODE:closed names",
    )
    return nothing
end

# Ownership and the run-control grant are independent (RTC-DEV-016).
function session_controlled(entry, role)
    name = entry["node.name"]
    ownership = get(entry, "ownership", "runner")
    grant = get(entry, "run-control", nothing)
    require(ownership in ("runner", "external"), "invalid node ownership: $name")
    return if ownership != "external"
        require(grant === nothing, "runner-owned node has an external run-control grant: $name")
        true
    elseif role == "graphs"
        require(
            grant in ("session", "application"),
            "external graph requires an explicit run-control grant: $name",
        )
        grant == "session"
    else
        require(
            grant in (nothing, "application"),
            "external source or sink remains application controlled: $name",
        )
        false
    end
end

has_managed_graphs(session) =
    any(graph -> session_controlled(graph, "graphs"), get(session, "graphs", ()))

const MANAGER_UNIT_KEY = "pipewireao.rtc.manager.unit"

validate_session_node!(controlled, required, processing, graphs, entry, role) =
    fail("session $role entry must be a mapping")
function validate_session_node!(
    controlled, required, processing, graphs, entry::AbstractDict, role
)
    name = get(entry, "node.name", nothing)
    validate_session_node_name(name, controlled)
    if haskey(entry, "primed-controls")
        require(role == "graphs", "primed-controls is only valid for graphs")
        validate_primed_controls(entry["primed-controls"])
    end
    managed = session_controlled(entry, role)
    controlled[name] = managed
    if role == "graphs" && managed
        push!(graphs, name)
        push!(required, name)
        get(entry, "factory", nothing) == "api.ndarray.latest-hold" ||
            push!(processing, name)
    elseif role == "sinks" && managed
        push!(required, name)
    end
    return nothing
end

validate_execution_group_memberships!(
    names, membership, groups, graphs, processing, controlled
) = fail("execution-groups must be a list")
function validate_execution_group_memberships!(
    names, membership, groups::AbstractVector, graphs, processing, controlled
)
    require(
        !isempty(graphs) == !isempty(groups),
        "execution groups require session-controlled graphs and vice versa",
    )
    return ExecutionGroup[
        validate_execution_group!(names, membership, group, processing, controlled) for
        group in groups
    ]
end
validate_execution_group!(names, membership, group, processing, controlled) =
    fail("execution group must be a mapping")
function validate_execution_group!(
    names, membership, group::AbstractDict, processing, controlled
)
    name = get(group, "name", nothing)
    validate_execution_group_name(name, names)
    push!(names, name)
    nodes = get(group, "nodes", nothing)
    validate_execution_group_nodes(nodes, name)
    for node in nodes
        validate_execution_group_member(node, controlled, membership)
        require(
            controlled[node],
            "application-controlled external node cannot belong to execution group: $node",
        )
        membership[node] = name
    end
    members = String[node for node in nodes]
    active = filter(in(processing), members)
    require(
        !isempty(active),
        "execution group contains no session-controlled processing graph: $name",
    )
    return ExecutionGroup(name, members, active)
end

required_thread_cpu_set(cpus::AbstractVector) = Placement.cpu_set(cpus)
required_thread_cpu_set(cpus) = fail("required thread CPUs must be a list")

validate_deployment_artifacts(artifacts, path) =
    fail("deployment artifacts must be a path mapping")
function validate_deployment_artifacts(artifacts::AbstractDict, path)
    package = dirname(path)
    verified = GitExport.verified_paths(package)
    for (name, entry) in artifacts
        relative_asset(package, name)
        require(
            entry === nothing,
            "deployment inventory values must be null: $name",
        )
        require(
            verified === nothing || name in verified,
            "untracked deployment artifact: $name",
        )
    end
    return nothing
end

collect_node_owner_endpoints!(nodes, entries, section) =
    fail("session $section must be a list for node-owners")
function collect_node_owner_endpoints!(nodes, entries::AbstractVector, section)
    fgn = false
    parameters = false
    for item in entries
        push!(nodes, node_owner_name(item))
        fgn |=
            section == "graphs" && get(item, "factory", nothing) == "pipewireao.fgn-native"
        parameters |=
            section == "sources" &&
            get(item, "factory", nothing) == "pipewireao.runtime-parameter"
    end
    return fgn, parameters
end

end

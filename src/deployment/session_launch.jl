"""Activation of an installed RTC session.

MediaSession binds its installation to the current systemd invocation. This module creates
processes and configuration; it never admits a session or issues source/link
operations. The MediaSession module owns those actions.

RTC-owned service names are exclusive per systemd invocation. Separately supervised
core and source services are observed by their exact unit and process identity. A query followed by a stop
cannot be atomic; manual replacement of the same name is outside this workflow.
Observed retained PID, invocation, or cgroup mismatches fence cleanup.
"""
module SessionLaunch

import Clocks
import PipeWireAO_jll

import ..PipeWireAORTC
using SHA: sha256
using Sockets
using UUIDs

export Request, Prepared, prepare!, cleanup_invocation!, main

# Service deployment manipulates cold, heterogeneous configuration trees.
# Keep its compile policy local to deployment, including in the RTC process.
Base.Experimental.@compiler_options compile=min optimize=0

const D = PipeWireAORTC.DeploymentConfiguration
const C = PipeWireAORTC.Common
const S = PipeWireAORTC.SystemdOwners
const N = PipeWireAORTC.ControlClient
const E = PipeWireAORTC.ScienceExport
const P = PipeWireAORTC.Placement
const LEDGER_VERSION = 2
const ADMISSION_UNIT_ENV = "PIPEWIREAORTC_SYSTEMD_UNIT"
const ACTIVATION_ENV = "PIPEWIREAORTC_ACTIVATION_SHA256"
const INSTALLATION_ENV = "PIPEWIREAORTC_INSTALLATION"
const ACTIVATION_FILE = "session-activation.json"
const SITE_PROJECT_ENV = PipeWireAORTC.SiteRuntime.PROJECT_ENV
const SITE_PROJECT_ARGUMENT = "--project=\${" * SITE_PROJECT_ENV * "}"
const SITE_RUNTIME_ENVIRONMENT_FILE = "site-runtime.env"
const SITE_JULIA_LOAD_PATH = "@:@stdlib"

"Reject unsupported private launch-ledger layouts before interpreting or changing them."
validate_ledger(record) = throw(ArgumentError("unsupported launch ledger version"))
function validate_ledger(record::AbstractDict)
    get(record, "version", nothing) === LEDGER_VERSION ||
        throw(ArgumentError("unsupported launch ledger version"))
    return nothing
end

struct LaunchError <: Exception
    message::String
end
Base.showerror(io::IO, error::LaunchError) = print(io, error.message)
fail(message) = throw(LaunchError(message))

site_owner_project(activation) = haskey(activation, "site-runtime") ? activation["project"] : nothing

function site_project_argument_index(argv)
    # Every generated owner supplies its project before the Julia entry.
    entry = findfirst(==("-e"), argv)
    index = findfirst(==(SITE_PROJECT_ARGUMENT), argv)
    entry !== nothing && index !== nothing && 1 < index < entry ||
        fail("installed Julia owner lacks its site project argument")
    return index
end

site_environment_line(::Nothing) = nothing
site_environment_line(site_runtime) = PipeWireAORTC.SiteRuntime.environment_line(site_runtime)

site_julia_bindir(julia) = dirname(realpath(julia))

function site_julia_bindir_matches(env, julia; allow_unset = false)
    settings = filter(startswith("JULIA_BINDIR="), env)
    return (allow_unset && isempty(settings)) || settings == ["JULIA_BINDIR=$(site_julia_bindir(julia))"]
end

function installed_owner_service_unit(role, argv, env, cwd, placement; site_environment, kwargs...)
    site_environment === nothing && return S.owner_service_unit(role, argv, env, cwd, placement; kwargs...)
    haskey(env, SITE_PROJECT_ENV) && fail("installed owner environment cannot override the site project")
    index = site_project_argument_index(argv)
    env["JULIA_BINDIR"] = site_julia_bindir(first(argv))
    unit = S.owner_service_unit(role, argv, env, cwd, placement; expand_environment_at = index, kwargs...)
    return unit * site_environment * "\n"
end

function julia_executable(executable, julia)
    resolved = isfile(executable) ? realpath(executable) : executable
    return resolved == julia || basename(resolved) == "julia" || basename(executable) == "julia"
end

function julia_owner_options(argv; strict = false)
    position = 2
    projects = Int[]
    evaluations = String[]
    startup = String[]
    while position <= length(argv)
        argument = argv[position]
        (argument in ("-", "--", "--module") || startswith(argument, "-m") ||
            startswith(argument, "--module=") || !startswith(argument, "-")) && break
        if startswith(argument, "--project=") || (!strict && argument == "--project")
            push!(projects, position)
        elseif startswith(argument, "--startup-file=")
            push!(startup, argument)
        elseif argument in ("-e", "--eval", "-E", "--print")
            position < length(argv) || return nothing
            position += 1
            push!(evaluations, argv[position])
            if strict
                # Require the declared entry boundary before interpreting any owner's payload.
                get(argv, position + 1, "--") == "--" || return nothing
                break
            end
        elseif !strict && argument in ("-L", "--load", "-J", "--sysimage", "-H", "--home", "--startup-file")
            position < length(argv) || return nothing
            position += 1
        elseif argument in ("-t", "--threads", "-p", "--procs", "-C", "--cpu-target", "--machine-file")
            position < length(argv) || return nothing
            position += 1
        elseif strict && !occursin(
            r"\A(?:-q|-O[0-3]|--(?:history-file|compiled-modules|pkgimages|threads|gcthreads|cpu-target)=.+)\z",
            argument,
        )
            return nothing
        end
        position += 1
    end
    return (; projects, evaluations, startup)
end

function site_owner_project_index(argv)
    options = julia_owner_options(argv; strict = true)
    if options === nothing || length(options.projects) != 1 ||
       options.startup != ["--startup-file=no"]
        return nothing
    end
    return only(options.projects)
end

function uses_application_project(project, sealed_project, cwd)
    (isempty(project) || startswith(project, '@')) && return false
    project = joinpath(cwd, project)
    if basename(project) == "Project.toml" && isfile(project)
        project = dirname(realpath(project))
    end
    return project == sealed_project || (isdir(project) && realpath(project) == sealed_project)
end

function bind_owner_project!(argv, env, sealed_project, site_project, julia, cwd)
    julia_executable(first(argv), julia) || return nothing
    options = julia_owner_options(argv)
    (options === nothing || isempty(options.projects)) && return nothing
    project_index = last(options.projects)
    argument = argv[project_index]
    startswith(argument, "--project=") || return nothing
    uses_application_project(argument[11:end], sealed_project, cwd) || return nothing
    site_owner_project_index(argv) == project_index || fail(
        "site Julia owner requires one --project option and --startup-file=no without custom loader options",
    )
    argv[1] = julia
    argv[project_index] = "--project=" * site_project
    env["JULIA_LOAD_PATH"] = SITE_JULIA_LOAD_PATH
    env["JULIA_BINDIR"] = site_julia_bindir(julia)
    return nothing
end

include("external_services.jl")
include("persistent_graphs.jl")

struct Request
    package::String
    prefix::String
    unit::String
    launcher::String
    runtime_root::String
    function Request(
        package::AbstractString,
        prefix::AbstractString,
        unit::AbstractString,
        launcher::AbstractString,
        runtime_root::AbstractString,
    )
        paths = (package, prefix, launcher, runtime_root)
        all(isabspath, paths) ||
            fail("package, prefix, launcher and runtime root must be absolute")
        all(value -> !occursin(r"[\n\r\0;]", value), paths) || fail("invalid launch path")
        occursin(r"^[A-Za-z0-9_.@-]+\.service$", unit) || fail("invalid RTC unit name")
        new(
            String(package),
            String(prefix),
            String(unit),
            String(launcher),
            String(runtime_root),
        )
    end
end

struct Prepared
    invocation::String
    runtime::String
    remote::String
    config::String
    owners::Dict{String,Any}
end

function cleanup_hook_valid(
    value::AbstractString, request::Request, source_role::AbstractString
)
    prefix =
        "{ path=" *
        request.launcher *
        " ; argv[]=" *
        request.launcher *
        " cleanup --invocation \${INVOCATION_ID} --runtime-root " *
        request.runtime_root *
        " --source-role " *
        source_role *
        " ; ignore_errors=no ; "
    startswith(value, prefix) || return false
    suffix = chopprefix(value, prefix)
    occursin(
        r"^start_time=[^;{}]* ; stop_time=[^;{}]* ; pid=[0-9]+ ; code=[^;{}]* ; status=[^;{}]* \}$",
        suffix,
    )
end

function shutdown_hook_valid(commands::Vector{S.ExecCommand}, argv::Vector{String})
    length(commands) == 1 || return false
    command = only(commands)
    return !command.ignore_failure && command.path == first(argv) && command.argv == argv
end

function direct_retirement_hook_valid(commands, request::Request)
    argv = [request.launcher, "retire-direct", "--unit", request.unit,
            "--runtime-root", request.runtime_root]
    return shutdown_hook_valid(commands, argv)
end

function stop_hook_argv(request::Request; direct = false, cooperative = false)
    cooperative && return [request.launcher, "request-stop", "--runtime-root", request.runtime_root]
    argv = [request.launcher, "stop", "--unit", request.unit, "--runtime-root", request.runtime_root]
    direct && push!(argv, "--direct")
    return argv
end

function stop_hook_valid(commands::Vector{S.ExecCommand}, request::Request; direct = false, cooperative = false)
    return shutdown_hook_valid(commands, stop_hook_argv(request; direct, cooperative))
end

function stop_hook_valid(value::AbstractString, request::Request; direct = false, cooperative = false)
    prefix =
        "{ path=" *
        request.launcher *
        " ; argv[]=" *
        join(stop_hook_argv(request; direct, cooperative), " ") * " ; ignore_errors=no ; "
    startswith(value, prefix) || return false
    suffix = chopprefix(value, prefix)
    occursin(
        r"^start_time=[^;{}]* ; stop_time=[^;{}]* ; pid=[0-9]+ ; code=[^;{}]* ; status=[^;{}]* \}$",
        suffix,
    )
end

const LIFETIME_PROPERTIES = "Type,NotifyAccess,Restart,KillMode"

function session_lifetime_valid(values; allow_exec = false)
    notify = values["Type"] == "notify" && values["NotifyAccess"] == "main"
    historical = allow_exec && values["Type"] == "exec" && values["NotifyAccess"] == "none"
    return (notify || historical) &&
           values["Restart"] == "no" &&
           values["KillMode"] == "control-group"
end

function preparation_identity(request::Request, source_role::AbstractString; main = false)
    values = S.properties(
        request.unit;
        extra = "ControlPID,ExecStop,ExecStopPost,InactiveExitTimestampMonotonic," *
                LIFETIME_PROPERTIES,
    )
    values["LoadState"] == "loaded" && values["ActiveState"] == "activating" ||
        fail("RTC unit is not in start preparation")
    property = main ? "MainPID" : "ControlPID"
    tryparse(Int, values[property]) == getpid() || fail("launcher is not the unit $property")
    invocation = S.valid_invocation(values["InvocationID"])
    S.valid_invocation(get(ENV, "INVOCATION_ID", "")) == invocation ||
        fail("launcher invocation environment differs from systemd")
    group = values["ControlGroup"]
    observed = S.proc_cgroup(getpid())
    startswith(group, "/") &&
    group != "/" &&
    (observed == group || startswith(observed, group * "/")) ||
        fail("launcher is outside the RTC unit cgroup")
    session_lifetime_valid(values) || fail("RTC unit has unexpected lifetime policy")
    cleanup_hook_valid(values["ExecStopPost"], request, source_role) ||
        fail("RTC unit lacks its exact emergency cleanup hook")
    (stop_hook_valid(values["ExecStop"], request; cooperative = true) ||
     stop_hook_valid(values["ExecStop"], request)) ||
        fail("RTC unit lacks its exact stop hook")
    return S.Coordinator(request.unit, invocation, group, request.launcher),
        values["InactiveExitTimestampMonotonic"]
end

function launch_record!(runtime, record)
    validate_ledger(record)
    C.write_json(joinpath(runtime, "launch.json"), record; atomic = true)
end

function private_remote_environment(env, runtime, bindings)
    for (key, value) in (
        "PIPEWIREAO_RUNTIME_DIR" => runtime,
        "PIPEWIRE_RUNTIME_DIR" => runtime,
        "PIPEWIREAO_REMOTE" => bindings["REMOTE"],
        "PIPEWIRE_REMOTE" => bindings["REMOTE"],
    )
        get(env, key, nothing) == value ||
            fail("owner environment overrides private remote binding $key")
    end
    return env
end

function owner_environment(paths, spec, bindings, runtime, role; ambient = ENV)
    env = Dict{String,String}(ambient)
    for key in (
        "NOTIFY_SOCKET", "INVOCATION_ID", "JOURNAL_STREAM", "SYSTEMD_EXEC_PID",
        EXTERNAL_SERVICE_ENV..., GRAPH_MANIFEST_ENV, ADMISSION_UNIT_ENV, ACTIVATION_ENV,
        INSTALLATION_ENV,
    )
        delete!(env, key)
    end
    if haskey(ambient, ACTIVATION_ENV)
        # These select the session launcher, never its graph or source runtime.
        delete!(env, "PIPEWIREAORTC_JULIA")
        delete!(env, "PIPEWIREAORTC_PROJECT")
    end
    merge!(
        env,
        Dict(
            "LD_LIBRARY_PATH" => paths["library"],
            "PIPEWIREAO_RUNTIME_DIR" => runtime,
            "PIPEWIRE_RUNTIME_DIR" => runtime,
            "PIPEWIREAO_CONFIG_DIR" => joinpath(runtime, role),
            "PIPEWIREAO_MODULE_DIR" => paths["modules"],
            "PIPEWIREAO_SPA_PLUGIN_DIR" => paths["spa"],
            "PIPEWIREAO_FITS_PLUGIN" => joinpath(paths["spa"], "fits/libspa-fits.so"),
            "PIPEWIREAO_DISCARD_PLUGIN" =>
                joinpath(paths["spa"], "discard/libspa-pipewireao-discard.so"),
            "PIPEWIREAO_REMOTE" => bindings["REMOTE"],
            "PIPEWIRE_REMOTE" => bindings["REMOTE"],
        ),
    )
    for (key, value) in spec["environment"]
        env[key] = D.substitute(value, bindings)
    end
    private_remote_environment(env, runtime, bindings)
    if !isempty(spec["owners"])
        env["JULIA_DEPOT_PATH"] =
            joinpath(runtime, "julia-depot") *
            ":" *
            get(ambient, "JULIA_DEPOT_PATH", joinpath(homedir(), ".julia") * ":")
    end
    return env
end

function graph_templates(package)
    directory = joinpath(package, "graphs")
    return isdir(directory) ? filter(name -> endswith(name, ".conf.in"), readdir(directory)) : String[]
end

function render_inputs!(request, spec, bindings, runtime; graphs = graph_templates(request.package))
    rendered = Dict{String,String}()
    function configuration(relative)
        return get!(rendered, relative) do
            source = D.relative_asset(request.package, relative)
            D.substitute(read(source, String), bindings; quoted = true)
        end
    end
    for role in keys(spec["placement"])
        directory = joinpath(runtime, role)
        mkdir(directory; mode = 0o700)
        write(joinpath(directory, "client.conf"), configuration(spec["client"][role]))
        write(joinpath(directory, "daemon.conf"), configuration(spec["core"]))
        write(joinpath(directory, "session.conf"), configuration(spec["session"]))
    end
    for name in graphs
        write(joinpath(runtime, name[1:(end-3)]), configuration(joinpath("graphs", name)))
    end
    return D.decode(joinpath(runtime, "core", "session.conf"), request.prefix)
end

function prepare_julia_overlay!(request, paths, spec, runtime)
    isempty(spec["owners"]) && return nothing
    realpath(request.prefix) == realpath(PipeWireAO_jll.artifact_dir) &&
        return nothing
    overlay = joinpath(runtime, "native-prefix")
    mkdir(overlay; mode = 0o700)
    symlink(paths["library"], joinpath(overlay, "lib"))
    for name in ("bin", "share", "etc", "include")
        path = joinpath(request.prefix, name)
        ispath(path) && symlink(realpath(path), joinpath(overlay, name))
    end
    artifacts = joinpath(runtime, "julia-depot", "artifacts")
    mkpath(artifacts)
    write(
        joinpath(artifacts, "Overrides.toml"),
        "[cde84cf6-9a21-5ce0-b5e3-1526e778c30b]\nPipeWireAO = " *
        String(C.JSON.json(overlay)) *
        "\n",
    )
    return nothing
end

function parameter_owner!(request, spec, session, declared_links, bindings, runtime; project = nothing)
    sources = filter(
        source -> get(source, "factory", nothing) == "pipewireao.runtime-parameter",
        session["sources"],
    )
    isempty(sources) && return nothing
    any(owner -> owner["role"] == "parameters", spec["owners"]) &&
        fail("parameter transport role conflicts with a declared owner")
    config = write_parameter_config!(joinpath(runtime, "parameters"), request.package,
        spec, session, declared_links, bindings, sources)
    executable = realpath(Base.julia_cmd().exec[1])
    isfile(executable) && Sys.isexecutable(executable) ||
        fail("Current Julia runtime is unavailable for parameter transport")
    environment = project === nothing ? D.application_environment(spec, request.package) : project
    entry = [
        "--project=" * environment,
        "-e",
        "using PipeWireAORTC; PipeWireAORTC.ParameterSource.main(ARGS)",
        "--",
    ]
    bootstrap = "pipewireao.rtc.bootstrap.parameters"
    control = "pipewireao.rtc.parameters." * spec["name"]
    bindings["BOOTSTRAP_INSTANCE_PARAMETERS"] = string(N.next_instance())
    bindings["PARAMETER_OWNER_INSTANCE"] = string(N.next_instance())
    return Dict{String,Any}(
        "role" => "parameters",
        "bootstrap-node" => bootstrap,
        "bootstrap-protocol" => "pipewireao.rtc.owner-bootstrap/1",
        "control-node" => control,
        "control-protocol" => "pipewireao.rtc.parameter-source/1",
        "control-instance" => bindings["PARAMETER_OWNER_INSTANCE"],
        "environment" => Dict("OPENBLAS_NUM_THREADS" => "1"),
        "argv" => [
            executable,
            "--startup-file=no",
            "--threads=2,0",
            entry...,
            "--config",
            config,
            "--remote",
            joinpath(runtime, bindings["REMOTE"]),
            "--bootstrap-node",
            bootstrap,
            "--bootstrap-instance",
            bindings["BOOTSTRAP_INSTANCE_PARAMETERS"],
            "--control-node",
            control,
            "--control-instance",
            bindings["PARAMETER_OWNER_INSTANCE"],
        ],
    )
end

function write_parameter_config!(directory, package, spec, session, declared_links, bindings, sources)
    mkdir(directory; mode = 0o700)
    client = D.relative_asset(package, spec["client"]["rtc"])
    write(
        joinpath(directory, "client.conf"),
        D.substitute(read(client, String), bindings; quoted = true),
    )
    declarations = Any[]
    for source in sources
        ports = source["ports"]
        length(ports) == 1 || fail("parameter source must have exactly one declared output")
        port = only(ports)
        get(port, "parameter", false) === true &&
        port["direction"] == "output" &&
        port["name"] == "output_1" &&
        port["element-type"] == "F32_LE" || fail("unsupported parameter source contract")
        address = D.PortAddress(source["node.name"], port["name"])
        links = filter(link -> link.output == address, declared_links)
        length(links) == 1 || fail("parameter source needs one exact declared destination")
        target = only(links).input
        graphs = filter(graph -> graph["node.name"] == target.node, session["graphs"])
        length(graphs) == 1 || fail("parameter destination graph is undeclared")
        inputs = filter(
            input -> input["name"] == target.port && input["direction"] == "input",
            only(graphs)["ports"],
        )
        length(inputs) == 1 || fail("parameter destination port is undeclared")
        input = only(inputs)
        get(input, "parameter", false) === true && all(
            key -> get(input, key, nothing) == get(port, key, nothing),
            ("element-type", "shape", "schema"),
        ) || fail("parameter contracts differ")
        layout = get(port, "layout", "ROW_MAJOR")
        layout in ("ROW_MAJOR", "COLUMN_MAJOR") && get(input, "layout", layout) == layout ||
            fail("parameter layouts differ")
        row = Dict{String,Any}(
            "node_name" => source["node.name"],
            "graph" => target.node,
            "inlet" => target.port,
            "shape" => port["shape"],
            "element_type" => "F32_LE",
            "schema" => get(port, "schema", ""),
            "layout" => layout == "ROW_MAJOR" ? "row-major" : "column-major",
        )
        initial = get(get(session, "parameters", Dict()), string(target), nothing)
        if initial !== nothing
            _initial_parameter_binding(initial)
            value = get(spec["environment"], initial, nothing)
            _initial_parameter_value(value)
            row["initial_payload_path"] = D.substitute(value, bindings)
        end
        push!(declarations, row)
    end
    config = joinpath(directory, "sources.json")
    C.write_json(config, Dict("version" => 1, "sources" => declarations))
    chmod(config, 0o600)
    return config
end

include("installed_parameters.jl")

_initial_parameter_binding(initial) =
    fail("initial parameter must name a declared artifact binding")
_initial_parameter_binding(initial::String) =
    startswith(initial, "PIPEWIREAO_RTC_PARAMETER_") ||
    fail("initial parameter must name a declared artifact binding")
_initial_parameter_value(value) = fail("initial parameter artifact binding is absent")
_initial_parameter_value(::String) = nothing
_core_socket_failure(error) = throw(error)
_core_socket_failure(::Union{Base.IOError,Base.SystemError}) = nothing
_fgn_graphs(graphs) = fail("session graphs must be a list")
_fgn_graphs(graphs::AbstractVector) =
    filter(graph -> get(graph, "factory", nothing) == "pipewireao.fgn-native", graphs)
fgn_binding(value, field) = fail("FGN graph $field must use a declared environment binding")
function fgn_binding(value::String, field)
    binding = match(r"^\$\{([A-Z][A-Z0-9_]*)\}\z", value)
    isnothing(binding) && fail("FGN graph $field must use a declared environment binding")
    return only(binding.captures)
end
_fgn_node_name(name) = fail("FGN graph node differs from its rendered host module")
_fgn_node_name(::String) = nothing
_source_owner(role, spec) = fail("RTC session requires a declared source owner")
_source_owner(role::String, spec) =
    any(owner -> owner["role"] == role, spec["owners"]) ||
    fail("RTC session requires a declared source owner")
_rendered_session_configuration(config, runtime) =
    fail("session generator did not return a private invocation configuration")
_rendered_session_configuration(config::AbstractString, runtime) =
    isabspath(config) &&
    isfile(config) &&
    startswith(realpath(config), realpath(runtime) * "/") ||
    fail("session generator did not return a private invocation configuration")
_unretained_launch_outcome(
    item, unit, deadline; clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock()
) = nothing
function _unretained_launch_outcome(
    item::AbstractDict,
    unit,
    deadline;
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
)
    if get(item, "state", "") in ("launching", "uncertain") &&
        S.properties(unit; deadline, clock)["LoadState"] == "not-found"
        fail("owner launch outcome remains uncertain for $unit")
    end
    return nothing
end
_session_renderer(renderer) = fail("RTC session renderer is unavailable")
_session_renderer(::Function) = nothing

function reserve_owner!(coordinator, role, placement, record)
    validate_ledger(record)
    service = S.Service(coordinator, role)
    haskey(record["owners"], role) && fail("duplicate owner role $role")
    record["owners"][role] = merge(
        S.record(service),
        Dict{String,Any}("role" => role, "placement" => deepcopy(placement)),
    )
    return service
end

function wait_core!(
    service,
    socket;
    seconds = 15,
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
)
    previous = Clocks.time_nanos(clock)
    deadline = Base.checked_add(previous, S.duration_ns(seconds))
    while true
        current = Clocks.time_nanos(clock)
        current >= previous || fail("private core wait clock regressed")
        previous = current
        current < deadline || break
        S.alive(service) || fail("private core exited before its socket was available")
        if ispath(socket)
            try
                close(Sockets.connect(socket))
                return nothing
            catch error
                _core_socket_failure(error)
            end
        end
        sleep(0.05)
    end
    fail("private core socket did not become available")
end

function fgn_graphs(session)
    graphs = get(session, "graphs", Any[])
    return _fgn_graphs(graphs)
end

graph_rate(value) = fail("FGN graph.rate must be a positive fraction N/D")
function graph_rate(value::AbstractString)
    parts = split(value, '/')
    length(parts) == 2 && all(p -> occursin(r"\A[0-9]+\z", p), parts) ||
        return graph_rate(nothing)
    num, denom = tryparse.(UInt32, parts)
    (isnothing(num) || iszero(num) || isnothing(denom) || iszero(denom)) &&
        return graph_rate(nothing)
    rate = num // denom
    return string(numerator(rate), '/', denominator(rate))
end

function graph_arguments(graph, env, runtime, prefix, deployment_environment)
    get(graph, "module", nothing) == "libpipewire-module-ndarray-filter-chain" ||
        fail("FGN host requires the maintained ndarray filter-chain module")
    config = fgn_binding(get(graph, "config.path", nothing), "configuration")
    path = get(env, config, "")
    isfile(path) && startswith(realpath(path), realpath(runtime) * "/") ||
        fail("FGN graph configuration is not a rendered invocation asset")
    args = D.decode(path, prefix)
    get(args, "node.name", nothing) == get(graph, "node.name", nothing) ||
        fail("FGN graph node differs from its rendered host module")
    _fgn_node_name(get(graph, "node.name", nothing))
    if haskey(graph, "graph.rate")
        rate = graph_rate(graph["graph.rate"])
        haskey(args, "graph.rate") && graph_rate(args["graph.rate"]) != rate &&
            fail("FGN graph.rate conflicts with its rendered host module")
        args["graph.rate"] = rate
    end
    if haskey(graph, "plugin.path")
        key = fgn_binding(graph["plugin.path"], "plugin.path")
        haskey(deployment_environment, key) ||
            fail("FGN plugin.path binding $key is missing from the deployment environment")
        plugin = get(env, key, "")
        isabspath(plugin) && isfile(plugin) ||
            fail("FGN plugin.path must resolve to an installed plugin file")
        body = get(args, "filter.graph", nothing)
        body isa AbstractDict || fail("FGN plugin.path requires a filter.graph")
        nodes = get(body, "nodes", nothing)
        nodes isa AbstractVector || fail("FGN filter.graph requires a nodes array")
        for node in nodes
            node isa AbstractDict && get(node, "type", "ndarray") == "ndarray" ||
                fail("FGN filter.graph requires ndarray nodes")
            get!(node, "plugin", plugin)
        end
    end
    return args
end

function render_fgn_host!(request, spec, session, env, runtime)
    graphs = fgn_graphs(session)
    isempty(graphs) && return String[]
    host = joinpath(runtime, "fgn")
    mkdir(host; mode = 0o700)
    template = D.relative_asset(request.package, spec["client"]["rtc"])
    config = D.decode(template, request.prefix)
    context = config["context.properties"]
    context["core.daemon"] = false
    for graph in graphs
        push!(
            config["context.modules"],
            Dict(
                "name" => graph["module"],
                "args" => graph_arguments(
                    graph, env, runtime, request.prefix, spec["environment"]
                ),
            ),
        )
    end
    E.write_spa_config(joinpath(host, "client-host.conf"), config)
    names = String[graph["node.name"] for graph in graphs]
    length(unique(names)) == length(names) || fail("FGN graph names must be unique")
    return names
end

# Session-only variables must not reach graph or source owners. If a value
# differs, apply it at process entry so native libraries and Julia see it too.
function apply_session_environment!(values, declared, binding)
    reexec = any(get(ENV, key, nothing) != values[key] for key in keys(declared))
    merge!(ENV, values)
    if reexec
        delete!(ENV, ACTIVATION_ENV)
        Base.systemerror("exec installed RTC", ccall(:execv, Cint, (Cstring, Ptr{Cstring}),
            binding["julia"], binding["argv"]) == -1)
    end
    return nothing
end

function atomic_environment(path, values)
    temporary, io = mktemp(dirname(path); cleanup = false)
    try
        chmod(temporary, 0o600)
        for key in sort!(collect(keys(values)))
            occursin(r"^[A-Za-z_][A-Za-z0-9_]*$", key) ||
                fail("invalid RTC environment key")
            value = values[key]
            !occursin(r"[\n\r\0]", value) || fail("invalid RTC environment path")
            escaped = replace(value, "\\" => "\\\\", "\"" => "\\\"")
            write(io, key, "=\"", escaped, "\"\n")
        end
        close(io)
        mv(temporary, path; force = true)
    finally
        isopen(io) && close(io)
        ispath(temporary) && rm(temporary)
    end
    return path
end

"""
    prepare!(request; render!, validate_profile=Returns(nothing))

Prepare a fresh systemd invocation. Run `validate_profile` on the
validated deployment spec before contacting systemd or changing the runtime
directory. The `render!` callback writes standard RTC SPA-JSON and returns
its absolute path. It receives the same deployment spec, decoded rendered
session, resolved bindings, exact owner records, and invocation runtime.
It must not release the source or realize links.
"""
function prepare!(
    request::Request; render!::Function, validate_profile::Function = Returns(nothing),
    activation = nothing,
)
    package = realpath(request.package)
    prefix = realpath(request.prefix)
    main = activation !== nothing
    spec = main ? activation["profile"] : D.profile(joinpath(package, "deployment.conf"), prefix)
    project = main ? String(activation["project"]) : D.application_environment(spec, package)
    site_project = main ? site_owner_project(activation) : nothing
    sealed_project = site_project === nothing ? nothing : realpath(joinpath(package, spec["runtime"]["project"]))
    validate_profile(spec)
    spec["cpu-latency-us"] === nothing || fail(
        "RTC session does not yet retain a CPU DMA latency lease; cpu-latency-us must be null",
    )
    source_role = get(spec, "source-owner", nothing)
    _source_owner(source_role, spec)
    source = only(filter(owner -> owner["role"] == source_role, spec["owners"]))
    external = external_services()
    external === nothing && D.uses_external_stream(source) &&
        fail("external stream requires independent core and source service bindings")
    external === nothing || external_source!(spec, source)
    coordinator, _ = preparation_identity(request, source_role; main)
    invocation = coordinator.invocation
    root = request.runtime_root
    isdir(root) && !islink(root) || fail("private runtime root is unavailable")
    stat(root).uid == ccall(:getuid, Cuint, ()) && (stat(root).mode & 0o777) == 0o700 ||
        fail("private runtime root must be owned with mode 0700")
    locator = joinpath(root, "current.env")
    ispath(locator) && rm(locator) # A stale ExecStart environment cannot be reused.
    runtime = joinpath(root, invocation)
    mkdir(runtime; mode = 0o700) # Never reuse a previous invocation directory.
    chmod(runtime, 0o700)
    record = Dict{String,Any}(
        "version" => LEDGER_VERSION,
        "phase" => "preparing",
        "name" => spec["name"],
        "unit" => request.unit,
        "invocation" => invocation,
        "source_role" => source_role,
        "runtime" => runtime,
        "owners" => Dict{String,Any}(),
        "error" => nothing,
    )
    persistent = retain_persistent_graphs!(package, prefix, spec, external, coordinator, record; site_project)
    persistent_services = persistent.services
    remote_name = external === nothing ? "rtc-" * invocation[1:12] : N.private_remote(external.socket)
    remote = joinpath(runtime, remote_name)
    ncodeunits(remote) <= 100 ||
        fail("private core socket path exceeds the Unix socket bound")
    session_uuid = string(uuid4())
    bindings = Dict{String,String}(
        "PACKAGE" => package,
        "PREFIX" => prefix,
        "RUNTIME" => runtime,
        "REMOTE" => remote_name,
        "INSTANCE" => invocation,
        "SESSION_UUID" => session_uuid,
        "ADMISSION_CONTROLLER_INSTANCE" => string(N.next_instance()),
        "SESSION_CONTROL_INSTANCE" => string(N.next_instance()),
        "SESSION_CONTROLLER_INSTANCE" => string(N.next_instance()),
    )
    for owner in spec["owners"]
        D.uses_bootstrap_protocol(owner) || continue
        role = owner["role"]
        service = get(persistent_services, role, nothing)
        bindings[D.bootstrap_instance_key(role)] = service === nothing ?
            string(N.next_instance()) : graph_bootstrap_instance(service.invocation)
    end
    if any(D.uses_heart_protocol, spec["owners"])
        heart = only(filter(D.uses_heart_protocol, spec["owners"]))
        bindings["HEART_OWNER_NODE"] = heart["control-node"]
        bindings["HEART_OWNER_INSTANCE"] = string(N.next_instance())
    end
    D.uses_acquisition_protocol(source) &&
        (bindings["SOURCE_OWNER_INSTANCE"] = string(N.next_instance()))
    paths = main ? activation["paths"] : D.installed_paths(prefix)
    graphs = main ? activation["graph-templates"] : graph_templates(package)
    session = render_inputs!(request, spec, bindings, runtime; graphs)
    declared_links = D.session_links(session)
    parameters = parameter_owner!(request, spec, session, declared_links, bindings, runtime; project)
    if parameters !== nothing
        push!(spec["owners"], parameters)
        spec["placement"]["parameters"] = deepcopy(spec["placement"]["session"])
        contract = spec["placement"]["parameters"]
        push!(
            contract["threads"],
            Dict(
                "cpus" => [contract["leader-cpu"]],
                "policy" => "other",
                "priority" => 0,
                "name" => "rtc-bootstrap",
                "count" => 1,
            ),
        )
    end
    !isempty(fgn_graphs(session)) &&
        any(owner -> owner["role"] == "fgn", spec["owners"]) &&
        fail("FGN host role conflicts with a declared external owner")
    prepare_julia_overlay!(request, paths, spec, runtime)
    merge!(record, Dict(
        "session_uuid" => session_uuid,
        "session_control_instance" => parse(Int64, bindings["SESSION_CONTROL_INSTANCE"]),
        "session_controller_instance" =>
            parse(Int64, bindings["SESSION_CONTROLLER_INSTANCE"]),
        "admission_controller_instance" =>
            parse(Int64, bindings["ADMISSION_CONTROLLER_INSTANCE"]),
        "remote" => remote,
        "session_executable" => D.session_executable(spec, package, prefix),
    ))
    launch_record!(runtime, record)
    try
        contracts = [contract for (role, contract) in spec["placement"]
                     if !(haskey(persistent_services, role) ||
                          (external !== nothing && role in ("core", source_role)))]
        priority = maximum(contract["rt-priority"] for contract in contracts)
        locked = maximum(contract["locked-bytes"] for contract in contracts)
        record["credentials"] = P.credentials(priority, locked, spec["cpu-latency-us"])
        launch_record!(runtime, record)
        services = Dict{String,S.Service}()
        if external === nothing
            services["core"] = reserve_owner!(coordinator, "core", spec["placement"]["core"], record)
        else
            services["core"] = record_external_service!(coordinator, record, "core", external.core, spec["placement"]["core"])
        end
        owner_records = record["owners"]
        for owner in spec["owners"]
            role = owner["role"]
            services[role] = if external !== nothing && role == source_role
                record_external_service!(coordinator, record, role, external.source, spec["placement"][role])
            elseif haskey(persistent_services, role)
                service = record_external_service!(record, persistent_services[role], spec["placement"][role])
                owner_records[role]["persistent"] = true
                service
            else
                reserve_owner!(coordinator, role, spec["placement"][role], record)
            end
            control_instance = if D.uses_heart_protocol(owner)
                bindings["HEART_OWNER_INSTANCE"]
            elseif D.uses_acquisition_protocol(owner)
                bindings["SOURCE_OWNER_INSTANCE"]
            else
                get(owner, "control-instance", nothing)
            end
            merge!(
                owner_records[role],
                Dict{String,Any}(
                    "bootstrap-node" => get(owner, "bootstrap-node", nothing),
                    "bootstrap-instance" =>
                        get(bindings, D.bootstrap_instance_key(role), nothing),
                    "control-node" => get(owner, "control-node", nothing),
                    "control-protocol" => get(owner, "control-protocol", nothing),
                    "control-instance" => control_instance,
                ),
            )
        end
        host_env = owner_environment(paths, spec, bindings, runtime, "fgn")
        fgn_nodes = render_fgn_host!(request, spec, session, host_env, runtime)
        if !isempty(fgn_nodes)
            services["fgn"] = reserve_owner!(
                coordinator, "fgn", spec["placement"]["rtc"], record
            )
            owner_records["fgn"]["graph-nodes"] = fgn_nodes
        end
        record["cohort_unit"] = S.cohort_name(invocation)
        record["unit_files"] = Dict{String,Any}()
        launch_record!(runtime, record) # Complete role/name intent before any process starts.
        core = services["core"]
        if external === nothing
            core_env = owner_environment(paths, spec, bindings, runtime, "core")
            S.install_fragment!(
                core.unit,
                S.service_unit(
                    core,
                    [paths["daemon"], "-c", "daemon.conf"],
                    core_env,
                    joinpath(runtime, "core"),
                    spec["placement"]["core"],
                ),
                runtime,
                record,
            )
            S.reload_fragments!(record)
            S.start_services!([core], core.unit, runtime, record)
        end
        wait_core!(core, remote)
        if external !== nothing
            client_env = owner_environment(paths, spec, bindings, runtime, "rtc")
            verify_external_core(request.prefix, remote, S.pid(core), client_env)
        end

        # The optional optical startup image has its own install-time Manifest.
        # It can supplement only the release against which it was built.
        use_optical_image = external === nothing &&
            (site_project === nothing || site_project == activation["installed-site-project"])
        hil_startup = use_optical_image ? PipeWireAORTC.HILStartup.interface(project) : nothing
        function install_owner!(owner)
            role = owner["role"]
            env = owner_environment(paths, spec, bindings, runtime, role)
            if !haskey(spec["environment"], "CUDA_CACHE_PATH")
                env["CUDA_CACHE_PATH"] = joinpath(request.runtime_root, "cuda-cache")
            end
            for (key, value) in owner["environment"]
                env[key] = D.substitute(value, bindings)
            end
            private_remote_environment(env, runtime, bindings)
            argv = [D.substitute(arg, bindings) for arg in owner["argv"]]
            directory = joinpath(runtime, role)
            site_project === nothing || bind_owner_project!(
                argv, env, sealed_project, site_project, activation["julia"], directory,
            )
            PipeWireAORTC.HILStartup.configure_owner!(hil_startup, argv, env, package, owner)
            PipeWireAORTC.GraphStartup.configure_owner!(argv, package, owner)
            S.install_fragment!(
                services[role].unit,
                S.service_unit(
                    services[role],
                    argv,
                    env,
                    directory,
                    spec["placement"][role];
                    after = [core.unit],
                    stop_signal = get(owner, "stop-signal", "SIGTERM"),
                ),
                runtime,
                record,
            )
        end
        # HEART's source command needs the real controller PID. Keep this
        # necessary stage; ordinary FGN/FilterGraphPipeWire owners start together below.
        staged_roles = Set(["core"])
        external === nothing || push!(staged_roles, source_role)
        union!(staged_roles, keys(persistent_services))
        for owner in filter(D.uses_heart_protocol, spec["owners"])
            install_owner!(owner)
            service = services[owner["role"]]
            S.reload_fragments!(record)
            S.start_services!([service], service.unit, runtime, record)
            bindings["HEART_OWNER_PID"] = string(S.pid(service))
            push!(staged_roles, owner["role"])
        end
        for owner in spec["owners"]
            owner["role"] in staged_roles || install_owner!(owner)
        end
        if !isempty(fgn_nodes)
            host = services["fgn"]
            S.install_fragment!(
                host.unit,
                S.service_unit(
                    host,
                    [paths["daemon"], "-c", "client-host.conf"],
                    host_env,
                    joinpath(runtime, "fgn"),
                    spec["placement"]["rtc"];
                    after = [core.unit],
                ),
                runtime,
                record,
            )
        end
        cohort = [
            services[role] for
            role in sort!(collect(keys(services))) if !(role in staged_roles)
        ]
        S.verify!(core)
        if !isempty(cohort)
            S.install_fragment!(
                record["cohort_unit"],
                S.cohort_unit(invocation, [service.unit for service in cohort]),
                runtime,
                record,
            )
            S.reload_fragments!(record)
            S.start_services!(cohort, record["cohort_unit"], runtime, record)
        end
        config = render!(
            spec, session, bindings, deepcopy(owner_records), runtime; links = declared_links
        )
        _rendered_session_configuration(config, runtime)
        generated = D.decode(String(config), prefix)
        all(
            haskey(generated, key) for
            key in ("context.properties", "context.modules", "pipewireao.session")
        ) || fail("session generator did not emit a standard RTC SPA-JSON configuration")
        any(startswith(key, "wireplumber.") for key in keys(generated)) &&
            fail("session generator emitted retired WirePlumber configuration")
        get(generated["context.properties"], "remote.name", nothing) == remote ||
            fail("RTC configuration targets a different private core")
        final_coordinator, started_us = preparation_identity(request, source_role; main)
        final_coordinator.invocation == invocation &&
        final_coordinator.cgroup == coordinator.cgroup ||
            fail("RTC unit incarnation changed during preparation")
        for (role, item) in owner_records
            service = recorded_service(coordinator, role, item)
            S.verify!(service)
        end
        julia = main ? String(activation["julia"]) : D.selected_julia_executable(Base.julia_cmd().exec[1])
        isfile(julia) && Sys.isexecutable(julia) ||
            fail("selected Julia runtime is unavailable")
        isdir(project) || fail("selected Julia project environment is unavailable")
        session_env = Dict{String,String}(
            "RTC_CONFIG" => String(config),
            ADMISSION_UNIT_ENV => request.unit,
            "PIPEWIRE_RUNTIME_DIR" => runtime,
            "PIPEWIRE_REMOTE" => remote,
            "PIPEWIREAO_REMOTE" => remote,
            "PIPEWIREAORTC_JULIA" => julia,
            "PIPEWIREAORTC_PROJECT" => project,
        )
        process_binding = main ? D.session_process_binding(activation, config) :
            D.session_process_binding(julia, project, config)
        # Reserve the main process's activation budget before staging optional
        # jobs. Their condition permits execution only after RTC notifies systemd.
        clock = Clocks.SystemNanoClock()
        analysis_deadline = analysis_start_deadline(spec, started_us, Clocks.time_nanos(clock))
        start_analysis!(package, prefix, spec, record; deadline = analysis_deadline, clock, paths, project, site_project)
        record["admission"] = Dict(
            "package" => package,
            "prefix" => prefix,
            "launcher" => request.launcher,
            "placement" => spec["placement"]["session"],
        )
        if persistent.digest !== nothing
            record["admission"]["graph_manifest_sha256"] = persistent.digest
        end
        site_project === nothing || (record["admission"]["site_project"] = site_project)
        record["session_process"] = process_binding
        record["config"] = String(config)
        record["phase"] = "prepared"
        launch_record!(runtime, record)
        for (key, value) in spec["session-runtime"]["environment"]
            (
                key in D.SESSION_PRIVATE_ENVIRONMENT ||
                haskey(session_env, key)
            ) && fail("session runtime environment cannot override private binding $key")
            resolved = D.substitute(value, bindings)
            occursin(r"^[A-Za-z_][A-Za-z0-9_]*$", key) && !occursin(r"[\n\r\0]", resolved) ||
                fail("invalid RTC environment declaration: $key")
            session_env[key] = resolved
        end
        if main
            apply_session_environment!(session_env, spec["session-runtime"]["environment"], process_binding)
        else
            atomic_environment(locator, session_env)
        end
        return Prepared(
            invocation, runtime, remote, String(config), deepcopy(owner_records)
        )
    catch error
        record["phase"] = "failed"
        record["error"] = sprint(showerror, error)
        launch_record!(runtime, record)
        # ExecStopPost runs after a failed activation. It performs the same
        # core/source-first cleanup using this retained launch ledger.
        rethrow()
    end
end

function _read_ledger(runtime)
    path = joinpath(runtime, "launch.json")
    isfile(path) || fail("invocation launch ledger is unavailable")
    return C.read_json(path; maximum = 1024 * 1024)
end

function load_record(runtime, invocation, source_role)
    record = _read_ledger(runtime)
    validate_ledger(record)
    record["invocation"] == invocation && record["source_role"] == source_role ||
        fail("invocation launch ledger identity differs from cleanup request")
    return record
end

function retained_service(record, role)
    validate_ledger(record)
    item = get(record["owners"], role, nothing)
    return _retained_service(record, role, item)
end
_retained_service(record, role, item) = nothing
function _retained_service(record, role, item::AbstractDict)
    get(item, "external", false) && return nothing
    get(item, "state", "") in ("running", "uncertain") || return nothing
    get(item, "pid", 0) > 0 &&
    !isempty(get(item, "invocation", "")) &&
    !isempty(get(item, "cgroup", "")) || return nothing
    owner = S.Coordinator(String(record["unit"]), String(record["invocation"]), "", "")
    return recorded_service(owner, role, item)
end

include("analysis_services.jl")

is_optional(item) = get(item, "optional", false) === true

function optional_role(record, role)
    item = get(record["owners"], role, nothing)
    return item === nothing ? startswith(role, "analysis-") : is_optional(item)
end

function cleanup_role!(
    record, role, deadline; clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock()
)
    validate_ledger(record)
    item = get(record["owners"], role, nothing)
    if item !== nothing && get(item, "external", false)
        if get(item, "persistent", false)
            item["unit"] == graph_unit_name(record["name"], role) ||
                fail("unexpected persistent graph unit")
        else
            role in ("core", record["source_role"]) || fail("unexpected external owner role")
        end
        external_unit(item["unit"])
        return nothing
    end
    invocation = record["invocation"]
    unit = S.PREFIX * invocation * "-" * role * ".service"
    for job in S.listed_jobs(invocation; deadline, clock)
        job.second == unit && S.cancel_job(job.first; deadline, clock)
    end
    if optional_role(record, role)
        # An optional service is submitted asynchronously. Its exact fragment
        # authorizes cleanup even if no MainPID was observed by ExecStartPost.
        if haskey(get(record, "unit_files", Dict()), unit)
            S.verify_cleanup_fragment!(record["runtime"], record, unit, deadline; clock)
        else
            S.properties(unit; deadline, clock)["LoadState"] == "not-found" ||
                fail("optional owner lacks its retained fragment: $unit")
        end
    end
    retained = retained_service(record, role)
    if retained === nothing
        item = get(record["owners"], role, nothing)
        _unretained_launch_outcome(item, unit, deadline; clock)
        S.cleanup_unit(unit; deadline, clock)
    else
        # A retained PID/start time and cgroup fence a replaced unit. This
        # query/stop pair is not atomic; unit-name exclusivity is required.
        S.stop!(retained, 0; clock)
    end
    return nothing
end

"""
    cleanup_invocation!(runtime_root, id; source_role, clock=Clocks.SystemNanoClock())

ExecStopPost fallback. Revoke the private core and held source before any
consumer; each stop must confirm its cgroup is empty. A failed core/source
stop fences later cleanup and leaves diagnostics for operator recovery.
"""
function cleanup_invocation!(
    runtime_root::AbstractString,
    id::AbstractString;
    source_role::AbstractString,
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
)
    invocation = S.valid_invocation(id)
    S.valid_invocation(get(ENV, "INVOCATION_ID", "")) == invocation ||
        fail("cleanup invocation differs from the RTC service environment")
    occursin(S.ROLE, source_role) || fail("invalid source role for cleanup")
    runtime = joinpath(runtime_root, invocation)
    record = try
        _read_ledger(runtime)
    catch error
        # If the ledger is unreadable, only ingress can be safely revoked by
        # the exact invocation names. Consumer cleanup remains fenced.
        deadline = Base.checked_add(Clocks.time_nanos(clock), Int64(45_000_000_000))
        S.cancel_start_jobs!(invocation, deadline; clock)
        for role in ("core", String(source_role))
            unit = S.PREFIX * invocation * "-" * role * ".service"
            for job in S.listed_jobs(invocation; deadline, clock)
                job.second == unit && S.cancel_job(job.first; deadline, clock)
            end
            S.cleanup_unit(unit; deadline, clock)
        end
        fail(
            "owner ledger unavailable after core/source revocation: " *
            sprint(showerror, error),
        )
    end
    # A readable unsupported ledger is not permission to reinterpret an older
    # layout, nor to enter the unreadable-ledger emergency fallback above.
    validate_ledger(record)
    record["invocation"] == invocation && record["source_role"] == source_role ||
        fail("invocation launch ledger identity differs from cleanup request")
    try
        cleanup_record!(runtime, record, invocation, source_role; clock)
    catch error
        record["phase"] = "failed"
        record["error"] === nothing && (record["error"] = sprint(showerror, error))
        push!(get!(record, "cleanup_errors", String[]), sprint(showerror, error))
        launch_record!(runtime, record)
        rethrow()
    end
    return nothing
end

function cleanup_record!(
    runtime,
    record,
    invocation,
    source_role;
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
    service_result = get(ENV, "SERVICE_RESULT", ""),
)
    validate_ledger(record)
    previous = Clocks.time_nanos(clock)
    deadline = Base.checked_add(previous, Int64(240_000_000_000))
    S.cancel_start_jobs!(invocation, deadline; clock)
    units = S.listed_units(invocation; deadline, clock)
    jobs = S.listed_jobs(invocation; deadline, clock)
    names = Set(vcat(units, last.(jobs)))
    roles = Set{String}()
    prefix = S.PREFIX * invocation * "-"
    for unit in names
        startswith(unit, prefix) && endswith(unit, ".service") || continue
        role = unit[(ncodeunits(prefix)+1):(end-ncodeunits(".service"))]
        occursin(S.ROLE, role) && push!(roles, role)
    end
    union!(roles, String.(keys(record["owners"])))
    for role in ("core", String(source_role))
        role in roles || continue
        cleanup_role!(record, role, deadline; clock)
    end
    cleanup_order(role) = (optional_role(record, role), role)
    for role in sort!(collect(setdiff(roles, Set(["core", String(source_role)]))); by = cleanup_order)
        cleanup_role!(record, role, deadline; clock)
    end
    # Start requests may materialize after the first enumeration. Repeat the
    # exact-prefix sweep; never accept a single empty listing as completion.
    quiet = 0
    while true
        current = Clocks.time_nanos(clock)
        previous === nothing ||
            current >= previous ||
            fail("invocation cleanup clock regressed")
        previous = current
        current < deadline || break
        units = S.listed_units(invocation; deadline, clock)
        jobs = S.listed_jobs(invocation; deadline, clock)
        if isempty(jobs) && all(unit -> S.quiescent_unit(unit; deadline, clock), units)
            quiet += 1
            quiet >= 3 && break
            sleep(0.05)
            continue
        end
        quiet = 0
        S.cancel_start_jobs!(invocation, deadline; clock)
        for role in ("core", String(source_role))
            cleanup_role!(record, role, deadline; clock)
        end
        for unit in sort!(units; by = unit -> startswith(unit, prefix * "analysis-"))
            startswith(unit, prefix) && endswith(unit, ".service") || continue
            role = unit[(ncodeunits(prefix)+1):(end-ncodeunits(".service"))]
            role in ("core", source_role) && continue
            occursin(S.ROLE, role) && cleanup_role!(record, role, deadline; clock)
        end
    end
    quiet >= 3 || fail("RTC invocation cleanup exceeded its deadline")
    # The target has no stop propagation. Stop it only after core/source and
    # every consumer are proven empty, then remove owned runtime definitions.
    if haskey(record, "cohort_unit")
        record["cohort_unit"] == S.cohort_name(invocation) ||
            fail("cleanup cohort identity differs")
        S.cleanup_unit(record["cohort_unit"]; deadline, clock)
    end
    get(record, "unit_files_removed", false) ||
        S.remove_fragments!(runtime, record, deadline; clock)
    record["service_result"] = service_result
    record["cleanup_pid"] = getpid()
    record["cleanup_complete"] = true
    if service_result == "success" && record["error"] === nothing
        record["phase"] = "stopped"
    else
        record["phase"] = "failed"
        record["error"] === nothing && (
            record["error"] =
                "RTC service exited with result " * (isempty(service_result) ? "unknown" : service_result)
        )
    end
    launch_record!(runtime, record)
    return nothing
end

"""
    main(argv=ARGS; render!=nothing, validate_profile=Returns(nothing))

Run the installed launcher command. The entrypoint supplies the session
renderer and any additional deployment profile validation.
"""
function main(argv = ARGS; render! = nothing, validate_profile = Returns(nothing))
    isempty(argv) && fail("expected prepare or cleanup")
    command = first(argv)
    if command == "prepare"
        _session_renderer(render!)
        args = C.cli_arguments(
            argv[2:end];
            required = ["package", "prefix", "unit", "launcher", "runtime-root"],
        )
        request = Request(
            args.package, args.prefix, args.unit, args.launcher, args.runtime_root
        )
        prepare!(request; render!, validate_profile)
    elseif command == "cleanup"
        args = C.cli_arguments(
            argv[2:end]; required = ["invocation", "runtime-root", "source-role"]
        )
        cleanup_invocation!(
            args.runtime_root, args.invocation; source_role = args.source_role
        )
    else
        fail("unknown RTC launch command")
    end
    return 0
end

end # module

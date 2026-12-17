#!/usr/bin/env julia
"""Operator session commands and one-shot systemd hooks."""
module SessionCLI

import ..PipeWireAORTC
using JSON
using PrecompileTools: @compile_workload
import Clocks

using ..SessionAdmission: render!, retire!, retire_record!
import ..SessionLaunch
import ..SessionInstall

export main

const C = PipeWireAORTC.Common
const D = PipeWireAORTC.DeploymentConfiguration
const S = PipeWireAORTC.SystemdOwners
const Discovery = PipeWireAORTC.SessionDiscovery
const Session = PipeWireAORTC.SessionCodec
const SessionClient = PipeWireAORTC.SessionClient
const Commands = PipeWireAORTC.RunnerCommands

function _direct_stop_record(args, invocation; missing_ok = false)
    args.runtime_root == S.runtime_directory(args.unit) ||
        throw(ArgumentError("direct stop runtime differs from the unit instance"))
    record = PipeWireAORTC.SessionRuntime._direct_launch_record(args.runtime_root)
    if record === nothing || record["invocation"] != invocation
        missing_ok && return nothing
        throw(ArgumentError("direct launch receipt belongs to a different invocation"))
    end
    record["unit"] == args.unit ||
        throw(ArgumentError("direct launch receipt belongs to a different unit"))
    return record
end

function shutdown_hook_properties(args, invocation; deadline, clock)
    values = S.properties(
        args.unit;
        extra = "ControlPID,SubState," * SessionLaunch.LIFETIME_PROPERTIES,
        deadline,
        clock,
    )
    values["LoadState"] == "loaded" &&
    values["ActiveState"] == "deactivating" &&
    SessionLaunch.session_lifetime_valid(values) &&
    S.valid_invocation(values["InvocationID"]) == invocation &&
    tryparse(Int, values["ControlPID"]) == getpid() ||
        throw(ArgumentError("native shutdown hook is not this session's control process"))
    group = values["ControlGroup"]
    observed = S.proc_cgroup(getpid())
    startswith(group, "/") &&
    group != "/" &&
    (observed == group || startswith(observed, group * "/")) ||
        throw(ArgumentError("native shutdown hook is outside this session's cgroup"))
    return values
end

function retire_direct!(args; clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock())
    invocation = S.valid_invocation(get(ENV, "INVOCATION_ID", ""))
    deadline = Base.checked_add(Clocks.time_nanos(clock), Int64(10_000_000_000))
    values = shutdown_hook_properties(args, invocation; deadline, clock)
    values["SubState"] == "stop-post" && values["MainPID"] == "0" ||
        throw(ArgumentError("direct retirement requires the RTC to have exited"))
    record = _direct_stop_record(args, invocation; missing_ok = true)
    record === nothing || retire_record!(record, get(record, "discovery_locator", nothing))
    return nothing
end

"List local POD hints without treating their presence as live-session proof."
function sessions()
    directory = Discovery.existing_registry_directory()
    entries =
        directory === nothing ? Discovery.DiscoveryEntry[] :
        Discovery.list_sessions(directory)
    return [
        Dict(
            "verification" => string(entry.verification),
            "detail" => entry.detail,
            "record" => entry.record,
        ) for entry in entries
    ]
end

function session_status(connection::SessionClient.Connection)
    status = SessionClient.selected_status(connection)
    status.authority === :rtc_session ||
        throw(ArgumentError("selected endpoint is not a direct RTC session"))
    return Dict(
        "label" => connection.selected.record.label,
        "session_id" => status.session_id,
        "owner_pid" => status.owner_pid,
        "instance" => status.incarnation,
        "remote" => status.remote,
        "node" => status.node_name,
        "global_id" => status.global_id,
        "serial" => status.object_serial,
        "native_token" => status.query_token,
        "lifecycle" => String(status.lifecycle),
        "authority" => "rtc_session",
    )
end

function control_session(
    session_id::AbstractString,
    argv;
    timeout = 30,
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
)
    isfinite(timeout) && timeout > 0 ||
        throw(ArgumentError("control timeout must be finite and positive"))
    command = Commands.parse(argv)
    deadline = Base.checked_add(Clocks.time_nanos(clock), S.duration_ns(timeout))
    connection = SessionClient.select_session(session_id; deadline_ns = deadline, clock)
    try
        completion = SessionClient.request!(connection, command; deadline_ns = deadline)
        return SessionClient.render_direct(connection, completion)
    finally
        close(connection)
    end
end

function _control_arguments(argv)
    separator = findfirst(==("--"), argv)
    separator === nothing &&
        throw(ArgumentError("control requires -- between --session and the native command"))
    args = C.cli_arguments(argv[1:(separator-1)]; required = ["session"])
    command = argv[(separator+1):end]
    isempty(command) && throw(ArgumentError("control requires a native command"))
    return args.session, command
end

function restart_step!(connection, operation, state, deadline)
    command = Session.RunnerCommand(operation)
    completion = SessionClient.request!(connection, command; deadline_ns = deadline)
    reply = SessionClient.render_direct(connection, completion)
    reply["ok"] === true && reply["state"] == state ||
        throw(ArgumentError("RTC $operation did not complete in $state: $(reply["error"])"))
    return reply
end

function restart_session(session_id::AbstractString; clock = Clocks.SystemNanoClock())
    started = Clocks.time_nanos(clock)
    deadline = Base.checked_add(started, S.duration_ns(30))
    connection = SessionClient.select_session(session_id; deadline_ns = deadline, clock)
    try
        hold = restart_step!(connection, :session_stop, "Ready", deadline)
        reset = restart_step!(connection, :reset, "Ready", deadline)
        ready_elapsed_ns = Clocks.time_nanos(clock) - started
        start = restart_step!(connection, :session_start, "Running", deadline)
        running_elapsed_ns = Clocks.time_nanos(clock) - started
        return (; hold, reset, start, ready_elapsed_ns, running_elapsed_ns)
    finally
        close(connection)
    end
end

const DEPLOY_OPTIONS = ["instrument", "profile", "host", "destination", "pipewire-prefix"]

function export_definitions(args, destination; output = stdout)
    # Resolve optional science packages in the site's pinned environment.
    runtime = Dict("kind" => "registered", "project" => ".")
    environment = D.application_environment(Dict("runtime" => runtime), args.environment)
    script = joinpath(PipeWireAORTC.package_root(), "scripts", "export_instrument.jl")
    julia = Base.julia_cmd().exec[1]
    command = `$julia --startup-file=no --project=$environment $script $(args.instrument) $destination $(args.profile) $(args.host)`
    loader =
        haskey(args, :site_runtime) ? SessionInstall.site_loader_environment(julia) :
        Dict("JULIA_LOAD_PATH" => "@:@stdlib")
    loader["PIPEWIREAO_PREFIX"] = abspath(args.pipewire_prefix)
    run(pipeline(addenv(command, loader); stdout = output))
    return nothing
end

const OPERATOR_HELP = """
    pipewireao-rtc-session select-runtime --site-runtime DIR --environment DIR [--qualify-installation DIR ...]
        Prepare a registered Julia environment and select it for future instrument starts.
    pipewireao-rtc-session deploy --instrument DIR --profile FILE --host FILE --site-runtime DIR --pipewire-prefix DIR --destination NEW_DIR
        Install an instrument that follows the site's selected runtime on restart.
    pipewireao-rtc-session deploy --instrument DIR --profile FILE --host FILE --environment DIR --pipewire-prefix DIR --destination NEW_DIR
        Install an instrument from its definitions in one step.
    pipewireao-rtc-session export --instrument DIR --profile FILE --host FILE --environment DIR --pipewire-prefix DIR --destination NEW_DIR
        Prepare a portable application from a registered environment for later installation.
    pipewireao-rtc-session install --package DIR --pipewire-prefix DIR --destination NEW_DIR
        Install a previously exported application.
    pipewireao-rtc-session sessions
        List local session records and their discovery status.
    pipewireao-rtc-session -- control --session UUID -- status|session-start|session-stop|quit
        Send a native command to one exact session. Start the installed service to reach Ready.
    """

"""
    main(argv=ARGS)

Run one session command, write its report to standard output, and return the
process exit code `0` on success. Invalid arguments and operation failures
throw; the executable wrapper preserves Julia's error reporting and exit status.
"""
function main(argv = ARGS)
    isempty(argv) && throw(
        ArgumentError(
            "use --help for operator commands; expected select-runtime, deploy, export, install, retire-direct, cleanup, sessions, select-session, control or restart",
        ),
    )
    command = first(argv)
    rest = argv[2:end]
    if command in ("--help", "-h", "help")
        isempty(rest) || throw(ArgumentError("help takes no arguments"))
        print(OPERATOR_HELP)
    elseif command == "select-runtime"
        args = C.cli_arguments(
            rest;
            required = ["site-runtime", "environment"],
            repeats = ["qualify-installation"],
        )
        installations = get(args, :qualify_installation, String[])
        function prepare(project)
            SessionInstall.prepare_site_runtime(project)
            for installation in installations
                SessionInstall.qualify_installation!(
                    installation, args.site_runtime, project
                )
            end
        end
        println(
            PipeWireAORTC.SiteRuntime.select!(args.site_runtime, args.environment; prepare)
        )
    elseif command == "export"
        args = C.cli_arguments(rest; required = [DEPLOY_OPTIONS; "environment"])
        export_definitions(args, args.destination)
    elseif command == "deploy"
        args = SessionInstall.install_arguments(
            rest; required = DEPLOY_OPTIONS, allowed = ["environment"]
        )
        haskey(args, :environment) != haskey(args, :site_runtime) ||
            throw(ArgumentError("deploy requires one of --site-runtime or --environment"))
        environment =
            haskey(args, :site_runtime) ?
            PipeWireAORTC.SiteRuntime.selected(args.site_runtime) : args.environment
        installed = mktempdir() do staging
            package = joinpath(staging, "application")
            export_definitions((; args..., environment), package; output = devnull)
            return SessionInstall.install((;
                args...,
                package,
                site_project = environment,
                instrument_project = isfile(joinpath(args.instrument, "Project.toml")),
            ))
        end
        println(installed)
    elseif command == "install"
        SessionInstall.main(rest)
    elseif command == "retire-direct"
        args = C.cli_arguments(rest; required = ["unit", "runtime-root"])
        retire_direct!(args)
    elseif command == "cleanup"
        args = C.cli_arguments(rest; required = ["invocation", "runtime-root", "source-role"])
        cleanup_error = nothing
        try
            SessionLaunch.cleanup_invocation!(
                args.runtime_root, args.invocation; source_role = args.source_role,
            )
        catch error
            cleanup_error = error
        end
        try
            retire!(args.runtime_root)
        catch error
            cleanup_error === nothing && rethrow(error)
        end
        cleanup_error === nothing || throw(cleanup_error)
    elseif command == "sessions"
        isempty(rest) || throw(ArgumentError("sessions takes no arguments"))
        println(JSON.json(sessions()))
    elseif command == "select-session"
        args = C.cli_arguments(rest; required = ["session"])
        connection = SessionClient.select_session(args.session)
        try
            println(JSON.json(session_status(connection)))
        finally
            close(connection)
        end
    elseif command == "control"
        session_id, fields = _control_arguments(rest)
        println(JSON.json(control_session(session_id, fields)))
    elseif command == "restart"
        args = C.cli_arguments(rest; required = ["session"])
        println(JSON.json(restart_session(args.session)))
    else
        throw(ArgumentError("unknown one-shot RTC command"))
    end
    return 0
end

@main

# Compile the installed CLI entry and shutdown specializations without opening a
# PipeWire connection or contacting the user systemd manager.
@compile_workload begin
    precompile(main, (Vector{String},))
    precompile(D.profile, (String, String))
    precompile(D.validate_application, (Dict{String,Any}, String, String))
    precompile(
        Core.kwcall,
        (
            NamedTuple{(:links,),Tuple{Vector{D.LinkDeclaration}}},
            typeof(render!),
            Dict{String,Any},
            Dict{String,Any},
            Dict{String,String},
            Dict{String,Any},
            String,
        ),
    )
    precompile(
        Core.kwcall,
        (
            NamedTuple{(:source_role,),Tuple{String}},
            typeof(SessionLaunch.cleanup_invocation!),
            String,
            String,
        ),
    )

    precompile(
        Core.kwcall,
        (
            NamedTuple{(:clock,),Tuple{Clocks.SystemNanoClock}},
            typeof(SessionLaunch.cleanup_record!),
            String,
            Dict{String,Any},
            String,
            String,
        ),
    )
    precompile(
        Core.kwcall,
        (
            NamedTuple{(:atomic,),Tuple{Bool}},
            typeof(C.write_json),
            String,
            Dict{String,Any},
        ),
    )
end

# Both hooks read and update the invocation record. Exercise the bounded JSON
# codec in memory so its dynamically dispatched object and array readers are cached.
@compile_workload begin
    record = C.parse_json("""
        {"phase":"stopped","owners":{"core":{"pid":42}},"links":[1,2],
         "systemd_stop":true}
        """)
    C.finite_json(record)
    JSON.json(record)
end

# Exercise the generated session's heterogeneous maps and arrays in memory.
# Native parser validation and the final file write still run on activation.
@compile_workload begin
    config = Dict{String,Any}(
        "context.properties" => Dict{String,Any}(
            "library.use-fallback" => false, "remote.name" => "/run/rtc/core"
        ),
        "context.modules" => Any[Dict("name" => "libpipewire-module-protocol-native")],
        "pipewireao.session" => Dict{String,Any}(
            "session" => Dict{String,Any}(
                "links" => Any[Dict(
                    "output" => "source:pixels", "input" => "graph:pixels"
                )],
            ),
            "node.pids" => Dict("source" => 42, "graph" => 43),
            "core.owner" => Dict("pid" => 41, "nodes" => String[]),
            "auxiliary-sources" => [Dict{String,Any}("role" => "lamp", "pid" => 44)],
            "startup.timeout-ms" => 300000,
        ),
    )
    PipeWireAORTC.ScienceExport.spa_config_payload(
        config, "Generated RTC session configuration."
    )
end

end # module

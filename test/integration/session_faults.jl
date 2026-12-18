#!/usr/bin/env julia
# Opt-in actual headless RTC/systemd qualification; never attaches to a live session.
using Test, PipeWireAO, PipeWireAORTC
import TOML

const W = PipeWireAORTC.SessionRuntime
const S = PipeWireAORTC.SystemdOwners
const C = PipeWireAORTC.Common
const D = PipeWireAORTC.DeploymentConfiguration
const Command = PipeWireAORTC.SessionCodec.RunnerCommand
const USAGE = """
usage: julia --startup-file=no --project=. test/integration/session_faults.jl \
  SEALED_NON_ACTUATING_PACKAGE FRESH_STAGE_ROOT [options]
  --case NAME              sink-removal (default), link-removal, controller-exit
  --sink NAME              Exact declared sink node; required for sink-removal
  --controller-role ROLE   Exact external graph owner; required for controller-exit
  --prefix PATH            Installed PipeWireAO prefix (default: /opt/pipewireao)
"""
clock() = time_ns() / 1e9

"""Record selected runtime assets separately from the loaded harness's sources.

`process` is an optional `(pid, binding)` from the retained launch ledger. Its
executable/argv are verified while that child is alive; no child source hash is
inferred from the harness checkout or from a matching package version. A sealed
Manifest records the selected dependency pin, not an observation of loaded code.
"""
function runtime_cohort(
    application, spec, prefix; expected = nothing, process = nothing,
    verify_process = D.verify_session_process,
)
    root = realpath(application)
    relative = relpath(D.session_executable(spec, root, prefix), root)
    launcher = D.relative_asset(root, relative)
    PipeWireAORTC.ScienceExport.validate_rtc(joinpath(root, "rtc"))
    launcher_hash = C.sha256_file(launcher)
    haskey(spec["artifacts"], relative) && spec["artifacts"][relative] === nothing ||
        throw(ArgumentError("RTC launcher missing from the deployment inventory"))
    project = D.application_environment(spec, root)
    project_hashes = Dict(
        name => C.sha256_file(joinpath(project, name)) for name in ("Project.toml", "Manifest.toml")
    )
    if expected !== nothing
        launcher_hash == expected["launcher"]["sha256"] &&
            project_hashes == expected["project"]["sha256"] ||
            throw(ArgumentError("installed RTC launcher or environment differs from the export"))
    end
    manifest = TOML.parsefile(joinpath(project, "Manifest.toml"))
    rtc = only(manifest["deps"]["PipeWireAORTC"])
    selected_pin = Dict(
        key => get(rtc, key, nothing) for key in ("uuid", "version", "git-tree-sha1")
    )
    executable = realpath(Base.julia_cmd().exec[1])
    observed = nothing
    if process !== nothing
        binding = deepcopy(process.binding)
        verify_process(process.pid, binding)
        realpath(binding["project"]) == project ||
            throw(ArgumentError("observed child project differs from the selected runtime"))
        executable = realpath(binding["julia"])
        observed = Dict("pid" => process.pid, "binding" => binding)
    end
    source_root = pkgdir(PipeWireAORTC)
    media_session = joinpath(source_root, "src", "media_session")
    sources = sort!(
        vcat(
            ["src/PipeWireAORTC.jl"],
            [
                relpath(joinpath(parent, name), source_root) for
                (parent, _, names) in walkdir(media_session) for
                name in names if endswith(name, ".jl")
            ],
        ),
    )
    isdir(media_session) && length(sources) > 1 ||
        throw(ArgumentError("harness MediaSession source cohort is unavailable"))
    return Dict(
        "launcher" => Dict("path" => launcher, "sha256" => launcher_hash),
        "julia" => Dict(
            "path" => executable,
            "sha256" => C.sha256_file(executable),
            "scope" =>
                process === nothing ? "harness executable; child unobserved" :
                "verified child executable and argv",
        ),
        "project" => Dict(
            "path" => project,
            "sha256" => project_hashes,
            "selected_rtc_pin" => selected_pin,
        ),
        "child_process" => observed,
        "harness" => Dict(
            "rtc_version" => string(pkgversion(PipeWireAORTC)),
            "sdk_version" => string(pkgversion(PipeWireAO)),
            "source_root" => source_root,
            "media_session_source_sha256" => Dict(
                name => C.sha256_file(joinpath(source_root, name)) for name in sources
            ),
            "scope" => "Current harness MediaSession files and package entrypoint; these are not child loaded-code hashes",
        ),
    )
end
function checked(condition, message)
    @test condition
    condition || error(message)
    return nothing
end

function options(args)
    any(==("--help"), args) && return nothing
    length(args) >= 2 || throw(ArgumentError(USAGE))
    iseven(length(args) - 2) || throw(ArgumentError(USAGE))
    values = Dict("--case" => "sink-removal", "--prefix" => "/opt/pipewireao")
    for index in 3:2:length(args)
        args[index] in ("--case", "--prefix", "--sink", "--controller-role") ||
            throw(ArgumentError("unknown option $(args[index])"))
        values[args[index]] = args[index+1]
    end
    case = values["--case"]
    case in ("sink-removal", "link-removal", "controller-exit") ||
        throw(ArgumentError("unknown fault case $case"))
    required = if case == "sink-removal"
        "--sink"
    elseif case == "controller-exit"
        "--controller-role"
    else
        nothing
    end
    required === nothing ||
        haskey(values, required) ||
        throw(ArgumentError("$case requires $required"))
    return (;
        package = realpath(args[1]),
        stage = abspath(args[2]),
        case,
        prefix = values["--prefix"],
        sink = get(values, "--sink", nothing),
        controller = get(values, "--controller-role", nothing),
    )
end

function await(predicate, seconds, description; now = clock, pause = sleep)
    deadline = now() + seconds
    while true
        result = predicate()
        result === nothing || return result
        now() < deadline || error("deadline expired: $description")
        pause(0.1)
    end
end

function with_registry(f, remote)
    loop = ThreadLoop("rtc-session-fault-test")
    context = core = registry = nothing
    try
        with_thread_loop_lock(loop) do _
            context = Context(loop)
            core = CoreConnection(context; properties = Dict("remote.name" => remote))
            registry = Registry(core)
        end
        start!(loop)
        roundtrip(core)
        return f(loop, core, registry)
    finally
        with_thread_loop_lock(loop) do _
            for resource in (registry, core, context)
                resource === nothing || close(resource)
            end
        end
        close(loop)
    end
end

identity(object) =
    (; id = object.id, serial = parse(UInt64, object.properties["object.serial"]))
function snapshot(loop, registry)
    return with_thread_loop_lock(loop) do _
        [
            (;
                interface = object.type,
                identity = identity(object),
                properties = copy(object.properties),
            ) for object in globals(registry) if haskey(object.properties, "object.serial")
        ]
    end
end
nodes(objects, name) = filter(
    x ->
        x.interface == "PipeWire:Interface:Node" &&
        get(x.properties, "node.name", "") == name,
    objects,
)
cohort_links(objects) = filter(
    x ->
        x.interface == "PipeWire:Interface:Link" &&
        startswith(get(x.properties, "object.path", ""), "pipewireao/session/"),
    objects,
)

function owned_nodes(objects, spec, ledger)
    result = Dict{String,Any}()
    for (name, role) in spec["node-owners"]
        object = only(nodes(objects, name))
        owner = ledger["owners"][role]
        client_id = get(object.properties, "client.id", nothing)
        if role != "core"
            client = only(
                filter(
                    x ->
                        x.interface == "PipeWire:Interface:Client" &&
                        string(x.identity.id) == client_id,
                    objects,
                ),
            )
            get(client.properties, "pipewire.sec.pid", "") == string(owner["pid"]) ||
                error("declared node $name belongs to a different process")
        end
        result[name] = object
    end
    return result
end

function verify_owners(ledger; missing = nothing)
    for (role, owner) in ledger["owners"]
        (role == missing || PipeWireAORTC.SessionLaunch.is_optional(owner)) && continue
        values = S.properties(owner["unit"]; deadline = clock() + 8)
        checked(
            values["InvocationID"] == owner["invocation"], "owner invocation changed: $role"
        )
        checked(values["MainPID"] == string(owner["pid"]), "owner PID changed: $role")
        checked(
            S.process_identity(owner["pid"], UInt64(owner["start-ticks"]), owner["cgroup"]),
            "owner process incarnation changed: $role",
        )
    end
end

function verify_nodes(captured, objects, spec, selected)
    for (name, old) in captured
        removed =
            selected.case == "sink-removal" && name == selected.sink ||
            selected.case == "controller-exit" &&
            spec["node-owners"][name] == selected.controller
        observed = nodes(objects, name)
        if removed
            checked(isempty(observed), "removed endpoint reappeared: $name")
        else
            checked(
                length(observed) == 1 && only(observed).identity == old.identity,
                "surviving node incarnation changed: $name",
            )
        end
    end
end

function selected_link(selected, captured, links)
    pair = get(selected, :link_nodes, nothing)
    pair === nothing && return first(sort(links; by = x -> x.properties["object.path"]))
    output, input = captured[pair[1]], captured[pair[2]]
    return only(
        filter(links) do link
            link.properties["link.output.node"] == string(output.identity.id) &&
                link.properties["link.input.node"] == string(input.identity.id)
        end,
    )
end

function inject!(selected, spec, session, ledger, loop, core, registry, captured, links)
    if selected.case == "controller-exit"
        role = selected.controller
        role != ledger["source_role"] && role != "core" ||
            error("controller must be a graph owner")
        graph_names = getindex.(session["graphs"], "node.name")
        any(name -> spec["node-owners"][name] == role, graph_names) ||
            error("selected controller role owns no declared graph")
        owner = ledger["owners"][role]
        values = S.properties(owner["unit"]; deadline = clock() + 8)
        values["InvocationID"] == owner["invocation"] &&
        values["MainPID"] == string(owner["pid"]) &&
        S.process_identity(owner["pid"], UInt64(owner["start-ticks"]), owner["cgroup"]) ||
            error("controller process identity changed before injection")
        # Revalidate immediately before signaling only the retained child PID.
        S.old_process_exists(owner["pid"], UInt64(owner["start-ticks"])) ||
            error("controller exited")
        result = C.run_checked(
            [
                "systemctl",
                "--user",
                "kill",
                "--kill-whom=main",
                "--signal=SIGTERM",
                owner["unit"],
            ];
            timeout = 8,
            maximum_output_bytes = 4096,
        )
        result.returncode == 0 || error("owned controller signal failed: $(result.stderr)")
        await(15, "owned controller process exit") do
            S.old_process_exists(owner["pid"], UInt64(owner["start-ticks"])) ? nothing :
            true
        end
        return (; role, process = owner)
    end
    target = if selected.case == "sink-removal"
        selected.sink in getindex.(session["sinks"], "node.name") ||
            error("sink is not declared")
        captured[selected.sink]
    else
        selected_link(selected, captured, links)
    end
    roundtrip(core)
    current = only(
        filter(
            x -> x.identity == target.identity && x.interface == target.interface,
            snapshot(loop, registry),
        ),
    )
    checked(current.properties == target.properties, "injection target properties changed")
    with_thread_loop_lock(loop) do _
        destroy_global!(registry, target.identity.id)
    end
    roundtrip(core)
    return target
end

function cleanup_evidence(destination)
    path = joinpath(destination, "observed-cleanup.json")
    return isfile(path) ? C.read_json(path) :
           Dict{String,Any}("observation_errors" => Any[])
end
save_cleanup(destination, evidence) =
    C.write_json(joinpath(destination, "observed-cleanup.json"), evidence; atomic = true)

"Reject a replacement manager before either inspection or an exact-unit stop."
function exact_manager(handle, values)
    invocation, group = values["InvocationID"], values["ControlGroup"]
    (isempty(invocation) || invocation == handle.invocation) &&
    (isempty(group) || group == handle.cgroup) &&
    values["MainPID"] in ("0", string(handle.main_pid)) ||
        throw(ArgumentError("session manager incarnation changed"))
    return values["LoadState"] == "loaded" &&
           values["ActiveState"] == "active" &&
           values["MainPID"] == string(handle.main_pid) &&
           invocation == handle.invocation &&
           group == handle.cgroup
end

function cleanup_checks(handle, record)
    exact_manager(handle, S.properties(handle.unit; deadline = clock() + 8))
    checks = Dict(
        "receipt_complete" => get(record, "cleanup_complete", false) === true,
        "no_cleanup_errors" => isempty(get(record, "cleanup_errors", [])),
        "unit_quiescent" => S.quiescent_unit(handle.unit; deadline = clock() + 8),
        "manager_exited" => !S.old_process_exists(handle.main_pid, handle.start_ticks),
        "manager_cgroup_empty" => S.cgroup_empty(handle.cgroup),
    )
    for (role, owner) in record["owners"]
        if PipeWireAORTC.SessionLaunch.is_optional(owner)
            checks[role*"_quiescent"] = S.quiescent_unit(
                owner["unit"]; deadline = clock() + 8
            )
            continue
        end
        checks[role*"_exited"] =
            !S.old_process_exists(owner["pid"], UInt64(owner["start-ticks"]))
        checks[role*"_cgroup_empty"] = S.cgroup_empty(owner["cgroup"])
    end
    return checks
end

function observe_cleanup!(
    handle,
    destination;
    failed,
    seconds = 320,
    now = clock,
    pause = sleep,
    read_record = () -> W.final_record(destination),
    read_checks = record -> cleanup_checks(handle, record),
)
    evidence = cleanup_evidence(destination)
    observations = get!(evidence, "settling_observations", Any[])
    try
        record = await(seconds, "complete exact session cleanup"; now, pause) do
            record = read_record()
            checks = read_checks(record)
            failed || (
                checks["successful_stop"] =
                    get(evidence, "stop_error", nothing) === nothing &&
                    get(record, "error", nothing) === nothing &&
                    get(record, "phase", nothing) == "stopped"
            )
            evidence["checks"], evidence["record"] = checks, record
            if isempty(observations) || last(observations)["checks"] != checks
                push!(observations, Dict("observed_at" => now(), "checks" => copy(checks)))
            end
            save_cleanup(destination, evidence)
            all(values(checks)) ? record : nothing
        end
        checked(all(values(evidence["checks"])), "exact session cleanup was not confirmed")
        return record
    catch error
        push!(evidence["observation_errors"], sprint(showerror, error))
        save_cleanup(destination, evidence)
        rethrow()
    end
end

function cleanup!(handle, destination; failed)
    evidence = cleanup_evidence(destination)
    active = exact_manager(handle, S.properties(handle.unit; deadline = clock() + 8))
    evidence["stop_attempted"] = handle.stop_attempted
    if active && !handle.stop_attempted
        evidence["action"] = "stop-exact-active-manager"
        save_cleanup(destination, evidence)
        evidence["stop_error"] = try
            W.stop!(handle; deadline = clock() + 320)
            nothing
        catch error
            sprint(showerror, error)
        end
        # W.stop! sets its fence only after verifying the exact active identity.
        evidence["stop_attempted"] = handle.stop_attempted
    else
        evidence["action"] =
            handle.stop_attempted ? "observe-submitted-stop" : "observe-policy-shutdown"
    end
    save_cleanup(destination, evidence)
    return observe_cleanup!(handle, destination; failed)
end

reconcile_cleanup!(handle, destination) =
    observe_cleanup!(handle, destination; failed = true)

function qualification_source(spec)
    source = only(filter(x -> x["role"] == spec["source-owner"], spec["owners"]))
    protocol = get(source, "control-protocol", nothing)
    if protocol == "pipewireao.rtc.calibration-lifecycle/1"
        PipeWireAORTC.AcquisitionLifecycleCodec.declared_instrument(
            get(source, "instrument", nothing)
        ) !== nothing || error("invalid source instrument ID")
    elseif protocol == "pipewireao.source-control/1"
        get(source, "control-node", nothing) isa String ||
            error("native source has no control node")
    else
        error("unsupported source control protocol")
    end
    return source
end

startup_budget(spec) = D.startup_timeout_ms(spec) / 1000 + 130 # Bounded installer and manager setup.

function session_phase(handle, expected; start = false)
    if start
        reply = W.control!(handle, Command(:session_start); deadline = clock() + 30)
        checked(
            reply["ok"] === true && reply["state"] == "Running",
            "session Start did not reach Running",
        )
    end
    reply = W.control!(handle, Command(:status); deadline = clock() + 8)
    checked(
        reply["ok"] === true && reply["state"] == expected,
        "session did not remain $expected",
    )
    return reply
end

function source_fields(node, prefix, names)
    records = filter(get(node["info"]["params"], "Props", [])) do record
        fields = get(record, "params", [])
        any(
            index -> fields[index] isa String && startswith(fields[index], prefix),
            1:2:length(fields),
        )
    end
    length(records) == 1 || throw(ArgumentError("source must publish one $prefix record"))
    fields = only(records)["params"]
    iseven(length(fields)) || throw(ArgumentError("malformed source named fields"))
    values = Dict{String,Any}()
    for index in 1:2:length(fields)
        key = fields[index]
        key isa String && startswith(key, prefix) && !haskey(values, key) ||
            throw(ArgumentError("invalid or duplicate source field"))
        values[key] = fields[index+1]
    end
    Set(keys(values)) == Set(names) ||
        throw(ArgumentError("source field set differs from native contract"))
    return Dict(replace(key, prefix => ""; count = 1) => value for (key, value) in values)
end

function source_integer(value, label; positive = false)
    value isa Integer &&
    !(value isa Bool) &&
    (positive ? value > 0 : value >= 0) &&
    value <= typemax(Int64) || throw(ArgumentError("invalid source $label"))
    return Int64(value)
end

"Decode retained public ACKs, binding the exact node, mailbox instance and authenticated client PID."
function decode_aos_source(objects, source, owner, node_identity; instance = nothing)
    name = source["control-node"]
    get(owner, "control-node", nothing) == name &&
    get(owner, "control-protocol", nothing) == source["control-protocol"] || throw(
        ArgumentError("source declaration differs from retained owner control identity")
    )
    node = only(
        filter(objects) do object
            get(object, "type", nothing) == "PipeWire:Interface:Node" &&
                get(
                    get(get(object, "info", Dict()), "props", Dict()), "node.name", nothing
                ) == name
        end,
    )
    properties = node["info"]["props"]
    string(get(properties, "pipewireao.run-control", nothing)) == "true" &&
    string(get(properties, "pipewireao.source-snapshot.version", nothing)) == "1" ||
        throw(ArgumentError("source native control capabilities are missing"))
    node["id"] == node_identity.id &&
    parse(UInt64, string(properties["object.serial"])) == node_identity.serial ||
        throw(ArgumentError("source node incarnation changed"))
    pid = parse(Int64, string(properties["pipewireao.source-control.owner-pid"]))
    pid == owner["pid"] ||
        throw(ArgumentError("source metadata owner PID differs from ledger"))
    client_id = parse(UInt32, string(properties["client.id"]))
    client = only(
        filter(
            object ->
                get(object, "type", nothing) == "PipeWire:Interface:Client" &&
                object["id"] == client_id,
            objects,
        ),
    )
    parse(Int64, string(client["info"]["props"]["pipewire.sec.pid"])) == pid ||
        throw(ArgumentError("source authenticated client PID differs from ledger"))
    mailbox = parse(Int64, string(properties["pipewireao.source-control.instance"]))
    mailbox > 0 && (instance === nothing || mailbox == instance) ||
        throw(ArgumentError("source mailbox incarnation changed"))
    names = PipeWireAORTC.SourceControl.SNAPSHOT_NAMES
    snapshot = source_fields(node, "pipewireao.source-snapshot.", names)
    for key in ("version", "instance", "generation", "report-generation")
        source_integer(snapshot[key], key; positive = true)
    end
    for key in ("kind", "completed-token", "result", "sequence", "report-sequence")
        source_integer(snapshot[key], key)
    end
    snapshot["version"] == 1 &&
    snapshot["instance"] == mailbox &&
    snapshot["result"] == 0 &&
    snapshot["kind"] <= 3 ||
        throw(ArgumentError("invalid native source snapshot identity/result"))
    snapshot["running"] isa Bool &&
    snapshot["completed"] isa Bool &&
    !(snapshot["running"] && snapshot["completed"]) ||
        throw(ArgumentError("invalid native source run state"))
    snapshot["report-generation"] <= snapshot["generation"] && (
        snapshot["report-generation"] != snapshot["generation"] ||
        snapshot["report-sequence"] <= snapshot["sequence"]
    ) || throw(ArgumentError("source report cursor exceeds acquisition cursor"))
    run_names = (
        "pipewireao.run-control.version",
        "pipewireao.run-control.completed-token",
        "pipewireao.run-control.result",
        "pipewireao.run-control.actual-state",
    )
    run = source_fields(node, "pipewireao.run-control.", run_names)
    source_integer(run["version"], "run version"; positive = true)
    source_integer(run["result"], "run result")
    source_integer(run["completed-token"], "run completed-token"; positive = true)
    run["version"] == 1 &&
    run["result"] == 0 &&
    run["actual-state"] in ("running", "stopped") ||
        throw(ArgumentError("invalid native source run acknowledgement"))
    snapshot["completed-token"] >= run["completed-token"] ||
        throw(ArgumentError("source snapshot predates run acknowledgement"))
    return Dict(
        "profile" => source["control-protocol"],
        "node" => name,
        "node_id" => node_identity.id,
        "node_serial" => node_identity.serial,
        "owner_pid" => pid,
        "instance" => mailbox,
        "snapshot" => snapshot,
        "run_ack" => run,
    )
end

function validate_source_report(report, observation)
    snapshot = observation["snapshot"]
    for key in ("owner_pid", "source_instance", "generation")
        source_integer(report[key], "report " * key; positive = true)
    end
    source_integer(report["sequence"], "report sequence")
    report["owner_pid"] == observation["owner_pid"] &&
    report["source_instance"] == observation["instance"] &&
    report["generation"] == snapshot["report-generation"] &&
    report["sequence"] == snapshot["report-sequence"] || throw(
        ArgumentError("saved source report differs from acknowledged report cursor/owner"),
    )
    isempty(get(report, "failures", [])) ||
        throw(ArgumentError("source report retains failures"))
    return nothing
end

function inspect_aos_source(
    selected, destination, ledger, source, node_identity, name; instance = nothing
)
    owner = ledger["owners"][ledger["source_role"]]
    S.process_identity(owner["pid"], UInt64(owner["start-ticks"]), owner["cgroup"]) ||
        error("source process incarnation changed before inspection")
    paths = D.installed_paths(selected.prefix)
    result = C.run_checked(
        [joinpath(selected.prefix, "bin/pwao-dump"), "-N", "-r", ledger["remote"]];
        env = merge(Dict(ENV), Dict("LD_LIBRARY_PATH" => paths["library"])),
        timeout = 8,
        maximum_output_bytes = 16 * 1024 * 1024,
    )
    result.returncode == 0 || error("source native inspection failed: $(result.stderr)")
    path = joinpath(destination, name * "-graph.json")
    write(path, result.stdout)
    observation = decode_aos_source(
        C.read_json(path), source, owner, node_identity; instance
    )
    report = C.read_json(
        joinpath(dirname(ledger["remote"]), source["control-node"] * "-report.json")
    )
    validate_source_report(report, observation)
    observation["report"] = report
    S.process_identity(owner["pid"], UInt64(owner["start-ticks"]), owner["cgroup"]) ||
        error("source process incarnation changed during inspection")
    return observation
end

function require_aos_hold(before, after)
    snapshot, previous = after["snapshot"], before["snapshot"]
    all(
        key -> after[key] == before[key],
        ("node_id", "node_serial", "owner_pid", "instance"),
    ) || throw(ArgumentError("source identity changed across fault"))
    !snapshot["running"] &&
    after["run_ack"]["actual-state"] == "stopped" &&
    after["run_ack"]["completed-token"] > before["run_ack"]["completed-token"] &&
    snapshot["generation"] == previous["generation"] &&
    snapshot["sequence"] >= previous["sequence"] ||
        throw(ArgumentError("source has no fresh held acknowledgement after fault"))
    return nothing
end

function journal_records(unit, invocation, pid, destination, label)
    result = C.run_checked(
        [
            "journalctl",
            "--user",
            "--no-pager",
            "--all",
            "-o",
            "json",
            "-u",
            unit,
            "_SYSTEMD_INVOCATION_ID=" * invocation,
            "_PID=" * string(pid),
        ];
        timeout = 8,
        maximum_output_bytes = 16 * 1024 * 1024,
    )
    result.returncode == 0 ||
        error("exact owner journal inspection failed: $(result.stderr)")
    write(joinpath(destination, label * "-journal.jsonl"), result.stdout)
    records = [C.parse_json(line) for line in split(result.stdout, '\n'; keepempty = false)]
    for record in records
        record["_SYSTEMD_USER_UNIT"] == unit &&
        record["_SYSTEMD_INVOCATION_ID"] == invocation &&
        record["_PID"] == string(pid) ||
            error("journal entry belongs to a different owner incarnation")
    end
    return records
end

journal_time(record) = parse(UInt64, record["__MONOTONIC_TIMESTAMP"])

function policy_fault_evidence(records, selected, injection; source_records = [])
    faults = sort(
        filter(record -> occursin("AO session fault: ", record["MESSAGE"]), records);
        by = journal_time,
    )
    isempty(faults) &&
        throw(ArgumentError("exact manager journal has no native policy Fault"))
    first_fault = first(faults)
    reason = first_fault["MESSAGE"]
    if selected.case == "link-removal"
        id = match(r"\bid=(\d+)(?: |$)", reason)
        serial = match(r"\bserial=\"(\d+)\"", reason)
        occursin("Required registry incarnation removed", reason) &&
        occursin("kind=\"link\"", reason) &&
        id !== nothing &&
        serial !== nothing &&
        parse(UInt32, id[1]) == injection.identity.id &&
        parse(UInt64, serial[1]) == injection.identity.serial || throw(
            ArgumentError("first policy Fault does not identify the injected owned link"),
        )
    end
    uncertain = filter(
        record -> occursin(
            "AO source hold uncertain; systemd emergency cleanup required:",
            record["MESSAGE"],
        ),
        records,
    )
    all(record -> journal_time(record) >= journal_time(first_fault), uncertain) ||
        throw(ArgumentError("source hold uncertainty predates the first policy Fault"))
    timeouts = filter(
        record ->
            occursin("correction_command.sequence", record["MESSAGE"]) &&
            occursin("timed out", record["MESSAGE"]),
        source_records,
    )
    all(
        record ->
            record["_BOOT_ID"] == first_fault["_BOOT_ID"] &&
            journal_time(record) > journal_time(first_fault),
        timeouts,
    ) || throw(
        ArgumentError("source command timeout was logged before the injected policy Fault"),
    )
    return Dict(
        "first_fault" => first_fault,
        "source_hold_uncertain" => uncertain,
        "source_command_timeouts" => timeouts,
    )
end

function require_fault_outcome(outcome, policy, cleanup = nothing)
    if outcome == "held"
        isempty(policy["source_hold_uncertain"]) ||
            throw(ArgumentError("held outcome also published source Hold uncertainty"))
    elseif outcome == "policy-shutdown"
        !isempty(policy["source_hold_uncertain"]) &&
        cleanup !== nothing &&
        get(cleanup, "cleanup_complete", false) === true &&
        isempty(get(cleanup, "cleanup_errors", [])) || throw(
            ArgumentError("policy shutdown lacks unknown-Hold and complete cleanup proof"),
        )
    else
        throw(ArgumentError("unknown fault outcome"))
    end
    return nothing
end

_no_session_progress(handle, destination, ledger) = nothing

function run_case(selected; progress = _no_session_progress)
    !ispath(selected.stage) && !islink(selected.stage) || error("stage root must be fresh")
    spec = D.profile(joinpath(selected.package, "deployment.conf"), selected.prefix)
    session = D.decode(D.relative_asset(selected.package, spec["session"]), selected.prefix)
    get(session, "profile", nothing) == "development" &&
    get(session, "authority", nothing) == "none" ||
        error("qualification requires session profile=development and authority=none")
    source = qualification_source(spec)
    aos_source = source["control-protocol"] == "pipewireao.source-control/1"
    if selected.case == "sink-removal"
        selected.sink in getindex.(session["sinks"], "node.name") ||
            error("sink is not declared")
    elseif selected.case == "controller-exit"
        role = selected.controller
        role != spec["source-owner"] &&
        role != "core" &&
        any(owner -> owner["role"] == role, spec["owners"]) &&
        any(graph -> spec["node-owners"][graph["node.name"]] == role, session["graphs"]) ||
            error("controller role must be a declared external graph owner")
    end
    mkpath(selected.stage; mode = 0o700)
    receipt = Dict{String,Any}(
        "case" => selected.case,
        "package" => selected.package,
        "deployment_sha256" => C.sha256_file(joinpath(selected.package, "deployment.conf")),
        "rtc_runtime" => runtime_cohort(selected.package, spec, selected.prefix),
        "source_protocol" => source["control-protocol"],
        "startup_budget_s" => startup_budget(spec),
        "test_sha256" => C.sha256_file(@__FILE__),
        "rtc_version" => string(pkgversion(PipeWireAORTC)),
        "sdk_version" => string(pkgversion(PipeWireAO)),
        "runtime_source_sha256" => C.sha256_file(
            joinpath(pkgdir(PipeWireAORTC), "src", "deployment", "session_runtime.jl")
        ),
        "completed" => false,
    )
    save() =
        C.write_json(joinpath(selected.stage, "qualification.json"), receipt; atomic = true)
    save()
    handle = nothing
    first_stage = joinpath(selected.stage, "faulted")
    try
        handle = W.start!(
            selected.package,
            first_stage;
            prefix = selected.prefix,
            deadline = clock() + startup_budget(spec),
        )
        ready = W.session_status(handle)
        ledger = W.final_record(first_stage)
        receipt["rtc_runtime"] = runtime_cohort(
            joinpath(first_stage, "installed"),
            spec,
            selected.prefix;
            expected = receipt["rtc_runtime"],
            process = (pid = handle.main_pid, binding = ledger["session_process"]),
        )
        receipt["first_ledger"] = ledger
        receipt["ready_status"] = session_phase(handle, "Ready")
        receipt["running_status"] = session_phase(handle, "Running"; start = true)
        receipt["running_progress"] = progress(handle, first_stage, ledger)
        save()
        verify_owners(ledger)
        with_registry(ledger["remote"]) do loop, core, registry
            before = snapshot(loop, registry)
            captured = owned_nodes(before, spec, ledger)
            links = cohort_links(before)
            checked(!isempty(links), "admitted session has no captured links")
            owned_ids = Set(x.identity.id for x in values(captured))
            all(
                x ->
                    parse(UInt32, x.properties["link.output.node"]) in owned_ids &&
                    parse(UInt32, x.properties["link.input.node"]) in owned_ids,
                links,
            ) || error("session link escapes the captured node cohort")
            receipt["nodes_before"], receipt["links_before"] = captured, links
            source_before = if aos_source
                observation = inspect_aos_source(
                    selected,
                    first_stage,
                    ledger,
                    source,
                    captured[source["control-node"]].identity,
                    "source-before-fault",
                )
                checked(
                    observation["snapshot"]["running"],
                    "source did not acknowledge Running before fault",
                )
                receipt["source_before_fault"] = observation
                observation
            else
                nothing
            end
            receipt["injection"] = inject!(
                selected, spec, session, ledger, loop, core, registry, captured, links
            )
            save()
            observations = get!(receipt, "fault_observation_errors", Any[])
            outcome = await(25, "held Fault or native policy shutdown") do
                active = exact_manager(
                    handle, S.properties(handle.unit; deadline = clock() + 8)
                )
                active || return "policy-shutdown"
                try
                    status = W.control!(handle, Command(:status); deadline = clock() + 8)
                    status["ok"] === true && status["state"] == "Fault" || return nothing
                    receipt["fault_status"] = status
                    source_status = if aos_source
                        observation = inspect_aos_source(
                            selected,
                            first_stage,
                            ledger,
                            source,
                            captured[source["control-node"]].identity,
                            "source-after-fault";
                            instance = source_before["instance"],
                        )
                        if observation["snapshot"]["running"] ||
                            observation["run_ack"]["completed-token"] <=
                           source_before["run_ack"]["completed-token"]
                            return nothing
                        end
                        require_aos_hold(source_before, observation)
                        observation
                    else
                        value = W.source_status(
                            ready, source["instrument"]; deadline = clock() + 8
                        )
                        value["ok"] === true && value["state"] == "paused" ||
                            return nothing
                        value
                    end
                    receipt["source_after_fault"] = source_status
                    isempty(cohort_links(snapshot(loop, registry))) || return nothing
                    return "held"
                catch error
                    message = sprint(showerror, error)
                    if isempty(observations) || last(observations)["error"] != message
                        push!(
                            observations, Dict("observed_at" => clock(), "error" => message)
                        )
                        save()
                    end
                    return nothing
                end
            end
            receipt["fault_outcome"] = outcome
            save()
            if outcome == "held"
                # A finite window checks this cohort, without claiming a general timing proof.
                for _ in 1:3
                    sleep(0.2)
                    checked(
                        W.control!(handle, Command(:status); deadline = clock() + 8)["state"] ==
                        "Fault",
                        "faulted session changed lifecycle without readmission",
                    )
                    objects = snapshot(loop, registry)
                    checked(isempty(cohort_links(objects)), "session links reappeared")
                    verify_nodes(captured, objects, spec, selected)
                    verify_owners(
                        ledger;
                        missing = selected.case == "controller-exit" ? selected.controller :
                                  nothing,
                    )
                end
            end
        end
        # A closed/deactivating manager is observed only; cleanup! sends no redundant stop.
        receipt["fault_cleanup"] = cleanup!(handle, first_stage; failed = true)
        manager_journal = journal_records(
            handle.unit, handle.invocation, handle.main_pid, first_stage, "manager"
        )
        owner = ledger["owners"][ledger["source_role"]]
        source_journal = journal_records(
            owner["unit"], owner["invocation"], owner["pid"], first_stage, "source"
        )
        receipt["policy_fault_evidence"] = policy_fault_evidence(
            manager_journal, selected, receipt["injection"]; source_records = source_journal
        )
        require_fault_outcome(
            receipt["fault_outcome"],
            receipt["policy_fault_evidence"],
            receipt["fault_cleanup"],
        )
        save()
        handle = nothing
        second_stage = joinpath(selected.stage, "readmitted")
        handle = W.start!(
            selected.package,
            second_stage;
            prefix = selected.prefix,
            deadline = clock() + startup_budget(spec),
        )
        aos_source || W.session_status(handle)
        fresh = session_phase(handle, "Ready")
        second = W.final_record(second_stage)
        receipt["fresh_rtc_runtime"] = runtime_cohort(
            joinpath(second_stage, "installed"),
            spec,
            selected.prefix;
            expected = receipt["rtc_runtime"],
            process = (pid = handle.main_pid, binding = second["session_process"]),
        )
        checked(
            second["session_uuid"] != ledger["session_uuid"], "fresh session reused UUID"
        )
        checked(
            handle.invocation != ledger["invocation"], "fresh session reused invocation"
        )
        for (role, old) in ledger["owners"]
            PipeWireAORTC.SessionLaunch.is_optional(old) && continue
            new = second["owners"][role]
            checked(
                (new["pid"], new["start-ticks"], new["invocation"]) !=
                (old["pid"], old["start-ticks"], old["invocation"]),
                "fresh owner reused incarnation: $role",
            )
        end
        receipt["fresh_ready_status"] = fresh
        receipt["fresh_running_status"] = session_phase(handle, "Running"; start = true)
        receipt["fresh_running_progress"] = progress(handle, second_stage, second)
        verify_owners(second)
        receipt["fresh_ledger"] = second
        receipt["fresh_cleanup"] = cleanup!(handle, second_stage; failed = false)
        handle = nothing
        receipt["completed"] = true
        save()
    catch error
        receipt["failure"] = sprint(showerror, error)
        save()
        rethrow()
    finally
        if handle !== nothing
            cleanup_error = try
                if handle.stop_attempted
                    reconcile_cleanup!(handle, handle.stage_root)
                else
                    cleanup!(handle, handle.stage_root; failed = true)
                end
                nothing
            catch error
                sprint(showerror, error)
            end
            receipt["failure_cleanup_error"] = cleanup_error
            save()
        end
    end
end

function main(args = ARGS)
    selected = options(args)
    if selected === nothing
        print(USAGE)
    else
        @testset "actual RTC $(selected.case)" begin
            run_case(selected)
        end
    end
end

abspath(PROGRAM_FILE) == (@__FILE__) && main()

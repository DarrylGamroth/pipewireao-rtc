# One-shot ordinary unit installation, startup reconciliation and removal.
# This code does not admit a session or release scientific ingress.
const LAUNCH_RECORD_BYTES = 1024 * 1024

read_launch_record(path) = Common.read_json(path; maximum = LAUNCH_RECORD_BYTES)

# Keep the live in-memory record intact. On overflow, replace only diagnostic
# text in the persisted copy. Identity, retained intent and failure flags survive.
function write_launch_record(path, record)
    payload = Common.json_payload(record)
    if ncodeunits(payload) > LAUNCH_RECORD_BYTES
        compact = deepcopy(record)
        compact["diagnostics_truncated"] = true
        notice = "Diagnostic truncated. See service journal."
        for key in ("analysis_errors", "cleanup_errors")
            isempty(get(compact, key, ())) && continue
            @warn "Launch diagnostics exceeded the record limit" key errors = compact[key]
            compact[key] = [notice]
        end
        for item in (compact, values(get(compact, "owners", ()))...)
            item isa AbstractDict || continue
            message = get(item, "error", nothing)
            message isa AbstractString && !isempty(message) || continue
            @warn "Launch error exceeded the record limit" message
            item["error"] = notice
        end
        payload = Common.json_payload(compact)
        ncodeunits(payload) <= LAUNCH_RECORD_BYTES ||
            throw(ArgumentError("required launch record exceeds size bound"))
    end
    return Common.write_payload(path, payload; atomic = true)
end

save_unit_record!(runtime, record) =
    write_launch_record(joinpath(runtime, "launch.json"), record)

function runtime_unit_directory()
    root = get(ENV, "XDG_RUNTIME_DIR", "")
    isabspath(root) &&
    isdir(root) &&
    !islink(root) &&
    stat(root).uid == ccall(:getuid, Cuint, ()) ||
        fail("user runtime directory is unavailable")
    directory = joinpath(root, "systemd", "user")
    mkpath(directory)
    islink(dirname(directory)) || islink(directory) ?
    fail("runtime systemd unit directory must not be a symlink") : nothing
    stat(directory).uid == ccall(:getuid, Cuint, ()) ||
        fail("runtime systemd unit directory belongs to another user")
    return directory
end

function install_fragment!(
    unit,
    text,
    runtime,
    record;
    deadline = nothing,
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
)
    path = joinpath(runtime, "units", unit)
    link = joinpath(runtime_unit_directory(), unit)
    ispath(path) || islink(path) || ispath(link) || islink(link) ?
    fail("invocation unit name is already reserved: $unit") : nothing
    properties(unit; deadline, clock)["LoadState"] == "not-found" ||
        fail("unit name is already loaded: $unit")
    mkpath(dirname(path); mode = 0o700)
    temporary, io = mktemp(dirname(path); cleanup = false)
    try
        chmod(temporary, 0o600)
        write(io, text)
        close(io)
        mv(temporary, path)
    finally
        isopen(io) && close(io)
        ispath(temporary) && rm(temporary)
    end
    record["unit_files"][unit] = Dict("path" => path, "sha256" => Common.sha256_file(path))
    save_unit_record!(runtime, record) # Retain intent before installing the manager link.
    symlink(path, link) # Exclusive creation; never replace an existing unit.
    return path
end

function verify_fragment!(
    unit,
    record;
    placement = nothing,
    ordinary = false,
    deadline = nothing,
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
)
    entry = record["unit_files"][unit]
    path = entry["path"]
    extra = "FragmentPath,DropInPaths"
    service = endswith(unit, ".service")
    service &&
        (extra *= ",Type,Restart,KillMode,CPUAffinity,LimitRTPRIO,LimitMEMLOCK,UMask")
    ordinary && (extra *= ",RestrictRealtime,Nice")
    values = properties(unit; extra, deadline, clock)
    values["LoadState"] == "loaded" &&
    isempty(values["DropInPaths"]) &&
    isfile(values["FragmentPath"]) &&
    realpath(values["FragmentPath"]) == realpath(path) &&
    Common.sha256_file(path) == entry["sha256"] ||
        fail("loaded unit definition differs: $unit")
    if service
        role = unit[(ncodeunits(PREFIX*record["invocation"]*"-")+1):(end-8)]
        placement === nothing && (placement = record["owners"][role]["placement"])
        if ordinary
            _unit_cpus(values["CPUAffinity"]) == sort(placement["cpus"]) &&
            values["LimitRTPRIO"] == "0" &&
            values["RestrictRealtime"] == "yes" &&
            values["Nice"] == "10" ||
                fail("loaded optional analysis resource policy differs: $unit")
        end
        values["Type"] == "exec" &&
        values["Restart"] == "no" &&
        values["KillMode"] == "control-group" &&
        values["UMask"] == "0077" &&
        (ordinary || values["CPUAffinity"] == string(placement["leader-cpu"])) &&
        (ordinary || values["LimitRTPRIO"] == "95") &&
        values["LimitMEMLOCK"] == "4294967296" ||
            fail("loaded owner resource/lifetime policy differs: $unit")
    end
    return nothing
end

# The user manager canonicalizes adjacent CPUs as ranges (for example 6-7),
# regardless of whether CPUAffinity was written as "6 7".
function _unit_cpus(value)
    return unique!(Placement.cpus_from_list(join(split(value), ',')))
end

function reload_fragments!(record)
    result = checked(["systemctl", "--user", "daemon-reload"]; timeout = 20)
    result.returncode == 0 || fail("cannot load invocation service definitions")
    for unit in keys(record["unit_files"])
        verify_fragment!(unit, record)
    end
end

function start_services!(services, unit, runtime, record)
    for service in services
        launching!(service)
        merge!(record["owners"][service.role], SystemdOwners.record(service))
    end
    save_unit_record!(runtime, record) # All roles retained before a single submission.
    errors = String[]
    try
        result = checked(["systemctl", "--user", "start", unit]; timeout = 20)
        result.returncode == 0 || push!(errors, "systemd start failed for $unit")
    catch error
        push!(errors, "systemd start outcome uncertain: " * sprint(showerror, error))
    end
    # A failed target transaction can leave running owners. Reconcile all of
    # them before reporting failure; target activation alone proves nothing.
    for service in services
        try
            verify_fragment!(service.unit, record)
            retain!(service, properties(service.unit))
            verify!(service)
        catch error
            uncertain!(service)
            service.error = sprint(showerror, error)
            push!(errors, service.role * ": " * service.error)
        end
        merge!(record["owners"][service.role], SystemdOwners.record(service))
        save_unit_record!(runtime, record)
    end
    isempty(errors) || fail(join(errors, "; "))
    return nothing
end

function cancel_start_jobs!(
    invocation, deadline; clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock()
)
    deadline = deadline_ns(deadline)
    previous = nothing
    while true
        current = Clocks.time_nanos(clock)
        previous === nothing || current >= previous || fail("systemd owner clock regressed")
        previous = current
        current < deadline || break
        jobs = listed_jobs(invocation; deadline, clock)
        isempty(jobs) && return nothing
        for job in jobs
            cancel_job(job.first; deadline, clock)
        end
    end
    fail("invocation start jobs did not quiesce")
end

function verify_cleanup_fragment!(
    runtime, record, unit, deadline; clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock()
)
    entry = record["unit_files"][unit]
    directory = runtime_unit_directory()
    removing = get(record, "unit_file_removal_started", false)
    path = joinpath(runtime, "units", unit)
    entry["path"] == path &&
    !islink(path) &&
    (
        (isfile(path) && Common.sha256_file(path) == entry["sha256"]) ||
        (removing && !ispath(path))
    ) || fail("cleanup unit fragment differs: $unit")
    link = joinpath(directory, unit)
    (islink(link) && readlink(link) == path) ||
        (!ispath(link) && !islink(link)) ||
        fail("cleanup unit link differs: $unit")
    values = properties(unit; extra = "FragmentPath,DropInPaths", deadline, clock)
    isempty(values["DropInPaths"]) && (
        values["LoadState"] == "not-found" ||
        (isfile(values["FragmentPath"]) && realpath(values["FragmentPath"]) == path) ||
        (removing && !ispath(path) && values["FragmentPath"] in (path, link))
    ) || fail("cleanup loaded unit definition differs: $unit")
    return nothing
end

function remove_fragments!(
    runtime, record, deadline; clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock()
)
    files = get(record, "unit_files", Dict())
    isempty(files) && return nothing # Older launch records have transient services.
    directory = runtime_unit_directory()
    prefix = PREFIX * record["invocation"] * "-"
    roles = keys(record["owners"])
    # Validate the entire set before removing any file.
    for unit in keys(files)
        (
            unit == cohort_name(record["invocation"]) ||
            unit in (prefix * role * ".service" for role in roles)
        ) || fail("cleanup ledger names a foreign unit")
        verify_cleanup_fragment!(runtime, record, unit, deadline; clock)
        quiescent_unit(unit; deadline, clock) || fail("cleanup unit remains active: $unit")
    end
    record["unit_file_removal_started"] = true
    save_unit_record!(runtime, record) # Recovery can recognize our own partial removal.
    for (unit, entry) in files
        link = joinpath(directory, unit)
        islink(link) && rm(link)
        isfile(entry["path"]) && rm(entry["path"])
    end
    result = checked(
        ["systemctl", "--user", "daemon-reload"]; timeout = 20, deadline, clock
    )
    result.returncode == 0 || fail("cannot unload invocation service definitions")
    record["unit_files_removed"] = true
    return nothing
end

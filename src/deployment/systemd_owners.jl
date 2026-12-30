module SystemdOwners

using ..Common
import ..Placement
using Hsm: @hsmdef, @statedef, @on_initial, @on_event
import Hsm
import Clocks

export Coordinator,
    Service, pid, alive, failure, record, verify!, stop!, launching!, running!, uncertain!

const SESSION_UNIT = r"^pipewireao-session@([a-z0-9][a-z0-9-]{0,39})\.service$"

function session_instance(unit::AbstractString)
    matched = match(SESSION_UNIT, unit)
    matched === nothing && throw(ArgumentError("invalid RTC session unit name"))
    return only(matched.captures)
end

function user_runtime()
    user_runtime = get(ENV, "XDG_RUNTIME_DIR", "")
    isabspath(user_runtime) && isdir(user_runtime) ||
        throw(ArgumentError("XDG_RUNTIME_DIR must identify the user manager runtime"))
    return user_runtime
end

function runtime_directory(unit::AbstractString)
    instance = session_instance(unit)
    return joinpath(user_runtime(), "pipewireao-session-" * instance)
end

const PREFIX = "pipewireao-owner-"
const NONCE = r"^[0-9a-f]{32}$"
cohort_name(invocation) = PREFIX * valid_invocation(invocation) * "-cohort.target"
const ROLE = r"^[a-z][a-z0-9-]{0,31}$"
const SHOW_FIELDS = "Id,LoadState,ActiveState,MainPID,InvocationID,ControlGroup"
# Compatibility for one-shot callers whose public deadlines still use seconds.
monotonic() = Clocks.time_nanos(Clocks.SystemNanoClock()) / 1.0e9

# Existing one-shot callers may supply absolute seconds. New internal callers
# retain Clocks' signed nanoseconds until subprocess/sleep boundaries.
deadline_ns(value::Int64) = value
function deadline_ns(value::Real)
    nanos = value * 1.0e9
    isfinite(nanos) && typemin(Int64) <= nanos < Float64(typemax(Int64)) ||
        fail("systemd deadline must fit signed nanoseconds")
    return floor(Int64, nanos)
end
function duration_ns(value::Real)
    isfinite(value) && value >= 0 || fail("invalid systemd timeout")
    nanos = value * 1.0e9
    nanos < Float64(typemax(Int64)) || fail("systemd timeout exceeds signed nanoseconds")
    return floor(Int64, nanos)
end

struct OwnerError <: Exception
    message::String
end
Base.showerror(io::IO, error::OwnerError) = print(io, error.message)
fail(message) = throw(OwnerError(message))

include("systemd_bus.jl")

function notify_ready!()
    result = ccall((:sd_notify, "libsystemd.so.0"), Cint, (Cint, Cstring), 0, "READY=1")
    result > 0 || throw(ArgumentError("systemd readiness notification failed (result $result)"))
    return nothing
end

struct Coordinator
    unit::String
    invocation::String
    cgroup::String
    launcher::String
end
Coordinator(unit::String, invocation::String, cgroup::String) =
    Coordinator(unit, invocation, cgroup, "")

"""
    Service(coordinator, role)

Create the pending client record for one named systemd unit in a deployment
cohort. One control task owns its Hsm and retained process identity. systemd
owns the process lifetime. The read-only `state` property reports client
bookkeeping; use `verify!` to check the actual retained incarnation.
"""
@hsmdef mutable struct Service
    coordinator::Coordinator
    role::String
    unit::String
    main_pid::Int
    invocation::String
    start_ticks::UInt64
    cgroup::String
    error::String
end

@statedef Service :Pending
@statedef Service :Launching
@statedef Service :Running
@statedef Service :Stopped
@statedef Service :Uncertain
@statedef Service :StopFailed

@on_initial function (service::Service, ::Root)
    return Hsm.transition!(service, :Pending)
end
@on_event function (service::Service, ::Root, ::LaunchRequested, _)
    return Hsm.transition!(service, :Launching)
end
@on_event function (service::Service, ::Root, ::RunningRecorded, _)
    return Hsm.transition!(service, :Running)
end
@on_event function (service::Service, ::Root, ::LaunchUncertain, _)
    return Hsm.transition!(service, :Uncertain)
end
@on_event function (service::Service, ::Root, ::IdentityRetained, values)
    retain_identity!(service, values)
    return Hsm.transition!(service, :Running)
end
@on_event function (service::Service, ::Running, ::Verified, timing)
    verify_identity(service; timing.manager, timing.deadline, timing.clock)
    return Hsm.EventHandled
end
@on_event function (service::Service, ::Root, ::Verified, _)
    fail("owner service has no retained running identity")
end
@on_event function (service::Service, ::Running, ::FailureChecked, _)
    check_failure!(service)
    return Hsm.EventHandled
end
@on_event function (service::Service, ::Root, ::FailureChecked, _)
    return Hsm.EventHandled
end
@on_event function (service::Service, ::Pending, ::Stop, _)
    return Hsm.EventHandled
end
@on_event function (service::Service, ::Stopped, ::Stop, _)
    return Hsm.EventHandled
end
@on_event function (service::Service, ::Root, ::Stop, timing)
    if stop_result(service, timing.grace; clock = timing.clock) === :uncertain
        Hsm.transition!(service, :Uncertain)
        fail("owner launch identity was never retained; refusing to stop uncertain unit")
    end
    return Hsm.transition!(service, :Stopped)
end
@on_event function (service::Service, ::Root, ::StopFailed, error)
    Hsm.transition!(service, :StopFailed)
    service.error = sprint(showerror, error)
    return Hsm.EventHandled
end

const SERVICE_STATES = (;
    Pending = :pending,
    Launching = :launching,
    Running = :running,
    Stopped = :stopped,
    Uncertain = :uncertain,
    StopFailed = :stop_failed,
)
Base.getproperty(service::Service, name::Symbol) =
    name === :state ? getproperty(SERVICE_STATES, Hsm.current(service)) :
    getfield(service, name)
Base.propertynames(service::Service, private::Bool = false) =
    private ? (fieldnames(typeof(service))..., :state) :
    (
        :coordinator,
        :role,
        :unit,
        :main_pid,
        :invocation,
        :start_ticks,
        :cgroup,
        :state,
        :error,
    )

"""
    launching!(service)

Dispatch launch-submission bookkeeping and return `nothing`. The caller submits
the unit separately; this event does not start a process or prove readiness.
"""
function launching!(service::Service)
    Hsm.dispatch!(service, :LaunchRequested)
    return nothing
end
"""
    running!(service)

Dispatch running bookkeeping after the caller populates the retained process
identity. Return `nothing`. This event performs no systemd query; use `verify!`
when admission requires proof of that exact incarnation.
"""
function running!(service::Service)
    Hsm.dispatch!(service, :RunningRecorded)
    return nothing
end
"""
    uncertain!(service)

Dispatch an uncertain launch outcome and return `nothing`. Retained identity and
error details remain available for cleanup checks; this event authorizes no
replacement process or retry.
"""
function uncertain!(service::Service)
    Hsm.dispatch!(service, :LaunchUncertain)
    return nothing
end

function valid_invocation(value)
    text = lowercase(String(value))
    occursin(NONCE, text) || fail("invalid systemd invocation identity")
    return text
end

function Service(owner::Coordinator, role::AbstractString)
    occursin(ROLE, role) || fail("invalid owner role")
    Service(
        owner,
        String(role),
        PREFIX * owner.invocation * "-" * role * ".service",
        0,
        "",
        0,
        "",
        "",
    )
end

function checked(
    argv;
    timeout = 5,
    run_command = Common.run_checked,
    deadline = nothing,
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
)
    if deadline !== nothing
        current = Clocks.time_nanos(clock)
        remaining = Base.checked_sub(deadline_ns(deadline), current)
        remaining > 0 || fail("systemd owner operation exceeded its deadline")
        timeout = min(timeout, remaining / 1.0e9)
    end
    run_command(argv; timeout, maximum_output_bytes = 64 * 1024)
end

function properties(
    unit::AbstractString;
    extra = "",
    deadline = nothing,
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
)
    base = endswith(unit, ".target") ? "Id,LoadState,ActiveState,InvocationID" : SHOW_FIELDS
    fields = isempty(extra) ? base : base * "," * extra
    result = checked(
        ["systemctl", "--user", "show", "--no-pager", "--property=" * fields, String(unit)];
        deadline,
        clock,
    )
    result.returncode == 0 ||
        fail("cannot query systemd unit $unit: $(strip(result.stderr))")
    values = parse_properties(result.stdout)
    for field in split(fields, ',')
        # systemctl omits an empty ExecStopPost command array, even with --all.
        field == "ExecStopPost" && get!(values, field, "")
        haskey(values, field) || fail("missing systemd property $field for $unit")
    end
    if endswith(unit, ".target") # Targets own jobs, not processes or cgroups.
        values["MainPID"] = "0"
        values["ControlGroup"] = ""
    end
    get(values, "Id", "") == unit ||
        fail("systemd returned a different unit identity for $unit")
    return values
end

unit_properties(::Nothing, unit; kwargs...) = properties(unit; kwargs...)

function parse_properties(output::AbstractString)
    values = Dict{String,String}()
    for line in split(output, '\n'; keepempty = false)
        pair = split(line, '='; limit = 2)
        length(pair) == 2 || fail("malformed systemd property output")
        haskey(values, pair[1]) && fail("duplicate systemd property $(pair[1])")
        values[pair[1]] = pair[2]
    end
    return values
end

function proc_cgroup(pid::Integer)
    for line in eachline("/proc/$pid/cgroup")
        startswith(line, "0::/") && return line[4:end]
    end
    fail("unified cgroup unavailable for process $pid")
end

function start_ticks(pid::Integer)
    stat = read("/proc/$pid/stat", String)
    close = findlast(')', stat)
    close === nothing && fail("malformed process stat for $pid")
    fields = split(strip(stat[nextind(stat, close):end]))
    length(fields) >= 20 || fail("incomplete process stat for $pid")
    value = tryparse(UInt64, fields[20]) # Field 22, after pid and comm.
    value === nothing && fail("invalid process start time for $pid")
    return value
end

_process_read_failure(error, fallback) = throw(error)
_process_read_failure(error::Union{Base.IOError,Base.SystemError}, fallback) = fallback
_owner_cpu(cpu) = fail("invalid owner CPU envelope or leader")
_owner_cpu(cpu::Int) = cpu >= 2 || fail("invalid owner CPU envelope or leader")
_owner_cpu_envelope(cpus, cpu) = fail("invalid owner CPU envelope or leader")
function _owner_cpu_envelope(cpus::AbstractVector, cpu::Int)
    !isempty(cpus) || fail("invalid owner CPU envelope or leader")
    foreach(_owner_cpu, cpus)
    length(unique(cpus)) == length(cpus) && cpu in cpus ||
        fail("invalid owner CPU envelope or leader")
    return nothing
end

function process_identity(pid::Integer, ticks::UInt64, group::AbstractString)
    old_process_exists(pid, ticks) || return false
    try
        observed = proc_cgroup(pid)
        return (observed == group || startswith(observed, group * "/")) &&
               old_process_exists(pid, ticks)
    catch error
        return _process_read_failure(error, false)
    end
end

function old_process_exists(pid::Integer, ticks::UInt64)
    pid > 0 && isfile("/proc/$pid/stat") || return false
    try
        return start_ticks(pid) == ticks
    catch error
        return _process_read_failure(error, false)
    end
end

function maybe_start_ticks(pid::Integer)
    pid > 0 && isfile("/proc/$pid/stat") || return nothing
    try
        return start_ticks(pid)
    catch error
        return _process_read_failure(error, nothing)
    end
end

property_pid(value::Integer) = Int(value)
property_pid(value::AbstractString) = tryparse(Int, value)

function parsed_pid(values)
    value = property_pid(values["MainPID"])
    value !== nothing && value > 0 || fail("owner systemd MainPID is unavailable")
    return value
end

function retain_identity!(service::Service, values)
    values["LoadState"] == "loaded" || fail("owner unit did not load")
    group = values["ControlGroup"]
    startswith(group, "/") && group != "/" || fail("owner cgroup is unavailable")
    invocation = valid_invocation(values["InvocationID"])
    service.invocation = invocation
    service.cgroup = group
    main = parsed_pid(values)
    ticks = start_ticks(main)
    observed = proc_cgroup(main)
    (observed == group || startswith(observed, group * "/")) ||
        fail("owner MainPID lies outside its unit cgroup")
    service.main_pid = main
    service.start_ticks = ticks
    return nothing
end
function retain!(service::Service, values)
    Hsm.dispatch!(service, :IdentityRetained, values)
    return service
end

validate_placement(placement) = fail("owner placement contract must be a mapping")
function validate_placement(placement::AbstractDict)
    cpus = get(placement, "cpus", nothing)
    cpu = get(placement, "leader-cpu", nothing)
    _owner_cpu_envelope(cpus, cpu)
    return cpu, sort(cpus)
end

"""
    pid(service)

Return the main PID retained for the owner service.
"""
pid(service::Service) = service.main_pid
function check_failure!(service::Service)
    if isempty(service.error) && !alive(service)
        detail = "owner process identity exited or left its cgroup"
        try
            values = properties(service.unit; extra = "Result,ExecMainCode,ExecMainStatus")
            detail *= "; Result=$(values["Result"]), ExecMainCode=$(values["ExecMainCode"]), ExecMainStatus=$(values["ExecMainStatus"])"
        catch error
            detail *= "; systemd result unavailable: " * sprint(showerror, error)
        end
        service.error = detail
    end
    return nothing
end
"""
    failure(service)

Check the owner service for failure and return the retained diagnostic string.
"""
function failure(service::Service)
    Hsm.dispatch!(service, :FailureChecked)
    return service.error
end
"""
    record(service)

Return the owner service's retained identity, state and diagnostic fields as a mapping.
"""
function record(service::Service)
    Dict{String,Any}(
        "unit" => service.unit,
        "pid" => service.main_pid,
        "invocation" => service.invocation,
        "start-ticks" => service.start_ticks,
        "cgroup" => service.cgroup,
        "state" => String(service.state),
        "error" => service.error,
    )
end

"""
    alive(service)

Return whether the retained running owner process still has the expected identity and
cgroup.
"""
function alive(service::Service)
    service.state == :running || return false
    process_identity(service.main_pid, service.start_ticks, service.cgroup)
end

function verify_identity(service::Service; manager = nothing, deadline, clock)
    values = unit_properties(manager, service.unit; deadline, clock)
    values["LoadState"] == "loaded" &&
    values["ActiveState"] == "active" &&
    same_incarnation(service, values) &&
    property_pid(values["MainPID"]) == service.main_pid &&
    alive(service) || fail("owner systemd identity differs from retained incarnation")
    return nothing
end
"""
    verify!(service; deadline=nothing, clock=Clocks.SystemNanoClock())
    verify!(manager, service; deadline=nothing, clock=Clocks.SystemNanoClock())

Verify the retained service identity against systemd and return the service.
"""
function verify!(service::Service; deadline = nothing, clock = Clocks.SystemNanoClock())
    return verify!(nothing, service; deadline, clock)
end

function verify!(
    manager::Union{Nothing,UserManager}, service::Service;
    deadline = nothing, clock = Clocks.SystemNanoClock(),
)
    Hsm.dispatch!(service, :Verified, (; manager, deadline, clock))
    return service
end

function same_incarnation(service::Service, values)
    lowercase(get(values, "InvocationID", "")) == service.invocation &&
        get(values, "ControlGroup", "") == service.cgroup &&
        property_pid(get(values, "MainPID", "")) in (0, service.main_pid)
end

function parse_populated(output::AbstractString)
    found = nothing
    for line in split(output, '\n'; keepempty = false)
        parts = split(line)
        if length(parts) == 2 && parts[1] == "populated"
            found === nothing || fail("duplicate cgroup populated field")
            parts[2] in ("0", "1") || fail("invalid cgroup populated field")
            found = parts[2] == "1"
        end
    end
    found === nothing && fail("cgroup.events has no populated field")
    return found
end

function cgroup_empty(group::AbstractString)
    startswith(group, "/") && group != "/" && !any(==(".."), splitpath(group)) ||
        fail("unsafe cgroup identity")
    path = joinpath("/sys/fs/cgroup", lstrip(group, '/'), "cgroup.events")
    isfile(path) || return true
    return !parse_populated(read(path, String))
end

function wait_empty(
    group, deadline; clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
    is_empty = cgroup_empty,
)
    deadline = deadline_ns(deadline)
    previous = nothing
    while true
        current = Clocks.time_nanos(clock)
        previous === nothing || current >= previous || fail("systemd owner clock regressed")
        previous = current
        current < deadline || return is_empty(group)
        is_empty(group) && return true
        sleep(min(Int64(50_000_000), Base.checked_sub(deadline, current)) / 1.0e9)
    end
end

function no_start_job(service::Service; clock)
    jobs = listed_jobs(service.coordinator.invocation; clock)
    return !any(job -> last(job) == service.unit, jobs)
end

function stop_result(
    service::Service,
    grace::Real;
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
)
    previous = Clocks.time_nanos(clock)
    deadline = Base.checked_add(previous, duration_ns(grace))
    while true
        current = Clocks.time_nanos(clock)
        current >= previous || fail("systemd owner clock regressed")
        previous = current
        alive(service) && current < deadline || break
        sleep(min(Int64(50_000_000), Base.checked_sub(deadline, current)) / 1.0e9)
    end
    values = properties(service.unit; clock)
    if isempty(service.invocation)
        if quiescent_unit(service.unit; clock) &&
            no_start_job(service; clock)
            return :stopped
        end
        return :uncertain
    end
    quiet =
        values["LoadState"] == "not-found" || (
            values["ActiveState"] in ("inactive", "failed") &&
            values["MainPID"] == "0" &&
            (
                isempty(values["InvocationID"]) ||
                lowercase(values["InvocationID"]) == service.invocation
            )
        )
    if quiet
        if !old_process_exists(service.main_pid, service.start_ticks) &&
            cgroup_empty(service.cgroup) &&
            no_start_job(service; clock)
            return :stopped
        end
        fail(
            "owner unit is inactive while its retained process, cgroup or start job remains"
        )
    end
    same_incarnation(service, values) ||
        fail("owner unit incarnation changed; refusing to stop it")
    result = checked(["systemctl", "--user", "stop", service.unit]; timeout = 20, clock)
    result.returncode == 0 || fail("systemd failed to stop owner $(service.unit)")
    wait_empty(
        service.cgroup,
        Base.checked_add(Clocks.time_nanos(clock), Int64(16_000_000_000));
        clock,
    ) || fail("owner cgroup remains populated after stop")
    old_process_exists(service.main_pid, service.start_ticks) &&
        fail("owner MainPID survived outside the retained cgroup")
    return :stopped
end
function stop_impl!(
    service::Service,
    grace::Real;
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
)
    isfinite(grace) && grace >= 0 || fail("invalid owner exit grace")
    Hsm.dispatch!(service, :Stop, (; grace, clock))
    return nothing
end

"""
    stop!(service, grace=0; clock=Clocks.SystemNanoClock())

Stop the exact retained owner service and wait for cleanup within the requested grace
period.
"""
function stop!(
    service::Service,
    grace::Real = 0;
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
)
    try
        return stop_impl!(service, grace; clock)
    catch error
        Hsm.dispatch!(service, :StopFailed, error)
        rethrow()
    end
end

function listed_units(
    invocation;
    deadline = nothing,
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
)
    result = checked(
        [
            "systemctl",
            "--user",
            "list-units",
            "--all",
            "--plain",
            "--no-legend",
            "--no-pager",
            PREFIX * invocation * "-*.service",
        ];
        deadline,
        clock,
    )
    result.returncode == 0 || fail("cannot list invocation owner units")
    return parse_units(result.stdout, invocation)
end

function parse_units(output, invocation)
    prefix = PREFIX * invocation * "-"
    units = String[]
    for line in split(output, '\n'; keepempty = false)
        fields = split(strip(line))
        isempty(fields) && continue
        name = fields[1] == "●" && length(fields) > 1 ? fields[2] : fields[1]
        startswith(name, prefix) && endswith(name, ".service") || continue
        role = name[(length(prefix)+1):(end-length(".service"))]
        occursin(ROLE, role) && push!(units, name)
    end
    return unique(units)
end

# The session client and owner have different command budgets. Both consume
# the same records, but only invocation-owned start jobs may be cancelled.
struct SystemdJob
    id::String
    unit::String
    operation::String
end

function query_jobs(run)
    output = run([
        "systemctl", "--user", "list-jobs", "--all", "--plain", "--no-legend", "--no-pager"
    ])
    jobs = SystemdJob[]
    for line in eachline(IOBuffer(output))
        isempty(strip(line)) && continue
        fields = split(strip(line); limit = 4)
        length(fields) >= 3 && occursin(r"^[0-9]+$", fields[1]) ||
            fail("invalid systemd job record")
        push!(jobs, SystemdJob(fields[1], fields[2], fields[3]))
    end
    return jobs
end

function query_jobs(; deadline, clock)
    return query_jobs() do argv
        result = checked(argv; deadline, clock)
        result.returncode == 0 || fail("cannot list systemd jobs")
        result.stdout
    end
end

function start_jobs(jobs, invocation)
    prefix = PREFIX * invocation * "-"
    target = cohort_name(invocation)
    selected = Pair{String,String}[]
    for job in jobs
        job.operation == "start" || continue
        if job.unit != target
            startswith(job.unit, prefix) && endswith(job.unit, ".service") || continue
            role = chop(job.unit; head = length(prefix), tail = length(".service"))
            occursin(ROLE, role) || continue
        end
        push!(selected, job.id => job.unit)
    end
    return selected
end

function listed_jobs(
    invocation;
    deadline = nothing,
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
)
    return start_jobs(query_jobs(; deadline, clock), invocation)
end

function cancel_unit_starts!(invocation, unit; deadline, clock)
    for (id, name) in listed_jobs(invocation; deadline, clock)
        name == unit && cancel_job(id; deadline, clock)
    end
    return nothing
end

function cancel_job(
    job; deadline = nothing, clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock()
)
    result = checked(["systemctl", "--user", "cancel", job]; timeout = 5, deadline, clock)
    result.returncode == 0 && return nothing
    # A job can finish between listing and cancellation.
    any(item -> item.id == job, query_jobs(; deadline, clock)) &&
        fail("cannot cancel owner start job $job")
    return nothing
end

function cleanup_unit(
    unit; deadline = nothing, clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock()
)
    values = properties(unit; deadline, clock)
    values["LoadState"] == "not-found" && return nothing
    group = values["ControlGroup"]
    if values["ActiveState"] in ("inactive", "failed") &&
        isempty(group) &&
        values["MainPID"] == "0"
        return nothing
    end
    if isempty(group) && values["MainPID"] == "0"
        result = checked(
            ["systemctl", "--user", "stop", unit]; timeout = 20, deadline, clock
        )
        result.returncode == 0 || fail("cleanup could not stop $unit")
        quiescent_unit(unit; deadline, clock) ||
            fail("cleanup cannot establish quiescence for $unit")
        return nothing
    end
    startswith(group, "/") && group != "/" ||
        fail("cleanup cannot establish cgroup for $unit")
    last(splitpath(group)) == unit || fail("cleanup found an unexpected cgroup for $unit")
    main = tryparse(Int, values["MainPID"])
    ticks = main === nothing ? nothing : maybe_start_ticks(main)
    result = checked(["systemctl", "--user", "stop", unit]; timeout = 20, deadline, clock)
    result.returncode == 0 || fail("cleanup could not stop $unit")
    wait_empty(
        group,
        min(
            Base.checked_add(Clocks.time_nanos(clock), Int64(16_000_000_000)),
            deadline === nothing ? typemax(Int64) : deadline_ns(deadline),
        );
        clock,
    ) || fail("cleanup found populated cgroup for $unit")
    ticks === nothing ||
        !old_process_exists(main, ticks) ||
        fail("cleanup found surviving MainPID for $unit")
    return nothing
end

function quiescent_unit(
    unit; deadline = nothing, clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock()
)
    values = properties(unit; deadline, clock)
    values["LoadState"] == "not-found" && return true
    values["ActiveState"] in ("inactive", "failed") && values["MainPID"] == "0" ||
        return false
    group = values["ControlGroup"]
    isempty(group) || cgroup_empty(group)
end

include("systemd_units.jl")
include("systemd_unit_files.jl")

end

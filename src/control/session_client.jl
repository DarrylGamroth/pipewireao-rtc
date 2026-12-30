"""Explicit native verification and a retained connection to one listed RTC session."""
module SessionClient
import Clocks

using PipeWireAO: with_thread_loop_lock
import ..SessionDiscovery
import ..ControlClient
import ..RunnerCodec
import ..SessionCodec
import ..SessionProfile
import ..RunnerCommands

using ..SessionCodec: RunnerCommand, Completion, Rejection

export Connection, select_session, request!, lifecycle, render_direct
public selected_status,
    parse_command, RunnerCommand, Completion, Rejection, retryable_rejection

const Discovery = SessionDiscovery
const Runner = RunnerCodec
const Session = SessionCodec

"A verified listing and the exact native client used to verify it."
struct Connection{C}
    selected::Discovery.SelectedSession
    client::C
end
Base.close(connection::Connection) = close(connection.client)

"""
    lifecycle(completion)

Return the direct session lifecycle without projecting it through a runner wrapper.
"""
function lifecycle(completion::Session.Completion)
    completion.header.result == 0 || throw(ArgumentError("native session Status failed"))
    completion.header.operation == UInt32(3) ||
        throw(ArgumentError("session lifecycle requires a Status completion"))
    return Symbol(lowercase(string(completion.lifecycle)))
end

function _fresh_session_status(record::Discovery.SessionRecord, client, completion)
    completion.header.operation == UInt32(3) && completion.header.result == 0 || throw(
        ArgumentError("session selection requires a successful fresh Status completion")
    )
    state = lifecycle(completion)
    return with_thread_loop_lock(client.loop) do _
        ControlClient.healthy(client)
        Discovery.FreshSessionStatus(
            client.observation.node_identity,
            client.observation.owner_pid,
            client.observation.instance,
            record.remote,
            client.node_name,
            client.global_id,
            client.serial,
            completion.header.token,
            state,
            :rtc_session,
        )
    end
end

function _session_entry(session_id::AbstractString)
    id = Discovery._session_id(session_id)
    directory = Discovery.existing_registry_directory()
    directory === nothing && throw(ArgumentError("no local RTC session registry exists"))
    entries = filter(Discovery.list_sessions(directory)) do entry
        entry.record !== nothing && entry.record.session_id == id
    end
    length(entries) == 1 ||
        throw(ArgumentError("selected RTC session is absent from the local listing"))
    return only(entries)
end

"""
    select_session(session_id; deadline_ns, clock)
    select_session(entry; deadline_ns, clock, check)

Verify a local listing with a fresh native Status. Retain the exact connection
on success. The caller must close it. A session ID requires a unique verified
endpoint and throws on failure. The discovery-entry method returns an updated
listing on failure. Deadlines are absolute signed monotonic nanoseconds.
"""
function select_session(
    session_id::AbstractString;
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
    deadline_ns::Int64 = Base.checked_add(Clocks.time_nanos(clock), Int64(30_000_000_000)),
)
    result = select_session(_session_entry(session_id); deadline_ns, clock)
    result isa Connection && return result
    throw(ArgumentError("selected RTC session is $(result.verification): $(result.detail)"))
end

function select_session(
    entry::Discovery.DiscoveryEntry;
    deadline_ns::Int64,
    check = () -> nothing,
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
)
    deadline = deadline_ns
    entry.record === nothing && return Discovery.DiscoveryEntry(
        nothing, Discovery.Malformed, "record cannot be selected"
    )
    entry.verification === Discovery.Unverified || return entry
    record = entry.record
    client = nothing
    try
        client = ControlClient.connect(
            SessionProfile.Profile(),
            record.remote,
            record.node_name,
            record.owner_pid,
            record.incarnation;
            deadline,
            check,
            clock,
        )
        completion = ControlClient.request!(
            client, Session.RunnerCommand(:status); deadline, check
        )
        fresh = _fresh_session_status(record, client, completion)
        selected = Discovery.select_session(entry, _ -> fresh)
        return _retain(selected, client)
    catch error
        client === nothing || close(client)
        return _discovery_failure(record, error)
    end
end

_discovery_failure(record, error::InterruptException) = throw(error)
_discovery_failure(record, error) =
    Discovery.DiscoveryEntry(record, Discovery.Inaccessible, sprint(showerror, error))

_retain(selected::Discovery.SelectedSession, client) = Connection(selected, client)
function _retain(failure::Discovery.DiscoveryEntry, client)
    close(client)
    return failure
end

"""
    selected_status(connection)

Return the immutable status verified at selection, including the session ID,
incarnation, owner PID, remote and Status query token. This snapshot does
not refresh lifecycle.
"""
selected_status(connection::Connection) = connection.selected.status

"""Parse session command arguments into a typed command accepted by `request!`."""
parse_command(argv::AbstractVector) = RunnerCommands.parse(argv)

"""
    request!(connection, command; deadline_ns, check)

Send a single command constructed with `parse_command` or `RunnerCommand`.
Use an absolute monotonic deadline in nanoseconds. An unknown outcome does
not authorize resubmission.
"""
function request!(
    connection::Connection,
    command::RunnerCommand;
    deadline_ns::Int64,
    check = ControlClient.NO_CHECK,
)
    return ControlClient.request!(connection.client, command; deadline = deadline_ns, check)
end

"""
    retryable_rejection(reply)

Identify a pre-dispatch refusal caused by a busy slot or superseded token on
the running session. Only a fresh request under the original deadline may
retry these refusals. A completion never proves a pre-dispatch refusal.
"""
retryable_rejection(::Completion) = false
function retryable_rejection(reply::Rejection)
    reply.lifecycle == Runner.Running && reply.error.field == "session" || return false
    return (
        reply.header.result == -Base.Libc.EBUSY &&
        reply.error.message == Session.PENDING_REASON
    ) || (
        reply.header.result == -Base.Libc.ESTALE &&
        reply.error.message == Session.SUPERSEDED_REASON
    )
end

function check_incarnation(connection::Connection, reply)
    reply.header.endpoint_instance == connection.selected.status.incarnation ||
        throw(ArgumentError("direct reply came from a different endpoint incarnation"))
end

function check_step(connection::Connection, reply, command, expected::Runner.Lifecycle)
    check_incarnation(connection, reply)
    reply isa Completion &&
        reply.header.operation == Session.operation_id(command) &&
        reply.header.result == 0 && reply.error === nothing &&
        reply.result !== nothing && reply.lifecycle == expected && return nothing
    reason = reply.error === nothing ? string(reply.lifecycle) : reply.error.message
    throw(ArgumentError("RTC operation $(Session.operation_id(command)) did not complete in $expected ($reason)"))
end

"""
    render_direct(connection, reply)

Render a direct typed reply with the selected session UUID, without supervisor fields.
"""
function render_direct(
    connection::Connection, reply::Union{Session.Completion,Session.Rejection}
)
    selected = connection.selected
    check_incarnation(connection, reply)
    result = RunnerCommands.render(reply)
    result["session_id"] = selected.status.session_id
    result["authority"] = "rtc_session"
    result["owner_pid"] = selected.status.owner_pid
    return result
end

end # module SessionClient

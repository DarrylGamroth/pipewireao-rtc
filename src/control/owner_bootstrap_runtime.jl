"""Cold native bootstrap resources and the reserved ordinary-owner monitor."""
module OwnerBootstrapRuntime

using PipeWireAO
import Agent
import Clocks
import Hsm
using Hsm: @hsmdef, @statedef, @finaldef, @on_initial, @on_event
using PrecompileTools: @compile_workload
import ThreadPinning
import ..ControlClient
import ..ControlEndpoint
import ..OwnerBootstrapCodec
import ..SystemdOwners

export Runtime,
    validate_threads,
    preparation_check!,
    prepared!,
    take_connect!,
    check_connect!,
    connecting!,
    connected!,
    await_connected!,
    cancelled,
    cancel!,
    finishing!,
    fault!,
    finish!,
    clean_cancel,
    with_owner

const Client = ControlClient
const Endpoint = ControlEndpoint
const Codec = OwnerBootstrapCodec
const POLL_SECONDS = 0.005
const CLEANUP_BUDGET_NS = Int64(5_000_000_000)

struct RetiredSession <: Exception
    controller_revoked::Bool
end

Base.showerror(io::IO, ::RetiredSession) = print(io, "persistent graph session ended")

"Check quiet transport health without registry traversal; consume only the old wake."
function _poll_ready!(runtime::Endpoint.Transport; persistent::Bool = false)
    wake = Base.Threads.atomic_xchg!(runtime.wake, false)
    pending = with_thread_loop_lock(runtime.loop) do _
        Endpoint.operational(runtime.endpoint)
        retained = runtime.endpoint.retained_controller
        if retained !== nothing && !Endpoint.controller_present(runtime.endpoint, retained)
            persistent && throw(RetiredSession(true))
            error("retained native bootstrap controller was revoked")
        end
        runtime.endpoint.pending !== nothing
    end
    if wake || pending
        Endpoint.poll!(runtime.endpoint)
        return true
    end
    return false
end
abstract type AbstractConnectionHooks end
struct Hooks{R,Q} <: AbstractConnectionHooks
    ready::R
    quit::Q
end

"Immutable owner observation, published only by the reserved monitor."
struct Status
    ready::Bool
    cancelled::Bool
    prepared::Bool
    connect_ticket::Union{Nothing,Endpoint.Ticket}
    connect_taken::Bool
    connected::Bool
    main_finished::Bool
    main_error::Union{Nothing,Exception}
    failure::Union{Nothing,Exception}
    hooks_excluded::Bool
    done::Bool
end
Status() = Status(
    false, false, false, nothing, false, false, false, nothing, nothing, false, false
)

struct OwnerReply
    ticket::Union{Nothing,Endpoint.Ticket}
    error::Union{Nothing,Exception}
end
abstract type AbstractOwnerMessage end
struct OwnerPrepared <: AbstractOwnerMessage
    reply::Channel{OwnerReply}
end
struct ConnectTaken <: AbstractOwnerMessage
    reply::Channel{OwnerReply}
    ticket::Endpoint.Ticket
end
struct ConnectChecked <: AbstractOwnerMessage
    reply::Channel{OwnerReply}
    ticket::Endpoint.Ticket
end
struct ConnectAwaited <: AbstractOwnerMessage
    reply::Channel{OwnerReply}
    ticket::Endpoint.Ticket
end
struct ConnectionRegistered <: AbstractOwnerMessage
    reply::Channel{OwnerReply}
    ticket::Endpoint.Ticket
    hooks::AbstractConnectionHooks
end
struct ConnectCompleted <: AbstractOwnerMessage
    reply::Channel{OwnerReply}
    ticket::Endpoint.Ticket
end
struct HooksExcluded <: AbstractOwnerMessage
    reply::Channel{OwnerReply}
end
struct OwnerFault <: AbstractOwnerMessage
    reply::Channel{OwnerReply}
    error::Exception
end
struct OwnerFinished <: AbstractOwnerMessage
    reply::Channel{OwnerReply}
end
struct OwnerClosed <: AbstractOwnerMessage
    reply::Channel{OwnerReply}
end
struct OwnerCancelled <: AbstractOwnerMessage
    reply::Channel{OwnerReply}
end

const MAILBOX_CAPACITY = 4
"Separate cleanup capacity keeps ordinary ingress from preventing hook exclusion."
struct Mailbox
    owner::Channel{AbstractOwnerMessage}
    cleanup::Channel{AbstractOwnerMessage}
end
Mailbox() = Mailbox(
    Channel{AbstractOwnerMessage}(MAILBOX_CAPACITY),
    Channel{AbstractOwnerMessage}(MAILBOX_CAPACITY),
)

"""Owner proxy; science stays on thread 1 and mutable handshakes on monitor 2.

The bounded Channels synchronise messages from owner tasks on thread 1. The
monitor is their sole consumer and each private reply has one producer/consumer.
Normal ingress rejects a full mailbox before acceptance. Cleanup has reserved
capacity and applies synchronous back pressure; closing the monitor wakes queued
senders/readers. No public operation retries an accepted message.
"""
mutable struct Runtime{T}
    const transport::T
    const mailbox::Mailbox
    const persistent::Bool
    const stop_file::Union{String,Nothing}
    @atomic status::Status
    # ThreadPinning does not promise a concrete, version-stable task handle type.
    # Only the owner uses this cold handle; it never enters science.
    monitor::Any
end
Runtime(transport; persistent::Bool = false, stop_file = nothing) =
    Runtime(transport, Mailbox(), persistent, stop_file, Status(), nothing)
_status(runtime::Runtime) = @atomic :acquire runtime.status
Base.getproperty(runtime::Runtime, name::Symbol) =
    name in (:failure, :main_error, :connect_ticket) ? getproperty(_status(runtime), name) :
    getfield(runtime, name)
Base.propertynames(runtime::Runtime, private::Bool = false) =
    (fieldnames(typeof(runtime))..., :failure, :main_error, :connect_ticket)

"""
    validate_threads()

Require construction on default thread 1 with a pool numbered `1:N`, `N ≥ 2`.
Thread 2 is reserved for the cold bootstrap Active Object. Public owner messages
must originate on thread 1; multiple tasks there use the Channel's synchronization.
"""
function validate_threads()
    VERSION >= v"1.12" || throw(ArgumentError("native bootstrap requires Julia >= 1.12"))
    Base.Threads.threadid() == 1 ||
        throw(ArgumentError("native owner must construct on Julia thread 1"))
    ids = ThreadPinning.threadids(; threadpool = :default)
    length(ids) >= 2 && ids == collect(1:length(ids)) || throw(
        ArgumentError(
            "native owner requires --threads=N,0 with N >= 2; thread 2 is the cold monitor",
        ),
    )
    return nothing
end
function Runtime(
    remote::AbstractString,
    name::AbstractString,
    instance::Int64;
    application_name::AbstractString = name,
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
    persistent::Bool = false,
    stop_file = nothing,
)
    validate_threads()
    transport = Endpoint.Transport(
        Codec.PROFILE,
        remote,
        name,
        instance,
        Codec.Preparing;
        application_name,
        clock,
        loop_name = "rtc-bootstrap",
    )
    runtime = Runtime(transport; persistent, stop_file)
    try
        _precompile_runtime!(typeof(runtime), typeof(clock))
        runtime.monitor = ThreadPinning.@spawnat 2 serve!(runtime; clock)
        started = Clocks.time_nanos(clock)::Int64
        deadline = Base.Checked.checked_add(started, Int64(5_000_000_000))
        previous = started
        while !_status(runtime).ready
            at = Clocks.time_nanos(clock)::Int64
            at >= previous ||
                throw(Client.UnknownOutcome("bootstrap startup clock regressed"))
            previous = at
            Client.deadline_check(deadline, Client.NO_CHECK, at)
            _status(runtime).done && error("bootstrap monitor stopped before startup")
            sleep(POLL_SECONDS)
        end
        return runtime
    catch primary
        if runtime.monitor !== nothing
            # Shutdown is a message too; never mutate monitor-owned handshakes.
            try
                _enqueue!(
                    runtime.mailbox, OwnerClosed(Channel{OwnerReply}(1)); cleanup = true
                )
            catch
            end
            timedwait(() -> istaskdone(runtime.monitor), 2.0; pollint = POLL_SECONDS) ==
            :ok || throw(
                CompositeException([
                    primary,
                    ErrorException(
                        "bootstrap monitor did not terminate; resources retained for finite process cleanup",
                    ),
                ]),
            )
            wait(runtime.monitor)
        end
        try
            close(transport)
        catch cleanup
            throw(CompositeException([primary, cleanup]))
        end
        rethrow()
    end
end

function _owner_thread()
    Base.Threads.threadid() == 1 ||
        throw(ArgumentError("bootstrap owner messages require constructing thread 1"))
    return nothing
end
function _enqueue!(mailbox::Mailbox, message::AbstractOwnerMessage; cleanup::Bool = false)
    channel = cleanup ? mailbox.cleanup : mailbox.owner
    lock(channel) do
        isopen(channel) || throw(InvalidStateException("bootstrap mailbox closed", :closed))
        Base.isfull(channel) &&
            throw(InvalidStateException("bootstrap mailbox full", :full))
        # Check and acceptance are one Channel transaction even with several
        # owner tasks. No blocked Channel producer can make isready report a
        # waiting sender instead of a buffered message to the monitor consumer.
        put!(channel, message)
    end
    return nothing
end
_mailbox_full(error) = false
_mailbox_full(error::InvalidStateException) = error.state === :full

function _request!(runtime::Runtime, message::AbstractOwnerMessage; cleanup::Bool = false)
    _owner_thread()
    _status(runtime).done &&
        throw(InvalidStateException("bootstrap monitor closed", :closed))
    while true
        try
            _enqueue!(runtime.mailbox, message; cleanup)
            break
        catch error
            # Reserved cleanup capacity applies back pressure before acceptance.
            # Accepted mutations are never retried, and no native lock is held.
            cleanup && _mailbox_full(error) || rethrow()
            _status(runtime).done && rethrow()
            sleep(POLL_SECONDS)
        end
    end
    while !isready(message.reply)
        status = _status(runtime)
        status.done && status.failure !== nothing && throw(status.failure)
        status.done &&
            throw(InvalidStateException("bootstrap monitor closed before reply", :closed))
        if runtime.monitor !== nothing && istaskdone(runtime.monitor)
            wait(runtime.monitor)
            error("bootstrap monitor stopped before reply")
        end
        sleep(POLL_SECONDS)
    end
    reply = Base.take!(message.reply)
    reply.error === nothing || throw(reply.error)
    return reply.ticket
end

"""
    cancelled(runtime)

Read the immutable status atomically. Use the scientific owner's cleanup result to verify cleanup.
"""
cancelled(runtime::Runtime) = _status(runtime).cancelled
"""
    clean_cancel(runtime)

Return whether the bootstrap runtime has recorded cancellation without a failure.
"""
function clean_cancel(runtime::Runtime)
    status = _status(runtime)
    return status.cancelled && status.failure === nothing
end

"Wait briefly for the monitor to prove loss of the retained controller."
function await_controller_revocation(runtime::Runtime)
    clock = Clocks.SystemNanoClock()
    deadline = Base.Checked.checked_add(Clocks.time_nanos(clock), CLEANUP_BUDGET_NS)
    while true
        status = _status(runtime)
        failure = status.failure
        if failure !== nothing
            return failure isa RetiredSession && failure.controller_revoked
        end
        status.done && return false
        Clocks.time_nanos(clock) < deadline || return false
        sleep(POLL_SECONDS)
    end
end
"""
    preparation_check!(runtime)

Check recorded failure/cancellation without queueing work or allocating.
"""
function preparation_check!(runtime::Runtime)
    status = _status(runtime)
    status.failure === nothing || throw(status.failure)
    status.cancelled && throw(InterruptException())
    return nothing
end
"""
    prepared!(runtime)

Signal prepared facts to the monitor. The owner publishes its science and lifecycle records separately.
"""
function prepared!(runtime::Runtime)
    preparation_check!(runtime)
    _request!(runtime, OwnerPrepared(Channel{OwnerReply}(1)))
    return nothing
end
"""
    take_connect!(runtime)

Wait for and claim the monitor's exact Connect ticket once.
"""
function take_connect!(runtime::Runtime)
    _owner_thread()
    while true
        preparation_check!(runtime)
        status = _status(runtime)
        if status.connect_ticket !== nothing && !status.connect_taken
            ticket = _request!(
                runtime, ConnectTaken(Channel{OwnerReply}(1), status.connect_ticket)
            )
            ticket === nothing || return ticket
        end
        status.done && error("bootstrap monitor stopped before Connect")
        sleep(POLL_SECONDS)
    end
end
"""
    check_connect!(runtime, ticket)

Validate the exact Connect through its monitor owner and native loop transaction.
"""
function check_connect!(runtime::Runtime, ticket::Endpoint.Ticket)
    preparation_check!(runtime)
    _request!(runtime, ConnectChecked(Channel{OwnerReply}(1), ticket))
    return nothing
end
"""
    connecting!(runtime, ticket; ready, quit)

Register public any-thread native readiness/quit capabilities for Connect.

The monitor owns these hooks after acceptance. They must not execute science or
mutate owner Julia state. A Quit capability must wake blocking native run! even
when thread 1 cannot consume messages. finishing! acknowledges hook exclusion
before the owner closes its scientific node.
"""
function connecting!(runtime::Runtime, ticket::Endpoint.Ticket; ready, quit)
    preparation_check!(runtime)
    # The monitor invokes this capability through invokelatest. Compile the
    # concrete hook before registration without requesting native shutdown.
    precompile(quit, ())
    _request!(
        runtime, ConnectionRegistered(Channel{OwnerReply}(1), ticket, Hooks(ready, quit))
    )
    return nothing
end
"""
    connected!(runtime, ticket)

Signal connection completion to the monitor that owns the native ticket.
"""
function connected!(runtime::Runtime, ticket::Endpoint.Ticket)
    preparation_check!(runtime)
    _request!(runtime, ConnectCompleted(Channel{OwnerReply}(1), ticket))
    return nothing
end
"""
    await_connected!(runtime, ticket)

Wait for exact native Connected completion using immutable monitor observations.
"""
function await_connected!(runtime::Runtime, ticket::Endpoint.Ticket)
    _owner_thread()
    while true
        preparation_check!(runtime)
        status = _status(runtime)
        status.connected && status.connect_ticket === ticket && return nothing
        observed = _request!(runtime, ConnectAwaited(Channel{OwnerReply}(1), ticket))
        observed === ticket && return nothing
        sleep(POLL_SECONDS)
    end
end
function _cleanup_request!(runtime::Runtime, message::AbstractOwnerMessage)
    _owner_thread()
    _status(runtime).done && return nothing
    try
        _request!(runtime, message; cleanup = true)
    catch error
        # Monitor close publishes exclusion before closing/draining its channels.
        # Once done, no further hook invocation can race scientific close.
        _status(runtime).done || rethrow()
    end
    return nothing
end
"""
    finishing!(runtime)

Synchronously acknowledge hook exclusion before scientific close.
"""
function finishing!(runtime::Runtime)
    _cleanup_request!(runtime, HooksExcluded(Channel{OwnerReply}(1)))
    return nothing
end
"""
    cancel!(runtime)

Request cooperative native wake/cancellation without claiming scientific cleanup.
"""
function cancel!(runtime::Runtime)
    _cleanup_request!(runtime, OwnerCancelled(Channel{OwnerReply}(1)))
    return nothing
end
"""
    fault!(runtime, error)

Retain the first owner failure on the monitor through cleanup.
"""
function fault!(runtime::Runtime, error::Exception)
    _cleanup_request!(runtime, OwnerFault(Channel{OwnerReply}(1), error))
    return nothing
end
"""
    finish!(runtime)

Acknowledge scientific cleanup, then wait for monitor terminal publication/release.
"""
function finish!(runtime::Runtime)
    finishing!(runtime)
    _cleanup_request!(runtime, OwnerFinished(Channel{OwnerReply}(1)))
    runtime.monitor === nothing || wait(runtime.monitor)
    failure = _status(runtime).failure
    failure === nothing || throw(failure)
    return nothing
end
function _message(error::Exception)
    text = sprint(showerror, error)
    io = IOBuffer()
    bytes = 0
    for char in text
        width = ncodeunits(string(char))
        bytes + width <= 8192 || break
        print(io, char == '\0' ? '?' : char)
        bytes += width
    end
    return String(Base.take!(io))
end
struct Facts
    prepared::Bool
    finished::Bool
    error::Union{Nothing,Exception}
end
function _facts(runtime::Runtime)
    status = _status(runtime)
    return Facts(status.prepared, status.main_finished, status.main_error)
end
function _apply!(runtime::Runtime, ticket, ::Codec.Command{:status}, lifecycle)
    error = _facts(runtime).error
    try
        Endpoint.complete!(
            runtime.transport,
            ticket,
            lifecycle;
            message = error === nothing ? "" : _message(error),
        )
    catch failure
        endpoint = runtime.transport.endpoint
        neutral = with_thread_loop_lock(runtime.transport.loop) do _
            Endpoint.operational(endpoint)
            Endpoint._now!(endpoint) >= ticket.deadline ||
                !Endpoint.controller_present(endpoint, ticket.header.controller)
        end
        neutral || rethrow()
        Endpoint.complete!(
            runtime.transport,
            ticket,
            lifecycle;
            result = Int32(-Base.Libc.ETIMEDOUT),
            message = "Status expired or controller removed",
        )
    end
    return nothing
end
_fault_reply!(runtime, ticket, command::Codec.Command{:status}, lifecycle) =
    _apply!(runtime, ticket, command, lifecycle)
_fault_reply!(
    runtime, ticket, command::Union{Codec.Command{:connect},Codec.Command{:quit}}, lifecycle
) = Endpoint.complete!(
    runtime.transport,
    ticket,
    lifecycle;
    result = Int32(-Base.Libc.EIO),
    message = "owner cleanup after failure",
)

"""Reserved-monitor state only; owner threads publish the bounded Runtime facts."""
@hsmdef mutable struct Monitor{R,N<:Clocks.AbstractNanoClock}
    const runtime::R
    const owner::Task
    const source_clock::N
    const clock::Clocks.CachedNanoClock
    prepare_done::Bool
    connect_ticket::Union{Nothing,Endpoint.Ticket}
    connect_taken::Bool
    connect_done::Bool
    hooks::Union{Nothing,AbstractConnectionHooks}
    finishing::Bool
    main_finished::Bool
    main_error::Union{Nothing,Exception}
    failure::Union{Nothing,Exception}
    cancel::Bool
    ready::Bool
    done::Bool
    active::Union{Nothing,Endpoint.Ticket}
    incoming::Union{Nothing,Endpoint.Ticket}
    ingress::Bool
    # Native wire projection, updated with publication by handlers. Pending Quit
    # retains its admission phase until actual scientific cleanup completes.
    lifecycle::Codec.Lifecycle
    cleanup_deadline::Int64
    last_at::Union{Nothing,Int64}
    next_stop_check::Int64
    service_stopping::Bool
end

@statedef Monitor :Monitoring
@statedef Monitor :Healthy :Monitoring
@statedef Monitor :Preparing :Healthy
@statedef Monitor :Prepared :Healthy
@statedef Monitor :ConnectPending :Prepared
@statedef Monitor :Connected :Healthy
@statedef Monitor :Fault :Monitoring
@statedef Monitor :FaultConnectPending :Fault
@statedef Monitor :QuitPending :Monitoring
@statedef Monitor :QuitPreparing :QuitPending
@statedef Monitor :QuitPrepared :QuitPending
@statedef Monitor :QuitConnected :QuitPending
@statedef Monitor :QuitFault :QuitPending
@statedef Monitor :Cleanup :Monitoring
@finaldef Monitor :Stopped
@finaldef Monitor :Done

@on_initial function (sm::Monitor{R}, ::Root) where {R}
    return Hsm.transition!(sm, :Preparing)
end
Monitor(runtime; clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock()) = Monitor(
    runtime,
    current_task(),
    clock,
    Clocks.CachedNanoClock(),
    false,
    nothing,
    false,
    false,
    nothing,
    false,
    false,
    nothing,
    nothing,
    false,
    false,
    false,
    nothing,
    nothing,
    false,
    Codec.Preparing,
    Int64(0),
    nothing,
    typemin(Int64),
    false,
)

_facts(sm::Monitor) = Facts(sm.prepare_done, sm.main_finished, sm.main_error)
_now(sm::Monitor) = Clocks.time_nanos(sm.clock)::Int64
function _observe!(sm::Monitor)
    snapshot = Status(
        sm.ready,
        sm.cancel,
        sm.prepare_done,
        sm.connect_ticket,
        sm.connect_taken,
        sm.lifecycle === Codec.Connected &&
            sm.active === nothing &&
            sm.main_error === nothing,
        sm.main_finished,
        sm.main_error,
        sm.failure,
        sm.finishing,
        sm.done,
    )
    @atomic :release sm.runtime.status = snapshot
    return nothing
end
function _stop!(sm::Monitor)
    if !sm.cancel
        sm.cancel = true
        _observe!(sm)
    end
    sm.hooks === nothing || Base.invokelatest(sm.hooks.quit)
    return nothing
end
_ready(sm::Monitor) =
    sm.connect_done || (sm.hooks !== nothing && Base.invokelatest(sm.hooks.ready))

function _publish!(sm::Monitor, lifecycle::Codec.Lifecycle)
    sm.lifecycle = lifecycle
    Endpoint.state!(sm.runtime.transport.endpoint, lifecycle)
    _observe!(sm)
    return nothing
end
function _owner_fault!(sm::Monitor)
    _publish!(sm, Codec.Fault)
    return nothing
end

@on_event function (sm::Monitor{R}, ::Healthy, ::OwnerObserved, facts) where {R}
    facts.error === nothing && return Hsm.EventHandled
    _owner_fault!(sm)
    return Hsm.transition!(sm, :Fault)
end
@on_event function (sm::Monitor{R}, ::Preparing, ::OwnerObserved, facts) where {R}
    facts.error === nothing || return Hsm.EventNotHandled
    if facts.prepared && !sm.cancel && !sm.finishing
        _publish!(sm, Codec.Prepared)
        if sm.runtime.persistent && haskey(ENV, "NOTIFY_SOCKET")
            SystemdOwners.notify_ready!()
        end
        return Hsm.transition!(sm, :Prepared)
    end
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::ConnectPending, ::OwnerObserved, facts) where {R}
    facts.error === nothing && return Hsm.EventHandled
    _owner_fault!(sm)
    return Hsm.transition!(sm, :FaultConnectPending)
end
@on_event function (sm::Monitor{R}, ::QuitPending, ::OwnerObserved, facts) where {R}
    facts.error === nothing && return Hsm.EventHandled
    _owner_fault!(sm)
    return Hsm.transition!(sm, :QuitFault)
end
@on_event function (sm::Monitor{R}, ::QuitFault, ::OwnerObserved, facts) where {R}
    return Hsm.EventHandled
end

@on_event function (sm::Monitor{R}, ::Monitoring, ::PollTransport, arg) where {R}
    transport = sm.runtime.transport
    sm.ingress = sm.runtime.persistent ? _poll_ready!(transport; persistent = true) :
                 _poll_ready!(transport)
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Monitoring, ::TakeIngress, arg) where {R}
    sm.incoming =
        sm.active === nothing && sm.ingress ?
        Endpoint.take!(sm.runtime.transport.endpoint) : nothing
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Monitoring, ::StatusRequested, ticket) where {R}
    _apply!(sm.runtime, ticket, ticket.command, sm.lifecycle)
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Monitoring, ::ConnectRequested, ticket) where {R}
    Endpoint.complete!(
        sm.runtime.transport,
        ticket,
        sm.lifecycle;
        result = Int32(-Base.Libc.EINVAL),
        message = "Connect requires Prepared",
    )
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Prepared, ::ConnectRequested, ticket) where {R}
    if sm.cancel || sm.finishing
        Endpoint.complete!(
            sm.runtime.transport, ticket, sm.lifecycle;
            result = Int32(-Base.Libc.ECANCELED), message = "owner is stopping",
        )
        return Hsm.EventHandled
    end
    sm.active = ticket
    runtime = sm.runtime
    if runtime.persistent
        _ticket_effect(runtime) do
            with_thread_loop_lock(runtime.transport.loop) do _
                _retain_controller!(runtime, ticket)
                Endpoint.publish!(runtime.transport.endpoint)
            end
        end
    end
    sm.connect_ticket = ticket
    _observe!(sm)
    return Hsm.transition!(sm, :ConnectPending)
end

function _retain_controller!(runtime::Runtime, ticket)
    close(runtime.transport.registry_listener)
    Endpoint.retain_controller!(runtime.transport.endpoint, ticket)
    return nothing
end

function _quit!(sm::Monitor, ticket)
    _stop!(sm)
    sm.active = ticket
    return nothing
end
@on_event function (sm::Monitor{R}, ::Preparing, ::QuitRequested, ticket) where {R}
    _quit!(sm, ticket)
    return Hsm.transition!(sm, :QuitPreparing)
end
@on_event function (sm::Monitor{R}, ::Prepared, ::QuitRequested, ticket) where {R}
    _quit!(sm, ticket)
    return Hsm.transition!(sm, :QuitPrepared)
end
@on_event function (sm::Monitor{R}, ::Connected, ::QuitRequested, ticket) where {R}
    _quit!(sm, ticket)
    return Hsm.transition!(sm, :QuitConnected)
end
@on_event function (sm::Monitor{R}, ::Fault, ::QuitRequested, ticket) where {R}
    _quit!(sm, ticket)
    return Hsm.transition!(sm, :QuitFault)
end

@on_event function (sm::Monitor{R}, ::ConnectPending, ::TicketObserved, facts) where {R}
    ticket = something(sm.active)
    _check_ticket(sm.runtime, ticket)
    if facts.finished
        Endpoint.complete!(
            sm.runtime.transport,
            ticket,
            sm.lifecycle;
            result = Int32(-Base.Libc.EIO),
            message = "owner stopped before Connect registered",
        )
        sm.active = nothing
        return Hsm.transition!(sm, :Prepared)
    elseif !sm.cancel && !sm.finishing && _ready(sm)
        # Seal registry discovery before publishing Connected, and complete the
        # exact accepted ticket before main may enter scientific execution.
        _ticket_effect(sm.runtime) do
            with_thread_loop_lock(sm.runtime.transport.loop) do _
                Endpoint.check_ticket(sm.runtime.transport.endpoint, ticket)
                sm.runtime.persistent || _retain_controller!(sm.runtime, ticket)
                _publish!(sm, Codec.Connected)
                Endpoint.complete!(sm.runtime.transport, ticket, sm.lifecycle)
            end
        end
        sm.active = nothing
        _observe!(sm)
        return Hsm.transition!(sm, :Connected)
    end
    return Hsm.EventHandled
end
@on_event function (
    sm::Monitor{R}, ::FaultConnectPending, ::TicketObserved, facts
) where {R}
    ticket = something(sm.active)
    _check_ticket(sm.runtime, ticket)
    Endpoint.complete!(
        sm.runtime.transport,
        ticket,
        sm.lifecycle;
        result = Int32(-Base.Libc.EIO),
        message = _message(something(facts.error)),
    )
    sm.active = nothing
    return Hsm.transition!(sm, :Fault)
end
function _complete_quit!(sm::Monitor, ticket::Endpoint.Ticket, facts::Facts)
    runtime = sm.runtime
    result = facts.error === nothing ? Int32(0) : Int32(-Base.Libc.EIO)
    lifecycle = result == 0 ? Codec.Stopped : Codec.Fault
    _ticket_effect(runtime) do
        with_thread_loop_lock(runtime.transport.loop) do _
            result == 0 && Endpoint.retain_controller!(runtime.transport.endpoint, ticket)
            _publish!(sm, lifecycle)
            Endpoint.complete!(
                runtime.transport,
                ticket,
                lifecycle;
                result,
                message = facts.error === nothing ? "" : _message(facts.error),
                terminal = result == 0,
            )
        end
        Endpoint.flush_terminal!(runtime.transport, ticket.deadline)
        result == 0 && Endpoint.wait_terminal_release!(runtime.transport.endpoint, ticket)
    end
    sm.active = nothing
    return result == 0
end
@on_event function (sm::Monitor{R}, ::QuitPending, ::TicketObserved, facts) where {R}
    ticket = something(sm.active)
    _check_ticket(sm.runtime, ticket)
    if facts.finished
        _complete_quit!(sm, ticket, facts) && return Hsm.transition!(sm, :Stopped)
        return Hsm.transition!(sm, :Done)
    end
    # Quit can race main entering its native blocking run loop. Repeat the
    # public hook until main excludes it before scientific close.
    _stop!(sm)
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Monitoring, ::FinishedObserved, facts) where {R}
    facts.finished && sm.active === nothing || return Hsm.EventHandled
    _publish!(sm, facts.error === nothing ? Codec.Stopped : Codec.Fault)
    Endpoint.flush_terminal!(
        sm.runtime.transport, Base.Checked.checked_add(_now(sm), CLEANUP_BUDGET_NS)
    )
    facts.error === nothing && return Hsm.transition!(sm, :Stopped)
    return Hsm.transition!(sm, :Done)
end

function _record_cleanup_failure!(sm::Monitor, cleanup)
    # Give CompositeException its backing vector type directly. Converting a
    # narrower vector lets optional array packages invalidate monitor code.
    sm.failure = CompositeException(Any[something(sm.failure), cleanup])
    _observe!(sm)
    return nothing
end
@on_event function (sm::Monitor{R}, ::Monitoring, ::MonitorFailed, error) where {R}
    runtime = sm.runtime
    sm.failure === nothing && (sm.failure = error)
    _observe!(sm)
    # Preserve actual completed scientific cleanup when terminal transport fails.
    facts = _facts(sm)
    failed_lifecycle =
        facts.finished && facts.error === nothing ? Codec.Stopped : Codec.Fault
    try
        _publish!(sm, failed_lifecycle)
    catch publication
        sm.failure = CompositeException(Any[error, publication])
        _observe!(sm)
    end
    try
        _stop!(sm)
        if sm.active !== nothing
            pending = with_thread_loop_lock(runtime.transport.loop) do _
                runtime.transport.endpoint.pending === sm.active &&
                    runtime.transport.endpoint.applying
            end
            pending && Endpoint.complete!(
                runtime.transport,
                sm.active,
                failed_lifecycle;
                result = Int32(-Base.Libc.EIO),
                message = _message(error),
            )
        end
        sm.active = nothing
        sm.incoming = nothing
        # This budget is anchored to the beginning of the failed duty cycle;
        # subordinate native I/O retains its fresh trust-boundary deadline clock.
        sm.cleanup_deadline = Base.Checked.checked_add(_now(sm), CLEANUP_BUDGET_NS)
    catch cleanup
        _record_cleanup_failure!(sm, cleanup)
        return Hsm.transition!(sm, :Done)
    end
    return Hsm.transition!(sm, :Cleanup)
end
@on_event function (sm::Monitor{R}, ::Cleanup, ::MonitorFailed, error) where {R}
    _record_cleanup_failure!(sm, error)
    return Hsm.transition!(sm, :Done)
end
@on_event function (sm::Monitor{R}, ::Cleanup, ::OwnerObserved, facts) where {R}
    if facts.finished || _now(sm) >= sm.cleanup_deadline
        Endpoint.flush_terminal!(sm.runtime.transport, sm.cleanup_deadline)
        return Hsm.transition!(sm, :Done)
    end
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Cleanup, ::PollTransport, arg) where {R}
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Cleanup, ::TakeIngress, arg) where {R}
    _stop!(sm)
    Endpoint.poll!(sm.runtime.transport.endpoint)
    sm.incoming = Endpoint.take!(sm.runtime.transport.endpoint)
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Cleanup, ::ConnectRequested, ticket) where {R}
    _fault_reply!(sm.runtime, ticket, ticket.command, sm.lifecycle)
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Cleanup, ::QuitRequested, ticket) where {R}
    _fault_reply!(sm.runtime, ticket, ticket.command, sm.lifecycle)
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Cleanup, ::FinishedObserved, facts) where {R}
    return Hsm.EventHandled
end

_dispatch_request!(sm::Monitor, ::Nothing) = nothing
_dispatch_request!(sm::Monitor, ticket::Endpoint.Ticket) =
    _dispatch_request!(sm, ticket, ticket.command)
_dispatch_request!(sm, ticket, ::Codec.Command{:status}) =
    Hsm.dispatch!(sm, :StatusRequested, ticket)
_dispatch_request!(sm, ticket, ::Codec.Command{:connect}) =
    Hsm.dispatch!(sm, :ConnectRequested, ticket)
function _dispatch_request!(sm, ticket, ::Codec.Command{:quit})
    if sm.runtime.persistent &&
            sm.runtime.transport.endpoint.retained_controller != ticket.header.controller
        Endpoint.complete!(
            sm.runtime.transport, ticket, sm.lifecycle;
            result = Int32(-Base.Libc.EPERM), message = "Quit requires this graph's attached controller",
        )
        return nothing
    end
    return Hsm.dispatch!(sm, :QuitRequested, ticket)
end

function _health(sm::Monitor)
    sm.failure === nothing || throw(sm.failure)
    sm.cancel && throw(InterruptException())
    sm.finishing && throw(
        InvalidStateException(
            "bootstrap owner finished admitting connection work", :closed
        ),
    )
    return nothing
end
function _connection_health(sm::Monitor, ticket)
    _health(sm)
    _check_ticket(sm.runtime, ticket)
    return nothing
end
function _check_ticket(runtime::Runtime, ticket::Endpoint.Ticket)
    _ticket_effect(runtime) do
        Endpoint.check_ticket(runtime.transport.endpoint, ticket)
    end
    return nothing
end
function _ticket_effect(f, runtime::Runtime)
    try
        return f()
    catch error
        if runtime.persistent && Endpoint.ticket_unavailable(error)
            controller_revoked = error === Endpoint.CONTROLLER_DISAPPEARED ||
                                 error === Endpoint.TERMINAL_CONTROLLER_REVOKED
            throw(RetiredSession(controller_revoked))
        end
        rethrow()
    end
end
function _reply!(
    sm::Monitor, message::AbstractOwnerMessage; ticket = nothing, error = nothing
)
    _observe!(sm)
    put!(message.reply, OwnerReply(ticket, error))
    return nothing
end
@on_event function (sm::Monitor{R}, ::Monitoring, ::PreparedByOwner, message) where {R}
    _health(sm)
    sm.prepare_done = true
    _reply!(sm, message)
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Monitoring, ::ConnectTakenByOwner, message) where {R}
    _health(sm)
    ticket = nothing
    if sm.connect_ticket === message.ticket && !sm.connect_taken
        sm.connect_taken = true
        ticket = sm.connect_ticket
    end
    _reply!(sm, message; ticket)
    return Hsm.EventHandled
end
@on_event function (
    sm::Monitor{R}, ::Monitoring, ::ConnectCheckedByOwner, message
) where {R}
    _connection_health(sm, message.ticket)
    _reply!(sm, message)
    return Hsm.EventHandled
end
@on_event function (
    sm::Monitor{R}, ::Monitoring, ::ConnectAwaitedByOwner, message
) where {R}
    _connection_health(sm, message.ticket)
    _reply!(sm, message)
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Connected, ::ConnectAwaitedByOwner, message) where {R}
    _health(sm)
    sm.connect_ticket === message.ticket ||
        error("native Connect observation does not match its ticket")
    _reply!(sm, message; ticket = message.ticket)
    return Hsm.EventHandled
end
@on_event function (
    sm::Monitor{R}, ::Monitoring, ::ConnectionRegisteredByOwner, message
) where {R}
    _connection_health(sm, message.ticket)
    sm.hooks = message.hooks
    _reply!(sm, message)
    return Hsm.EventHandled
end
@on_event function (
    sm::Monitor{R}, ::Monitoring, ::ConnectCompletedByOwner, message
) where {R}
    _connection_health(sm, message.ticket)
    sm.connect_done = true
    _reply!(sm, message)
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Monitoring, ::HooksExcludedByOwner, message) where {R}
    sm.hooks = nothing
    sm.finishing = true
    _reply!(sm, message)
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Monitoring, ::FaultedByOwner, message) where {R}
    sm.main_error === nothing && (sm.main_error = message.error)
    _reply!(sm, message)
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Monitoring, ::FinishedByOwner, message) where {R}
    sm.hooks = nothing
    sm.finishing = true
    sm.main_finished = true
    _reply!(sm, message)
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Monitoring, ::ClosedByOwner, message) where {R}
    sm.cancel || _stop!(sm)
    sm.hooks = nothing
    sm.finishing = true
    sm.main_finished = true
    _reply!(sm, message)
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Monitoring, ::CancelledByOwner, message) where {R}
    _stop!(sm)
    _reply!(sm, message)
    return Hsm.EventHandled
end
@on_event function (sm::Monitor{R}, ::Monitoring, ::CancellationObserved, arg) where {R}
    # An owner cancellation with no pending native Quit still needs repeated
    # public wake: its first wake may precede main entering native run!.
    sm.main_finished && return Hsm.EventHandled
    file = sm.runtime.stop_file
    if file !== nothing && !sm.service_stopping && _now(sm) >= sm.next_stop_check
        sm.service_stopping = isfile(file)
        sm.next_stop_check = Base.Checked.checked_add(_now(sm), Int64(50_000_000))
    end
    (sm.service_stopping || (sm.cancel && sm.active === nothing)) && _stop!(sm)
    return Hsm.EventHandled
end

_dispatch_owner!(sm, message::OwnerPrepared) = Hsm.dispatch!(sm, :PreparedByOwner, message)
_dispatch_owner!(sm, message::ConnectTaken) =
    Hsm.dispatch!(sm, :ConnectTakenByOwner, message)
_dispatch_owner!(sm, message::ConnectChecked) =
    Hsm.dispatch!(sm, :ConnectCheckedByOwner, message)
_dispatch_owner!(sm, message::ConnectAwaited) =
    Hsm.dispatch!(sm, :ConnectAwaitedByOwner, message)
_dispatch_owner!(sm, message::ConnectionRegistered) =
    Hsm.dispatch!(sm, :ConnectionRegisteredByOwner, message)
_dispatch_owner!(sm, message::ConnectCompleted) =
    Hsm.dispatch!(sm, :ConnectCompletedByOwner, message)
_dispatch_owner!(sm, message::HooksExcluded) =
    Hsm.dispatch!(sm, :HooksExcludedByOwner, message)
_dispatch_owner!(sm, message::OwnerFault) = Hsm.dispatch!(sm, :FaultedByOwner, message)
_dispatch_owner!(sm, message::OwnerFinished) = Hsm.dispatch!(sm, :FinishedByOwner, message)
_dispatch_owner!(sm, message::OwnerClosed) = Hsm.dispatch!(sm, :ClosedByOwner, message)
_dispatch_owner!(sm, message::OwnerCancelled) =
    Hsm.dispatch!(sm, :CancelledByOwner, message)
function _precompile_owner_routes!(::Type{M}) where {M<:Monitor}
    ticket_type = Endpoint.Ticket{Client.command_type(Codec.PROFILE)}
    precompile(_dispatch_request!, (M, ticket_type, Codec.Command{:quit}))
    # Channel erases the concrete message type at the consumer boundary. Warm
    # every bounded route before admission; first-use compilation of registration
    # must not consume an already accepted native ticket's deadline.
    for message in (
        OwnerPrepared,
        ConnectTaken,
        ConnectChecked,
        ConnectAwaited,
        ConnectionRegistered,
        ConnectCompleted,
        HooksExcluded,
        OwnerFault,
        OwnerFinished,
        OwnerClosed,
        OwnerCancelled,
    )
        precompile(_dispatch_owner!, (M, message)) ||
            error("cannot compile native bootstrap owner message before startup")
    end
    return nothing
end
function _drain_owner!(sm::Monitor)
    work = 0
    # A finite per-direction budget keeps native duties responsive under callers.
    for channel in (sm.runtime.mailbox.cleanup, sm.runtime.mailbox.owner)
        for _ in 1:MAILBOX_CAPACITY
            isready(channel) || break
            message = Base.take!(channel)
            try
                _dispatch_owner!(sm, message)
            catch error
                _reply!(sm, message; error)
            end
            work += 1
        end
    end
    return work
end

function Agent.on_start(sm::Monitor)
    sm.ready = true
    _observe!(sm)
    return nothing
end
function Agent.do_work(sm::Monitor)
    current_task() === sm.owner || error("bootstrap monitor belongs to its reserved task")
    at = Clocks.time_nanos(sm.source_clock)::Int64
    sm.last_at === nothing ||
        at >= sm.last_at ||
        throw(Client.UnknownOutcome("bootstrap monitor clock regressed"))
    sm.last_at = at
    Clocks.update!(sm.clock, at)
    Hsm.dispatch!(sm, :PollTransport)
    work = _drain_owner!(sm)
    Hsm.dispatch!(sm, :CancellationObserved)
    facts = _facts(sm)
    Hsm.dispatch!(sm, :OwnerObserved, facts)
    Hsm.isrunning(sm) || return work
    Hsm.dispatch!(sm, :TakeIngress)
    _dispatch_request!(sm, sm.incoming)
    Hsm.dispatch!(sm, :TicketObserved, facts)
    Hsm.isrunning(sm) || return work
    Hsm.dispatch!(sm, :FinishedObserved, facts)
    return work
end
function Agent.on_close(sm::Monitor)
    # Release-publish exclusion before waking senders/reply readers. No hook can
    # be invoked after this point, including when the monitor failed unexpectedly.
    sm.hooks = nothing
    sm.finishing = true
    sm.done = true
    _observe!(sm)
    for channel in (sm.runtime.mailbox.cleanup, sm.runtime.mailbox.owner)
        close(channel)
        while isready(channel)
            message = Base.take!(channel)
            put!(
                message.reply,
                OwnerReply(
                    nothing,
                    something(
                        sm.failure,
                        InvalidStateException("bootstrap monitor closed", :closed),
                    ),
                ),
            )
        end
    end
    return nothing
end

function _idle!()
    # Julia Timer progress can depend on the construction thread's libuv loop.
    # This ordinary cold syscall stays responsive while main is in native code.
    @ccall gc_safe = true usleep(Cuint(5000)::Cuint)::Cint
    yield()
    return nothing
end
function serve!(
    runtime::Runtime; clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock()
)
    bind(runtime.mailbox.owner, current_task())
    bind(runtime.mailbox.cleanup, current_task())
    sm = Monitor(runtime; clock)
    invoker = Agent.AgentInvoker(sm)
    try
        Agent.start(invoker)
        while Hsm.isrunning(sm)
            try
                Agent.invoke_unchecked(invoker)
                Hsm.isrunning(sm) && _idle!()
            catch error
                Hsm.dispatch!(sm, :MonitorFailed, error)
            end
        end
    finally
        close(invoker)
    end
    return nothing
end
function Base.close(runtime::Runtime)
    _cleanup_request!(runtime, OwnerClosed(Channel{OwnerReply}(1)))
    runtime.monitor === nothing || wait(runtime.monitor)
    close(runtime.transport)
    return nothing
end

"""
    with_owner(f, options)

Publish the native bootstrap `Preparing` endpoint before running cold owner
construction on the caller thread. Call `f` with `options` extended by
`bootstrap_runtime` and `owner_check`; the latter checks preparation failure and
cooperative cancellation. Retain primary and cleanup failures in order, and
treat an interrupt after accepted cancellation as clean owner shutdown.
"""
function with_owner(f, options; application_name::AbstractString = options.bootstrap_node)
    runtime = Runtime(
        options.remote, options.bootstrap_node, options.bootstrap_instance;
        application_name, persistent = get(options, :persistent, false),
        stop_file = get(options, :stop_file, nothing),
    )
    return _with_owner(f, options, runtime)
end

function _record_owner_failure!(failures, runtime, error)
    push!(failures, error)
    fault!(runtime, error)
    return nothing
end
function _record_owner_failure!(failures, runtime, error::InterruptException)
    cancelled(runtime) && return nothing
    push!(failures, error)
    fault!(runtime, error)
    return nothing
end
function _record_owner_failure!(failures, runtime::Runtime, error::RetiredSession)
    runtime.persistent && return nothing
    push!(failures, error)
    fault!(runtime, error)
    return nothing
end

function _with_owner(f, options, runtime)
    failures = Exception[]
    admitted = merge(
        options,
        (; bootstrap_runtime = runtime, owner_check = () -> preparation_check!(runtime)),
    )
    try
        f(admitted)
    catch error
        _record_owner_failure!(failures, runtime, error)
    finally
        try
            finish!(runtime)
        catch error
            (error isa RetiredSession && runtime isa Runtime && runtime.persistent) ||
                push!(failures, error)
        end
        try
            close(runtime)
        catch error
            push!(failures, error)
        end
    end
    isempty(failures) ||
        throw(length(failures) == 1 ? only(failures) : CompositeException(failures))
    return nothing
end

function _precompile_runtime!(
    ::Type{Runtime{T}}, ::Type{N}
) where {T<:Endpoint.Transport,N<:Clocks.AbstractNanoClock}
    kwargs = NamedTuple{(:clock,),Tuple{N}}
    precompile(Core.kwcall, (kwargs, typeof(serve!), Runtime{T})) ||
        error("cannot compile native bootstrap monitor before startup")
    monitor = Monitor{Runtime{T},N}
    _precompile_owner_routes!(monitor)
    precompile(finish!, (Runtime{T},))
    precompile(close, (Runtime{T},))
    precompile(Endpoint.flush_terminal!, (T, Int64))
    endpoint = fieldtype(T, :endpoint)
    ticket = Endpoint.Ticket{Client.command_type(Codec.PROFILE)}
    # Bootstrap commands arrive through a decoded union. Compile the concrete
    # Quit event and its terminal cleanup before the shared shutdown deadline.
    request = Core.Compiler.return_type(
        Endpoint.requested_event,
        Tuple{Endpoint.Envelope.RequestHeader,Codec.Command{:quit},Vector{UInt8},Int64},
    )
    precompile(Hsm.dispatch!, (endpoint, Symbol, request))
    precompile(_complete_quit!, (monitor, ticket, Facts))
    precompile(Endpoint.retain_controller!, (endpoint, ticket))
    precompile(Endpoint.wait_terminal_release!, (endpoint, ticket))
    precompile(close, (endpoint,))
    return nothing
end

# Infer the production transport without opening a PipeWire core or spawning a
# monitor at package build time. The constructor also covers cache misses and
# non-default clock types before it starts servicing requests.
function _precompile_runtime!()
    clock = Clocks.SystemNanoClock
    transport = Core.Compiler.return_type(
        Endpoint.Transport,
        Tuple{typeof(Codec.PROFILE),String,String,Int64,typeof(Codec.Preparing)},
    )
    if isconcretetype(transport)
        _precompile_runtime!(Runtime{transport}, clock)
    end
    return nothing
end

@compile_workload begin
    _precompile_runtime!()
end

end # module OwnerBootstrapRuntime

const SESSION_EFFECT_TIMEOUT_NS = Int64(5_000_000_000)
const DEFAULT_STARTUP_TIMEOUT_NS = Int64(300_000_000_000)
const MIN_STARTUP_TIMEOUT_NS = Int64(1_000_000_000)
const MAX_STARTUP_TIMEOUT_NS = Int64(3_600_000_000_000)

"""Exact native endpoint/controller incarnation, including its owning process."""
struct Identity
    global_id::UInt32
    serial::UInt64
    instance::UInt64
    pid::UInt32
end

"Lifecycle evidence retained when an operation temporarily leaves its admitted state."
abstract type AbstractOrigin end
struct OfflineOrigin <: AbstractOrigin end
struct ConfiguringOrigin <: AbstractOrigin end
struct ReadyOrigin <: AbstractOrigin end
struct RunningOrigin <: AbstractOrigin end
struct FaultOrigin <: AbstractOrigin end

"Closed session operation interface: `operation(command)` is its codec-defined wire ID."
abstract type AbstractCommand end
struct Quit <: AbstractCommand end

const QUIT_OPERATION = RunnerCodec.operation_id(RunnerCodec.RunnerCommand(:quit))
operation(::Quit) = QUIT_OPERATION

_command(::Val{QUIT_OPERATION}) = Quit()

struct Groups <: AbstractCommand end

const GROUPS_OPERATION = RunnerCodec.operation_id(RunnerCodec.RunnerCommand(:groups))
operation(::Groups) = GROUPS_OPERATION

_command(::Val{GROUPS_OPERATION}) = Groups()

struct Status <: AbstractCommand end

const STATUS_OPERATION = RunnerCodec.operation_id(RunnerCodec.RunnerCommand(:status))
operation(::Status) = STATUS_OPERATION

_command(::Val{STATUS_OPERATION}) = Status()

struct Properties <: AbstractCommand end

const PROPERTIES_OPERATION = RunnerCodec.operation_id(
    RunnerCodec.RunnerCommand(:properties)
)
operation(::Properties) = PROPERTIES_OPERATION

_command(::Val{PROPERTIES_OPERATION}) = Properties()

struct PropertyGeneration <: AbstractCommand end

const PROPERTY_GENERATION_OPERATION = RunnerCodec.operation_id(
    RunnerCodec.RunnerCommand(:property_generation)
)
operation(::PropertyGeneration) = PROPERTY_GENERATION_OPERATION

_command(::Val{PROPERTY_GENERATION_OPERATION}) = PropertyGeneration()

struct ParameterGeneration <: AbstractCommand end

const PARAMETER_GENERATION_OPERATION = RunnerCodec.operation_id(
    RunnerCodec.RunnerCommand(:parameter_generation)
)
operation(::ParameterGeneration) = PARAMETER_GENERATION_OPERATION

_command(::Val{PARAMETER_GENERATION_OPERATION}) = ParameterGeneration()

struct StopGroup <: AbstractCommand end

const STOP_GROUP_OPERATION = RunnerCodec.operation_id(
    RunnerCodec.RunnerCommand(:stop_group)
)
operation(::StopGroup) = STOP_GROUP_OPERATION

_command(::Val{STOP_GROUP_OPERATION}) = StopGroup()

struct StartGroup <: AbstractCommand end

const START_GROUP_OPERATION = RunnerCodec.operation_id(
    RunnerCodec.RunnerCommand(:start_group)
)
operation(::StartGroup) = START_GROUP_OPERATION

_command(::Val{START_GROUP_OPERATION}) = StartGroup()

struct Stop <: AbstractCommand end

const SESSION_STOP_OPERATION = RunnerCodec.operation_id(
    RunnerCodec.RunnerCommand(:session_stop)
)
operation(::Stop) = SESSION_STOP_OPERATION

_command(::Val{SESSION_STOP_OPERATION}) = Stop()

struct Start <: AbstractCommand end

const SESSION_START_OPERATION = RunnerCodec.operation_id(
    RunnerCodec.RunnerCommand(:session_start)
)
operation(::Start) = SESSION_START_OPERATION

_command(::Val{SESSION_START_OPERATION}) = Start()

struct SourceEnded <: AbstractCommand end

const SOURCE_ENDED_OPERATION = RunnerCodec.operation_id(
    RunnerCodec.RunnerCommand(:source_ended)
)
operation(::SourceEnded) = SOURCE_ENDED_OPERATION

_command(::Val{SOURCE_ENDED_OPERATION}) = SourceEnded()

struct Reset <: AbstractCommand end

const RESET_OPERATION = RunnerCodec.operation_id(RunnerCodec.RunnerCommand(:reset))
operation(::Reset) = RESET_OPERATION

_command(::Val{RESET_OPERATION}) = Reset()

struct SetProperties <: AbstractCommand end

const PROPERTIES_SET_OPERATION = RunnerCodec.operation_id(
    RunnerCodec.RunnerCommand(:properties_set)
)
operation(::SetProperties) = PROPERTIES_SET_OPERATION

_command(::Val{PROPERTIES_SET_OPERATION}) = SetProperties()

struct SetParameter <: AbstractCommand end

const PARAMETER_OPERATION = RunnerCodec.operation_id(RunnerCodec.RunnerCommand(:parameter))
operation(::SetParameter) = PARAMETER_OPERATION

_command(::Val{PARAMETER_OPERATION}) = SetParameter()

struct SetParameterNdArray <: AbstractCommand end

const PARAMETER_NDARRAY_OPERATION = RunnerCodec.PARAMETER_NDARRAY_OPERATION
operation(::SetParameterNdArray) = PARAMETER_NDARRAY_OPERATION

_command(::Val{PARAMETER_NDARRAY_OPERATION}) = SetParameterNdArray()


struct InspectWarmup <: AbstractCommand end

const WARMUP_OPERATION = SessionCodec.operation_id(SessionCodec.WarmupCommand())
operation(::InspectWarmup) = WARMUP_OPERATION

_command(::Val{WARMUP_OPERATION}) = InspectWarmup()

struct Admit <: AbstractCommand end

const ADMIT_OPERATION = SessionCodec.operation_id(SessionCodec.AdmitCommand())
operation(::Admit) = ADMIT_OPERATION

_command(::Val{ADMIT_OPERATION}) = Admit()

"""Owned, normalized public request. Deadlines are absolute signed monotonic nanoseconds.

The ingress proves the native controller record and copies the payload before
constructing this value. Admission additionally pins the launcher's identity.
`deadline` must be an `Int64` in the clock's nanosecond domain; seconds and
unsigned ticks are rejected. Negative clock origins are valid. The default
`typemax(Int64)` leaves the machine's five-second effect budget in force.
"""
struct Request{C<:AbstractCommand,P}
    command::C
    token::UInt64
    deadline::Int64
    payload::P
    controller::Union{Nothing,Identity}
end
function Request(
    command::AbstractCommand;
    token::Integer = 0,
    deadline::Int64 = typemax(Int64),
    payload = nothing,
    controller::Union{Nothing,Identity} = nothing,
)
    token >= 0 || throw(ArgumentError("negative request token"))
    return Request(command, UInt64(token), deadline, payload, controller)
end
function Request(id::Integer; kwargs...)
    0 <= id <= typemax(UInt32) || throw(ArgumentError("invalid session operation"))
    return Request(_command(Val(UInt32(id))); kwargs...)
end
_command(::Val) = throw(ArgumentError("unsupported session operation"))
operation(r::Request) = operation(r.command)

# After accepting a request the machine needs only its reply correlation.
struct PendingRequest
    token::UInt64
    operation::UInt32
    controller::Union{Nothing,Identity}
end
PendingRequest(r::Request) = PendingRequest(r.token, operation(r), r.controller)
operation(r::PendingRequest) = r.operation
_is_quit(::Nothing) = false
_is_quit(r::PendingRequest) = r.operation == QUIT_OPERATION

"""Work requested by a handler and executed once by the session task.

The backend implements `perform!(session, job, effect)` for each concrete effect
and returns its documented evidence. Only correlated completion/failure events
advance the machine. The independent `budgeted` trait controls deadline checks;
it does not select an Hsm phase or grant retry permission.
"""
abstract type AbstractEffect end
struct CaptureOwners <: AbstractEffect end

struct ConnectOwners <: AbstractEffect end

struct CaptureParameters <: AbstractEffect end

struct CaptureSources <: AbstractEffect end

struct PrepareSources <: AbstractEffect end

struct DiscoverGraphs <: AbstractEffect end

struct HoldSources <: AbstractEffect
    revoke::Bool
end
HoldSources() = HoldSources(false)

struct ConnectLinks <: AbstractEffect end

struct HoldGraphs <: AbstractEffect end
struct VerifyAdmission <: AbstractEffect end
struct CheckHeldStatus <: AbstractEffect end
struct ConfirmReady <: AbstractEffect end

struct RunSources <: AbstractEffect end

struct QuerySourceEnd <: AbstractEffect end

struct ResetSources <: AbstractEffect end

struct ResetGraphs <: AbstractEffect end

struct ShutdownGraphOwners <: AbstractEffect end

struct WithdrawLinks <: AbstractEffect end

struct ShutdownSources <: AbstractEffect end

struct ShutdownOwners <: AbstractEffect end

struct RemoveControls <: AbstractEffect end

struct PublishQuit <: AbstractEffect end

struct Disconnect <: AbstractEffect end

struct QueryGroups <: AbstractEffect end

struct QueryStatus <: AbstractEffect end

struct RunGraphs{G} <: AbstractEffect
    group::G
    running::Bool
end
RunGraphs(group = nothing) = RunGraphs(group, true)

"""Whether the backend must enforce a scientific operation budget.

Disconnect is an emergency transport teardown, with an explicit receipt. It
must execute even after the source-Hold deadline; no scientific mutation is
authorized by this exception. The backend dispatches Disconnect directly and
must not route it through a deadline-admission check for ordinary effects.

The default is `true`. Emergency `Disconnect` returns `false` so an expired
scientific request cannot revoke transport teardown. The machine assigns the
ticket deadline and the transport checks the trait before submission.
"""
budgeted(::AbstractEffect) = true
budgeted(::Disconnect) = false
struct QueryProperties{P} <: AbstractEffect
    payload::P
end

struct QueryPropertyGeneration{P} <: AbstractEffect
    payload::P
end

struct QueryParameterGeneration{P} <: AbstractEffect
    payload::P
end

struct UpdateProperties{P} <: AbstractEffect
    payload::P
end

struct SubmitParameter{P} <: AbstractEffect
    payload::P
end

"A correlated ndarray publisher completion that proves no scientific submission."
struct ParameterRefusal
    reason::String
end

"""Immutable record of the effect requested from the session owner.

The owner runs the effect outside the Hsm and returns this record with its
result. Session, epoch and serial correlate the result to its active request.
The adapter validates native identity, payload and acknowledgement semantics.
`submitted!` must precede each native mutation, including a send that can fail.
Cancellation fences delivery. The target may be absent for a cohort effect
whose adapter tracks the exact identities of its component transactions.
"""
struct EffectTicket
    session::UInt64
    epoch::UInt64
    serial::UInt64
    operation::UInt32
    origin::AbstractOrigin
    deadline::Int64
    effect::AbstractEffect
    target::Union{Nothing,Identity}

    @inline function EffectTicket(session, epoch, serial, operation, origin, deadline, effect, target)
        return new(session, epoch, serial, operation, origin, deadline, effect, target)
    end
end

const EMPTY_EFFECT_TICKET = EffectTicket(0, 0, 0, 0, OfflineOrigin(), 0, CaptureOwners(), nothing)

"""A correlated completion shared by the effect task and Hsm dispatcher.

The result remains parametric. The ticket is retained through its common
interface so each effect kind does not create another Hsm payload specialization.
This cold-control boundary preserves exact ticket correlation while avoiding
repeated compilation of the entire hierarchy during a cleanup deadline.
"""
struct EffectCompleted{R} <: AbstractEvent
    ticket::EffectTicket
    result::R
    at::Int64
end

"A failed effect; `submitted` records possible mutation in addition to prior receipts."
struct EffectFailed <: AbstractEvent
    ticket::EffectTicket
    reason::String
    submitted::Bool
end

"Submission intent, published to the Hsm immediately before a scientific write."
struct EffectSubmitted <: AbstractEvent
    ticket::EffectTicket
end

"""Incarnation and acknowledgement state of one target in a Quit effect."""
struct QuitTarget
    kind::Symbol
    name::String
    id::Union{Nothing,UInt32}
    serial::Union{Nothing,UInt64}
    pid::Union{Nothing,UInt32}
    instance::Union{Nothing,Int64}
end

struct QuitTargetAttempt
    target::QuitTarget
    submitted::Bool
    acknowledged::Bool
end

"""Retained evidence for the first failed effect of one Quit attempt."""
struct QuitFailure
    ticket::EffectTicket
    admitted_at::Int64
    failed_at::Int64
    reason::String
    submitted::Bool
    targets::Vector{QuitTargetAttempt}
end

struct Reply{D}
    token::UInt64
    operation::UInt32
    lifecycle::RunnerCodec.Lifecycle
    outcome::Symbol
    details::D
    error::Union{Nothing,String}
    unknown::Bool
end

const EMPTY_NATIVE_REPLY_DETAILS = PipeWireAO.SPA.Struct(PipeWireAO.Pod[])
const EMPTY_REPLY = Reply(
    UInt64(0), UInt32(0), RunnerCodec.Offline, :none, nothing, nothing, false,
)

# Keep native payloads and Boolean replies inline while preserving arbitrary details.
struct ReplySlot
    header::Reply{Nothing}
    native::PipeWireAO.SPA.Struct
    fallback::Union{Nothing,Bool,Reply}
    has_native::Bool
end

@inline ReplySlot(reply::Reply{Nothing}) =
    ReplySlot(reply, EMPTY_NATIVE_REPLY_DETAILS, nothing, false)
@inline function ReplySlot(reply::Union{Reply{Bool},Reply{PipeWireAO.SPA.Struct}})
    header = Reply(
        reply.token, reply.operation, reply.lifecycle, reply.outcome, nothing, reply.error,
        reply.unknown,
    )
    if reply.details isa Bool
        return ReplySlot(header, EMPTY_NATIVE_REPLY_DETAILS, reply.details, false)
    end
    return ReplySlot(header, reply.details, nothing, true)
end
@inline ReplySlot(reply::Reply) = ReplySlot(EMPTY_REPLY, EMPTY_NATIVE_REPLY_DETAILS, reply, false)
const EMPTY_REPLY_SLOT = ReplySlot(EMPTY_REPLY)

struct Replies
    first::ReplySlot
    second::ReplySlot
    count::Int
end
Replies() = Replies(EMPTY_REPLY_SLOT, EMPTY_REPLY_SLOT, 0)
Base.length(replies::Replies) = replies.count

@inline function _with_reply_details(header::Reply{Nothing}, details)
    return Reply(
        header.token, header.operation, header.lifecycle, header.outcome, details,
        header.error, header.unknown,
    )
end

@inline function _visit_reply(visit, slot::ReplySlot)
    header = slot.header
    fallback = slot.fallback
    if slot.has_native
        visit(_with_reply_details(header, slot.native))
    elseif fallback isa Bool
        visit(_with_reply_details(header, fallback))
    elseif fallback === nothing
        visit(header)
    else
        visit(fallback)
    end
    return nothing
end

"""Fresh primary-source completion evidence, normalized by the adapter."""
struct SourceEnd
    completed::Bool
    running::Bool
end

"""Owned observational facts published by the backend; `nothing` is unknown.

This permits status/group inspection while startup or fault compensation owns
the single effect slot. Updating facts is an internal event and never restarts
an operation deadline. Status receipts must retain their producer timestamp.
"""
struct Observation{G,S}
    groups::G
    status::S
end

"""Pure session authority. One owner task dispatches events and executes effects.

`effect` is a bounded single-slot outbox and remains the current ticket until a
correlated terminal event. The owner drains cancellation before starting the
replacement effect. Replies have capacity two, including a cancelled request.
No method in this machine performs native I/O, polls an owner or runs science.
Wire lifecycle uses RunnerCodec.Lifecycle; transient Hsm states are private.
The clock must implement `Clocks.AbstractNanoClock`. Its signed nanosecond
values are used directly, including negative injected clock origins. Deadline
addition is checked; an unrepresentable deadline raises `OverflowError`.
"""
@hsmdef mutable struct Machine{C<:Clocks.AbstractNanoClock}
    session::UInt64
    clock::C
    startup_timeout_ns::Int64
    source_end_supported::Bool
    installed::Bool
    admission_controller::Union{Nothing,Identity}
    readiness::ReadinessHandshake
    stop::StopProtocol
    lifecycle::RunnerCodec.Lifecycle
    lifecycle_origin::AbstractOrigin
    warmed::Bool
    epoch::UInt64
    serial::UInt64
    origin::AbstractOrigin
    request::Union{Nothing,PendingRequest}
    fault_request::Union{Nothing,PendingRequest}
    effect::EffectTicket
    cancelled::EffectTicket
    cancellation_delivery::EffectTicket
    replies::Replies
    reply_delivery::Replies
    deadline::Int64
    mutated::Bool
    failure::Union{Nothing,String}
    cleanup_failure::Union{Nothing,String}
    quit_failure::Union{Nothing,QuitFailure}
    quit_cleanup_failure::Union{Nothing,String}
    quit_admitted_at::Int64
    quit_submitted::Bool
    quit_targets::Vector{QuitTargetAttempt}
    fault_unknown::Bool
    observation::Observation
end

# Serial zero denotes an empty slot. Issued tickets remain immutable.
@inline function Base.getproperty(m::Machine, name::Symbol)
    value = getfield(m, name)
    if name === :effect || name === :cancelled || name === :cancellation_delivery
        return value.serial == 0 ? nothing : value
    end
    return value
end

@inline function Base.setproperty!(m::Machine, name::Symbol, value)
    if name === :effect || name === :cancelled || name === :cancellation_delivery
        return setfield!(m, name, value === nothing ? EMPTY_EFFECT_TICKET : value)
    end
    return setfield!(m, name, convert(fieldtype(typeof(m), name), value))
end

@inline effect_pending(m::Machine) = getfield(m, :effect).serial != 0

@inline function current_effect(m::Machine)
    ticket = getfield(m, :effect)
    ticket.serial != 0 || throw(ArgumentError("no session effect pending"))
    return ticket
end

@statedef Machine :Offline
@statedef Machine :Managed
@statedef Machine :Configuring :Managed
@statedef Machine :Admitted :Managed
@statedef Machine :Ready :Admitted
@statedef Machine :Running :Admitted
@statedef Machine :Executing :Managed
@statedef Machine :Stopping :Executing
@statedef Machine :ShuttingDown :Managed
@statedef Machine :PublishingQuit :ShuttingDown

@statedef Machine :Fault :Managed
@statedef Machine :HeldFault :Fault
@statedef Machine :EmergencyDisconnect :Fault

@on_initial function (m::Machine, ::Root)
    return Hsm.transition!(m, :Offline)
end

_now(m::Machine)::Int64 = Clocks.time_nanos(m.clock)
_deadline(m::Machine, duration_ns::Int64) = Base.Checked.checked_add(_now(m), duration_ns)
# Keep the concrete ticket inline and its effect behind the common interface.
@noinline function _issue!(m::Machine, @nospecialize(effect::AbstractEffect); target = nothing)
    !effect_pending(m) || error("session effect already pending")
    m.serial = Base.Checked.checked_add(m.serial, UInt64(1))
    if _is_quit(m.request)
        m.quit_submitted = false
        empty!(m.quit_targets)
    end
    m.effect = EffectTicket(
        m.session,
        m.epoch,
        m.serial,
        m.request === nothing ? UInt32(0) : operation(m.request),
        m.origin,
        budgeted(effect) ? m.deadline : typemax(Int64),
        effect,
        target,
    )
    return nothing
end
function _reply!(
    m::Machine,
    r::Union{Request,PendingRequest},
    outcome::Symbol,
    details = nothing;
    error = nothing,
    unknown = false,
    lifecycle = m.lifecycle,
)
    length(m.replies) < 2 || throw(ArgumentError("session reply outbox is full"))
    reply = ReplySlot(Reply(
        r.token, operation(r), lifecycle, outcome, details,
        error === nothing ? nothing : String(error), unknown,
    ))
    m.replies = if length(m.replies) == 0
        Replies(reply, EMPTY_REPLY_SLOT, 1)
    else
        Replies(m.replies.first, reply, 2)
    end
    return nothing
end
function _retire!(m::Machine)
    # Fence before exposing cancellation, which may synchronously deliver I/O.
    m.epoch = Base.Checked.checked_add(m.epoch, UInt64(1))
    if effect_pending(m)
        getfield(m, :cancelled).serial == 0 || error("session cancellation outbox is full")
        m.cancelled = current_effect(m)
        m.effect = nothing
    end
    return nothing
end
function _begin!(m::Machine, r::Request, origin::AbstractOrigin)
    !effect_pending(m) || error("session effect already pending")
    deadline = min(r.deadline, _deadline(m, SESSION_EFFECT_TIMEOUT_NS))
    m.epoch = Base.Checked.checked_add(m.epoch, UInt64(1))
    m.origin, m.request, m.mutated = origin, PendingRequest(r), false
    m.deadline = deadline
    return nothing
end
function _finish!(m::Machine, outcome::Symbol, details = nothing)
    r = m.request
    m.request = nothing
    r === nothing || _reply!(m, r, outcome, details)
    return nothing
end
_ready(::ReadyOrigin) = true
_ready(::RunningOrigin) = false
_wire_id(::OfflineOrigin) = RunnerCodec.Offline
_wire_id(::ConfiguringOrigin) = RunnerCodec.Configuring
_wire_id(::ReadyOrigin) = RunnerCodec.Ready
_wire_id(::RunningOrigin) = RunnerCodec.Running
_wire_id(::FaultOrigin) = RunnerCodec.Fault
function _lifecycle!(m::Machine, origin::AbstractOrigin)
    m.lifecycle_origin, m.lifecycle = origin, _wire_id(origin)
    return nothing
end

function _matches(m::Machine, t::EffectTicket)
    current = getfield(m, :effect)
    return current.serial != 0 &&
           t.session == m.session &&
           t.epoch == m.epoch &&
           t.serial == current.serial &&
           t.operation == current.operation &&
           t.target == current.target &&
           t.effect === current.effect &&
           t.origin === current.origin
end
_expired(m, event) = event.at >= m.deadline || _now(m) >= m.deadline
function _accept!(m, event)
    _matches(m, event.ticket) && !_expired(m, event) || return false
    m.effect = nothing
    return true
end
function _receive_failure!(m, event)
    _matches(m, event.ticket) || return false
    m.mutated = m.mutated || event.submitted
    m.effect = nothing
    return true
end
function _enter_fault!(m::Machine, reason; initial_effect::AbstractEffect = HoldSources())
    deadline = _deadline(m, SESSION_EFFECT_TIMEOUT_NS)
    _retire!(m)
    m.failure === nothing && (m.failure = String(reason))
    m.fault_request, m.request = m.request, nothing
    m.fault_unknown = m.mutated
    _lifecycle!(m, FaultOrigin())
    m.origin = FaultOrigin()
    m.deadline = deadline
    _issue!(m, initial_effect)
    return nothing
end
function _fault_reply!(m::Machine)
    r = m.fault_request
    m.fault_request = nothing
    r === nothing && return nothing
    diagnostic = _is_quit(r) ? quit_failure_message(m.quit_failure) : m.failure
    _reply!(m, r, :Failed; error = diagnostic, unknown = m.fault_unknown)
    return nothing
end

first_unacknowledged_index(failure::QuitFailure) =
    findfirst(attempt -> !attempt.acknowledged, failure.targets)

function quit_failure_message(failure::QuitFailure)
    ticket = failure.ticket
    index = first_unacknowledged_index(failure)
    target = index === nothing ? nothing : failure.targets[index].target
    location = if target === nothing
        ""
    else
        " for $(target.kind) $(target.name) (id=$(target.id), serial=$(target.serial), " *
        "pid=$(target.pid), instance=$(target.instance))"
    end
    return "Quit $(nameof(typeof(ticket.effect)))$location failed: $(failure.reason)"
end

function _record_quit_failure!(m::Machine, reason; submitted = false)
    m.quit_failure === nothing || return nothing
    m.quit_failure = QuitFailure(
        current_effect(m), m.quit_admitted_at, _now(m), String(reason),
        m.quit_submitted || submitted, copy(m.quit_targets),
    )
    return nothing
end

_local_quit(::Nothing) = false
_local_quit(r::PendingRequest) = _is_quit(r) && r.token == 0 && r.controller === nothing

function _finish_fault_cleanup!(m::Machine)
    # A local Quit ends the process even when cleanup cannot be confirmed.
    # Keep its failure until transport closes and systemd can reap the owners.
    if _local_quit(m.fault_request)
        _issue!(m, Disconnect())
        return true
    end
    _fault_reply!(m)
    return false
end
function _refuse_operation!(m::Machine, reason)
    _retire!(m)
    r, m.request = m.request, nothing
    _reply!(m, something(r), :Failed; error = reason)
    return nothing
end
function _begin_quit!(m::Machine, r::Request{Quit}, admitted_at::Int64)
    effect_deadline = Base.Checked.checked_add(admitted_at, SESSION_EFFECT_TIMEOUT_NS)
    deadline = min(r.deadline, effect_deadline)
    _retire!(m)
    old, m.request = m.request, nothing
    old === nothing ||
        _reply!(m, old, :Failed; error = "Cancelled by shutdown", unknown = m.mutated)
    _fault_reply!(m)
    m.request, m.origin = PendingRequest(r), m.lifecycle_origin
    m.quit_failure = nothing
    m.quit_cleanup_failure = nothing
    m.quit_admitted_at = admitted_at
    m.deadline = deadline
    m.mutated = false
    _issue!(m, HoldSources())
    return nothing
end
function _record_cleanup_failure!(m::Machine, reason)
    m.cleanup_failure = String(reason)
    if _is_quit(m.fault_request) && m.quit_cleanup_failure === nothing
        m.quit_cleanup_failure = m.cleanup_failure
    end
    return nothing
end
function _cleanup_failed!(m::Machine, reason)
    _record_cleanup_failure!(m, reason)
    _retire!(m)
    return nothing
end

@on_event function (m::Machine, ::Offline, ::Boot, _)
    _lifecycle!(m, ConfiguringOrigin())
    m.origin = ConfiguringOrigin()
    m.epoch = Base.Checked.checked_add(m.epoch, UInt64(1))
    m.deadline = _deadline(m, m.startup_timeout_ns)
    _issue!(m, CaptureOwners())
    return Hsm.transition!(m, :Configuring)
end
@on_event function (m::Machine, ::Root, ::TakeCancellation, _)
    m.cancellation_delivery, m.cancelled = getfield(m, :cancelled), nothing
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Root, ::TakeReplies, _)
    m.reply_delivery = m.replies
    m.replies = Replies()
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Root, ::Submitted, event)
    _matches(m, event.ticket) || return Hsm.EventHandled
    m.mutated = true
    if event.ticket.operation == QUIT_OPERATION
        m.quit_submitted = true
        if !isempty(m.quit_targets)
            target = last(m.quit_targets).target
            m.quit_targets[end] = QuitTargetAttempt(target, true, false)
        end
    end
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Root, ::QuitTargetStarted, event)
    if _matches(m, event.ticket)
        push!(m.quit_targets, QuitTargetAttempt(event.target, false, false))
    end
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Root, ::QuitTargetAcknowledged, ticket)
    if _matches(m, ticket)
        attempt = last(m.quit_targets)
        m.quit_targets[end] = QuitTargetAttempt(attempt.target, attempt.submitted, true)
    end
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Root, ::Observed, observation)
    m.observation = observation
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Managed, ::RequiredLost, reason)
    # Losing a required dependency revokes the admitted session as a whole.
    admitted = m.lifecycle == RunnerCodec.Running || m.lifecycle == RunnerCodec.Ready
    if admitted
        _enter_fault!(m, reason; initial_effect = HoldSources(true))
    else
        _enter_fault!(m, reason)
    end
    return Hsm.transition!(m, :Fault)
end
@on_event function (m::Machine, ::Fault, ::RequiredLost, _)
    return Hsm.EventHandled
end

# During preparation the outstanding ticket identifies the step within the
# original startup deadline. Only the last acknowledgement enters admission.
_next_preparation_effect(::CaptureOwners) = ConnectOwners()
_next_preparation_effect(::ConnectOwners) = CaptureParameters()
_next_preparation_effect(::CaptureParameters) = CaptureSources()
_next_preparation_effect(::CaptureSources) = PrepareSources()
_next_preparation_effect(::PrepareSources) = DiscoverGraphs()
# Reuse the immutable HoldSources value across the abstract return boundary.
const HOLD_PREPARATION_SOURCES = HoldSources()
@noinline _next_preparation_effect(::DiscoverGraphs)::AbstractEffect = HOLD_PREPARATION_SOURCES
_next_preparation_effect(::HoldSources) = ConnectLinks()
_next_preparation_effect(::ConnectLinks) = HoldGraphs()
_next_preparation_effect(::HoldGraphs) = nothing

@on_event function (m::Machine, ::Configuring, ::Completion, event)
    if Hsm.current(m.readiness) !== :Inactive
        return Hsm.dispatch!(m.readiness, :Completion, (m, event))
    end
    _accept!(m, event) || return Hsm.EventNotHandled
    next = _next_preparation_effect(event.ticket.effect)
    if next === nothing
        m.warmed = true
        m.installed && Hsm.dispatch!(m.readiness, :Begin, m)
    else
        _issue!(m, next)
    end
    return Hsm.EventHandled
end

readiness_phase(m::Machine) = Hsm.current(m.readiness)
confirming_publication(m::Machine) = confirming_publication(m.readiness)

@on_exit function (m::Machine, ::Configuring)
    Hsm.current(m.readiness) === :Inactive || Hsm.dispatch!(m.readiness, :Leave)
    return nothing
end

@on_event function (m::Machine, ::Configuring, ::StatusRequested, r)
    return Hsm.dispatch!(m.readiness, :StatusRequested, (m, r))
end
@on_event function (m::Machine, ::Configuring, ::ReadyPublished, _)
    return Hsm.dispatch!(m.readiness, :ReadyPublished, m)
end

@on_event function (m::Machine, ::Configuring, ::AdmissionConfirmed, _)
    m.installed && m.warmed && readiness_phase(m) === :Confirmed &&
        !effect_pending(m) || return Hsm.EventNotHandled
    _lifecycle!(m, ReadyOrigin())
    return Hsm.transition!(m, :Ready)
end
@on_event function (m::Machine, ::Configuring, ::Tick, _)
    confirming_publication(m) || return Hsm.EventNotHandled
    _now(m) < m.deadline && return Hsm.EventHandled
    _enter_fault!(m, "Installed RTC readiness confirmation expired")
    return Hsm.transition!(m, :Fault)
end
# Quit is exclusive. A phase can advance only after a correlated in-budget
# acknowledgement, and no Run can intervene. Once retirement or withdrawal can
# have started, pass the outstanding work to the exact supervised cleanup path.
# Re-entering ordinary Hold would address endpoints that Quit can have fenced.
function _prepare_quit_recovery!(m::Machine)
    failure = something(m.quit_failure)
    # An unsubmitted first Hold can still establish ingress revocation with
    # the separate fault budget. Once submitted, its outcome may be unknown.
    retry_hold = failure.ticket.effect isa HoldSources && !failure.submitted
    _enter_fault!(m, failure.reason; initial_effect = retry_hold ? HoldSources() : Disconnect())
    return retry_hold
end

_next_quit_effect(::HoldSources) = HoldGraphs()
_next_quit_effect(::HoldGraphs) = ShutdownGraphOwners()
_next_quit_effect(::ShutdownGraphOwners) = WithdrawLinks()
_next_quit_effect(::WithdrawLinks) = ShutdownSources()
_next_quit_effect(::ShutdownSources) = ShutdownOwners()
_next_quit_effect(::ShutdownOwners) = RemoveControls()
_next_quit_effect(::RemoveControls) = PublishQuit()

@on_event function (m::Machine, ::ShuttingDown, ::Failure, event)
    _matches(m, event.ticket) || return Hsm.EventHandled
    _record_quit_failure!(m, event.reason; submitted = event.submitted)
    _receive_failure!(m, event)
    if _prepare_quit_recovery!(m)
        return Hsm.transition!(m, :Fault)
    end
    return Hsm.transition!(m, :EmergencyDisconnect)
end
@on_event function (m::Machine, ::ShuttingDown, ::Completion, event)
    _matches(m, event.ticket) || return Hsm.EventHandled
    if _expired(m, event)
        _record_quit_failure!(m, "Session effect expired")
        if _prepare_quit_recovery!(m)
            return Hsm.transition!(m, :Fault)
        end
        return Hsm.transition!(m, :EmergencyDisconnect)
    end
    m.effect = nothing
    next = _next_quit_effect(event.ticket.effect)
    if next isa PublishQuit
        # Cleanup is established. Publish the successful reply before the
        # backend fences publication and disconnects transport.
        _lifecycle!(m, OfflineOrigin())
        _reply!(m, something(m.request), :Quit, true)
        _issue!(m, next)
        return Hsm.transition!(m, :PublishingQuit)
    end
    _issue!(m, next)
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::ShuttingDown, ::Tick, _)
    effect_pending(m) && _now(m) >= m.deadline || return Hsm.EventHandled
    _record_quit_failure!(m, "Session effect expired")
    if _prepare_quit_recovery!(m)
        return Hsm.transition!(m, :Fault)
    end
    return Hsm.transition!(m, :EmergencyDisconnect)
end
@on_event function (m::Machine, ::ShuttingDown, ::RequiredLost, reason)
    _record_quit_failure!(m, reason)
    if _prepare_quit_recovery!(m)
        return Hsm.transition!(m, :Fault)
    end
    return Hsm.transition!(m, :EmergencyDisconnect)
end

@on_event function (m::Machine, ::PublishingQuit, ::Completion, event)
    _matches(m, event.ticket) || return Hsm.EventHandled
    if _expired(m, event)
        reason = "Quit completion publication fence expired"
        _record_quit_failure!(m, reason)
        m.cleanup_failure = reason
    end
    m.effect, m.request = nothing, nothing
    return Hsm.transition!(m, :Offline)
end
@on_event function (m::Machine, ::PublishingQuit, ::Failure, event)
    _matches(m, event.ticket) || return Hsm.EventHandled
    _record_quit_failure!(m, event.reason; submitted = event.submitted)
    _receive_failure!(m, event)
    m.cleanup_failure = event.reason
    m.request = nothing
    return Hsm.transition!(m, :Offline)
end
@on_event function (m::Machine, ::PublishingQuit, ::Tick, _)
    !effect_pending(m) && return Hsm.EventHandled
    _now(m) < m.deadline && return Hsm.EventHandled
    reason = "Quit completion publication fence expired"
    _record_quit_failure!(m, reason)
    m.cleanup_failure = reason
    _retire!(m)
    m.request = nothing
    return Hsm.transition!(m, :Offline)
end
@on_event function (m::Machine, ::PublishingQuit, ::RequiredLost, _)
    # Owner disappearance is expected after acknowledged cleanup. The final
    # publication fence can fail, but cannot undo the successful shutdown.
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::EmergencyDisconnect, ::Completion, event)
    _matches(m, event.ticket) || return Hsm.EventHandled
    m.effect = nothing
    _fault_reply!(m)
    return Hsm.transition!(m, :HeldFault)
end
@on_event function (m::Machine, ::EmergencyDisconnect, ::Failure, event)
    _receive_failure!(m, event) || return Hsm.EventHandled
    _record_cleanup_failure!(m, event.reason)
    _fault_reply!(m)
    return Hsm.transition!(m, :HeldFault)
end
@on_event function (m::Machine, ::EmergencyDisconnect, ::Tick, _)
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::EmergencyDisconnect, ::RequiredLost, _)
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Managed, ::Completion, event)
    _matches(m, event.ticket) || return Hsm.EventHandled
    _enter_fault!(m, "Session effect expired; outcome unknown")
    return Hsm.transition!(m, :Fault)
end
# Return the terminal reply outcome, or issue another effect in the same busy state.
# Keep completion results with the typed receipt that carries them.
function _advance_operation!(m, ::RunGraphs, operation)
    if operation == SESSION_START_OPERATION
        return _issue!(m, RunSources())
    end
    return :Group
end

function _advance_operation!(m, ::RunSources, _)
    _lifecycle!(m, RunningOrigin())
    return :Lifecycle
end

_advance_operation!(m, ::QuerySourceEnd, _) = _issue!(m, HoldSources())
_source_ended(result::SourceEnd) = result.completed && !result.running
_source_ended(result) = false

function _advance_operation!(m, ::HoldSources, _)
    _lifecycle!(m, ReadyOrigin())
    return _issue!(m, HoldGraphs())
end

function _advance_operation!(m, ::HoldGraphs, operation)
    if operation == RESET_OPERATION
        return _issue!(m, ResetSources())
    end
    _lifecycle!(m, ReadyOrigin())
    return :Lifecycle
end

_advance_operation!(m, ::ResetSources, _) = _issue!(m, ResetGraphs())
_advance_operation!(m, ::ResetGraphs, _) = :Lifecycle

_advance_operation!(
    _,
    ::Union{
        QueryGroups,QueryStatus,QueryProperties,QueryPropertyGeneration,QueryParameterGeneration,
    },
    _,
) = :Observed
_advance_operation!(_, ::Union{UpdateProperties,SubmitParameter}, _) = :Updated

@on_event function (m::Machine, ::Executing, ::Completion, event)
    if _accept!(m, event)
        ticket = event.ticket
        effect, result = ticket.effect, event.result
        if effect isa QuerySourceEnd && !_source_ended(result)
            _enter_fault!(m, "Source end is not confirmed")
            return Hsm.transition!(m, :Fault)
        end
        outcome = _advance_operation!(m, effect, ticket.operation)
        outcome === nothing && return Hsm.EventHandled
        destination = if outcome === :Lifecycle
            _finish!(m, outcome)
            m.lifecycle_origin
        elseif result isa ParameterRefusal && effect isa SubmitParameter{<:ParameterSource.NdArrayParameter}
            m.mutated = false
            _refuse_operation!(m, result.reason)
            m.origin
        else
            _finish!(m, outcome, result)
            outcome === :Group ? RunningOrigin() : m.origin
        end
        if _ready(destination)
            return Hsm.transition!(m, :Ready)
        end
        return Hsm.transition!(m, :Running)
    end
    _matches(m, event.ticket) || return Hsm.EventHandled
    if m.mutated
        _enter_fault!(m, "Session effect expired; outcome unknown")
        return Hsm.transition!(m, :Fault)
    end
    _refuse_operation!(m, "Session query expired")
    if _ready(m.origin)
        return Hsm.transition!(m, :Ready)
    end
    return Hsm.transition!(m, :Running)
end
@on_event function (m::Machine, ::Root, ::Completion, _)
    return Hsm.EventHandled
end

@on_event function (m::Machine, ::Managed, ::Failure, event)
    _receive_failure!(m, event) || return Hsm.EventHandled
    _enter_fault!(m, event.reason)
    return Hsm.transition!(m, :Fault)
end
@on_event function (m::Machine, ::Executing, ::Failure, event)
    _receive_failure!(m, event) || return Hsm.EventHandled
    if m.mutated
        _enter_fault!(m, event.reason)
        return Hsm.transition!(m, :Fault)
    end
    _refuse_operation!(m, event.reason)
    if _ready(m.origin)
        return Hsm.transition!(m, :Ready)
    end
    return Hsm.transition!(m, :Running)
end
@on_event function (m::Machine, ::Root, ::Failure, _)
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Managed, ::Tick, _)
    !effect_pending(m) && return Hsm.EventHandled
    _now(m) < m.deadline && return Hsm.EventHandled
    _enter_fault!(m, "Session effect expired; outcome unknown")
    return Hsm.transition!(m, :Fault)
end
@on_event function (m::Machine, ::Executing, ::Tick, _)
    !effect_pending(m) && return Hsm.EventHandled
    _now(m) < m.deadline && return Hsm.EventHandled
    if m.mutated
        _enter_fault!(m, "Session effect expired; outcome unknown")
        return Hsm.transition!(m, :Fault)
    end
    _refuse_operation!(m, "Session query expired")
    if _ready(m.origin)
        return Hsm.transition!(m, :Ready)
    end
    return Hsm.transition!(m, :Running)
end
@on_event function (m::Machine, ::Root, ::Tick, _)
    return Hsm.EventHandled
end

# Fault compensation has its own absolute budget. A failed source Hold cannot
# establish safe graph teardown: disconnect invokes systemd's emergency path.
_next_fault_effect(::HoldSources, completed::Bool) = completed ? HoldGraphs() : Disconnect()
_next_fault_effect(::HoldGraphs, _) = WithdrawLinks()
_next_fault_effect(::WithdrawLinks, _) = nothing

_fault_completion_expiry(::HoldSources) = "Fault source Hold expired; outcome unknown"
_fault_completion_expiry(::HoldGraphs) = "Fault graph Hold expired; outcome unknown"
_fault_completion_expiry(::WithdrawLinks) = "Fault cleanup expired; outcome unknown"

# Report whether an emergency disconnect must finish cleanup.
function _advance_fault_cleanup!(m::Machine, effect::AbstractEffect, completed::Bool)
    next = _next_fault_effect(effect, completed)
    next === nothing && return _finish_fault_cleanup!(m)
    _issue!(m, next)
    return next isa Disconnect
end

@on_event function (m::Machine, ::Fault, ::Failure, event)
    _receive_failure!(m, event) || return Hsm.EventHandled
    _cleanup_failed!(m, event.reason)
    if _advance_fault_cleanup!(m, event.ticket.effect, false)
        return Hsm.transition!(m, :EmergencyDisconnect)
    end
    effect_pending(m) && return Hsm.EventHandled
    return Hsm.transition!(m, :HeldFault)
end

@on_event function (m::Machine, ::Fault, ::Tick, _)
    effect_pending(m) && _now(m) >= m.deadline || return Hsm.EventHandled
    effect = current_effect(m).effect
    _cleanup_failed!(m, "Fault cleanup expired; outcome unknown")
    if _advance_fault_cleanup!(m, effect, false)
        return Hsm.transition!(m, :EmergencyDisconnect)
    end
    effect_pending(m) && return Hsm.EventHandled
    return Hsm.transition!(m, :HeldFault)
end

@on_event function (m::Machine, ::Fault, ::Completion, event)
    _matches(m, event.ticket) || return Hsm.EventHandled
    effect = event.ticket.effect
    completed = !_expired(m, event)
    if completed
        m.effect = nothing
    else
        _cleanup_failed!(m, _fault_completion_expiry(effect))
    end
    if _advance_fault_cleanup!(m, effect, completed)
        return Hsm.transition!(m, :EmergencyDisconnect)
    end
    effect_pending(m) && return Hsm.EventHandled
    return Hsm.transition!(m, :HeldFault)
end

@on_event function (m::Machine, ::Managed, ::QuitRequested, event)
    _begin_quit!(m, event.request, event.admitted_at)
    return Hsm.transition!(m, :ShuttingDown)
end
@on_event function (m::Machine, ::EmergencyDisconnect, ::QuitRequested, event)
    _reply!(m, event.request, :Failed; error = "Session transport retirement is pending")
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::ShuttingDown, ::QuitRequested, event)
    _reply!(m, event.request, :Failed; error = "Session shutdown already pending")
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Root, ::QuitRequested, event)
    _reply!(m, event.request, :Failed; error = "Session is offline")
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Configuring, ::AdmissionControllerRemoved, event)
    admission_verified(m.readiness) && return Hsm.EventNotHandled
    launcher = m.admission_controller
    launcher !== nothing && launcher.global_id == event.id &&
    launcher.serial == event.serial || return Hsm.EventHandled
    _begin_quit!(m, Request(Quit()), _now(m))
    return Hsm.transition!(m, :ShuttingDown)
end
@on_event function (m::Machine, ::Root, ::AdmissionControllerRemoved, _)
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Configuring, ::WarmupRequested, r)
    admission_verified(m.readiness) && return Hsm.EventNotHandled
    if m.installed
        _reply!(m, r, :Failed; error = "Installed RTC owns admission")
    elseif r.controller === nothing ||
        (m.admission_controller !== nothing && r.controller != m.admission_controller)
        _reply!(m, r, :Failed; error = "Resource admission launcher incarnation changed")
    else
        m.admission_controller = r.controller
        _reply!(m, r, :Warmup, m.warmed)
    end
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Configuring, ::AdmissionRequested, r)
    # The launcher can admit only after all preparation receipts have arrived.
    (!m.installed && m.warmed && !effect_pending(m)) || return Hsm.EventNotHandled
    if m.admission_controller === nothing || r.controller != m.admission_controller
        _reply!(
            m, r, :Failed; error = "Resource admission requires prior launcher inspection"
        )
        return Hsm.EventHandled
    end
    _lifecycle!(m, ReadyOrigin())
    _reply!(m, r, :Warmup, true)
    return Hsm.transition!(m, :Ready)
end
@on_event function (m::Machine, ::Root, ::WarmupRequested, r)
    _reply!(
        m, r, :Failed;
        error = something(m.failure, "Resource admission is not available in this state"),
    )
    return Hsm.EventHandled
end

@on_event function (m::Machine, ::Root, ::AdmissionRequested, r)
    _reply!(m, r, :Failed; error = "Resource admission is not available in this state")
    return Hsm.EventHandled
end

_event(::InspectWarmup) = :WarmupRequested
_event(::Admit) = :AdmissionRequested
_event(::Groups) = :GroupsRequested

_event(::Status) = :StatusRequested

_event(::Properties) = :PropertiesRequested

@on_event function (m::Machine, ::Root, ::PropertiesRequested, r)
    _reply!(m, r, :Failed; error = "Operation is not admitted in this state")
    return Hsm.EventHandled
end

_event(::PropertyGeneration) = :PropertyGenerationRequested

@on_event function (m::Machine, ::Root, ::PropertyGenerationRequested, r)
    _reply!(m, r, :Failed; error = "Operation is not admitted in this state")
    return Hsm.EventHandled
end

_event(::ParameterGeneration) = :ParameterGenerationRequested

@on_event function (m::Machine, ::Root, ::ParameterGenerationRequested, r)
    _reply!(m, r, :Failed; error = "Operation is not admitted in this state")
    return Hsm.EventHandled
end

_event(::StopGroup) = :StopGroupRequested

@on_event function (m::Machine, ::Root, ::StopGroupRequested, r)
    _reply!(m, r, :Failed; error = "Operation is not admitted in this state")
    return Hsm.EventHandled
end

_event(::StartGroup) = :StartGroupRequested

@on_event function (m::Machine, ::Root, ::StartGroupRequested, r)
    _reply!(m, r, :Failed; error = "Operation is not admitted in this state")
    return Hsm.EventHandled
end

_event(::Stop) = :StopRequested

@on_event function (m::Machine, ::Root, ::StopRequested, r)
    _reply!(m, r, :Failed; error = "Operation is not admitted in this state")
    return Hsm.EventHandled
end

_event(::Start) = :StartRequested

@on_event function (m::Machine, ::Root, ::StartRequested, r)
    _reply!(m, r, :Failed; error = "Operation is not admitted in this state")
    return Hsm.EventHandled
end

_event(::SourceEnded) = :SourceEndedRequested

@on_event function (m::Machine, ::Root, ::SourceEndedRequested, r)
    _reply!(m, r, :Failed; error = "Operation is not admitted in this state")
    return Hsm.EventHandled
end

_event(::Reset) = :ResetRequested

@on_event function (m::Machine, ::Root, ::ResetRequested, r)
    _reply!(m, r, :Failed; error = "Operation is not admitted in this state")
    return Hsm.EventHandled
end

_event(::SetProperties) = :SetPropertiesRequested

@on_event function (m::Machine, ::Root, ::SetPropertiesRequested, r)
    _reply!(m, r, :Failed; error = "Operation is not admitted in this state")
    return Hsm.EventHandled
end

_event(::Union{SetParameter,SetParameterNdArray}) = :SetParameterRequested

@on_event function (m::Machine, ::Root, ::SetParameterRequested, r)
    _reply!(m, r, :Failed; error = "Operation is not admitted in this state")
    return Hsm.EventHandled
end

@on_event function (m::Machine, ::Root, ::GroupsRequested, r)
    _reply!(m, r, :Observed, m.observation.groups)
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Root, ::StatusRequested, r)
    _reply!(m, r, :Observed, m.observation.status)
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Ready, ::StartRequested, r)
    _begin!(m, r, ReadyOrigin())
    _issue!(m, RunGraphs())
    return Hsm.transition!(m, :Executing)
end
@on_event function (m::Machine, ::Ready, ::ResetRequested, r)
    _begin!(m, r, ReadyOrigin())
    _issue!(m, HoldSources())
    return Hsm.transition!(m, :Executing)
end
@on_event function (m::Machine, ::Admitted, ::StopRequested, r)
    _begin!(m, r, m.lifecycle_origin)
    return Hsm.transition!(m, :Stopping) do
        Hsm.dispatch!(m.stop, :Begin, m)
    end
end

@on_event function (m::Machine, ::Stopping, ::Completion, event)
    return Hsm.dispatch!(m.stop, :Completion, (m, event))
end
@on_event function (m::Machine, ::Stopping, ::StopConfirmed, _)
    Hsm.current(m.stop) === :Confirmed && !effect_pending(m) || return Hsm.EventNotHandled
    return Hsm.transition!(m, :Ready) do
        _lifecycle!(m, ReadyOrigin())
        _finish!(m, :Lifecycle)
    end
end
@on_exit function (m::Machine, ::Stopping)
    Hsm.dispatch!(m.stop, :Leave)
    return nothing
end
@on_event function (m::Machine, ::ControllingGroup, ::StopRequested, r)
    group = something(m.request)
    _retire!(m)
    _reply!(m, group, :Failed; error = "Cancelled by session Stop", unknown = m.mutated)
    _begin!(m, r, m.lifecycle_origin)
    _issue!(m, HoldSources())
    return Hsm.transition!(m, :StoppingSources)
end

@on_event function (m::Machine, ::Admitted, ::SourceEndedRequested, r)
    if !m.source_end_supported
        _reply!(m, r, :Failed; error = "External stream has no source end protocol")
        return Hsm.EventHandled
    end
    _begin!(m, r, m.lifecycle_origin)
    _issue!(m, QuerySourceEnd())
    return Hsm.transition!(m, :Executing)
end

@on_event function (m::Machine, ::Admitted, ::GroupsRequested, r)
    _begin!(m, r, m.lifecycle_origin)
    _issue!(m, QueryGroups())
    return Hsm.transition!(m, :Executing)
end

@on_event function (m::Machine, ::Admitted, ::StatusRequested, r)
    _begin!(m, r, m.lifecycle_origin)
    _issue!(m, QueryStatus())
    return Hsm.transition!(m, :Executing)
end

@on_event function (m::Machine, ::Admitted, ::PropertiesRequested, r)
    _begin!(m, r, m.lifecycle_origin)
    _issue!(m, QueryProperties(r.payload))
    return Hsm.transition!(m, :Executing)
end

@on_event function (m::Machine, ::Admitted, ::PropertyGenerationRequested, r)
    _begin!(m, r, m.lifecycle_origin)
    _issue!(m, QueryPropertyGeneration(r.payload))
    return Hsm.transition!(m, :Executing)
end

@on_event function (m::Machine, ::Admitted, ::ParameterGenerationRequested, r)
    _begin!(m, r, m.lifecycle_origin)
    _issue!(m, QueryParameterGeneration(r.payload))
    return Hsm.transition!(m, :Executing)
end

@on_event function (m::Machine, ::Admitted, ::SetPropertiesRequested, r)
    _begin!(m, r, m.lifecycle_origin)
    _issue!(m, UpdateProperties(r.payload))
    return Hsm.transition!(m, :Executing)
end

parameter_request(r::Request{SetParameter}) = r.payload
function parameter_request(r::Request{SetParameterNdArray})
    controller = r.controller
    controller !== nothing || throw(ArgumentError("parameter ndarray requires a native controller"))
    origin = ControlCodec.ControllerIdentity(
        controller.global_id, controller.serial, Int64(controller.instance),
    )
    return ParameterSource.NdArrayParameter(r.payload..., origin)
end

@on_event function (m::Machine, ::Admitted, ::SetParameterRequested, r)
    command = parameter_request(r)
    _begin!(m, r, m.lifecycle_origin)
    _issue!(m, SubmitParameter(command))
    return Hsm.transition!(m, :Executing)
end

@on_event function (m::Machine, ::Running, ::StopGroupRequested, r)
    _begin!(m, r, RunningOrigin())
    _issue!(m, RunGraphs(r.payload, false))
    return Hsm.transition!(m, :Executing)
end

@on_event function (m::Machine, ::Running, ::StartGroupRequested, r)
    _begin!(m, r, RunningOrigin())
    _issue!(m, RunGraphs(r.payload, true))
    return Hsm.transition!(m, :Executing)
end

function Machine(
    session::Integer;
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
    startup_timeout_ns::Int64 = DEFAULT_STARTUP_TIMEOUT_NS,
    source_end_supported::Bool = true,
    installed::Bool = false,
    admission_controller::Union{Nothing,Identity} = nothing,
)
    0 < session <= typemax(Int64) || throw(ArgumentError("invalid session incarnation"))
    MIN_STARTUP_TIMEOUT_NS <= startup_timeout_ns <= MAX_STARTUP_TIMEOUT_NS ||
        throw(ArgumentError("invalid startup timeout"))
    m = Machine(
        UInt64(session),
        clock,
        startup_timeout_ns,
        source_end_supported,
        installed,
        admission_controller,
        ReadinessHandshake(),
        StopProtocol(),
        RunnerCodec.Offline,
        OfflineOrigin(),
        false,
        UInt64(0),
        UInt64(0),
        ConfiguringOrigin(),
        nothing,
        nothing,
        EMPTY_EFFECT_TICKET,
        EMPTY_EFFECT_TICKET,
        EMPTY_EFFECT_TICKET,
        Replies(),
        Replies(),
        typemax(Int64),
        false,
        nothing,
        nothing,
        nothing,
        nothing,
        Int64(0),
        false,
        QuitTargetAttempt[],
        false,
        Observation(nothing, nothing),
    )
    Hsm.dispatch!(m, :Boot)
    return m
end
submit!(m::Machine, r::Request) = (Hsm.dispatch!(m, _event(r.command), r); nothing)
submit!(m::Machine, request::Request{Quit}) = submit!(m, request, _now(m))
function submit!(m::Machine, request::Request{Quit}, admitted_at::Int64)
    previous = m.request
    Hsm.dispatch!(m, :QuitRequested, (; request, admitted_at))
    return m.request === request && previous !== request
end
submitted!(m::Machine, t::EffectTicket) =
    (Hsm.dispatch!(m, :Submitted, EffectSubmitted(t)); nothing)
complete!(m::Machine, t::EffectTicket, result = nothing; at::Int64 = _now(m)) =
    complete!(m, EffectCompleted(t, result, at))
function complete!(m::Machine, event::EffectCompleted)
    Hsm.dispatch!(m, :Completion, event)
    # A protocol result is a fresh lifecycle event, delivered by the same owner.
    state = Hsm.current(m)
    if state === :Configuring && Hsm.current(m.readiness) === :Confirmed
        Hsm.dispatch!(m, :AdmissionConfirmed)
    elseif state === :Stopping && Hsm.current(m.stop) === :Confirmed
        Hsm.dispatch!(m, :StopConfirmed)
    end
    return nothing
end
fail!(m::Machine, t::EffectTicket, reason::AbstractString; submitted::Bool = true) =
    fail!(m, EffectFailed(t, String(reason), submitted))
fail!(m::Machine, event::EffectFailed) = (Hsm.dispatch!(m, :Failure, event); nothing)
tick!(m::Machine) = (Hsm.dispatch!(m, :Tick); nothing)
required_lost!(m::Machine, reason::AbstractString) =
    (Hsm.dispatch!(m, :RequiredLost, String(reason)); nothing)
take_cancelled!(m::Machine) = (Hsm.dispatch!(m, :TakeCancellation); m.cancellation_delivery)
function foreach_reply!(visit::F, m::Machine) where {F}
    Hsm.dispatch!(m, :TakeReplies)
    replies = m.reply_delivery
    replies.count >= 1 && _visit_reply(visit, replies.first)
    replies.count == 2 && _visit_reply(visit, replies.second)
    return nothing
end
function take_replies!(m::Machine)
    replies = Reply[]
    foreach_reply!(reply -> push!(replies, reply), m)
    return replies
end
observe!(m::Machine, o::Observation) = (Hsm.dispatch!(m, :Observed, o); nothing)

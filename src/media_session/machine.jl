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

"Confirmed lifecycle at the start of the work identified by an effect ticket."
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

struct ComputeParameter <: AbstractCommand end
operation(::ComputeParameter) = RunnerCodec.SRTC_OPERATION
_command(::Val{RunnerCodec.SRTC_OPERATION}) = ComputeParameter()

struct ComputeProperty <: AbstractCommand end
operation(::ComputeProperty) = RunnerCodec.SRTC_PROPERTY_OPERATION
_command(::Val{RunnerCodec.SRTC_PROPERTY_OPERATION}) = ComputeProperty()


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

# A native command contributes owned references to an immutable ticket. Keep
# its arguments inline so wrapping a group name or a tuple of names does not
# require a separately allocated AbstractEffect. Other effects retain their
# original object, including adapter-specific payload types.
const NativeProperties = Dict{String,V} where {V<:RunnerCodec.RunnerScalar}
const RefusableSubmission = Union{
    SubmitParameter{<:ParameterSource.NdArrayParameter},SubmitParameter{ParameterSource.SRTCRequest},
}
const EffectData = Union{Nothing,NativeProperties,Vector{UInt32},RunnerCodec.ParameterContents}

struct EffectStorage
    kind::Union{DataType,AbstractEffect}
    graph::String
    name::String
    data::EffectData
    file::NTuple{3,String}
    controller::Union{Nothing,ControlCodec.ControllerIdentity}
    running::Bool
end
function EffectStorage(
    kind, graph = "", name = "";
    data = nothing, file = ("", "", ""), controller = nothing, running = false,
)
    return EffectStorage(kind, graph, name, data, file, controller, running)
end

_store_effect(e::AbstractEffect) = EffectStorage(e)
const HOLD_SOURCES_WORK = EffectStorage(HoldSources(false))
const REVOKE_SOURCES_WORK = EffectStorage(HoldSources(true))
_store_effect(e::HoldSources) = e.revoke ? REVOKE_SOURCES_WORK : HOLD_SOURCES_WORK
_store_effect(e::RunGraphs{String}) = EffectStorage(typeof(e), e.group; running = e.running)
_store_effect(e::QueryProperties{Tuple{String}}) = EffectStorage(typeof(e), only(e.payload))
function _store_effect(
    e::Union{QueryPropertyGeneration{NTuple{2,String}},QueryParameterGeneration{NTuple{2,String}}},
)
    return EffectStorage(typeof(e), e.payload...)
end
function _store_effect(e::UpdateProperties{Tuple{String,D}}) where {D<:NativeProperties}
    isconcretetype(D) || return EffectStorage(e)
    return EffectStorage(typeof(e), e.payload[1]; data = e.payload[2])
end
function _store_effect(e::SubmitParameter{ParameterSource.Arguments})
    graph, inlet, format, shape, schema, path = e.payload
    return EffectStorage(typeof(e), graph, inlet; data = shape, file = (format, schema, path))
end
function _store_effect(e::SubmitParameter{ParameterSource.NdArrayParameter{P}}) where {P}
    isconcretetype(P) || return EffectStorage(e)
    p = e.payload
    return EffectStorage(
        typeof(e), p.graph, p.inlet; data = getfield(p.parameter, :contents), controller = p.controller,
    )
end

# Invoke the adapter with the original concrete effect and any owned arguments.
@inline function with_effect(f::F, owner, args...) where {F}
    work = _effect_work(owner)
    kind, data = work.kind, work.data
    if kind isa AbstractEffect
        return f(args..., kind)
    elseif kind === RunGraphs{String}
        return f(args..., RunGraphs(work.graph, work.running))
    elseif kind === QueryProperties{Tuple{String}}
        return f(args..., QueryProperties((work.graph,)))
    elseif kind === QueryPropertyGeneration{NTuple{2,String}}
        return f(args..., QueryPropertyGeneration((work.graph, work.name)))
    elseif kind === QueryParameterGeneration{NTuple{2,String}}
        return f(args..., QueryParameterGeneration((work.graph, work.name)))
    elseif data isa Dict{String,RunnerCodec.RunnerScalar}
        # Native decoding produces this dictionary type.
        return f(args..., UpdateProperties((work.graph, data)))
    elseif data isa NativeProperties
        return _with_properties_effect(f, data, work.graph, args...)
    elseif data isa Vector{UInt32}
        format, schema, path = work.file
        return f(args..., SubmitParameter((work.graph, work.name, format, data, schema, path)))
    end
    return _with_array_effect(f, typeof(data::RunnerCodec.ParameterContents), owner, args...)
end
# Dispatch on the dictionary's concrete scalar type before constructing the
# callback argument. Inlining here can box the payload and its effect wrapper.
@noinline function _with_properties_effect(f::F, properties::NativeProperties, graph, args...) where {F}
    return f(args..., UpdateProperties((graph, properties)))
end

# Select by rank and storage type, then read the existing reference from the
# owner. Passing the immutable contents by value here would box them again.
function _with_array_effect(
    f::F, ::Type{P}, owner, args...
) where {F,P<:RunnerCodec.ParameterContents}
    work = _effect_work(owner)
    array = RunnerCodec.ParameterNdArray(work.data::P)
    parameter = ParameterSource.NdArrayParameter(
        work.graph, work.name, array, something(work.controller),
    )
    return f(args..., SubmitParameter(parameter))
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
    work::EffectStorage
    target::Union{Nothing,Identity}
end
function EffectTicket(session, epoch, serial, operation, origin, deadline, effect::AbstractEffect, target)
    return EffectTicket(session, epoch, serial, operation, origin, deadline, _store_effect(effect), target)
end
@inline function Base.getproperty(ticket::EffectTicket, name::Symbol)
    if name === :effect
        return with_effect(identity, ticket)
    end
    return getfield(ticket, name)
end

Base.propertynames(::EffectTicket, private::Bool = false) =
    (:session, :epoch, :serial, :operation, :origin, :deadline, :effect, :target)
_effect_work(t::EffectTicket) = getfield(t, :work)
_effect_type(k::AbstractEffect) = typeof(k)
_effect_type(k::DataType) = k
_effect_type(t::EffectTicket) = _effect_type(t.work.kind)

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

# Keep native reply details in a concrete field so cached replies can reuse them.
struct ReplyDetails
    native::PipeWireAO.SPA.Struct
    other::Any
    has_native::Bool
end
ReplyDetails(value::PipeWireAO.SPA.Struct) = ReplyDetails(value, nothing, true)
ReplyDetails(value) = ReplyDetails(EMPTY_NATIVE_REPLY_DETAILS, value, false)

struct ReplySlot
    header::Reply{Nothing}
    details::ReplyDetails
end

const EMPTY_REPLY_SLOT = ReplySlot(EMPTY_REPLY, ReplyDetails(nothing))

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

function _visit_generic_reply(visit::F, header::Reply{Nothing}, payload::D) where {F,D}
    visit(_with_reply_details(header, payload))
    return nothing
end

@inline function _visit_reply(visit, slot::ReplySlot)
    header = slot.header
    details = slot.details
    other = details.other
    if details.has_native
        visit(_with_reply_details(header, details.native))
    elseif other === nothing
        visit(header)
    elseif other isa Bool
        # Deliver launcher replies with a concrete Bool payload.
        visit(_with_reply_details(header, other))
    else
        _visit_generic_reply(visit, header, other)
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

_cached_observation(o::Observation) = Observation(ReplyDetails(o.groups), ReplyDetails(o.status))

include("retirement.jl")

"""Pure session authority. One owner task dispatches events and executes effects.

`effect` is a bounded single-slot outbox and remains the current ticket until a
correlated terminal event. The owner drains cancellation before starting the
replacement effect. Replies have capacity two, including a cancelled request.
No method in this machine performs native I/O, polls an owner or runs science.
The active parent state determines the RunnerCodec lifecycle in every reply.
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
    retirement::Retirement
    epoch::UInt64
    serial::UInt64
    origin::AbstractOrigin
    request::Union{Nothing,PendingRequest}
    fault_request::Union{Nothing,PendingRequest}
    effect::EffectTicket
    cancelled::EffectTicket
    replies::Replies
    deadline::Int64
    mutated::Bool  # Any effect in this request reached submission.
    failure::Union{Nothing,String}
    cleanup_failure::Union{Nothing,String}
    quit_failure::Union{Nothing,QuitFailure}
    quit_cleanup_failure::Union{Nothing,String}
    quit_admitted_at::Int64
    effect_submitted::Bool  # Only the outstanding effect.
    quit_targets::Vector{QuitTargetAttempt}
    fault_unknown::Bool
    observation::Observation{ReplyDetails,ReplyDetails}
end

# Serial zero denotes an empty slot. Issued tickets remain immutable.
@inline function Base.getproperty(m::Machine, name::Symbol)
    name === :lifecycle_origin && return _mode_origin(Hsm.current(m))
    name === :lifecycle && return _wire_id(_mode_origin(Hsm.current(m)))
    value = getfield(m, name)
    if name === :effect || name === :cancelled
        return value.serial == 0 ? nothing : value
    end
    return value
end

Base.propertynames(m::Machine, private::Bool = false) =
    (fieldnames(typeof(m))..., :lifecycle, :lifecycle_origin)

@inline function Base.setproperty!(m::Machine, name::Symbol, value)
    if name === :effect || name === :cancelled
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

_effect_work(m::Machine) = _effect_work(current_effect(m))

@statedef Machine :Offline
@statedef Machine :Configuring
@statedef Machine :Preparing :Configuring
@statedef Machine :AwaitingAdmission :Configuring
@statedef Machine :Admitted
@statedef Machine :Ready :Admitted
@statedef Machine :Running :Admitted
@statedef Machine :Fault

@on_initial function (m::Machine, ::Root)
    return Hsm.transition!(m, :Offline)
end
@on_initial function (m::Machine, ::Configuring)
    return Hsm.transition!(m, :Preparing)
end

_now(m::Machine)::Int64 = Clocks.time_nanos(m.clock)
_deadline(m::Machine, duration_ns::Int64) = Base.Checked.checked_add(_now(m), duration_ns)
function _issue!(m::Machine, effect::AbstractEffect; target = nothing)
    return _issue!(m, _store_effect(effect), budgeted(effect), target)
end
function _issue!(m::Machine, work::EffectStorage, bounded::Bool, target)
    !effect_pending(m) || error("session effect already pending")
    m.serial = Base.Checked.checked_add(m.serial, UInt64(1))
    m.effect_submitted = false
    if _is_quit(m.request)
        empty!(m.quit_targets)
    end
    m.effect = EffectTicket(
        m.session,
        m.epoch,
        m.serial,
        m.request === nothing ? UInt32(0) : operation(m.request),
        m.origin,
        bounded ? m.deadline : typemax(Int64),
        work,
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
    return _queue_reply!(m, r, outcome, ReplyDetails(details), error, unknown, lifecycle)
end
function _queue_reply!(
    m::Machine, r, outcome::Symbol, details::ReplyDetails, error = nothing, unknown = false,
    lifecycle = m.lifecycle,
)
    length(m.replies) < 2 || throw(ArgumentError("session reply outbox is full"))
    header = Reply(
        r.token, operation(r), lifecycle, outcome, nothing,
        error === nothing ? nothing : String(error), unknown,
    )
    reply = ReplySlot(header, details)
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
function _begin!(m::Machine, r::Request)
    !effect_pending(m) || error("session effect already pending")
    deadline = min(r.deadline, _deadline(m, SESSION_EFFECT_TIMEOUT_NS))
    m.epoch = Base.Checked.checked_add(m.epoch, UInt64(1))
    m.origin, m.request, m.mutated = m.lifecycle_origin, PendingRequest(r), false
    m.deadline = deadline
    return nothing
end
function _finish!(m::Machine, outcome::Symbol, details = nothing; lifecycle = m.lifecycle)
    r = m.request
    m.request = nothing
    r === nothing || _reply!(m, r, outcome, details; lifecycle)
    return nothing
end
_wire_id(::OfflineOrigin) = RunnerCodec.Offline
_wire_id(::ConfiguringOrigin) = RunnerCodec.Configuring
_wire_id(::ReadyOrigin) = RunnerCodec.Ready
_wire_id(::RunningOrigin) = RunnerCodec.Running
_wire_id(::FaultOrigin) = RunnerCodec.Fault
function _mode_origin(mode::Symbol)
    mode === :Ready && return ReadyOrigin()
    mode === :Running && return RunningOrigin()
    mode in (:Preparing, :AwaitingAdmission, :Configuring) && return ConfiguringOrigin()
    mode === :Fault && return FaultOrigin()
    mode === :Offline && return OfflineOrigin()
    error("Unknown RTC lifecycle mode: $mode")
end

fault_settled(m) = Hsm.current(m) === :Fault && !_retiring(m)

function _matches(m::Machine, t::EffectTicket)
    current = getfield(m, :effect)
    return current.serial != 0 &&
           t.session == m.session &&
           t.epoch == m.epoch &&
           t.serial == current.serial &&
           t.operation == current.operation &&
           t.deadline == current.deadline &&
           t.target == current.target &&
           t.work === current.work &&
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
    m.origin = FaultOrigin()
    m.deadline = deadline
    _issue!(m, initial_effect)
    return nothing
end
function _fault_reply!(m::Machine; shutdown = false)
    r = m.fault_request
    m.fault_request = nothing
    r === nothing && return nothing
    diagnostic = _is_quit(r) ? quit_failure_message(m.quit_failure) : m.failure
    outcome = shutdown && r.operation == SESSION_STOP_OPERATION ? :StopSuperseded : :Failed
    _reply!(m, r, outcome; error = diagnostic, unknown = m.fault_unknown)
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
    return "Quit $(nameof(_effect_type(ticket)))$location failed: $(failure.reason)"
end

function _record_quit_failure!(m::Machine, reason; submitted = false)
    m.quit_failure === nothing || return nothing
    m.quit_failure = QuitFailure(
        current_effect(m), m.quit_admitted_at, _now(m), String(reason),
        m.effect_submitted || submitted, copy(m.quit_targets),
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
# Fence the old epoch before exposing its reply. An acknowledged earlier
# Hold does not imply that the current Hold was submitted.
function _supersede_stop!(m, stop, admitted_at)
    ticket = something(m.cancelled)
    expired = admitted_at >= ticket.deadline
    reason = expired ? "Session Stop expired" : "Cancelled by shutdown"
    if m.effect_submitted
        cause = expired ? "expired" : "superseded by Quit"
        reason = "Session Stop $cause after submitting $(nameof(_effect_type(ticket))) " *
                 "(epoch=$(ticket.epoch), ticket=$(ticket.serial), deadline_ns=$(ticket.deadline))"
        m.failure = reason * "; effect outcome unknown"
        m.fault_unknown = true
    end
    _reply!(m, stop, :StopSuperseded; error = reason, unknown = m.effect_submitted)
    return m.effect_submitted
end

function _begin_quit!(m::Machine, r::Request{Quit}, admitted_at::Int64)
    effect_deadline = Base.Checked.checked_add(admitted_at, SESSION_EFFECT_TIMEOUT_NS)
    deadline = min(r.deadline, effect_deadline)
    _retire!(m)
    old, m.request = m.request, nothing
    uncertain = false
    if old !== nothing && operation(old) == SESSION_STOP_OPERATION
        uncertain = _supersede_stop!(m, old, admitted_at)
    elseif old !== nothing
        _reply!(m, old, :Failed; error = "Cancelled by shutdown", unknown = m.mutated)
    end
    _fault_reply!(m; shutdown = true)
    m.request, m.origin = PendingRequest(r), m.lifecycle_origin
    m.quit_failure = nothing
    m.quit_cleanup_failure = nothing
    m.quit_admitted_at = admitted_at
    m.deadline = deadline
    m.mutated = false
    # A new scientific Hold would repeat the unresolved Stop mutation.
    _issue!(m, uncertain ? Disconnect() : HoldSources())
    return uncertain
end
function _record_cleanup_failure!(m::Machine, reason)
    m.cleanup_failure = String(reason)
    if (_is_quit(m.fault_request) || _is_quit(m.request)) && m.quit_cleanup_failure === nothing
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
    _retiring(m) && return Hsm.EventNotHandled
    return Hsm.transition!(m, :Configuring) do
        m.origin = ConfiguringOrigin()
        m.epoch = Base.Checked.checked_add(m.epoch, UInt64(1))
        m.deadline = _deadline(m, m.startup_timeout_ns)
        _issue!(m, CaptureOwners())
    end
end
@on_event function (m::Machine, ::Root, ::Submitted, event)
    _matches(m, event.ticket) || return Hsm.EventHandled
    m.mutated = true
    m.effect_submitted = true
    if event.ticket.operation == QUIT_OPERATION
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
    m.observation = _cached_observation(observation)
    return Hsm.EventHandled
end
function _start_recovery!(m, reason; initial_effect = HoldSources())
    # Loss or a tick can precede Quit in the same turn. Do not start
    # compensation that could repeat an in-flight Stop Hold.
    disconnect = effect_pending(m) && current_effect(m).operation == SESSION_STOP_OPERATION &&
                 m.effect_submitted
    if disconnect
        _enter_fault!(m, reason; initial_effect = Disconnect())
    else
        _enter_fault!(m, reason; initial_effect)
    end
    Hsm.dispatch!(m.retirement, :Recover, disconnect)
    return nothing
end

@on_event function (m::Machine, ::Root, ::RequiredLost, reason)
    if _retiring(m)
        _retirement_outcome!(m, :RequiredLost, reason) === RunnerCodec.Fault || return Hsm.EventHandled
    else
        Hsm.current(m) === :Offline && return Hsm.EventNotHandled
        Hsm.current(m) === :Fault && return Hsm.EventHandled
        revoke = Hsm.isancestorof(m, :Admitted, Hsm.current(m))
        _start_recovery!(m, reason; initial_effect = HoldSources(revoke))
    end
    return Hsm.transition!(m, :Fault)
end

# During preparation the outstanding ticket identifies the step within the
# original startup deadline. Only the last acknowledgement enters admission.
_advance_preparation!(m, ::CaptureOwners) = _issue!(m, ConnectOwners())
_advance_preparation!(m, ::ConnectOwners) = _issue!(m, CaptureParameters())
_advance_preparation!(m, ::CaptureParameters) = _issue!(m, CaptureSources())
_advance_preparation!(m, ::CaptureSources) = _issue!(m, PrepareSources())
_advance_preparation!(m, ::PrepareSources) = _issue!(m, DiscoverGraphs())
_advance_preparation!(m, ::DiscoverGraphs) = _issue!(m, HoldSources())
_advance_preparation!(m, ::HoldSources) = _issue!(m, ConnectLinks())
_advance_preparation!(m, ::ConnectLinks) = _issue!(m, HoldGraphs())
@on_event function (m::Machine, ::Preparing, ::Completion, event)
    _retiring(m) && return Hsm.EventNotHandled
    _accept!(m, event) || return Hsm.EventNotHandled
    if event.ticket.effect isa HoldGraphs
        return Hsm.transition!(m, :AwaitingAdmission) do
            m.installed && _issue!(m, VerifyAdmission())
        end
    end
    _advance_preparation!(m, event.ticket.effect)
    return Hsm.EventHandled
end

# Admission has its own receipt event. Shutdown still consumes ordinary completions.
@on_event function (m::Machine, ::AwaitingAdmission, ::Completion, _)
    return _retiring(m) ? Hsm.EventNotHandled : Hsm.EventHandled
end

# An ordinary command retains its confirmed mode until its final receipt.
function _advance_operation!(m, ::Type{<:RunGraphs}, operation)
    if operation == SESSION_START_OPERATION
        return _issue!(m, RunSources())
    end
    return :Group
end

_advance_operation!(m, ::Type{RunSources}, _) = RunnerCodec.Running

_advance_operation!(m, ::Type{QuerySourceEnd}, _) = _issue!(m, HoldSources())
_source_ended(result::SourceEnd) = result.completed && !result.running
_source_ended(result) = false

_advance_operation!(m, ::Type{HoldSources}, _) = _issue!(m, HoldGraphs())

function _advance_operation!(m, ::Type{HoldGraphs}, operation)
    if operation == RESET_OPERATION
        return _issue!(m, ResetSources())
    end
    return RunnerCodec.Ready
end

_advance_operation!(m, ::Type{ResetSources}, _) = _issue!(m, ResetGraphs())
_advance_operation!(m, ::Type{ResetGraphs}, _) = :Lifecycle

_advance_operation!(
    _,
    ::Type{<:Union{QueryGroups,QueryStatus,QueryProperties,QueryPropertyGeneration,QueryParameterGeneration}},
    _,
) = :Observed
_advance_operation!(_, ::Type{<:Union{UpdateProperties,SubmitParameter}}, _) = :Updated

# A failed read-only operation returns to its caller. Startup failures and
# uncertain mutations require compensation before the failure can be delivered.
function _operation_failed!(m, reason)
    if m.lifecycle === RunnerCodec.Configuring || m.mutated
        _start_recovery!(m, reason)
        return true
    end
    _refuse_operation!(m, reason)
    return false
end

_expiry_reason(m) = m.lifecycle === RunnerCodec.Configuring || m.mutated ?
    "Session effect expired; outcome unknown" : "Session query expired"

@on_event function (m::Machine, ::Root, ::Completion, event)
    if _retiring(m)
        outcome = _retirement_outcome!(m, :Completion, event)
        if outcome === RunnerCodec.Offline
            return Hsm.transition!(m, :Offline)
        elseif outcome === RunnerCodec.Fault
            return Hsm.transition!(m, :Fault)
        end
        return Hsm.EventHandled
    end
    _matches(m, event.ticket) || return Hsm.EventHandled
    if _expired(m, event)
        if _operation_failed!(m, _expiry_reason(m))
            return Hsm.transition!(m, :Fault)
        end
        return Hsm.EventHandled
    end
    m.effect = nothing
    ticket, result = event.ticket, event.result
    kind = _effect_type(ticket)
    if kind === QuerySourceEnd && !_source_ended(result)
        _start_recovery!(m, "Source end is not confirmed")
        return Hsm.transition!(m, :Fault)
    end
    outcome = _advance_operation!(m, kind, ticket.operation)
    if outcome === RunnerCodec.Running
        _finish!(m, :Lifecycle; lifecycle = outcome)
        return Hsm.transition!(m, :Running)
    elseif outcome === RunnerCodec.Ready
        _finish!(m, :Lifecycle; lifecycle = outcome)
        Hsm.current(m) === :Ready && return Hsm.EventHandled
        return Hsm.transition!(m, :Ready)
    elseif outcome === :Lifecycle
        _finish!(m, outcome)
    elseif result isa ParameterRefusal && kind <: RefusableSubmission
        m.mutated = false
        _refuse_operation!(m, result.reason)
    elseif outcome !== nothing
        _finish!(m, outcome, result)
    end
    return Hsm.EventHandled
end

@on_event function (m::Machine, ::Root, ::Failure, event)
    if _retiring(m)
        _retirement_outcome!(m, :Failure, event) === RunnerCodec.Fault || return Hsm.EventHandled
    else
        _receive_failure!(m, event) || return Hsm.EventHandled
        _operation_failed!(m, event.reason) || return Hsm.EventHandled
    end
    return Hsm.transition!(m, :Fault)
end

@on_event function (m::Machine, ::Root, ::Tick, _)
    if _retiring(m)
        _retirement_outcome!(m, :Tick, nothing) === RunnerCodec.Fault || return Hsm.EventHandled
    else
        effect_pending(m) && _now(m) >= m.deadline || return Hsm.EventHandled
        _operation_failed!(m, _expiry_reason(m)) || return Hsm.EventHandled
    end
    return Hsm.transition!(m, :Fault)
end

@on_event function (m::Machine, ::Root, ::QuitRequested, event)
    if Hsm.current(m) === :Offline && !_retiring(m)
        _reply!(m, event.request, :Failed; error = "Session is offline")
        return Hsm.EventHandled
    end
    if _retirement_outcome!(m, :QuitRequested, event) === RunnerCodec.Fault
        return Hsm.transition!(m, :Fault)
    end
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Configuring, ::AdmissionControllerRemoved, event)
    _retiring(m) && return Hsm.EventNotHandled
    launcher = m.admission_controller
    launcher !== nothing && launcher.global_id == event.id &&
    launcher.serial == event.serial || return Hsm.EventHandled
    quit = (; request = Request(Quit()), admitted_at = _now(m))
    return Hsm.dispatch!(m.retirement, :QuitRequested, (m, quit))
end
@on_event function (m::Machine, ::Root, ::AdmissionControllerRemoved, _)
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Configuring, ::WarmupRequested, r)
    _retiring(m) && return Hsm.EventNotHandled
    if m.installed
        _reply!(m, r, :Failed; error = "Installed RTC owns admission")
    elseif r.controller === nothing ||
        (m.admission_controller !== nothing && r.controller != m.admission_controller)
        _reply!(m, r, :Failed; error = "Resource admission launcher incarnation changed")
    else
        m.admission_controller = r.controller
        _reply!(m, r, :Warmup, Hsm.current(m) === :AwaitingAdmission)
    end
    return Hsm.EventHandled
end
# A launcher supplies its inspected identity. The installed service supplies
# the final native receipt, with the original startup deadline and epoch.
function _accept_launcher!(m, r::Request{Admit})
    if m.installed || _retiring(m)
        _reply!(m, r, :Failed; error = "Resource admission is not available in this state")
        return false
    end
    if m.admission_controller === nothing || r.controller != m.admission_controller
        _reply!(m, r, :Failed; error = "Resource admission requires prior launcher inspection")
        return false
    end
    _reply!(m, r, :Warmup, true; lifecycle = RunnerCodec.Ready)
    return true
end

@on_event function (m::Machine, ::AwaitingAdmission, ::AdmissionRequested, evidence)
    if evidence isa Request{Admit}
        _accept_launcher!(m, evidence) || return Hsm.EventHandled
    elseif evidence isa EffectCompleted
        !_retiring(m) &&
            _effect_type(evidence.ticket) === VerifyAdmission &&
            _matches(m, evidence.ticket) || return Hsm.EventHandled
        if _expired(m, evidence)
            _start_recovery!(m, _expiry_reason(m))
            return Hsm.transition!(m, :Fault)
        elseif evidence.result !== nothing
            _start_recovery!(m, "Invalid installed admission receipt")
            return Hsm.transition!(m, :Fault)
        end
        m.effect = nothing
    else
        return Hsm.EventHandled
    end
    return Hsm.transition!(m, :Ready)
end

function _warmup_unavailable!(m, r)
    _reply!(
        m, r, :Failed;
        error = something(m.failure, "Resource admission is not available in this state"),
    )
    return nothing
end

@on_event function (m::Machine, ::Root, ::WarmupRequested, r)
    _warmup_unavailable!(m, r)
    return Hsm.EventHandled
end

@on_event function (m::Machine, ::Root, ::AdmissionRequested, evidence)
    if evidence isa Request{Admit}
        _reply!(m, evidence, :Failed; error = "Resource admission is not available in this state")
    end
    return Hsm.EventHandled
end

_event(::InspectWarmup) = :WarmupRequested
_event(::Admit) = :AdmissionRequested
_event(::Groups) = :GroupsRequested
_event(::Status) = :StatusRequested
_event(::Properties) = :PropertiesRequested
_event(::PropertyGeneration) = :PropertyGenerationRequested
_event(::ParameterGeneration) = :ParameterGenerationRequested
_event(::StopGroup) = :StopGroupRequested
_event(::StartGroup) = :StartGroupRequested
_event(::Stop) = :StopRequested
_event(::Start) = :StartRequested
_event(::SourceEnded) = :SourceEndedRequested
_event(::Reset) = :ResetRequested
_event(::SetProperties) = :SetPropertiesRequested
_event(::Union{SetParameter,SetParameterNdArray,ComputeParameter,ComputeProperty}) =
    :SetParameterRequested
_event(::Quit) = :QuitRequested

function _not_admitted!(m, event, r)
    r isa Request && event === _event(r.command) || return Hsm.EventNotHandled
    _reply!(m, r, :Failed; error = "Operation is not admitted in this state")
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Root, event::Any, r)
    return _not_admitted!(m, event, r)
end

@on_event function (m::Machine, ::Ready, ::StartRequested, r)
    effect_pending(m) && return Hsm.EventNotHandled
    _begin!(m, r)
    _issue!(m, RunGraphs())
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Ready, ::ResetRequested, r)
    effect_pending(m) && return Hsm.EventNotHandled
    _begin!(m, r)
    _issue!(m, HoldSources())
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Admitted, ::StopRequested, r)
    if effect_pending(m)
        group = m.request
        r isa Request{Stop} && group !== nothing &&
            operation(group) in (START_GROUP_OPERATION, STOP_GROUP_OPERATION) ||
            return Hsm.EventNotHandled
        _retire!(m)
        _reply!(m, group, :Failed; error = "Cancelled by session Stop", unknown = m.mutated)
    end
    _begin!(m, r)
    _issue!(m, HoldSources())
    return Hsm.EventHandled
end

@on_event function (m::Machine, ::Admitted, ::SourceEndedRequested, r)
    effect_pending(m) && return Hsm.EventNotHandled
    if !m.source_end_supported
        _reply!(m, r, :Failed; error = "External stream has no source end protocol")
        return Hsm.EventHandled
    end
    _begin!(m, r)
    _issue!(m, QuerySourceEnd())
    return Hsm.EventHandled
end

@on_event function (m::Machine, ::Root, ::GroupsRequested, r)
    _queue_reply!(m, r, :Observed, m.observation.groups)
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Admitted, ::GroupsRequested, r)
    effect_pending(m) && return Hsm.EventNotHandled
    _begin!(m, r)
    _issue!(m, QueryGroups())
    return Hsm.EventHandled
end

@on_event function (m::Machine, ::Root, ::StatusRequested, r)
    _queue_reply!(m, r, :Observed, m.observation.status)
    return Hsm.EventHandled
end
@on_event function (m::Machine, ::Admitted, ::StatusRequested, r)
    effect_pending(m) && return Hsm.EventNotHandled
    _begin!(m, r)
    _issue!(m, QueryStatus())
    return Hsm.EventHandled
end

@on_event function (m::Machine, ::Admitted, ::PropertiesRequested, r)
    effect_pending(m) && return Hsm.EventNotHandled
    _begin!(m, r)
    _issue!(m, QueryProperties(r.payload))
    return Hsm.EventHandled
end

@on_event function (m::Machine, ::Admitted, ::PropertyGenerationRequested, r)
    effect_pending(m) && return Hsm.EventNotHandled
    _begin!(m, r)
    _issue!(m, QueryPropertyGeneration(r.payload))
    return Hsm.EventHandled
end

@on_event function (m::Machine, ::Admitted, ::ParameterGenerationRequested, r)
    effect_pending(m) && return Hsm.EventNotHandled
    _begin!(m, r)
    _issue!(m, QueryParameterGeneration(r.payload))
    return Hsm.EventHandled
end

@on_event function (m::Machine, ::Admitted, ::SetPropertiesRequested, r)
    effect_pending(m) && return Hsm.EventNotHandled
    _begin!(m, r)
    _issue!(m, UpdateProperties(r.payload))
    return Hsm.EventHandled
end

parameter_request(r::Request{SetParameter}) = r.payload
function parameter_request(
    r::Union{Request{SetParameterNdArray},Request{ComputeParameter},Request{ComputeProperty}},
)
    controller = r.controller
    controller !== nothing || throw(ArgumentError("forwarded parameter requires a native controller"))
    origin = ControlCodec.ControllerIdentity(
        controller.global_id, controller.serial, Int64(controller.instance),
    )
    r isa Request{ComputeParameter} && return ParameterSource.SRTCRequest(r.payload..., origin)
    r isa Request{ComputeProperty} &&
        return ParameterSource.SRTCRequest(r.payload..., origin; property = true)
    return ParameterSource.NdArrayParameter(r.payload..., origin)
end

@on_event function (m::Machine, ::Admitted, ::SetParameterRequested, r)
    effect_pending(m) && return Hsm.EventNotHandled
    command = parameter_request(r)
    _begin!(m, r)
    _issue!(m, SubmitParameter(command))
    return Hsm.EventHandled
end

@on_event function (m::Machine, ::Running, ::StopGroupRequested, r)
    effect_pending(m) && return Hsm.EventNotHandled
    _begin!(m, r)
    _issue!(m, RunGraphs(r.payload, false))
    return Hsm.EventHandled
end

@on_event function (m::Machine, ::Running, ::StartGroupRequested, r)
    effect_pending(m) && return Hsm.EventNotHandled
    _begin!(m, r)
    _issue!(m, RunGraphs(r.payload, true))
    return Hsm.EventHandled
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
        Retirement(),
        UInt64(0),
        UInt64(0),
        ConfiguringOrigin(),
        nothing,
        nothing,
        EMPTY_EFFECT_TICKET,
        EMPTY_EFFECT_TICKET,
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
        Observation(ReplyDetails(nothing), ReplyDetails(nothing)),
    )
    Hsm.dispatch!(m, :Boot)
    return m
end
submit!(m::Machine, r::Request) = (Hsm.dispatch!(m, _event(r.command), r); nothing)
submit!(m::Machine, request::Request{Quit}) = submit!(m, request, _now(m))
function submit!(m::Machine, request::Request{Quit}, admitted_at::Int64)
    serial = m.serial
    Hsm.dispatch!(m, :QuitRequested, (; request, admitted_at))
    # Acceptance issues the first Quit effect. Refusal only queues a reply.
    return m.serial != serial && _is_quit(m.request)
end
submitted!(m::Machine, t::EffectTicket) =
    (Hsm.dispatch!(m, :Submitted, EffectSubmitted(t)); nothing)
complete!(m::Machine, t::EffectTicket, result = nothing; at::Int64 = _now(m)) =
    complete!(m, EffectCompleted(t, result, at))
function complete!(m::Machine, event::EffectCompleted)
    name = _effect_type(event.ticket) === VerifyAdmission ? :AdmissionRequested : :Completion
    Hsm.dispatch!(m, name, event)
    return nothing
end
fail!(m::Machine, t::EffectTicket, reason::AbstractString; submitted::Bool = true) =
    fail!(m, EffectFailed(t, String(reason), submitted))
fail!(m::Machine, event::EffectFailed) = (Hsm.dispatch!(m, :Failure, event); nothing)
tick!(m::Machine) = (Hsm.dispatch!(m, :Tick); nothing)
required_lost!(m::Machine, reason::AbstractString) =
    (Hsm.dispatch!(m, :RequiredLost, String(reason)); nothing)
function take_cancelled!(m::Machine)
    ticket = m.cancelled
    m.cancelled = nothing
    return ticket
end
function foreach_reply!(visit::F, m::Machine) where {F}
    replies = m.replies
    m.replies = Replies()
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

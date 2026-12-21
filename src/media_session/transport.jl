# Native callbacks only append owned records to this owner-thread queue. All
# application observations and Hsm events are applied after iterate! returns.
# A single dispatch can deliver registry, bound and info records for the
# nodes, ports, clients and links of a full session.
const MAX_OBSERVATION_RECORDS = 2048
const MAX_OBSERVATION_BYTES = 4 * 1024 * 1024
const MAX_ENUMERATION_BYTES = 4 * 1024 * 1024
const MAX_ENUMERATION_RECORDS = 4096

struct ObservationOverflow
    event::DataType
    event_bytes::Int
    records::Int
    bytes::Int
end

mutable struct EventQueue
    records::Vector{Union{Nothing,AbstractEvent}}
    head::Int
    count::Int
    bytes::Int
    byte_limit::Int
    overflow::Union{Nothing,ObservationOverflow}
end
EventQueue(
    capacity::Integer = MAX_OBSERVATION_RECORDS;
    byte_limit::Integer = MAX_OBSERVATION_BYTES,
) = (
    capacity > 0 && byte_limit > 0 ||
        throw(ArgumentError("invalid event queue bounds"));
    EventQueue(
        fill!(Vector{Union{Nothing,AbstractEvent}}(undef, capacity), nothing),
        1,
        0,
        0,
        byte_limit,
        nothing,
    )
)
"Conservative retained Julia size of a copied observation; this is cold control."
event_size(event::AbstractEvent) = Base.summarysize(event)
function stage!(queue::EventQueue, event::AbstractEvent)
    extent = event_size(event)
    if queue.count == length(queue.records) || extent > queue.byte_limit - queue.bytes
        if queue.overflow === nothing
            queue.overflow = ObservationOverflow(typeof(event), extent, queue.count, queue.bytes)
        end
        return false
    end
    index = mod1(queue.head + queue.count, length(queue.records))
    queue.records[index] = event
    queue.count += 1
    queue.bytes += extent
    return true
end
function observation_overflow_message(queue::EventQueue, overflow::ObservationOverflow)
    return "session observation queue overflow " *
           "($(overflow.records)/$(length(queue.records)) records, " *
           "$(overflow.bytes)/$(queue.byte_limit) bytes, " *
           "rejected $(nameof(overflow.event)) of $(overflow.event_bytes) bytes)"
end

function next_event!(queue::EventQueue)
    queue.count == 0 && return nothing
    event = something(queue.records[queue.head])
    queue.records[queue.head] = nothing
    queue.head = mod1(queue.head + 1, length(queue.records))
    queue.count -= 1
    queue.bytes -= event_size(event)
    return event
end

struct ControllerAdded <: AbstractEvent
    id::UInt32
    serial::UInt64
end
struct GlobalRemoved <: AbstractEvent
    id::UInt32
end
struct CoreUpdated <: AbstractEvent
    info::CoreInfo
end
struct CoreDone <: AbstractEvent
    id::UInt32
    sequence::Cint
end
struct CoreError <: AbstractEvent
    id::UInt32
    sequence::Cint
    message::String
end
struct ParamReceived <: AbstractEvent
    object::UInt32
    sequence::Cint
    param::UInt32
    pod::Union{Nothing,Pod}
end
struct RequestReceived <: AbstractEvent
    pod::Union{Nothing,Pod}
    received::Int64
end
struct FilterChanged <: AbstractEvent
    state::Int32
    message::Union{Nothing,String}
end

# Before creating the filters, verify the Core and manager grant on the connection
# that will publish them. Leave the staged observations for the session owner.
function verify_attachment_core!(
    loop, core, queue, pid; deadline, clock, access = nothing, registry = nothing,
)
    sequence = PipeWireAO.sync!(core)
    while Clocks.time_nanos(clock) < deadline
        work = PipeWireAO.iterate!(loop; max_dispatches = 1)
        overflow = queue.overflow
        overflow === nothing ||
            throw(ArgumentError(observation_overflow_message(queue, overflow)))
        info = nothing
        client_id = UInt32(0)
        done = false
        for event in @view queue.records[1:queue.count]
            if event isa CoreUpdated
                info = event.info
            elseif event isa ClientBound && event.local_id == 1
                client_id = event.global_id
            elseif event isa CoreDone && event.id == 0 && event.sequence == sequence
                done = true
            elseif event isa CoreError && (event.id == 0 || event.sequence == sequence)
                throw(ArgumentError(event.message))
            end
        end
        if done && Clocks.time_nanos(clock) < deadline
            require_core_pid(info, pid)
            if access !== nothing && access.unit !== nothing
                verify_site_manager(access, registry, info, client_id)
            end
            return nothing
        end
        work == 0 && sleep(0.001)
    end
    throw(ArgumentError("timed out verifying the declared PipeWire core"))
end

param_callback(queue::EventQueue, object::UInt32) =
    (_proxy, sequence, param, _index, _next, pod) ->
        stage!(queue, ParamReceived(object, sequence, param, pod))

struct Cancelled <: Exception end
Base.showerror(io::IO, ::Cancelled) = print(io, "retired session operation")

struct SetParam
    handle::UInt64
    param::UInt32
    pod::Pod
    deadline::Int64
end
SetParam(handle, param, pod) = SetParam(handle, param, pod, typemax(Int64))

struct SendOwnerCommand
    handle::UInt64
    deadline::Int64
    profile::Union{Nothing,OwnerBootstrapCodec.Profile,AcquisitionLifecycleCodec.Profile,ParameterSource.Profile}
    command::Union{
        Nothing,OwnerBootstrapCodec.Command,AcquisitionLifecycleCodec.LifecycleCommand,
        ParameterSource.ParameterCommand,
    }
    header::Union{Nothing,ControlCodec.RequestHeader}
end

struct QuitTargetAcknowledged end

const EffectRequest = Union{
    SetParam,SendOwnerCommand,WithdrawLinks,RemoveControls,QuitTarget,QuitTargetAcknowledged,
}
const EffectRequestType = Union{
    Type{SetParam},Type{SendOwnerCommand},Type{WithdrawLinks},Type{RemoveControls},
    Type{QuitTarget},Type{QuitTargetAcknowledged},
}
const EMPTY_SET_PARAM = SetParam(0, 0, Pod(nothing))
const EMPTY_OWNER_COMMAND = SendOwnerCommand(0, 0, nothing, nothing, nothing)
const EMPTY_QUIT_TARGET = QuitTarget(:none, "", nothing, nothing, nothing, nothing)

# The session reuses the slot after its active worker and children have joined.
mutable struct EffectRequests
    # Keep payloads inline so publishing an already-owned Pod does not box it.
    request::Union{Nothing,EffectRequestType}
    parameter::SetParam
    owner_command::SendOwnerCommand
    target::QuitTarget
    request_done::Bool
    request_error::Union{Nothing,Exception}
    request_changed::Condition
end
EffectRequests() = EffectRequests(
    nothing, EMPTY_SET_PARAM, EMPTY_OWNER_COMMAND, EMPTY_QUIT_TARGET, false, nothing, Condition(),
)

# Transport waits and owner transactions share one cancellation handle across
# lifecycle states. The ticket retains the original effect and origin.
mutable struct Job
    ticket::EffectTicket
    cancelled::Bool
    # A Link effect and its owner run as cooperative tasks on the same thread.
    link_progress::Union{Nothing,Condition}
    requests::EffectRequests
end
_effect_work(job::Job) = _effect_work(job.ticket)
function Job(ticket::EffectTicket, cancelled::Bool, requests::EffectRequests = EffectRequests())
    progress = _effect_type(ticket) === ConnectLinks ? Condition() : nothing
    return Job(ticket, cancelled, progress, requests)
end

function cancel_job!(job::Job)
    job.cancelled = true
    job.link_progress === nothing || notify(job.link_progress)
    notify(job.requests.request_changed)
    return nothing
end

# Workers and the session owner share one cooperative Julia thread. One request
# may occupy the slot until its submitting worker consumes the result. The
# bootstrap children wait for the same slot, keeping their native replies parallel.
function request_effect!(runtime, job::Job, request::EffectRequest)
    current_task() === runtime.owner && error("session owner cannot wait for its own effect")
    runtime.active_job === job || throw(Cancelled())
    slot = job.requests
    while slot.request !== nothing
        job.cancelled && throw(Cancelled())
        wait(slot.request_changed)
    end
    job.cancelled && throw(Cancelled())
    try
        store_effect_request!(slot, request)
        slot.request = typeof(request)
        while !slot.request_done
            job.cancelled && throw(Cancelled())
            wait(slot.request_changed)
        end
        slot.request_error === nothing || throw(slot.request_error)
    finally
        slot.parameter = EMPTY_SET_PARAM
        slot.owner_command = EMPTY_OWNER_COMMAND
        slot.target = EMPTY_QUIT_TARGET
        slot.request_error = nothing
        slot.request_done = false
        slot.request = nothing
        notify(slot.request_changed)
    end
    return nothing
end

store_effect_request!(slot, ::EffectRequest) = nothing
store_effect_request!(slot, request::SetParam) = (slot.parameter = request; nothing)
store_effect_request!(slot, request::SendOwnerCommand) = (slot.owner_command = request; nothing)
store_effect_request!(slot, request::QuitTarget) = (slot.target = request; nothing)

_effect_progress(::EffectRequestType) = false
_effect_progress(::Union{Type{QuitTarget},Type{QuitTargetAcknowledged}}) = true

function service_effect_request!(runtime, progress::Bool = false)
    current_task() === runtime.owner || error("session task ownership changed")
    job = runtime.active_job
    job === nothing && return 0
    slot = job.requests
    request = slot.request
    (request === nothing || slot.request_done || _effect_progress(request) != progress) &&
        return 0
    try
        !job.cancelled && _matches(runtime.machine, job.ticket) || throw(Cancelled())
        apply_effect_request!(runtime, job, request)
    catch error
        # The native call may already have submitted. Return even an interrupt
        # to the waiting effect so its request cannot run on another turn.
        slot.request_error = error
    end
    slot.request_done = true
    notify(slot.request_changed)
    return 1
end

apply_effect_request!(runtime, job, ::Type{SetParam}) =
    apply_effect_request!(runtime, job, job.requests.parameter)
apply_effect_request!(runtime, job, ::Type{SendOwnerCommand}) =
    apply_effect_request!(runtime, job, job.requests.owner_command)
apply_effect_request!(runtime, job, ::Type{QuitTarget}) =
    apply_effect_request!(runtime, job, job.requests.target)
apply_effect_request!(
    runtime, job, ::Type{R}
) where {R<:Union{WithdrawLinks,RemoveControls,QuitTargetAcknowledged}} =
    apply_effect_request!(runtime, job, R())

# Fixtures execute synchronously. Session workers use the owner handoff.
effect_request!(runtime, job, request) = apply_effect_request!(runtime, job, request)

function apply_effect_request!(runtime, job, target::QuitTarget)
    Hsm.dispatch!(runtime.machine, :QuitTargetStarted, (; ticket = job.ticket, target))
    return nothing
end
function apply_effect_request!(runtime, job, ::QuitTargetAcknowledged)
    Hsm.dispatch!(runtime.machine, :QuitTargetAcknowledged, job.ticket)
    return nothing
end

# Only Quit needs to retain per-target progress across effect cancellation.
# Other jobs and effect-test adapters need no diagnostic state.
quit_target!(runtime, job, args...; kwargs...) = nothing
function quit_target!(
    runtime,
    job::Job,
    kind::Symbol,
    name::AbstractString,
    handle::Union{Nothing,Integer};
    pid = nothing,
    instance = nothing,
    serial = nothing,
)
    ticket = job.ticket
    ticket.operation == QUIT_OPERATION || return nothing
    id = handle === nothing ? nothing : UInt32(handle)
    captured = get(runtime.captured, id, nothing)
    serial === nothing && captured !== nothing && (serial = captured.serial)
    target = QuitTarget(kind, String(name), id, serial, pid, instance)
    return effect_request!(runtime, job, target)
end

quit_acknowledge!(runtime, job) = nothing
function quit_acknowledge!(runtime, job::Job)
    job.ticket.operation == QUIT_OPERATION &&
        effect_request!(runtime, job, QuitTargetAcknowledged())
    return nothing
end

mutable struct Parameters
    param::UInt32
    records::Vector{Pod}
    bytes::Int
    error::Union{Nothing,String}
end
mutable struct Barrier
    done::Bool
    error::Union{Nothing,String}
end
now(runtime) = Clocks.time_nanos(runtime.clock)
function check_core!(runtime)
    runtime.transport_error === nothing || throw(ArgumentError(runtime.transport_error))
    isopen(runtime.core) || throw(InvalidStateException("session core is closed", :closed))
    return nothing
end
function check_job(runtime, job::Job, deadline::Int64 = job.ticket.deadline)
    job.cancelled && throw(Cancelled())
    with_effect(budgeted, job) &&
        Clocks.time_nanos(runtime.source_clock) >= deadline &&
        throw(ArgumentError("session effect expired"))
    check_core!(runtime)
    return nothing
end
function await_condition!(f, runtime, job)
    while true
        check_job(runtime, job)
        result = f()
        result === nothing || result === false || return result
        if job.link_progress === nothing
            sleep(0.001)
        else
            wait(job.link_progress)
        end
    end
end
function parameter_error!(runtime, id::UInt32, sequence::Cint, message::AbstractString)
    pending = get(runtime.parameters_io, (id, sequence), nothing)
    pending === nothing && return false
    pending.error = String(message)
    return true
end
function update!(runtime, event::ParamReceived)
    pending = get(runtime.parameters_io, (event.object, event.sequence), nothing)
    pending === nothing && return nothing
    if event.param != pending.param
        pending.error = "parameter enumeration identity changed"
    elseif event.pod !== nothing
        extent = sizeof(event.pod)
        if length(pending.records) >= MAX_ENUMERATION_RECORDS ||
            extent > MAX_ENUMERATION_BYTES - pending.bytes
            pending.error = "parameter enumeration exceeds bound"
        else
            push!(pending.records, event.pod)
            pending.bytes += extent
        end
    end
    return nothing
end
update!(runtime, event::GlobalRemoved) = remove_object!(runtime, event.id)
function update!(runtime, event::CoreUpdated)
    previous = runtime.core_info
    if previous !== nothing &&
        (previous.cookie, previous.name) != (event.info.cookie, event.info.name)
        required_lost!(runtime.machine, "remote core incarnation changed")
    end
    runtime.core_info = event.info
    return nothing
end
function update!(runtime, event::CoreDone)
    event.id == 0 || return nothing
    pending = get(runtime.barriers, event.sequence, nothing)
    pending === nothing || (pending.done = true)
    return nothing
end
function update!(runtime, event::CoreError)
    pending = get(runtime.barriers, event.sequence, nothing)
    if pending !== nothing
        pending.error = event.message
    elseif event.id == 0
        runtime.transport_error = event.message
        required_lost!(runtime.machine, event.message)
    end
    return nothing
end

function synchronize!(runtime, job)
    check_job(runtime, job)
    sequence = PipeWireAO.sync!(runtime.core)
    barrier = Barrier(false, nothing)
    runtime.barriers[sequence] = barrier
    try
        await_condition!(runtime, job) do
            barrier.error === nothing || throw(ArgumentError(barrier.error))
            barrier.done
        end
    finally
        delete!(runtime.barriers, sequence)
    end
    return nothing
end
parameter_id(::Val{:Props}) = SPA.PARAM_PROPS
parameter_id(::Val{:PropInfo}) = SPA.PARAM_PROP_INFO
parameter_id(::Val{:EnumFormat}) = SPA.PARAM_ENUM_FORMAT
parameter_id(::Val{:Format}) = SPA.PARAM_FORMAT
parameter_id(::Val) = throw(ArgumentError("unsupported parameter enumeration"))
function enumerate!(runtime, job, handle::UInt64, name::AbstractString)
    check_job(runtime, job)
    assert_identity!(runtime, handle)
    object = something(find_object(runtime, handle))
    records = _enumerate_object!(runtime, job, object, parameter_id(Val(Symbol(name))))
    assert_identity!(runtime, handle)
    records === nothing && throw(ArgumentError("enumerated object incarnation disappeared"))
    return records
end

# A read-only candidate can disappear while its enumeration is in flight.
# Callers which already depend on this object recheck their captured identity.
function _enumerate_object!(runtime, job, object, param)
    sequence = Ref(Cint(0))
    check_job(runtime, job)
    PipeWireAO.enum_params!(
        object.proxy,
        param;
        count = UInt32(MAX_ENUMERATION_RECORDS),
        sequence_out = sequence,
    )
    key = (object.id, sequence[])
    haskey(runtime.parameters_io, key) &&
        throw(ArgumentError("duplicate native parameter sequence"))
    pending = Parameters(param, Pod[], 0, nothing)
    runtime.parameters_io[key] = pending
    try
        synchronize!(runtime, job)
        (object.removed || find_object(runtime, object.id) !== object ||
            registry_serial(runtime, object.id) != object.serial) && return nothing
        if pending.error !== nothing
            # The server may refuse a read-only enum while keeping its global
            # alive. PipeWireAO correctly retains the failed proxy's error;
            # replace that local binding only after the native barrier.
            refresh_object!(runtime, object.id)
            throw(ArgumentError(pending.error))
        end
        return pending.records
    finally
        delete!(runtime.parameters_io, key)
    end
end
setparam!(runtime, job, handle::UInt64, name::AbstractString, pod::Pod) =
    effect_request!(runtime, job, SetParam(handle, parameter_id(Val(Symbol(name))), pod))
setparam!(runtime, job, handle, name, pod, deadline::Int64) =
    setparam!(runtime, job, handle, name, pod)

function apply_effect_request!(runtime, job, request::SetParam)
    deadline = min(request.deadline, job.ticket.deadline)
    check_job(runtime, job, deadline)
    assert_identity!(runtime, request.handle)
    object = something(find_object(runtime, request.handle))
    submit_native_parameter!(runtime, job, object.proxy, request.param, request.pod, deadline)
    return nothing
end

function apply_effect_request!(runtime, job, request::SendOwnerCommand)
    deadline = min(request.deadline, job.ticket.deadline)
    check_job(runtime, job, deadline)
    assert_identity!(runtime, request.handle)
    object = something(find_object(runtime, request.handle))
    original = something(request.header)
    now = Clocks.time_nanos(runtime.source_clock)
    now < deadline || throw(ArgumentError("owner request expired before submission"))
    budget = min(original.budget_ns, Base.Checked.checked_sub(deadline, now))
    header = ControlCodec.RequestHeader(
        original.version, original.endpoint_instance, original.controller,
        original.token, original.operation, budget,
    )
    pod = ControlClient.encode_request(request.profile, header, request.command)
    submit_native_parameter!(runtime, job, object.proxy, SPA.PARAM_PROPS, pod, deadline)
    return nothing
end

function submit_native_parameter!(runtime, job, proxy, param, pod, deadline)
    check_job(runtime, job, deadline)
    submitted!(runtime.machine, job.ticket)
    PipeWireAO.set_param!(proxy, param, pod)
    return nothing
end
function queryparam!(runtime, job, handle::UInt64, name::AbstractString, pod::Pod)
    check_job(runtime, job)
    assert_identity!(runtime, handle)
    object = something(find_object(runtime, handle))
    param = parameter_id(Val(Symbol(name)))
    check_job(runtime, job)
    PipeWireAO.set_param!(object.proxy, param, pod)
    return nothing
end

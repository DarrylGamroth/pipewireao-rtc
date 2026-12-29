struct ClientBound <: AbstractEvent
    local_id::UInt32
    global_id::UInt32
end
struct ShutdownRequested <: AbstractEvent
    systemd::Bool
end
ShutdownRequested() = ShutdownRequested(false)

include("access.jl")

mutable struct Admission
    deployment::SessionAdmission.InstalledAdmission
    remote::String
    notified::Bool
    systemd_stop::Bool
end

"""One session's control state, owned by its creating task and OS thread.

The native callbacks stage copied `AbstractEvent`s. Only the owner's Agent duty
cycle applies those observations, dispatches Hsm events and starts typed effects.
Scientific graph state remains in its separate process and data thread.
"""
mutable struct Session{C,R,F,G,S<:Clocks.AbstractNanoClock}
    configuration::Dict{String,Any}
    admission::Union{Nothing,Admission}
    declared_links::Vector{DeploymentConfiguration.LinkDeclaration}
    groups_plan::Vector{DeploymentConfiguration.ExecutionGroup}
    link_plan::Union{Nothing,SessionConfiguration.LinkPlan}
    loop::MainLoop
    context::Context{MainLoop}
    core::C
    registry::R
    registry_listener::ManagedListener
    access::Union{Nothing,SessionAccess}
    endpoint::F
    controller_endpoint::G
    const owner::Task
    source_clock::S
    clock::Clocks.CachedNanoClock
    machine::Machine{Clocks.CachedNanoClock}
    ingress::Ingress.Gate{Clocks.CachedNanoClock}
    queue::EventQueue
    objects::Dict{UInt32,Object}
    captured::Dict{UInt32,Captured}
    retired::Dict{UInt32,UInt64}
    graphs::Dict{String,UInt64}
    groups::Dict{String,Group}
    links::Vector{LinkRecord}
    owners::Vector{AbstractOwner}
    sources::Vector{AbstractSource}
    parameters::Union{Nothing,AbstractOwner}
    core_info::Union{Nothing,CoreInfo}
    client_id::UInt32
    controller::Union{Nothing,ControlCodec.ControllerIdentity}
    controller_facts::Vector{Ingress.Controller}
    # Latest ingress decision for the pinned local controller, published to the effect task.
    admitted_local::Union{Nothing,Ingress.Controller}
    token::Int64
    parameters_io::Dict{Tuple{UInt32,Cint},Parameters}
    barriers::Dict{Cint,Barrier}
    requests::Dict{UInt64,Ingress.AbstractTicket}
    next_request::UInt64
    effect_requests::EffectRequests
    active_job::Union{Nothing,Job}
    active_task::Union{Nothing,Task}
    effect_result::Union{Nothing,EffectCompleted,EffectFailed}
    withdrawing::Bool
    overflow_seen::Bool
    transport_error::Union{Nothing,String}
    fault_reported::Bool
    reported_quit_failure::UInt64
    done::Bool
    exitcode::Int
end

# The native effect tasks share transport resources with their owner. Only the
# owner may obtain a session state machine to dispatch or inspect its state.
function Base.getproperty(session::Session, field::Symbol)
    if field === :machine || field === :ingress
        current_task() === getfield(session, :owner) ||
            error("session state machines belong to the owner task")
    end
    return getfield(session, field)
end

link_plan(session::Session) = session.link_plan
execution_groups(session::Session) = session.groups_plan

include("admission.jl")

# Only the admitted owner request can create this Link. The receiver removes
# its Stream and verifies withdrawal before publication. The effect retains
# the proxy until completion or cancellation, separate from declared Links.
function transfer_link(
    session::Session,
    job,
    owner,
    command::ParameterSource.NdArrayParameter,
    header,
    deadline,
)
    session.access === nothing && return nothing
    output = command.parameter.data
    output isa RunnerCodec.ParameterStream || return nothing
    owner === session.parameters || throw(ArgumentError("parameter owner changed"))
    check_owner!(session, owner)
    client = _node_client(something(find_object(session, owner.handle)))
    client === nothing && throw(ArgumentError("parameter owner has no client"))
    name = ParameterSource.parameter_prefix(owner.instance) * string(header.token)
    input = transfer_input(session.registry, client, name)
    input === nothing && return nothing
    receiver = bind_object!(session, input.node)
    receiver.info === nothing && return nothing
    props = object_properties(receiver)
    key = "pipewireao.rtc.parameter-input"
    get(props, key, "") == "1" &&
    get(props, key * ".node-serial", "") == string(output.node_serial) &&
    get(props, key * ".port-serial", "") == string(output.port_serial) &&
    get(props, key * ".controller-serial", "") == string(command.controller.serial) ||
        throw(ArgumentError("parameter receiver does not match pending transfer"))
    producer = ParameterSource.parameter_output(
        session.registry, command.controller, output
    )
    check_job(session, job, deadline)
    return Common.selected_link(
        session.registry, producer, input; properties = ("object.path" => name,)
    )
end

function transfer_input(registry, client, name)
    nodes = find_globals(
        registry;
        interface = PipeWireAO.NODE_INTERFACE,
        properties = ("client.id" => string(client), "node.name" => name),
    )
    isempty(nodes) && return nothing
    length(nodes) == 1 || throw(ArgumentError("ambiguous parameter receiver"))
    input = ParameterSource.parameter_input(registry, only(nodes).id)
    input === nothing && return nothing
    isempty(ParameterSource.parameter_input_links(registry, input.port.id)) ||
        throw(ArgumentError("parameter receiver already linked"))
    return input
end

function update!(session::Session, event::ClientBound)
    # PipeWire's local core client proxy has ID 1. The server supplies its
    # global ID through this public Core event; no daemon layout is inspected.
    event.local_id == UInt32(1) || return nothing
    if session.client_id != 0 && session.client_id != event.global_id
        required_lost!(session.machine, "session client incarnation changed")
    end
    session.client_id = event.global_id
    return nothing
end
function update!(session::Session, event::RequestReceived)
    Ingress.receive!(session.ingress, event.pod, event.received)
    return nothing
end
function update!(session::Session, event::EffectCompleted)
    machine = session.machine
    current = _matches(machine, event.ticket)
    kind = _effect_type(event.ticket)
    current && kind === VerifyAdmission && return complete_admission!(session, event)
    complete!(machine, event)
    current && after_completion!(session, kind)
    return nothing
end
after_completion!(session, ::Type{<:AbstractEffect}) = nothing
function after_completion!(session, ::Type{PublishQuit})
    session.exitcode = 0
    session.done = true
    return nothing
end
function after_completion!(session, ::Type{Disconnect})
    @error "Session disconnected during cleanup" failure=session.machine.failure cleanup=session.machine.cleanup_failure
    session.exitcode = 1
    session.done = true
    return nothing
end
function update!(session::Session, event::EffectFailed)
    current = _matches(session.machine, event.ticket)
    fail!(session.machine, event)
    current && after_failure!(session, _effect_type(event.ticket))
    return nothing
end
after_failure!(session, ::Type{<:AbstractEffect}) = nothing
after_failure!(session, effect::Type{PublishQuit}) = after_completion!(session, effect)
after_failure!(session, effect::Type{Disconnect}) = after_completion!(session, effect)
after_retirement!(session, ::Type{<:AbstractEffect}) = nothing
after_retirement!(session, effect::Type{PublishQuit}) = after_completion!(session, effect)
function update!(session::Session, event::FilterChanged)
    event.state == PipeWireAO.LibPipeWire.PW_FILTER_STATE_ERROR || return nothing
    required_lost!(session.machine, something(event.message, "session endpoint failed"))
    return nothing
end
function update!(session::Session, event::ShutdownRequested)
    accepted = submit!(session, Request(Quit()))
    if event.systemd && accepted
        something(session.admission).systemd_stop = true
    end
    return nothing
end

submit!(session::Session, request::Request) = submit!(session.machine, request)
# Transient states answer inspection from this owner's current facts. The
# admitted states still run their ordinary correlated query effects.
function submit!(session::Session, request::Request{Groups})
    observe!(session.machine, Observation(groups_details(session), nothing))
    return submit!(session.machine, request)
end
function submit!(session::Session, request::Request{Status})
    running = _status_running(session.machine.lifecycle_origin)
    observe!(session.machine, Observation(nothing, status_details(session; running)))
    return submit!(session.machine, request)
end
function submit!(session::Session, request::Request{Quit})
    # Ingress can consume part of a duty cycle before it admits Quit. Start
    # the effect budget at admission and leave the client's deadline intact.
    admitted_at = Clocks.time_nanos(session.source_clock)
    return submit!(session.machine, request, admitted_at)
end

request_payload(command::RunnerCodec.RunnerCommand) = command.args
request_payload(
    command::Union{
        RunnerCodec.RunnerCommand{:start_group},RunnerCodec.RunnerCommand{:stop_group}
    },
) = only(command.args)
request_payload(::Union{SessionCodec.WarmupCommand,SessionCodec.AdmitCommand}) = nothing

function Request(ticket::Ingress.Ticket, token::UInt64)
    return Request(
        ticket.header.operation;
        token,
        deadline = ticket.deadline,
        payload = request_payload(ticket.command),
        controller = ticket.controller,
    )
end

function apply!(session::Session, action::Ingress.DispatchRequest)
    ticket = action.ticket
    operation = ticket.header.operation
    if operation in (WARMUP_OPERATION, ADMIT_OPERATION) &&
        ticket.controller.instance !=
       parse(UInt64, session.configuration["admission.controller-instance"])
        header = ControlCodec.ReplyHeader(
            ticket.header.controller,
            ticket.header.endpoint_instance,
            ticket.header.token,
            operation,
            Int32(-Base.Libc.ESTALE),
        )
        payload = policy_struct(
            Pod("session"),
            Pod("Resource admission launcher incarnation differs"),
            Pod(SPA.Id(UInt32(session.machine.lifecycle))),
        )
        Ingress.complete!(
            session.ingress,
            ticket,
            ControlCodec.encode_completion(header, payload; endpoint = :lifecycle),
        )
        return nothing
    end
    length(session.requests) < 2 || error("session request correlation capacity exceeded")
    session.next_request = Base.Checked.checked_add(session.next_request, UInt64(1))
    token = session.next_request
    session.requests[token] = ticket
    submit!(session, Request(ticket, token))
    return nothing
end
function apply!(session::Session, action::Ingress.PublishRecords)
    # Emergency Disconnect can retire transport before ingress retains its final
    # reply. Gate records still drain; a closed endpoint
    # cannot establish wire delivery.
    isopen(session.endpoint) || return nothing
    PipeWireAO.update_params!(
        session.endpoint, Pod[action.capability, action.completion, action.rejection]
    )
    return nothing
end
function apply!(session::Session, action::Ingress.AuthorityFailed)
    required_lost!(session.machine, action.message)
    return nothing
end

reply_outcome(::Val{:Quit}, reply) = RunnerCodec.Accepted
reply_outcome(::Val{:Observed}, reply) = RunnerCodec.Observed
reply_outcome(::Val{:Lifecycle}, reply) = RunnerCodec.Completed
reply_outcome(::Val{:Group}, reply) = RunnerCodec.Requested
function reply_outcome(::Val{:Updated}, reply)
    # Both update adapters return the wire's final active-adoption Bool. A
    # parameter submission never claims adoption; its adapter always emits false.
    return policy_bool(last(reply.details.values)) ? RunnerCodec.Active :
           RunnerCodec.Submitted
end
reply_details(::Val{:Quit}, reply) = policy_struct(Pod(true))
reply_details(::Val{:Lifecycle}, reply) =
    policy_struct(Pod(SPA.Id(UInt32(reply.lifecycle))))
reply_details(::Val, reply) = reply.details::SPA.Struct
failure_message(reply::Reply) =
    something(reply.error) * (reply.unknown ? "; effect outcome unknown" : "")

function reply_pod(ticket::Ingress.AbstractTicket, reply::Reply)
    h = ticket.header
    result = reply.error === nothing ? Int32(0) : Int32(-Base.Libc.EIO)
    header = ControlCodec.ReplyHeader(
        h.controller, h.endpoint_instance, h.token, h.operation, result
    )
    payload = if reply.error !== nothing
        message = failure_message(reply)
        policy_struct(
            Pod("session"),
            Pod(first(message, 2048)),
            Pod(SPA.Id(UInt32(reply.lifecycle))),
        )
    elseif reply.outcome === :Warmup
        policy_struct(Pod(SPA.Id(UInt32(reply.lifecycle))), Pod(reply.details::Bool))
    else
        kind = Val(reply.outcome)
        policy_struct(
            Pod(SPA.Id(UInt32(reply.lifecycle))),
            Pod(SPA.Id(UInt32(reply_outcome(kind, reply)))),
            Pod(reply_details(kind, reply)),
        )
    end
    pod = ControlCodec.encode_completion(header, payload; endpoint = :lifecycle)
    SessionCodec.decode_completion(pod)
    return pod
end

function drain!(session::Session)
    # Dispatch can generate a cancellation and a reply. Drain both before the
    # next native observation so it can supersede the remaining public request.
    for _ in 1:Ingress.MAX_ACTIONS
        drain_machine!(session)
        isempty(session.ingress.actions) && return nothing
        foreach(action -> apply!(session, action), Ingress.take_actions!(session.ingress))
    end
    error("session ingress action cycle exceeds bound")
end

function drain_machine!(session::Session)
    cancellation = take_cancelled!(session.machine)
    job = session.active_job
    if cancellation !== nothing &&
        job !== nothing &&
        cancellation.serial == job.ticket.serial
        cancel_job!(job)
    end
    cancellation === nothing || after_retirement!(session, _effect_type(cancellation))
    session.ingress.lifecycle == session.machine.lifecycle ||
        Ingress.state!(session.ingress, session.machine.lifecycle)
    foreach_reply!(session.machine) do reply
        ticket = pop!(session.requests, reply.token, nothing)
        ticket === nothing && return nothing
        if reply.outcome === :StopSuperseded
            return Ingress.supersede_stop!(session.ingress, ticket, failure_message(reply))
        end
        Ingress.complete!(
            session.ingress,
            ticket,
            reply_pod(ticket, reply);
            unknown = reply.unknown,
            terminal = reply.outcome === :Quit,
        )
        return nothing
    end
    return nothing
end

function start_effect!(session::Session)
    session.done && return 0
    task = session.active_task
    task !== nothing && !istaskdone(task) && return 0
    effect_pending(session.machine) || return 0
    ticket = current_effect(session.machine)
    session.active_job !== nothing &&
        session.active_job.ticket.serial == ticket.serial &&
        return 0
    # Retained terminal replies must leave ingress before the final native fence.
    with_effect(ready_for_effect, session.machine, session) || return 0
    job = Job(ticket, false, session.effect_requests)
    session.active_job = job
    # Disconnect commits to closing transport at dispatch. Unlike scientific
    # writes it has no later authorization request back to the owner.
    _effect_type(ticket) === Disconnect && submitted!(session.machine, ticket)
    session.active_task = @async execute_effect!(session, job)
    return 1
end

function execute_effect!(session::Session, job::Job)
    ticket = job.ticket
    try
        result = with_effect(perform!, job, session, job)
        session.effect_result = EffectCompleted(
            ticket, result, Clocks.time_nanos(session.source_clock)
        )
    catch error
        if error isa InterruptException
            stage!(session.queue, ShutdownRequested())
        else
            session.effect_result = EffectFailed(ticket, sprint(showerror, error), false)
        end
    end
    return nothing
end

effect_request!(session::Session, job::Job, request::EffectRequest) =
    request_effect!(session, job, request)

function send_owner_request!(
    session::Session, job::Job, owner, command, header::ControlCodec.RequestHeader, deadline::Int64,
)
    if command isa OwnerStatusCommand
        pod = ControlClient.encode_request(owner.profile, header, command)
        return queryparam!(session, job, owner.handle, "Props", pod)
    end
    request = SendOwnerCommand(owner.handle, deadline, owner.profile, command, header)
    return effect_request!(session, job, request)
end

function setparam!(
    session::Session, job::Job, handle::UInt64, name::AbstractString, pod::Pod, deadline::Int64,
)
    return effect_request!(
        session, job, SetParam(handle, parameter_id(Val(Symbol(name))), pod, deadline),
    )
end

ready_for_effect(session, ::AbstractEffect) = true
ready_for_effect(session, ::PublishQuit) =
    session.ingress.pending === nothing && session.ingress.retired === nothing

function take_effect_result!(session)
    result = session.effect_result
    # A staged native loss or Quit takes precedence over admission even if
    # the observation drain filled again during this bounded duty cycle.
    if result !== nothing && _effect_type(result.ticket) === VerifyAdmission &&
       session.queue.count > 0 && _matches(session.machine, result.ticket)
        return nothing
    end
    session.effect_result = nothing
    return result
end

function Agent.do_work(session::Session)
    current_task() === session.owner || error("session task ownership changed")
    Clocks.update!(session.clock, Clocks.time_nanos(session.source_clock))
    # Record progress already observed by the effect before handling later loss
    # or revocation. New mutations wait until queued observations and deadlines.
    work = service_effect_request!(session, true)
    work += session.done ? 0 : PipeWireAO.iterate!(session.loop; max_dispatches = 1)
    overflow = session.queue.overflow
    if overflow !== nothing && !session.overflow_seen
        session.overflow_seen = true
        required_lost!(session.machine, observation_overflow_message(session.queue, overflow))
        drain!(session)
    end
    for _ in eachindex(session.queue.records)
        event = next_event!(session.queue)
        event === nothing && break
        update!(session, event)
        # Consume a shutdown fence before a controller refresh can expire
        # the displaced ticket. Recheck live authority before allowing I/O.
        if event isa ShutdownRequested ||
            (event isa RequestReceived && Hsm.current(session.ingress) === :Closing)
            drain!(session)
        end
        observe_controllers!(session)
        drain!(session)
        work += 1
    end
    # Registry visibility can change even when no application event was staged.
    # Wake the Link effect after applying this dispatch's observations.
    job = session.active_job
    if work > 0 && job !== nothing && job.link_progress !== nothing
        notify(job.link_progress)
    end
    # The owner coroutine has one result slot, separate from native ingress.
    # Observation overflow must not drop the emergency teardown acknowledgement.
    result = take_effect_result!(session)
    if result !== nothing
        update!(session, result)
        drain!(session)
        work += 1
    end
    tick!(session.machine)
    Ingress.tick!(session.ingress)
    drain!(session)
    if !session.done && session.queue.count == 0
        work += service_effect_request!(session)
    end
    session.access === nothing || service_viewers!(session)
    work += start_effect!(session)
    if session.done || fault_settled(session.machine)
        report_quit_failure!(session)
    end
    # Report the fault once its compensation has finished.
    if !session.done && !session.fault_reported && fault_settled(session.machine)
        session.fault_reported = true
        if session.admission !== nothing && !session.admission.notified
            session.done = true
        end
        @error(
            "Session fault handling settled",
            session_instance = session.machine.session,
            lifecycle = session.machine.lifecycle,
            failure = session.machine.failure,
            cleanup = session.machine.cleanup_failure,
            outcome_unknown = session.machine.fault_unknown,
        )
    end
    return work
end

function report_quit_failure!(session)
    machine = session.machine
    failure = machine.quit_failure
    failure === nothing && return nothing
    ticket = failure.ticket
    ticket.serial == session.reported_quit_failure && return nothing
    session.reported_quit_failure = ticket.serial
    principal = first_unacknowledged_index(failure)
    attempt = principal === nothing ? nothing : failure.targets[principal]
    target = attempt === nothing ? nothing : attempt.target
    @error(
        "Session Quit effect failed",
        effect = nameof(_effect_type(ticket)),
        session_instance = ticket.session,
        epoch = ticket.epoch,
        ticket = ticket.serial,
        admitted_ns = failure.admitted_at,
        deadline_ns = ticket.deadline,
        failed_ns = failure.failed_at,
        submitted = failure.submitted,
        target_count = length(failure.targets),
        target_kind = target === nothing ? nothing : target.kind,
        target_name = target === nothing ? nothing : target.name,
        global_id = target === nothing ? nothing : target.id,
        object_serial = target === nothing ? nothing : target.serial,
        owner_pid = target === nothing ? nothing : target.pid,
        owner_instance = target === nothing ? nothing : target.instance,
        target_submitted = attempt === nothing ? nothing : attempt.submitted,
        target_acknowledged = attempt === nothing ? nothing : attempt.acknowledged,
        reason = failure.reason,
        fault = machine.failure,
        cleanup = machine.quit_cleanup_failure,
        outcome_unknown = machine.fault_unknown,
    )
    # The console logger can truncate typed collections even for two targets.
    # Write scalar records so the journal retains each exact incarnation.
    for (index, attempt) in pairs(failure.targets)
        index == principal && continue
        target = attempt.target
        @error(
            "Session Quit effect target",
            session_instance = ticket.session,
            ticket = ticket.serial,
            kind = target.kind,
            name = target.name,
            global_id = target.id,
            object_serial = target.serial,
            owner_pid = target.pid,
            owner_instance = target.instance,
            submitted = attempt.submitted,
            acknowledged = attempt.acknowledged,
        )
    end
    return nothing
end

controller_fact(session, object::Object) = nothing
controller_fact(session, object::Object{P,NodeInfo}) where {P} =
    controller_fact(session, object, object.info)
controller_fact(session, object, ::Nothing) = nothing
function controller_fact(session, object, info::NodeInfo)
    properties = object_properties(object)
    get(properties, "pipewireao.rtc-control.profile", nothing) ==
    ControlClient.CONTROLLER_PROFILE || return nothing
    object.removed && return nothing
    instance = tryparse(UInt64, get(properties, "pipewireao.rtc-control.instance", ""))
    pid = tryparse(UInt32, get(properties, "pipewireao.rtc-control.owner-pid", ""))
    name = get(properties, "node.name", "")
    isempty(name) && return nothing
    instance === nothing && return nothing
    pid === nothing && return nothing
    # The advertised PID is checked against the server-owned ClientInfo record.
    id = _node_client(object)
    id === nothing && return nothing
    client = find_object(session, id)
    client !== nothing && !client.removed && client_pid(client) == pid || return nothing
    registry_serial(session, id) == client.serial || return nothing
    registry_serial(session, object.id) == object.serial || return nothing
    mask =
        PipeWireAO.NODE_CHANGE_INPUT_PORTS | PipeWireAO.NODE_CHANGE_OUTPUT_PORTS |
        PipeWireAO.NODE_CHANGE_PROPERTIES
    identity = Identity(object.id, object.serial, instance, pid)
    return Ingress.Controller(
        identity,
        name;
        input_ports = info.n_input_ports,
        output_ports = info.n_output_ports,
        protocol = get(properties, "pipewireao.rtc-control.protocol", ""),
        full_info = info.change_mask & mask == mask,
    )
end
# The session owner publishes an immutable controller observation for its workers.
_local_controller_facts(runtime, id) = Ingress.admitted_controller(runtime.ingress, id)
_local_controller_facts(session::Session, _) = session.admitted_local

function local_controller(runtime, id::UInt32)
    facts = _local_controller_facts(runtime, id)
    facts === nothing && return nothing
    identity = facts.identity
    facts.name == runtime.configuration["controller.node.name"] &&
    identity.instance == _declared_instance(runtime.configuration, "controller.instance") &&
    identity.pid == getpid() || return nothing
    object = find_object(runtime, id)
    object !== nothing && controller_fact(runtime, object) == facts || return nothing
    return ControlCodec.ControllerIdentity(id, identity.serial, Int64(identity.instance))
end
function observe_controllers!(session::Session)
    observations = Ingress.Controller[]
    for object in values(session.objects)
        fact = controller_fact(session, object)
        fact === nothing || push!(observations, fact)
    end
    local_controller_identity = session.controller
    if local_controller_identity === nothing
        isopen(session.controller_endpoint) || return nothing
        local_id = node_id(session.controller_endpoint)
        # Admit the RTC's own marker before external clients consume the bound.
        # Its global ID comes from the local Filter and requires full NodeInfo.
        any(
            fact -> fact.identity.global_id == local_id && Ingress._valid(fact), observations
        ) || return nothing
    else
        local_id = local_controller_identity.global_id
    end
    sort!(
        observations; by = fact -> (fact.identity.global_id != local_id, fact.identity.global_id)
    )
    if observations != session.controller_facts
        Ingress.controllers!(session.ingress, observations)
        session.controller_facts = observations
        session.access === nothing || authorize_controllers!(session, session.access)
    end
    session.admitted_local = Ingress.admitted_controller(session.ingress, local_id)
    if local_controller_identity === nothing
        session.controller = local_controller(session, local_id)
    end
    return nothing
end
function update!(session::Session, event::ControllerAdded)
    object = PipeWireAO.find_global(session.registry, event.id)
    object === nothing && return nothing
    _serial(object.properties) == event.serial || return nothing
    id = tryparse(UInt32, get(object.properties, "client.id", ""))
    id === nothing && return nothing
    client = PipeWireAO.find_global(session.registry, id)
    client === nothing && return nothing
    client.type == PipeWireAO.CLIENT_INTERFACE || return nothing
    bind_object!(session, client)
    bind_object!(session, object)
    return nothing
end
function update!(session::Session, event::GlobalRemoved)
    if session.access !== nothing
        viewer_global_removed!(session.access, event.id)
        delete!(session.access.clients, event.id)
        delete!(session.access.writers, event.id)
    end
    object = find_object(session, event.id)
    if object !== nothing
        count = length(session.ingress.controllers)
        Ingress.controller_removed!(session.ingress, event.id, object.serial)
        if length(session.ingress.controllers) < count
            # A registry snapshot can lose sight of a controller before its
            # removal record reclaims the slot. Reconsider the waiting clients.
            empty!(session.controller_facts)
        end
        Hsm.dispatch!(
            session.machine, :AdmissionControllerRemoved, (; id = event.id, object.serial)
        )
    end
    remove_object!(session, event.id)
    return nothing
end

function perform!(session::Session, job, ::RemoveControls)
    identity = session.controller
    if identity !== nothing
        quit_target!(
            session, job, :controller, session.configuration["controller.node.name"],
            identity.global_id; pid = getpid(), instance = identity.instance,
            serial = identity.serial,
        )
    end
    effect_request!(session, job, RemoveControls())
    synchronize!(session, job)
    identity === nothing || quit_acknowledge!(session, job)
    for (id, serial) in session.retired
        quit_target!(session, job, :retired_global, "registry withdrawal", id; serial)
        await_condition!(() -> registry_serial(session, id) != serial, session, job)
        quit_acknowledge!(session, job)
    end
    return nothing
end

function apply_effect_request!(session::Session, job, ::RemoveControls)
    check_job(session, job)
    identity = session.controller
    if identity !== nothing
        object = find_object(session, identity.global_id)
        object !== nothing && object.serial == identity.serial ||
            throw(ArgumentError("session controller changed before retirement"))
        retire_object!(session, identity.global_id)
    end
    check_job(session, job)
    submitted!(session.machine, job.ticket)
    close(session.controller_endpoint)
    return nothing
end
function perform!(session::Session, job, ::PublishQuit)
    synchronize!(session, job)
    return nothing
end
function perform!(session::Session, job, ::Disconnect)
    # Transport retirement bypasses the expired scientific budget. Completion
    # is returned only after the actual Core connection has been closed.
    failures = Exception[]
    _close_transport!(session, failures)
    isempty(failures) || throw(CompositeException(failures))
    return nothing
end

Agent.on_start(session::Session) = nothing
Agent.on_error(::Session, error) = throw(error)
Agent.on_close(::Session) = nothing
"Run the serialized session policy on its creating task until shutdown."
function serve!(session::Session)
    current_task() === session.owner || error("session belongs to another task")
    invoker = Agent.AgentInvoker(session)
    idle_strategy = Agent.SleepingMillisIdleStrategy(1)
    terminate = SignalSource(
        session.loop, Base.SIGTERM, (_, _) -> stage!(session.queue, ShutdownRequested())
    )
    admission = session.admission
    stop_file = if admission !== nothing
        SessionAdmission.stop_request_path(admission.deployment)
    else
        nothing
    end
    next_stop_check = Clocks.time_nanos(session.clock)
    try
        Agent.start(invoker)
        while !session.done
            try
                work = Base.disable_sigint(() -> Agent.invoke_unchecked(invoker))
                now = Clocks.time_nanos(session.clock)
                if stop_file !== nothing && now >= next_stop_check
                    next_stop_check = now + Int64(50_000_000)
                    if isfile(stop_file)
                        stage!(session.queue, ShutdownRequested(true))
                        stop_file = nothing
                    end
                end
                Agent.idle(idle_strategy, work)
                # A productive turn skips the timer. Give same-thread effects a turn.
                work > 0 && yield()
            catch error
                error isa InterruptException || rethrow()
                stage!(session.queue, ShutdownRequested())
            end
        end
    finally
        close(invoker)
        close(terminate)
    end
    return session.exitcode
end

function publish_parameter_source!(session::Session, job, handle, properties)
    assert_identity!(session, handle)
    check_job(session, job)
    PipeWireAO.update_properties!(session.endpoint, properties)
    synchronize!(session, job)
    assert_identity!(session, handle)
    return nothing
end

function endpoint_properties(profile, instance, name)
    properties = Dict{String,String}(
        "node.name" => name,
        "node.cache-params" => "false",
        "media.class" => "Control",
        "pipewireao.rtc-control.protocol" => ControlClient.PROTOCOL,
        "pipewireao.rtc-control.profile" => profile,
        "pipewireao.rtc-control.instance" => string(instance),
        "pipewireao.rtc-control.owner-pid" => string(getpid()),
    )
    if profile == SessionCodec.PROFILE
        properties["pipewireao.rtc-control.parameter-ndarray"] = "true"
    end
    return properties
end

# CoreConnection takes ownership of its descriptor, even on failure.
function manager_fd(socket::Base.PipeEndpoint)
    # Linux F_DUPFD_CLOEXEC keeps the manager connection out of child processes.
    fd = ccall(:fcntl, Cint, (Cint, Cint, Cint...), reinterpret(Cint, Base._fd(socket)), 1030, 3)
    Base.systemerror("fcntl", fd == -1)
    close(socket)
    return fd
end

function session_core(context, remote, queue, manager = nothing, unit = nothing)
    properties = Dict("remote.name" => remote)
    unit === nothing || (properties[DeploymentConfiguration.MANAGER_UNIT_KEY] = unit)
    return CoreConnection(
        context;
        fd = manager === nothing ? nothing : manager_fd(manager),
        properties,
        on_info = (_, info) -> stage!(queue, CoreUpdated(info)),
        on_done = (_, id, sequence) -> stage!(queue, CoreDone(id, sequence)),
        on_error = (_, id, sequence, error) ->
            stage!(queue, CoreError(id, sequence, sprint(showerror, error))),
        on_bound_id = (_, local_id, global_id) ->
            stage!(queue, ClientBound(local_id, global_id)),
    )
end

session_controller(core, controller_properties) =
    Filter(core, "RTC controller"; properties = controller_properties)

session_endpoint(core, properties, queue, clock) =
    Filter(
        core,
        "RTC session";
        properties,
        max_param_bytes = ControlCodec._limit(Val(:request), nothing),
        on_state_changed = (_, previous, state, message) ->
            stage!(queue, FilterChanged(state, message)),
        on_param_changed = (_, port, id, pod) ->
            id == SPA.PARAM_PROPS &&
            stage!(queue, RequestReceived(pod, Clocks.time_nanos(clock))),
        on_param_rejected = (_, port, id, size) ->
            id == SPA.PARAM_PROPS &&
            stage!(queue, RequestReceived(nothing, Clocks.time_nanos(clock))),
    )

const MAX_DISPATCH_PREPARATION_EFFECTS = 32

# The package image covers ordinary controls, including vector and matrix
# edits. Prepare only extra ranks declared by this installation.
function prepare_parameter_ranks!(session::Session)
    sources = get(session.configuration["session"], "sources", [])
    ranks = Set{Int}()
    for source in sources
        get(source, "factory", nothing) == "pipewireao.runtime-parameter" || continue
        rank = length(only(source["ports"])["shape"])
        rank in RunnerCodec.PARAMETER_NDARRAY_PRECOMPILE_RANKS || push!(ranks, rank)
    end
    for rank in sort!(collect(ranks))
        prepare_parameter_ndarray!(typeof(session), rank)
    end
    return nothing
end

function prepare_parameter_ndarray!(::Type{T}, rank) where {T<:Session}
    identity = Identity(3, 4, 5, 6)
    controller = ControlCodec.ControllerIdentity(
        identity.global_id, identity.serial, Int64(identity.instance),
    )
    # Exercise admission and the correlated Submitted reply on an unpublished gate.
    # The live effect and forwarding paths are compiled without sending a request.
    gate = Ingress.Gate(1; clock = Clocks.CachedNanoClock(Int64(0)), owner_pid = 2)
    Ingress.controllers!(gate, [Ingress.Controller(identity, "ndarray preparation")])
    Ingress.state!(gate, RunnerCodec.Running)
    Ingress.take_actions!(gate)
    graph, inlet = "graph", "parameter"
    details = policy_struct(Pod(graph), Pod(inlet), Pod(nothing), Pod(false))
    # The retained control owner and decoded configuration expose these values
    # through abstract fields during forwarding.
    Base.precompile(getproperty, (ParameterSource.Completion, Symbol))
    Base.precompile(getproperty, (ControlCodec.ReplyHeader, Symbol))
    Base.precompile(==, (NTuple{rank,Int32}, NTuple{rank,Int}))
    for (token, parameter) in enumerate(RunnerCodec.parameter_ndarray_workload(rank))
        header = ControlCodec.RequestHeader(
            controller, gate.instance, Int64(token), PARAMETER_NDARRAY_OPERATION,
            SESSION_EFFECT_TIMEOUT_NS,
        )
        command = RunnerCodec.RunnerCommand(:parameter_ndarray, graph, inlet, parameter)
        Ingress.receive!(gate, SessionCodec.encode_request(header, command), Int64(0))
        ticket = something(gate.pending)
        request = Request(ticket, UInt64(token))
        forwarded = typeof(parameter_request(request))
        effect = SubmitParameter{forwarded}
        Base.precompile(apply!, (T, Ingress.DispatchRequest{typeof(ticket)}))
        Base.precompile(submit!, (T, typeof(request)))
        machine = fieldtype(T, :machine)
        Base.precompile(submit!, (machine, typeof(request)))
        Base.precompile(_reply!, (machine, typeof(request), Symbol, typeof(details)))
        Base.precompile(perform!, (T, Job, effect))
        contents = Type{typeof(getfield(parameter, :contents))}
        Base.precompile(_with_array_effect, (typeof(perform!), contents, Job, T, Job))
        Base.precompile(_with_array_effect, (typeof(budgeted), contents, Job))
        Base.precompile(_with_array_effect, (typeof(ready_for_effect), contents, machine, T))
        prepare_parameter_forward!(T, Job, forwarded)
        reply = Reply(
            request.token, header.operation, RunnerCodec.Running, :Updated, details, nothing, false,
        )
        Ingress.complete!(
            gate, ticket, reply_pod(ticket, reply); unknown = reply.unknown, terminal = false,
        )
        Ingress.take_actions!(gate)
    end
    return nothing
end

# The retained parameter source has an abstract owner field in Session. Compile
# its concrete forwarding method before an admitted operator request reaches it.
function prepare_parameter_forward!(session_type, job, command)
    parameter_owner = Owner{
        ParameterSource.Profile,
        ControlClient.Observation{
            ParameterSource.Profile,ParameterSource.Lifecycle,
            ParameterSource.Completion,ParameterSource.Rejection
        }
    }
    Base.precompile(request_owner!, (session_type, job, parameter_owner, command))
    Base.precompile(
        ControlClient.encode_request, (ParameterSource.Profile, ControlCodec.RequestHeader, command),
    )
    return nothing
end

function prepare_dispatch!(::Type{T}) where {T<:Session}
    for event in (GlobalRemoved, RequestReceived, LinkUpdated)
        Base.precompile(update!, (T, event))
    end
    status = Ingress.Ticket{RunnerCodec.RunnerCommand{:status,Tuple{}}}
    Base.precompile(apply!, (T, Ingress.DispatchRequest{status}))
    Base.precompile(PipeWireAORTC.Placement.snapshot, (Int64, Dict{String,Any}))
    Base.precompile(update!, (T, EffectCompleted{Nothing}))
    Base.precompile(update!, (T, EffectCompleted{SPA.Struct}))
    Base.precompile(update!, (T, EffectFailed))
    Base.precompile(service_effect_request!, (T, Bool))
    controls = (
        (Status, Tuple{}, QueryStatus),
        (Properties, Tuple{String}, QueryProperties{Tuple{String}}),
        (PropertyGeneration, Tuple{String,String}, QueryPropertyGeneration{Tuple{String,String}}),
        (ParameterGeneration, Tuple{String,String}, QueryParameterGeneration{Tuple{String,String}}),
        (
            SetProperties,
            Tuple{String,Dict{String,RunnerCodec.RunnerScalar}},
            UpdateProperties{Tuple{String,Dict{String,RunnerCodec.RunnerScalar}}},
        ),
        (
            SetParameter,
            ParameterSource.Arguments,
            SubmitParameter{ParameterSource.Arguments},
        ),
        (
            ComputeParameter,
            Tuple{String,String,String,Int64},
            SubmitParameter{ParameterSource.SRTCRequest},
        ),
        (
            ComputeProperty,
            Tuple{String,String,String,Int64},
            SubmitParameter{ParameterSource.SRTCRequest},
        ),
    )
    for (command, payload, effect) in controls
        Base.precompile(submit!, (fieldtype(T, :machine), Request{command,payload}))
        Base.precompile(perform!, (T, Job, effect))
    end
    # Prepare the native restart sequence before its first live request.
    # Each command's effects share its deadline.
    Base.precompile(submit!, (fieldtype(T, :machine), Request{Start,Tuple{}}))
    for effect in (RunGraphs{Nothing}, RunSources)
        Base.precompile(perform!, (T, Job, effect))
    end
    for (command, operation, effects) in (
        (Stop, :session_stop, (HoldSources, HoldGraphs)),
        (Reset, :reset, (HoldSources, HoldGraphs, ResetSources, ResetGraphs)),
    )
        Base.precompile(submit!, (fieldtype(T, :machine), Request{command,Tuple{}}))
        ticket = Ingress.Ticket{RunnerCodec.RunnerCommand{operation,Tuple{}}}
        Base.precompile(reply_pod, (ticket, Reply{Nothing}))
        Base.precompile(Ingress._finish!, (fieldtype(T, :ingress), ticket, Pod))
        for effect in effects
            Base.precompile(perform!, (T, Job, effect))
        end
    end
    parameter_command = RunnerCodec.RunnerCommand{:parameter,ParameterSource.Arguments}
    prepare_parameter_forward!(T, Job, parameter_command)
    prepare_parameter_forward!(T, Job, ParameterSource.SRTCRequest)
    bootstrap = OwnerBootstrapCodec.PROFILE
    for command in (OwnerBootstrapCodec.Command{:connect}, OwnerBootstrapCodec.Command{:quit})
        Base.precompile(
            ControlClient.encode_request, (typeof(bootstrap), ControlCodec.RequestHeader, command),
        )
    end
    for profile in (AcquisitionLifecycleCodec.CalibrationLifecycleProfile,
                    AcquisitionLifecycleCodec.CorrectionLifecycleProfile),
        (operation, _) in AcquisitionLifecycleCodec.OPERATIONS
        Base.precompile(
            ControlClient.encode_request,
            (profile, ControlCodec.RequestHeader, AcquisitionLifecycleCodec.LifecycleCommand{operation}),
        )
    end
    bootstrap_owner = Owner{
        typeof(bootstrap),
        ControlClient.Observation{
            typeof(bootstrap),ControlClient.lifecycle_type(bootstrap),
            ControlClient.completion_type(bootstrap),ControlClient.rejection_type(bootstrap)
        }
    }
    Base.precompile(execute_effect!, (T, Job))
    Base.precompile(_shutdown_bootstrap!, (T, Job, bootstrap_owner))
    for effect in (CaptureOwners, ConnectOwners, CaptureParameters, CaptureSources,
                   PrepareSources, DiscoverGraphs, ConnectLinks, VerifyAdmission, Disconnect)
        Base.precompile(perform!, (T, Job, effect))
    end
    Base.precompile(_hold_graphs!, (T, Job, FaultOrigin))
    for command in (InspectWarmup, Admit)
        Base.precompile(submit!, (T, Request{command,Nothing}))
    end
    quit_ticket = Ingress.Ticket{RunnerCodec.RunnerCommand{:quit,Tuple{}}}
    Base.precompile(reply_pod, (quit_ticket, Reply{Bool}))
    Base.precompile(Ingress._finish!, (fieldtype(T, :ingress), quit_ticket, Pod))
    Base.precompile(close, (T,))
    for name in (:endpoint, :controller_endpoint, :registry_listener)
        Base.precompile(_close_resource!, (Vector{Exception}, fieldtype(T, name)))
    end
    Base.precompile(close, (fieldtype(T, :controller_endpoint),))
    for payload in ((), nothing)
        machine = Machine(1; clock = Clocks.CachedNanoClock(0))
        submit!(machine, Request(Quit(); payload))
        take_cancelled!(machine)
        target = QuitTarget(:controller, "controller", nothing, nothing, nothing, nothing)
        for _ in 1:MAX_DISPATCH_PREPARATION_EFFECTS
            effect_pending(machine) || break
            ticket = current_effect(machine)
            Base.precompile(perform!, (T, Job, _effect_type(ticket)))
            Hsm.dispatch!(machine, :QuitTargetStarted, (; ticket, target))
            submitted!(machine, ticket)
            Hsm.dispatch!(machine, :QuitTargetAcknowledged, ticket)
            complete!(machine, ticket)
            take_replies!(machine)
        end
        !effect_pending(machine) ||
            error("cleanup dispatch preparation exceeded its bound")
    end
    return nothing
end

"""Open a session from its generated standard SPA-JSON configuration.

No service, device or graph process is started here. The caller owns `close`.
The creating task must stay on its creating OS thread.
"""
function Session(
    path::AbstractString; clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
    attachment = nothing,
    manager = nothing,
)
    file = realpath(path)
    override = get(ENV, "PIPEWIREAO_CONFIG_NAME", file)
    override == file || throw(
        ArgumentError(
            "PipeWire context configuration override differs from session configuration"
        ),
    )
    prefix = String(PipeWireAO.LibPipeWire.PipeWireAO_jll.artifact_dir)
    config = attachment === nothing ? DeploymentConfiguration.decode(file, prefix) : attachment.config
    Set(keys(config)) ==
    Set(("context.properties", "context.modules", "pipewireao.session")) ||
        throw(ArgumentError("session configuration has unsupported sections"))
    configuration = Dict{String,Any}(config["pipewireao.session"])
    if haskey(configuration, "journal.path") ||
        haskey(get(configuration, "properties", Dict()), "pipewireao.rtc.session.journal")
        throw(
            ArgumentError(
                "session journaling is retired; regenerate the session configuration"
            ),
        )
    end
    spec = configuration["session"]
    link_plan = attachment isa SessionAdmission.DirectAttachment ? attachment.link_plan : nothing
    declared_links = if link_plan === nothing
        links = DeploymentConfiguration.validate_session_links(spec)
        isempty(links) && throw(ArgumentError("session requires a declared connection"))
        links
    else
        link_plan.declarations
    end
    groups_plan = DeploymentConfiguration.execution_groups(spec, declared_links)
    validate_external_stream(configuration, declared_links)
    source_end_supported = !external_stream(configuration)
    modules = [entry["name"] for entry in config["context.modules"]]
    modules == ["libpipewire-module-protocol-native", "libpipewire-module-client-node"] ||
        throw(ArgumentError("session configuration has unsupported context modules"))
    deployment = attachment === nothing ? SessionAdmission.installed_admission(file; clock) : attachment.deployment
    admission = deployment === nothing ? nothing : Admission(
        deployment, config["context.properties"]["remote.name"], false, false,
    )
    remote = config["context.properties"]["remote.name"]
    access = session_access(remote, spec, deployment, manager)
    site_unit = access === nothing ? nothing : access.unit
    queue = EventQueue()
    objects = Dict{UInt32,Object}()
    loop = MainLoop()
    context = nothing
    core = nothing
    registry = nothing
    listener = nothing
    endpoint = nothing
    controller = nothing
    try
        context = Context(loop; properties = Dict("config.name" => file))
        core = session_core(context, remote, queue, manager, site_unit)
        registry = Registry(core)
        controller_name = configuration["controller.node.name"]
        listener = add_listener!(
            registry;
            on_global_added = (_, object) -> begin
                if access !== nothing && visible_object(object)
                    stage!(queue, AccessAdded(object.id, _serial(object.properties)))
                end
                if object.type == PipeWireAO.NODE_INTERFACE
                    name = get(object.properties, "node.name", "")
                    if name == controller_name || startswith(name, ControlClient.CONTROLLER_NODE_PREFIX)
                        stage!(queue, ControllerAdded(object.id, _serial(object.properties)))
                    end
                end
                nothing
            end,
            on_global_removed = (_, id) -> begin
                haskey(objects, id) && stage!(queue, GlobalRemoved(id))
                nothing
            end,
        )
        if attachment !== nothing || site_unit !== nothing
            pid = deployment.record["owners"]["core"]["pid"]
            deadline = Base.checked_add(Clocks.time_nanos(clock), Int64(10_000_000_000))
            attachment === nothing || (deadline = min(deadline, attachment.deadline))
            verify_attachment_core!(loop, core, queue, pid; deadline, clock, access, registry)
        end
        instance = parse(Int64, configuration["instance"])
        controller_instance = parse(Int64, configuration["controller.instance"])
        controller_properties = endpoint_properties(
            ControlClient.CONTROLLER_PROFILE,
            controller_instance,
            configuration["controller.node.name"],
        )
        controller = session_controller(core, controller_properties)
        properties = merge(
            Dict{String,String}(configuration["properties"]),
            endpoint_properties(SessionCodec.PROFILE, instance, configuration["node.name"]),
        )
        endpoint = session_endpoint(core, properties, queue, clock)
        cached = Clocks.CachedNanoClock(Clocks.time_nanos(clock))
        machine = Machine(
            instance;
            clock = cached,
            source_end_supported,
            installed = admission !== nothing,
            startup_timeout_ns = Base.Checked.checked_mul(
                Int64(configuration["startup.timeout-ms"]), Int64(1_000_000)
            ),
        )
        ingress = Ingress.Gate(instance; clock = cached)
        session = Session(
            configuration,
            admission,
            declared_links,
            groups_plan,
            link_plan,
            loop,
            context,
            core,
            registry,
            listener,
            access,
            endpoint,
            controller,
            current_task(),
            clock,
            cached,
            machine,
            ingress,
            queue,
            objects,
            Dict{UInt32,Captured}(),
            Dict{UInt32,UInt64}(),
            Dict{String,UInt64}(),
            Dict{String,Group}(),
            LinkRecord[],
            AbstractOwner[],
            AbstractSource[],
            nothing,
            nothing,
            UInt32(0),
            nothing,
            Ingress.Controller[],
            nothing,
            Int64(0),
            Dict{Tuple{UInt32,Cint},Parameters}(),
            Dict{Cint,Barrier}(),
            Dict{UInt64,Ingress.AbstractTicket}(),
            UInt64(0),
            EffectRequests(),
            nothing,
            nothing,
            nothing,
            false,
            false,
            nothing,
            false,
            UInt64(0),
            false,
            1,
        )
        Common.startup_phase("RTC", "prepare control dispatch") do
            prepare_parameter_ranks!(session)
        end
        # The real startup budget begins after offline code preparation. No
        # public Filter has connected yet, so no caller's receipt is deferred.
        Clocks.update!(cached, Clocks.time_nanos(clock))
        machine = Machine(
            instance; clock = cached, source_end_supported, installed = admission !== nothing,
            startup_timeout_ns = machine.startup_timeout_ns,
        )
        session.machine = machine
        flags = PipeWireAO.FILTER_INACTIVE | PipeWireAO.FILTER_ASYNC
        PipeWireAO.connect!(controller; flags)
        PipeWireAO.connect!(endpoint; flags)
        drain!(session)
        return session
    catch primary
        failures = Exception[primary]
        for resource in (endpoint, controller, listener, registry, core, context, loop)
            resource === nothing && continue
            try
                close(resource)
            catch cleanup
                push!(failures, cleanup)
            end
        end
        length(failures) == 1 && rethrow()
        throw(CompositeException(failures))
    end
end

function _close_resource!(failures::Vector{Exception}, resource)
    try
        close(resource)
        return true
    catch cleanup
        push!(failures, cleanup)
        return false
    end
end
_close_resource!(failures::Vector{Exception}, ::Nothing) = true

"Close native transport on the serialized owner thread, retaining every failure."
function _close_transport!(session::Session, failures::Vector{Exception})
    # No callbacks may retain a live hook into a proxy while it is freed. Each
    # public close also deactivates its own callbacks before native destruction.
    _close_resource!(failures, session.registry_listener)
    if session.access !== nothing
        for viewer in values(session.access.viewers)
            viewer.proxy === nothing || _close_resource!(failures, viewer.proxy)
        end
        empty!(session.access.viewers)
    end
    for record in session.links
        record.retiring = true
        if _close_resource!(failures, record.listener)
            record.listener = nothing
        end
        if _close_resource!(failures, record.proxy)
            record.proxy = nothing
        end
    end
    filter!(
        record -> record.listener !== nothing || record.proxy !== nothing, session.links
    )
    for (id, object) in session.objects
        if _close_resource!(failures, object.proxy)
            delete!(session.objects, id)
            delete!(session.captured, id)
        end
    end
    for resource in
        (session.endpoint, session.controller_endpoint, session.registry, session.core)
        _close_resource!(failures, resource)
    end
    return nothing
end

function Base.close(session::Session)
    current_task() === session.owner || error("session belongs to another task")
    session.active_job === nothing || cancel_job!(session.active_job)
    session.done = true
    failures = Exception[]
    if session.active_task !== nothing
        try
            wait(session.active_task)
        catch cleanup
            push!(failures, cleanup)
        end
    end
    if session.admission !== nothing
        admission = session.admission
        try
            SessionAdmission.retire_admission!(admission.deployment)
        catch error
            push!(failures, error)
        end
    end
    _close_transport!(session, failures)
    for resource in (session.context, session.loop)
        _close_resource!(failures, resource)
    end
    isempty(failures) || throw(CompositeException(failures))
    return nothing
end

"Run the headless RTC entrypoint with `-c CONFIG`; systemd owns process lifetime."
function main(arguments = ARGS)
    length(arguments) == 2 && first(arguments) == "-c" ||
        throw(ArgumentError("usage: pipewireao-rtc -c CONFIG"))
    config = last(arguments)
    return SessionAdmission.with_installed_attachment(Base.Fix1(run_session, config), config)
end

run_session(config, manager::Base.PipeEndpoint) = run_session(config, nothing; manager)

function run_session(config, attachment; manager = nothing)
    session = Session(config; attachment, manager)
    result = try
        serve!(session)
    catch primary
        try
            close(session)
        catch cleanup
            throw(CompositeException(Exception[primary, cleanup]))
        end
        rethrow()
    end
    close(session)
    admission = session.admission
    if result == 0 && admission !== nothing && admission.notified
        session.machine.quit_failure !== nothing && return 1
        SessionAdmission.finish_installed_quit!(
            admission.deployment, admission.systemd_stop; clock = session.source_clock
        )
    end
    return result
end

# Compile native session construction without creating a PipeWire context.
@compile_workload begin
    precompile(Session, (String,))
    precompile(main, (Vector{String},))
end

function precompile_ingress()
    clock = Clocks.CachedNanoClock(Int64(0))
    # Capture the same standalone constructor and tick signatures used by Session.
    gate = Base.invokelatest(Ingress.Gate, 1; clock)
    Ingress.take_actions!(gate)
    identity = Identity(3, 4, 5, 6)
    Ingress.controllers!(gate, [Ingress.Controller(identity, "precompile")])
    Ingress.state!(gate, RunnerCodec.Configuring)
    Base.invokelatest(Ingress.tick!, gate)
    Ingress.take_actions!(gate)

    controller = ControlCodec.ControllerIdentity(identity.global_id, identity.serial, Int64(identity.instance))
    commands = ((SessionCodec.WarmupCommand(), RunnerCodec.Configuring),
                (SessionCodec.AdmitCommand(), RunnerCodec.Ready))
    for (token, (command, lifecycle)) in enumerate(commands)
        operation = SessionCodec.operation_id(command)
        request = ControlCodec.RequestHeader(controller, Int64(1), Int64(token), operation, Int64(1_000_000))
        Ingress.receive!(gate, SessionCodec.encode_request(request, command), Int64(0))
        ticket = gate.pending
        ticket === nothing && error("startup ingress workload did not admit its request")
        header = ControlCodec.ReplyHeader(controller, Int64(1), Int64(token), operation, Int32(0))
        payload = SPA.Struct(Pod[Pod(SPA.Id(UInt32(lifecycle))), Pod(true)])
        Ingress.complete!(gate, ticket, ControlCodec.encode_completion(header, payload; endpoint = :lifecycle))
        Ingress.take_actions!(gate)
    end
    Ingress.controller_removed!(gate, identity.global_id, identity.serial)
    Ingress.take_actions!(gate)
    return nothing
end

function precompile_registry(::Type{T}) where {T<:Session}
    registry = fieldtype(T, :registry)
    callbacks = Core.Compiler.return_type(object_callbacks, Tuple{EventQueue,UInt32,UInt64})
    for (interface, info) in ((Node, NodeInfo), (Port, PortInfo), (Client, ClientInfo),
                              (Factory, FactoryInfo))
        precompile(_bind_object!, (T, Global, Type{interface}, Type{info}))
        arguments = (registry, Global, Type{interface}, callbacks, EventQueue, UInt32)
        precompile(_bind_object, arguments)
        proxy = Core.Compiler.return_type(_bind_object, Tuple{arguments...})
        isconcretetype(proxy) || continue
        precompile(close, (proxy,))
        precompile(update!, (T, ObjectUpdated{info}))
        if interface === Node || interface === Port
            precompile(_enumerate_object!, (T, Job, Object{proxy,info}, UInt32))
        end
        if interface === Node
            precompile(controller_fact, (T, Object{proxy,info}, NodeInfo))
        end
    end
    for event in (ObjectBound, ObjectError, ParamReceived)
        precompile(update!, (T, event))
    end
    return nothing
end

function precompile_installed_session(::Type{T}) where {T<:Session}
    attachment = SessionAdmission.DirectAttachment
    callback = typeof(Base.Fix1(run_session, ""))
    precompile(SessionAdmission.with_installed_attachment, (callback, String))
    precompile(SessionAdmission.with_direct_attachment,
        (callback, String, Dict{String,Any}, String, String, String))
    precompile(run_session, (String, attachment))
    precompile(Core.kwcall,
        (NamedTuple{(:attachment,),Tuple{attachment}}, Type{Session}, String))
    precompile(SessionConfiguration.bind_session_configuration,
        (Dict{String,Any}, Dict{String,Any}, Dict{String,String}, Dict{String,Any}))
    precompile(SessionConfiguration.installed_links, (Dict{String,Any}, Dict{String,Any}))
    precompile(serve!, (T,))
    precompile(create_links!, (T, Job))
    precompile(_validate_link!, (T, LinkRecord, LinkInfo))
    precompile(validate_format, (PolicyPod, PortContract))
    PortContract(Dict{String,Any}(
        "shape" => Any[8, 8], "element-type" => "Float32", "schema" => "array",
        "layout" => "row-major", "rate" => "100/1",
    ))
    return nothing
end

# Infer the same concrete wrappers as live construction without opening a core.
@compile_workload begin
    precompile_ingress()
    clock = Clocks.SystemNanoClock
    core = Core.Compiler.return_type(session_core, Tuple{Context{MainLoop},String,EventQueue})
    registry = Core.Compiler.return_type(Registry, Tuple{core})
    endpoint = Core.Compiler.return_type(
        session_endpoint, Tuple{core,Dict{String,String},EventQueue,clock}
    )
    controller = Core.Compiler.return_type(session_controller, Tuple{core,Dict{String,String}})
    types = (core, registry, endpoint, controller)
    if all(isconcretetype, types)
        session_type = Session{types...,clock}
        prepare_dispatch!(session_type)
        precompile_registry(session_type)
        precompile_installed_session(session_type)
        for rank in RunnerCodec.PARAMETER_NDARRAY_PRECOMPILE_RANKS
            prepare_parameter_ndarray!(session_type, rank)
        end
    end
end

# Exercise the installed lifecycle locally, from Boot through admission and Quit.
@compile_workload begin
    now = Int64(0)
    machine = Base.invokelatest(
        Machine,
        101;
        clock = Clocks.CachedNanoClock(now),
        source_end_supported = true,
        installed = true,
        startup_timeout_ns = DEFAULT_STARTUP_TIMEOUT_NS,
    )
    @assert Hsm.current(machine) === :Preparing
    for _ in 1:9
        ticket = current_effect(machine)
        complete!(machine, EffectCompleted(ticket, nothing, now))
    end
    @assert Hsm.current(machine) === :AwaitingAdmission
    ticket = current_effect(machine)
    @assert ticket.effect isa VerifyAdmission
    complete!(machine, EffectCompleted(ticket, nothing, now))
    @assert Hsm.current(machine) === :Ready && !effect_pending(machine)
    @assert Base.invokelatest(submit!, machine, Request(Quit()), now)
end

# The effect slot identifies in-flight work. The proof retains the verified
# controller and the serial of the one Status check allowed for this startup.
_installed_startup(m) = m.installed && m.warmed &&
    Hsm.current(m) === :Configuring && !_retiring(m)

proof_active(m, proof) = _installed_startup(m) && proof.controller !== nothing &&
    proof.session == m.session && proof.epoch == m.epoch

confirming_publication(m, proof) = proof_active(m, proof) &&
    (!effect_pending(m) || _effect_type(current_effect(m)) === CheckHeldStatus)

_proof_checked(m, proof) = proof_active(m, proof) &&
    proof.status_serial != 0 && proof.status_serial == m.serial && !effect_pending(m)

function installed_complete!(m::Machine, proof::InstalledProof, event::EffectCompleted)
    ticket = event.ticket
    kind = _effect_type(ticket)
    kind in (VerifyAdmission, CheckHeldStatus, ConfirmReady) || return complete!(m, event)
    _matches(m, ticket) || return nothing
    _expired(m, event) && return complete!(m, event)

    if kind === VerifyAdmission
        _installed_startup(m) || return nothing
        controller = event.result::Identity
        m.effect = nothing
        m.admission_controller = nothing
        proof.session = ticket.session
        proof.epoch = ticket.epoch
        proof.controller = controller
        proof.status_serial = 0
    elseif kind === CheckHeldStatus
        proof_active(m, proof) && proof.status_serial == ticket.serial || return nothing
        m.effect = nothing
        _finish!(m, :Observed, event.result)
    elseif event isa EffectCompleted{Nothing} && proof_active(m, proof) && proof.status_serial != 0 &&
           proof.status_serial == ticket.serial - 1
        Hsm.dispatch!(m, :AdmissionRequested, InstalledAdmissionConfirmed(event))
    end
    return nothing
end

function submit_status!(m::Machine, proof::InstalledProof, request::Request{Status})
    proof_active(m, proof) || return submit!(m, request)
    if proof.status_serial == 0 && request.controller == proof.controller && !effect_pending(m)
        m.request = PendingRequest(request)
        _issue!(m, CheckHeldStatus())
        proof.status_serial = current_effect(m).serial
    elseif proof.status_serial == 0 || request.controller == proof.controller
        _reply!(m, request, :Failed; error = "Installed RTC admission is in progress")
    else
        return submit!(m, request)
    end
    return nothing
end

function submit_warmup!(m::Machine, proof::InstalledProof, request::Request{InspectWarmup})
    proof_active(m, proof) && return _warmup_unavailable!(m, request)
    return submit!(m, request)
end

function tick!(m::Machine, proof::InstalledProof)
    if confirming_publication(m, proof) && _now(m) >= m.deadline
        return required_lost!(m, "Installed RTC readiness confirmation expired")
    end
    return tick!(m)
end

function proof_published!(m::Machine, proof::InstalledProof)
    _proof_checked(m, proof) && _now(m) < m.deadline || return false
    _issue!(m, ConfirmReady())
    return true
end

# The dedicated client's request! matches the new native token and identity.
# Its Status can succeed during admission only after the fresh held check.
function confirm_held_status(machine::Machine, proof::InstalledProof, reply, owned_links::Integer)
    if _proof_checked(machine, proof) && reply isa SessionCodec.Completion &&
       reply.header.endpoint_instance == machine.session &&
       _proof_controller_matches(proof, reply.header.controller) &&
       reply.header.operation == STATUS_OPERATION && reply.header.result == 0 &&
       reply.error === nothing && reply.lifecycle === RunnerCodec.Configuring
        result = reply.result
        if result isa RunnerCodec.RunnerResult{:status,RunnerCodec.StatusDetails} &&
           result.outcome === RunnerCodec.Observed
            details = result.details
            !details.running && details.owned_links == owned_links ||
                throw(ArgumentError("RTC Status did not confirm held execution and declared Links"))
            return nothing
        end
    end
    throw(ArgumentError("fresh direct Status did not confirm installed admission"))
end

function _proof_controller_matches(proof, wire)
    controller = something(proof.controller)
    return wire !== nothing && wire.global_id == controller.global_id &&
        wire.serial == controller.serial && wire.instance == controller.instance
end

# Managed activation verifies the public native endpoint from a separate PipeWire
# connection in the RTC process. Only the session owner advances the machine.
function admission_endpoint(session)
    admission = something(session.admission)
    client = something(admission.client)
    return with_thread_loop_lock(client.loop) do _
        ControlClient.healthy(client)
        client.global_id == node_id(session.endpoint) ||
            throw(ArgumentError("admission observed a different RTC endpoint"))
        (; session_id = something(client.observation.node_identity),
            instance = client.observation.instance, remote = admission.remote,
            client.node_name, owner_pid = client.observation.owner_pid,
            client.global_id, client.serial)
    end
end

admission_check(session, job) = () -> check_job(session, job)

function perform!(session::Session, job, ::VerifyAdmission)
    admission = something(session.admission)
    config = session.configuration
    clock = session.source_clock
    deadline = job.ticket.deadline
    client = ControlClient.connect(
        SessionProfile.Profile(), admission.remote, config["node.name"], getpid(),
        session.machine.session; deadline, clock,
        controller_instance = parse(Int64, config["admission.controller-instance"]),
        check = admission_check(session, job),
    )
    admission.client = client
    endpoint = admission_endpoint(session)
    SessionAdmission.verify_admission!(admission.deployment, endpoint; deadline, clock)
    check_job(session, job)
    admission_endpoint(session) == endpoint ||
        throw(ArgumentError("RTC endpoint changed during placement verification"))
    marker = something(client.identity)
    expected = Identity(marker.global_id, marker.serial, marker.instance, getpid())
    facts = Ingress.admitted_controller(session.ingress, marker.global_id)
    facts !== nothing && facts.identity == expected ||
        throw(ArgumentError("public Status controller incarnation changed"))
    return expected
end

function check_publication(session, deadline, startup = (session.machine.session, session.machine.epoch))
    machine = session.machine
    admission = session.admission
    !session.done && session.queue.overflow === nothing &&
        startup == (machine.session, machine.epoch) &&
        admission !== nothing && confirming_publication(machine, admission.proof) ||
        throw(ArgumentError("RTC admission was revoked during publication"))
    Clocks.time_nanos(session.source_clock) < deadline ||
        throw(ArgumentError("RTC admission publication expired"))
    check_core!(session)
    return nothing
end

publication_check(session, deadline, startup) = () -> check_publication(session, deadline, startup)

function confirm_installed_ready!(session, admission, deadline, startup)
    try
        check = publication_check(session, deadline, startup)
        client = something(admission.client)
        clock = session.source_clock
        completion = ControlClient.request!(
            client, SessionCodec.RunnerCommand(:status);
            deadline = min(deadline, Base.checked_add(Clocks.time_nanos(clock), Int64(10_000_000_000))),
            check,
        )
        confirm_held_status(session.machine, admission.proof, completion, length(session.declared_links))
        endpoint = admission_endpoint(session)
        SessionAdmission.publish_ready!(admission.deployment, endpoint; deadline, clock) do
            check()
            admission_endpoint(session) == endpoint ||
                throw(ArgumentError("RTC endpoint changed before Ready publication"))
        end
        admission.result = DiscoveryPublished(startup...)
    catch error
        admission.result = PublicationFailed(startup..., sprint(showerror, error))
    end
    return nothing
end

function after_completion!(session::Session, ::Type{VerifyAdmission})
    admission = something(session.admission)
    machine = session.machine
    proof = admission.proof
    proof_active(machine, proof) || return nothing
    startup = (proof.session, proof.epoch)
    deadline = machine.deadline
    # The Agent must keep dispatching PipeWire while its public Status is in flight.
    admission.confirmation = @async confirm_installed_ready!(session, admission, deadline, startup)
    return nothing
end

# A removal or shutdown already staged in this duty cycle takes precedence over
# service notification, including events that arrived after the receipt.
function finish_publication!(session)
    admission = session.admission
    admission === nothing && return 0
    result = admission.result
    result === nothing && return 0
    session.queue.count == 0 || return 0
    admission.result = nothing
    update!(session, result)
    return 1
end

function update!(session, event::PublicationFailed)
    machine = session.machine
    (event.session, event.epoch) == (machine.session, machine.epoch) || return nothing
    admission = session.admission
    admission === nothing && return nothing
    confirming_publication(machine, admission.proof) && required_lost!(machine, event.reason)
    return nothing
end

function update!(session, event::DiscoveryPublished)
    machine = session.machine
    startup = (event.session, event.epoch)
    startup == (machine.session, machine.epoch) || return nothing
    admission = session.admission
    admission !== nothing && _proof_checked(machine, admission.proof) || return nothing
    try
        check_publication(session, machine.deadline, startup)
        admission_endpoint(session)
        proof_published!(machine, admission.proof)
        drain!(session)
    catch error
        required_lost!(machine, sprint(showerror, error))
    end
    return nothing
end

# Retire the proof client and flush outstanding PipeWire observations before
# accepting the held graph and advertising Ready.
function perform!(session::Session, job, ::ConfirmReady)
    admission = something(session.admission)
    endpoint = admission_endpoint(session)
    close(something(admission.client))
    admission.client = nothing
    clock = session.source_clock
    deadline = job.ticket.deadline
    while true
        SessionAdmission.check_ready_units!(admission.deployment; deadline, clock)
        synchronize!(session, job)
        registry_serial(session, node_id(session.endpoint)) == endpoint.serial ||
            throw(ArgumentError("RTC endpoint changed before Ready notification"))
        verify_held_links!(session)
        SessionAdmission.units_changed(admission.deployment; deadline, clock) || return nothing
    end
end

function after_completion!(session::Session, ::Type{ConfirmReady})
    Hsm.current(session.machine) === :Ready && !effect_pending(session.machine) || return nothing
    try
        SessionAdmission.units_changed(session.admission.deployment;
            deadline = session.machine.deadline, clock = session.source_clock) &&
            throw(ArgumentError("systemd service changed after the final held Link check"))
        drain!(session)
        Hsm.current(session.machine) === :Ready && !effect_pending(session.machine) || return nothing
        # Queue draining and the last unit check can outlast this duty cycle’s cached clock.
        Clocks.time_nanos(session.source_clock) < session.machine.deadline ||
            throw(ArgumentError("Installed RTC readiness confirmation expired"))
        SystemdOwners.notify_ready!()
        session.admission.notified = true
        manager = session.admission.deployment.manager
        manager === nothing || close(manager)
    catch error
        required_lost!(session.machine, sprint(showerror, error))
    end
    return nothing
end

# Infer the native resource types from their actual constructors. Package
# compilation must never acquire a core connection or a proof client.
function precompile_admission(::Type{T}) where {T<:Session}
    clock = fieldtype(T, :source_clock)
    profile = SessionProfile.Profile()
    observation = ControlClient.Observation{
        typeof(profile), ControlClient.lifecycle_type(profile),
        ControlClient.completion_type(profile), ControlClient.rejection_type(profile),
    }
    client = ControlClient.Client{observation,clock}
    check = Core.Compiler.return_type(admission_check, Tuple{T,Job})
    status_check = Core.Compiler.return_type(publication_check, Tuple{T,Int64,Tuple{UInt64,UInt64}})
    status = typeof(SessionCodec.RunnerCommand(:status))
    precompile(
        Core.kwcall,
        (
            NamedTuple{(:deadline, :clock, :controller_instance, :check),
                Tuple{Int64,clock,Int64,check}},
            typeof(ControlClient.connect), typeof(profile), String, String, Int32, UInt64,
        ),
    )
    precompile(
        Core.kwcall,
        (
            NamedTuple{(:deadline, :check),Tuple{Int64,status_check}},
            typeof(ControlClient.request!), client, status,
        ),
    )
    precompile(admission_endpoint, (T,))
    precompile(close, (client,))
    connection = (Context{ThreadLoop}, String, client)
    precompile(ControlClient.client_core, connection)
    core = Core.Compiler.return_type(ControlClient.client_core, Tuple{connection...})
    isconcretetype(core) || return nothing
    precompile(Registry, (core,))
    precompile(close, (core,))
    registry = Core.Compiler.return_type(Registry, Tuple{core})
    isconcretetype(registry) || return nothing
    precompile(close, (registry,))
    listener = (registry, client)
    precompile(ControlClient.listen_registry!, listener)
    listener_type = Core.Compiler.return_type(ControlClient.listen_registry!, Tuple{listener...})
    isconcretetype(listener_type) && precompile(close, (listener_type,))
    for (bind_node, arguments) in (
        (ControlClient.bind_marker, (registry, Global, client)),
        (ControlClient.bind_owner, (registry, Global, client, observation)),
    )
        precompile(bind_node, arguments)
        node = Core.Compiler.return_type(bind_node, Tuple{arguments...})
        isconcretetype(node) || continue
        precompile(close, (node,))
        if bind_node === ControlClient.bind_owner
            precompile(subscribe_params!, (node, Tuple{UInt32}))
            precompile(
                Core.kwcall,
                (NamedTuple{(:count,),Tuple{UInt32}}, typeof(enum_params!), node, UInt32),
            )
        end
    end
    return nothing
end

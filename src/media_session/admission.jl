# Read the public Filter's NodeInfo and its server-owned ClientInfo on the
# session's existing Core. The bound ID must also be the unique registry name.
function admission_endpoint(session::Session, expected_instance::UInt64)
    id = node_id(session.endpoint)
    assert_identity!(session, UInt64(id))
    object = something(find_object(session, id))
    info = object.info::NodeInfo
    properties = info.properties
    name = session.configuration["node.name"]
    matches = find_globals(
        session.registry; interface = "PipeWire:Interface:Node",
        properties = ("node.name" => name,),
    )
    client_id = session.client_id
    assert_identity!(session, UInt64(client_id))
    pid = client_pid(something(find_object(session, client_id)))
    instance = tryparse(Int64, get(properties, "pipewireao.rtc-control.instance", ""))
    length(matches) == 1 && only(matches).id == id &&
        get(properties, "node.name", nothing) == name &&
        _serial(properties) == object.serial &&
        _node_client(object) == client_id && pid == getpid() &&
        info.error === nothing && iszero(info.n_input_ports) && iszero(info.n_output_ports) &&
        get(properties, "pipewireao.rtc-control.protocol", nothing) == ControlClient.PROTOCOL &&
        get(properties, "pipewireao.rtc-control.profile", nothing) == SessionCodec.PROFILE &&
        get(properties, "pipewireao.rtc-control.owner-pid", nothing) == string(pid) &&
        instance == expected_instance ||
        throw(ArgumentError("public RTC endpoint differs from its bound session identity"))
    return (;
        session_id = ControlClient.node_identity(SessionProfile.Profile(), properties, nothing),
        instance, remote = something(session.admission).remote, node_name = name,
        owner_pid = pid, global_id = id, serial = object.serial,
    )
end

function perform!(session::Session, job, ::VerifyAdmission)
    admission = something(session.admission)
    deployment = admission.deployment
    clock = session.source_clock
    deadline = job.ticket.deadline
    handle = node!(session, job, session.configuration["node.name"], getpid())
    handle == node_id(session.endpoint) ||
        throw(ArgumentError("installed admission found a different public RTC Filter"))
    capture!(session, handle)
    capture!(session, UInt64(session.client_id))
    endpoint = admission_endpoint(session, job.ticket.session)
    SessionAdmission.verify_admission!(deployment, endpoint; deadline, clock)

    # The independent provider has no managed Hold contract. Its native Links
    # and endpoint incarnations are still checked before and after publication.
    if !external_stream(session.configuration)
        observe_sources!(session, job; held = true)
    end
    check = () -> begin
        check_job(session, job)
        admission_endpoint(session, job.ticket.session) == endpoint ||
            throw(ArgumentError("RTC endpoint changed during installed admission"))
        verify_held_links!(session)
    end
    SessionAdmission.publish_ready!(check, deployment, endpoint; deadline, clock)
    while true
        SessionAdmission.check_ready_units!(deployment; deadline, clock)
        synchronize!(session, job)
        check()
        SessionAdmission.units_changed(deployment; deadline, clock) || return nothing
    end
end

function withdraw_discovery!(session::Session)
    deployment = something(session.admission).deployment
    deployment.discovery === nothing && return nothing
    try
        SessionAdmission.retire_admission!(deployment)
    catch error
        # The session close retries withdrawal of this invocation's locator.
        @error "Could not withdraw RTC discovery" exception = (error, catch_backtrace())
    end
    return nothing
end

after_failure!(session::Session, ::Type{VerifyAdmission}) = withdraw_discovery!(session)
after_retirement!(session::Session, ::Type{VerifyAdmission}) = withdraw_discovery!(session)

function complete_admission!(session::Session, event::EffectCompleted)
    clock = session.source_clock
    deadline = event.ticket.deadline
    deployment = something(session.admission).deployment
    try
        # Native observations were applied before this receipt. Check the
        # watched units again before handing the receipt to the lifecycle.
        SessionAdmission.units_changed(deployment; deadline, clock) &&
            throw(ArgumentError("systemd service changed after the final held Link check"))
        Clocks.time_nanos(clock) < deadline ||
            throw(ArgumentError("Installed RTC readiness confirmation expired"))
    catch error
        return update!(session, EffectFailed(event.ticket, sprint(showerror, error), false))
    end

    complete!(session.machine, event)
    if Hsm.current(session.machine) === :Ready
        try
            drain!(session)
            if Hsm.current(session.machine) !== :Ready || effect_pending(session.machine)
                withdraw_discovery!(session)
                return nothing
            end
            Clocks.time_nanos(clock) < deadline ||
                throw(ArgumentError("Installed RTC readiness confirmation expired"))
            SystemdOwners.notify_ready!()
            session.admission.notified = true
            manager = deployment.manager
            manager === nothing || close(manager)
        catch error
            withdraw_discovery!(session)
            required_lost!(session.machine, sprint(showerror, error))
        end
    else
        withdraw_discovery!(session)
    end
    return nothing
end

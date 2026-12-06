# The session owner drives this child only while installed readiness is active.
# The parent retains the effect slot, deadline and public lifecycle.
@hsmdef mutable struct ReadinessHandshake
end
@statedef ReadinessHandshake :Inactive
@statedef ReadinessHandshake :AwaitingReadyStatus
@statedef ReadinessHandshake :CheckingReadyStatus
@statedef ReadinessHandshake :AwaitingReadyPublication
@statedef ReadinessHandshake :AnnouncingReady

@on_initial function (h::ReadinessHandshake, ::Root)
    return Hsm.transition!(h, :Inactive)
end
@on_event function (h::ReadinessHandshake, ::Inactive, ::Begin, _)
    return Hsm.transition!(h, :AwaitingReadyStatus)
end
@on_event function (h::ReadinessHandshake, ::Root, ::Leave, _)
    return Hsm.transition!(h, :Inactive)
end

@on_event function (h::ReadinessHandshake, ::AwaitingReadyStatus, ::StatusRequested, args)
    m, request = args
    if request.controller != m.admission_controller
        _reply!(m, request, :Failed; error = "Installed RTC admission is in progress")
        return Hsm.EventHandled
    end
    m.origin, m.request = ReadyOrigin(), PendingRequest(request)
    _issue!(m, CheckHeldStatus())
    return Hsm.transition!(h, :CheckingReadyStatus)
end
@on_event function (h::ReadinessHandshake, ::CheckingReadyStatus, ::Completion, args)
    m, event = args
    _accept!(m, event) || return Hsm.EventNotHandled
    request = something(m.request)
    m.request = nothing
    # This controller's proof reply can say Ready while the public capability stays Configuring.
    _reply!(m, request, :Observed, event.result; lifecycle = RunnerCodec.Ready)
    return Hsm.transition!(h, :AwaitingReadyPublication)
end
@on_event function (h::ReadinessHandshake, ::AwaitingReadyPublication, ::ReadyPublished, m)
    _now(m) < m.deadline || return Hsm.EventHandled
    _issue!(m, ConfirmReady())
    return Hsm.transition!(h, :AnnouncingReady)
end
@on_event function (h::ReadinessHandshake, ::AnnouncingReady, ::Completion, args)
    m, event = args
    _accept!(m, event) || return Hsm.EventNotHandled
    return Hsm.transition!(h, :Inactive)
end

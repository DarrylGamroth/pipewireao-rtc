# The session owner drives this protocol while the lifecycle is Configuring.
# It shares the parent's effect slot and deadline. Only the parent sets Ready.
@hsmdef mutable struct ReadinessHandshake
end
@statedef ReadinessHandshake :Inactive
@statedef ReadinessHandshake :VerifyingAdmission
@statedef ReadinessHandshake :AwaitingReadyStatus
@statedef ReadinessHandshake :CheckingReadyStatus
@statedef ReadinessHandshake :AwaitingReadyPublication
@statedef ReadinessHandshake :AnnouncingReady

admission_verified(h::ReadinessHandshake) = Hsm.current(h) ∉ (:Inactive, :VerifyingAdmission)
confirming_publication(h::ReadinessHandshake) =
    Hsm.current(h) in (:AwaitingReadyStatus, :CheckingReadyStatus, :AwaitingReadyPublication)

@on_initial function (h::ReadinessHandshake, ::Root)
    return Hsm.transition!(h, :Inactive)
end
@on_event function (h::ReadinessHandshake, ::Inactive, ::Begin, m)
    _issue!(m, VerifyAdmission())
    return Hsm.transition!(h, :VerifyingAdmission)
end
@on_event function (h::ReadinessHandshake, ::Root, ::Leave, _)
    return Hsm.transition!(h, :Inactive)
end

@on_event function (h::ReadinessHandshake, ::VerifyingAdmission, ::Completion, args)
    m, event = args
    _accept!(m, event) || return Hsm.EventNotHandled
    m.admission_controller = event.result::Identity
    return Hsm.transition!(h, :AwaitingReadyStatus)
end

@on_event function (h::ReadinessHandshake, ::AwaitingReadyStatus, ::StatusRequested, args)
    m, request = args
    if request.controller != m.admission_controller
        _reply!(m, request, :Failed; error = "Installed RTC admission is in progress")
        return Hsm.EventHandled
    end
    m.request = PendingRequest(request)
    _issue!(m, CheckHeldStatus())
    return Hsm.transition!(h, :CheckingReadyStatus)
end
@on_event function (h::ReadinessHandshake, ::Root, ::StatusRequested, args)
    m, request = args
    # A successful reply to the proof controller must come from CheckHeldStatus.
    admission_verified(h) && request.controller == m.admission_controller ||
        return Hsm.EventNotHandled
    _reply!(m, request, :Failed; error = "Installed RTC admission is in progress")
    return Hsm.EventHandled
end
@on_event function (h::ReadinessHandshake, ::CheckingReadyStatus, ::Completion, args)
    m, event = args
    _accept!(m, event) || return Hsm.EventNotHandled
    request = something(m.request)
    m.request = nothing
    _reply!(m, request, :Observed, event.result)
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

# Shutdown and recovery share the session owner's effect slot. The parent
# publishes lifecycle changes after dispatching the corresponding child event.
@hsmdef mutable struct Retirement
end

@statedef Retirement :Inactive
@statedef Retirement :ShuttingDown
@statedef Retirement :PublishingQuit :ShuttingDown
@statedef Retirement :Recovering
@statedef Retirement :EmergencyDisconnect

_retiring(m) = Hsm.current(m.retirement) !== :Inactive

# Quit can publish Offline or start fault recovery. Report that edge once,
# after the child queues the successful reply or the first compensation effect.
function _retirement_outcome!(m, event, arg)
    h = m.retirement
    previous = Hsm.current(h)
    Hsm.dispatch!(h, event, (m, arg))
    previous === :ShuttingDown || (previous === :Inactive && event === :QuitRequested) ||
        return nothing
    phase = Hsm.current(h)
    phase === :PublishingQuit && return RunnerCodec.Offline
    if phase in (:Recovering, :EmergencyDisconnect) && m.lifecycle !== RunnerCodec.Fault
        return RunnerCodec.Fault
    end
    return nothing
end

@on_initial function (h::Retirement, ::Root)
    return Hsm.transition!(h, :Inactive)
end

@on_event function (h::Retirement, ::Inactive, ::QuitRequested, args)
    m, event = args
    if _begin_quit!(m, event.request, event.admitted_at)
        return Hsm.transition!(h, :EmergencyDisconnect)
    end
    return Hsm.transition!(h, :ShuttingDown)
end
@on_event function (h::Retirement, ::Recovering, ::QuitRequested, args)
    m, event = args
    return Hsm.transition!(h, :ShuttingDown) do
        _begin_quit!(m, event.request, event.admitted_at)
    end
end
@on_event function (h::Retirement, ::ShuttingDown, ::QuitRequested, args)
    m, event = args
    _reply!(m, event.request, :Failed; error = "Session shutdown already pending")
    return Hsm.EventHandled
end
@on_event function (h::Retirement, ::EmergencyDisconnect, ::QuitRequested, args)
    m, event = args
    _reply!(m, event.request, :Failed; error = "Session transport retirement is pending")
    return Hsm.EventHandled
end
@on_event function (h::Retirement, ::Inactive, ::Recover, disconnect)
    disconnect && return Hsm.transition!(h, :EmergencyDisconnect)
    return Hsm.transition!(h, :Recovering)
end

# An unsubmitted first Hold can establish ingress revocation with a fresh
# fault budget. Later Quit steps can have fenced endpoints, so disconnect
# hands the outstanding work to systemd's emergency cleanup path.
function _prepare_quit_recovery!(m)
    failure = something(m.quit_failure)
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

@on_event function (h::Retirement, ::ShuttingDown, ::Failure, args)
    m, event = args
    _matches(m, event.ticket) || return Hsm.EventHandled
    _record_quit_failure!(m, event.reason; submitted = event.submitted)
    _receive_failure!(m, event)
    if _prepare_quit_recovery!(m)
        return Hsm.transition!(h, :Recovering)
    end
    return Hsm.transition!(h, :EmergencyDisconnect)
end
@on_event function (h::Retirement, ::ShuttingDown, ::Completion, args)
    m, event = args
    _matches(m, event.ticket) || return Hsm.EventHandled
    if _expired(m, event)
        _record_quit_failure!(m, "Session effect expired")
        if _prepare_quit_recovery!(m)
            return Hsm.transition!(h, :Recovering)
        end
        return Hsm.transition!(h, :EmergencyDisconnect)
    end
    m.effect = nothing
    next = _next_quit_effect(event.ticket.effect)
    if next isa PublishQuit
        # Queue the successful reply before the backend fences publication
        # and disconnects transport.
        _reply!(m, something(m.request), :Quit, true; lifecycle = RunnerCodec.Offline)
        _issue!(m, next)
        return Hsm.transition!(h, :PublishingQuit)
    end
    _issue!(m, next)
    return Hsm.EventHandled
end
@on_event function (h::Retirement, ::ShuttingDown, ::Tick, args)
    m, _ = args
    effect_pending(m) && _now(m) >= m.deadline || return Hsm.EventHandled
    _record_quit_failure!(m, "Session effect expired")
    if _prepare_quit_recovery!(m)
        return Hsm.transition!(h, :Recovering)
    end
    return Hsm.transition!(h, :EmergencyDisconnect)
end
@on_event function (h::Retirement, ::ShuttingDown, ::RequiredLost, args)
    m, reason = args
    _record_quit_failure!(m, reason)
    if _prepare_quit_recovery!(m)
        return Hsm.transition!(h, :Recovering)
    end
    return Hsm.transition!(h, :EmergencyDisconnect)
end

@on_event function (h::Retirement, ::PublishingQuit, ::Completion, args)
    m, event = args
    _matches(m, event.ticket) || return Hsm.EventHandled
    if _expired(m, event)
        reason = "Quit completion publication fence expired"
        _record_quit_failure!(m, reason)
        m.cleanup_failure = reason
    end
    m.effect, m.request = nothing, nothing
    return Hsm.transition!(h, :Inactive)
end
@on_event function (h::Retirement, ::PublishingQuit, ::Failure, args)
    m, event = args
    _matches(m, event.ticket) || return Hsm.EventHandled
    _record_quit_failure!(m, event.reason; submitted = event.submitted)
    _receive_failure!(m, event)
    m.cleanup_failure = event.reason
    m.request = nothing
    return Hsm.transition!(h, :Inactive)
end
@on_event function (h::Retirement, ::PublishingQuit, ::Tick, args)
    m, _ = args
    effect_pending(m) && _now(m) >= m.deadline || return Hsm.EventHandled
    reason = "Quit completion publication fence expired"
    _record_quit_failure!(m, reason)
    m.cleanup_failure = reason
    _retire!(m)
    m.request = nothing
    return Hsm.transition!(h, :Inactive)
end
@on_event function (h::Retirement, ::PublishingQuit, ::RequiredLost, _)
    # Loss is expected after acknowledged cleanup. Retain the successful reply.
    return Hsm.EventHandled
end

# Fault compensation has its own budget. A failed source Hold cannot establish
# safe graph teardown. Disconnect invokes systemd's emergency path.
_next_fault_effect(::HoldSources, completed::Bool) = completed ? HoldGraphs() : Disconnect()
_next_fault_effect(::HoldGraphs, _) = WithdrawLinks()
_next_fault_effect(::WithdrawLinks, _) = nothing

_fault_completion_expiry(::HoldSources) = "Fault source Hold expired; outcome unknown"
_fault_completion_expiry(::HoldGraphs) = "Fault graph Hold expired; outcome unknown"
_fault_completion_expiry(::WithdrawLinks) = "Fault cleanup expired; outcome unknown"

# Report whether an emergency disconnect must finish cleanup.
function _advance_fault_cleanup!(m, effect::AbstractEffect, completed::Bool)
    next = _next_fault_effect(effect, completed)
    next === nothing && return _finish_fault_cleanup!(m)
    _issue!(m, next)
    return next isa Disconnect
end

@on_event function (h::Retirement, ::Recovering, ::Failure, args)
    m, event = args
    _receive_failure!(m, event) || return Hsm.EventHandled
    _cleanup_failed!(m, event.reason)
    if _advance_fault_cleanup!(m, event.ticket.effect, false)
        return Hsm.transition!(h, :EmergencyDisconnect)
    end
    effect_pending(m) && return Hsm.EventHandled
    return Hsm.transition!(h, :Inactive)
end
@on_event function (h::Retirement, ::Recovering, ::Tick, args)
    m, _ = args
    effect_pending(m) && _now(m) >= m.deadline || return Hsm.EventHandled
    effect = current_effect(m).effect
    _cleanup_failed!(m, "Fault cleanup expired; outcome unknown")
    if _advance_fault_cleanup!(m, effect, false)
        return Hsm.transition!(h, :EmergencyDisconnect)
    end
    effect_pending(m) && return Hsm.EventHandled
    return Hsm.transition!(h, :Inactive)
end
@on_event function (h::Retirement, ::Recovering, ::Completion, args)
    m, event = args
    _matches(m, event.ticket) || return Hsm.EventHandled
    effect = event.ticket.effect
    completed = !_expired(m, event)
    if completed
        m.effect = nothing
    else
        _cleanup_failed!(m, _fault_completion_expiry(effect))
    end
    if _advance_fault_cleanup!(m, effect, completed)
        return Hsm.transition!(h, :EmergencyDisconnect)
    end
    effect_pending(m) && return Hsm.EventHandled
    return Hsm.transition!(h, :Inactive)
end
@on_event function (h::Retirement, ::Recovering, ::RequiredLost, _)
    return Hsm.EventHandled
end

function _finish_disconnect!(m)
    if _is_quit(m.request)
        # Shutdown went straight to disconnect because Stop was unresolved.
        reason = m.quit_failure === nothing ? m.failure : quit_failure_message(m.quit_failure)
        _reply!(m, m.request, :Failed; error = reason)
        m.request = nothing
    else
        _fault_reply!(m)
    end
    return nothing
end

@on_event function (h::Retirement, ::EmergencyDisconnect, ::Completion, args)
    m, event = args
    _matches(m, event.ticket) || return Hsm.EventHandled
    m.effect = nothing
    _finish_disconnect!(m)
    return Hsm.transition!(h, :Inactive)
end
@on_event function (h::Retirement, ::EmergencyDisconnect, ::Failure, args)
    m, event = args
    _matches(m, event.ticket) || return Hsm.EventHandled
    _is_quit(m.request) && _record_quit_failure!(m, event.reason; submitted = event.submitted)
    _receive_failure!(m, event)
    _record_cleanup_failure!(m, event.reason)
    _finish_disconnect!(m)
    return Hsm.transition!(h, :Inactive)
end
@on_event function (h::Retirement, ::EmergencyDisconnect, ::Tick, _)
    return Hsm.EventHandled
end
@on_event function (h::Retirement, ::EmergencyDisconnect, ::RequiredLost, _)
    return Hsm.EventHandled
end

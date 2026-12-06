# The session owner drives both holds against the original Stop deadline.
@hsmdef mutable struct StopProtocol
end
@statedef StopProtocol :Inactive
@statedef StopProtocol :AwaitingSourceHold
@statedef StopProtocol :AwaitingGraphHold
@statedef StopProtocol :Confirmed

@on_initial function (p::StopProtocol, ::Root)
    return Hsm.transition!(p, :Inactive)
end
@on_event function (p::StopProtocol, ::Inactive, ::Begin, m)
    return Hsm.transition!(p, :AwaitingSourceHold) do
        _issue!(m, HoldSources())
    end
end
@on_event function (p::StopProtocol, ::AwaitingSourceHold, ::Completion, args)
    m, event = args
    _accept!(m, event) || return Hsm.EventNotHandled
    return Hsm.transition!(p, :AwaitingGraphHold) do
        _issue!(m, HoldGraphs())
    end
end
@on_event function (p::StopProtocol, ::AwaitingGraphHold, ::Completion, args)
    m, event = args
    _accept!(m, event) || return Hsm.EventNotHandled
    return Hsm.transition!(p, :Confirmed)
end
@on_event function (p::StopProtocol, ::Root, ::Leave, _)
    return Hsm.transition!(p, :Inactive)
end

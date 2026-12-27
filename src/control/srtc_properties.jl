"""
    SRTCPropertyWorker(solve; shutdown = () -> nothing)

Propose a scalar for one declared graph property. Return the exact declared
`Float32` or `Float64` from `solve(recipe, check)`. For a calibrated
magnitude binding, return a nonnegative value in the declared bounds.
MediaSession applies the polarity. Call `check()` between
bounded steps. The parameter owner serializes solves and calls `shutdown()`
once on exit. Only MediaSession can write the graph and confirm adoption.
"""
struct SRTCPropertyWorker{S,C}
    solve::S
    shutdown::C
end
SRTCPropertyWorker(solve; shutdown = () -> nothing) = SRTCPropertyWorker(solve, shutdown)

const PropertyValue = Union{Float32,Float64}

mutable struct PropertySlot
    graph::String
    property::String
    lower::PropertyValue
    upper::PropertyValue
    polarity::Union{Nothing,Int8}
    provider::Symbol
    settings::Dict{String,Any}
    worker::Union{Nothing,SRTCPropertyWorker}
end

function property_slots(rows)
    rows isa AbstractVector && length(rows) <= MAX_SOURCES ||
        throw(ArgumentError("invalid SRTC property list"))
    slots = PropertySlot[]
    for row in rows
        required = ("graph", "property", "type", "minimum", "maximum", "srtc")
        row isa AbstractDict && required ⊆ keys(row) &&
            keys(row) ⊆ (required..., "polarity") ||
            throw(ArgumentError("invalid SRTC property declaration"))
        graph = _string(row["graph"]; maximum = 128)
        name = _string(row["property"]; maximum = 256)
        !startswith(graph, "@") && occursin(r"^[^:]+:[^:]+$", name) ||
            throw(ArgumentError("expected a qualified graph property"))
        any(s -> s.graph == graph && s.property == name, slots) &&
            throw(ArgumentError("duplicate SRTC property"))
        kind = row["type"]
        kind in ("Float32", "Float64") || throw(ArgumentError("invalid SRTC scalar type"))
        T = kind == "Float32" ? Float32 : Float64
        lower, upper = map(("minimum", "maximum")) do key
            v = row[key]
            v isa Real && !(v isa Bool) && isfinite(T(v)) && iszero(v) == iszero(T(v)) ||
                throw(ArgumentError("invalid SRTC scalar bound"))
            T(v)
        end
        lower <= upper || throw(ArgumentError("inverted SRTC property bounds"))
        polarity = if haskey(row, "polarity")
            sign = row["polarity"]
            sign isa Integer && !(sign isa Bool) && sign in (-1, 1) && lower >= 0 ||
                throw(ArgumentError("expected polarity ±1 and nonnegative magnitude bounds"))
            Int8(sign)
        end
        spec = srtc_declaration(row["srtc"])
        push!(slots, PropertySlot(graph, name, lower, upper, polarity,
            Symbol(spec["provider"]), spec["settings"], nothing))
    end
    return slots
end

function _start_property!(slot::PropertySlot, check)
    check()
    provider = Base.require(Main, slot.provider)
    check()
    contract = (; slot.graph, slot.property, type = typeof(slot.lower),
        minimum = slot.lower, maximum = slot.upper)
    slot.worker = Base.invokelatest(getproperty(provider, :build_srtc_property_worker),
        contract, slot.settings, check)::SRTCPropertyWorker
    check()
    return nothing
end

function check_proposal(slot::PropertySlot, value)
    typeof(value) === typeof(slot.lower) && slot.lower <= value <= slot.upper ||
        throw(ArgumentError("SRTC proposal outside the declared scalar contract"))
    return value
end

# Providers and the control wire carry the magnitude. Convert exactly once
# in the session, immediately before the native property transaction.
function property_value(slot::PropertySlot, proposal)
    value = check_proposal(slot, proposal)
    isnothing(slot.polarity) && return value
    iszero(value) && return zero(value)
    return slot.polarity == -1 ? -value : value
end

function _propose_property!(runtime, endpoint, ticket, slots)
    command = ticket.command
    slot = only(s for s in slots if s.graph == command.graph && s.property == command.inlet)
    function check()
        check_parameter_ticket(runtime, endpoint, ticket)
        if command.controller !== nothing
            with_thread_loop_lock(endpoint.loop) do _
                parameter_controller(endpoint.registry, command.controller)
            end
        end
        return nothing
    end
    check()
    value = Base.invokelatest(something(slot.worker).solve, command.recipe, check)
    check_proposal(slot, value)
    with_thread_loop_lock(endpoint.loop) do _
        check_parameter_ticket(runtime, endpoint, ticket)
        command.controller === nothing || parameter_controller(endpoint.registry, command.controller)
        _completion!(endpoint, ticket, nothing, Int32(0), ""; proposal = value)
    end
    return nothing
end

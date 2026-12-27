"""
    SRTCWorker(solve, write!; shutdown = () -> nothing)

Bind one slow calibration producer to a parameter port. The parameter owner
calls `solve(recipe, check)` before borrowing storage, then
`write!(storage, format, solution, check)` outside the PipeWire loop lock.
Write every element in the declared physical order and return `true` to
submit. Row-major physical axes are reversed. Never retain the borrowed
array. Return `false` or throw to discard the update. Call `check()` between
bounded steps to observe revocation and deadline expiry. Neither callback
runs on the frame path. Calls are serialized. `shutdown()` releases owned
resources once on exit, including after partial startup.
"""
struct SRTCWorker{S,W,C}
    solve::S
    write!::W
    shutdown::C
end
SRTCWorker(solve, write!; shutdown = () -> nothing) = SRTCWorker(solve, write!, shutdown)

"""
    SRTCRequest(graph, inlet, recipe, previous; property = false)

Request a declared worker recipe if the last submitted sequence equals
`previous` (zero initially). A completion confirms queueing only. Check the
graph's active generation separately. For a scalar proposal use `property = true`,
the qualified property name and its active generation. Only MediaSession
can apply the proposal. Never replay an unknown outcome.
"""
struct SRTCRequest
    graph::String
    inlet::String
    recipe::String
    previous::Int64
    controller::Union{Nothing,Envelope.ControllerIdentity}
    property::Bool
    function SRTCRequest(
        graph, inlet, recipe, previous::Integer, controller = nothing; property::Bool = false,
    )
        !(previous isa Bool) && 0 <= previous < typemax(Int64) ||
            throw(ArgumentError("invalid previous sequence"))
        return new(_string(graph; maximum = 16 * 1024), _string(inlet; maximum = 16 * 1024),
            _string(recipe; maximum = 128), previous, controller, property)
    end
end

const SRTC_OPERATION = Runner.SRTC_OPERATION
Client.operation_id(::Profile, request::SRTCRequest) =
    request.property ? Runner.SRTC_PROPERTY_OPERATION : SRTC_OPERATION
parameter_address(request::SRTCRequest) = (request.graph, request.inlet)

function Client.encode_request(::Profile, header::Envelope.RequestHeader, request::SRTCRequest)
    header.operation == Client.operation_id(PROFILE, request) ||
        throw(ArgumentError("wrong SRTC operation"))
    command = Runner.RunnerCommand(request.property ? :srtc_property : :srtc,
        request.graph, request.inlet, request.recipe, request.previous)
    request.controller === nothing && return Runner.encode_request(header, command)
    return _forward_request(header, command, request.controller)
end

mutable struct SRTCSlot
    provider::Symbol
    settings::Dict{String,Any}
    worker::Union{Nothing,SRTCWorker}
    pool::UInt64
    negotiated::Bool
end

# Only a cold application declaration can select a provider package.
function srtc_declaration(value)
    value isa AbstractDict && haskey(value, "provider") &&
        keys(value) ⊆ ("provider", "settings") || throw(ArgumentError("invalid SRTC declaration"))
    provider = _string(value["provider"]; maximum = 128)
    occursin(r"^[A-Za-z][A-Za-z0-9_]*$", provider) || throw(ArgumentError("invalid SRTC provider"))
    settings = get(value, "settings", Dict{String,Any}())
    settings isa AbstractDict || throw(ArgumentError("SRTC settings must be an object"))
    return Dict("provider" => provider, "settings" => Dict{String,Any}(settings))
end

function _srtc_slot(row)
    haskey(row, "srtc") || return nothing
    haskey(row, "initial_artifact") && throw(ArgumentError("SRTC source cannot preload a file"))
    spec = srtc_declaration(row["srtc"])
    return SRTCSlot(Symbol(spec["provider"]), spec["settings"], nothing, 0, false)
end

function _start_worker!(source, slot::SRTCSlot, check)
    check()
    provider = Base.require(Main, slot.provider)
    check()
    contract = (; source.node_name, source.graph, source.inlet, source.format, source.schema)
    slot.worker = Base.invokelatest(getproperty(provider, :build_srtc_worker),
        contract, slot.settings, check)::SRTCWorker
    check()
    return nothing
end

function _stop_worker!(slot)
    worker = slot.worker
    slot.worker = nothing
    worker === nothing || Base.invokelatest(worker.shutdown)
    return nothing
end

function _write_srtc!(worker, mapping, format, solution, check)
    shape = Int.(format.shape)
    dims = format.layout == NdArray.ROW_MAJOR ? reverse(shape) : shape
    GC.@preserve mapping begin
        address = pointer(PipeWireAO.bytes(mapping))
        UInt(address) % Base.datatype_alignment(Float32) == 0 ||
            throw(ArgumentError("unaligned SRTC loan"))
        storage = unsafe_wrap(Array, Ptr{Float32}(address), dims; own = false)
        worker.write!(storage, format, solution, check) === true ||
            throw(ArgumentError("SRTC update cancelled"))
        all(isfinite, storage) || throw(ArgumentError("nonfinite SRTC output"))
    end
    return nothing
end

function _worker_current(source, slot, pool, previous)
    source.failure === nothing || throw(source.failure)
    slot.negotiated && slot.pool == pool || throw(ArgumentError("SRTC buffer pool changed"))
    source.phase == IDLE && source.sequence == previous ||
        throw(ArgumentError("stale SRTC sequence or busy publisher"))
end

# The service has one applying ticket. Never put a worker through PENDING.
# Native process callbacks must not queue a partially filled loan.
function _compute_parameter!(runtime, endpoint, active, source, request::SRTCRequest)
    slot = source.srtc
    slot === nothing && throw(ArgumentError("parameter has no SRTC worker"))
    worker = something(slot.worker)
    stream = something(source.stream)
    check() = check_parameter_ticket(runtime, endpoint, active)
    check()
    pool = with_thread_loop_lock(endpoint.loop) do _
        request.controller === nothing || parameter_controller(endpoint.registry, request.controller)
        source.revoked = nothing
        _worker_current(source, slot, slot.pool, request.previous)
        slot.pool
    end
    solution = Base.invokelatest(worker.solve, request.recipe, check)
    extent = payload_size(source.format)
    # Withdrawal invalidates the native handle. Never reuse its wrapper.
    buffer = StreamBuffer()
    mapping = with_thread_loop_lock(endpoint.loop) do _
        check()
        _worker_current(source, slot, pool, request.previous)
        dequeue_buffer!(buffer, stream) || throw(ArgumentError("no SRTC buffer available"))
        try
            data = buffer_data(buffer)
            data_type(data) == SPA.DATA_MEM_FD && capacity(data) >= extent &&
                chunk_info(data).flags == 0 || throw(ArgumentError("invalid SRTC buffer"))
            map_data(data; writable = true)
        catch
            return_buffer!(buffer, stream)
            rethrow()
        end
    end
    queued = false
    try
        try
            Base.invokelatest(_write_srtc!, worker, mapping, source.format, solution, check)
        finally
            close(mapping)
        end
        with_thread_loop_lock(endpoint.loop) do _
            _worker_current(source, slot, pool, request.previous)
            sequence = request.previous + 1
            set_chunk!(buffer_data(buffer); offset = 0, size = extent, stride = source.stride)
            set_buffer_size!(buffer, extent ÷ sizeof(Float32))
            set_buffer_header!(buffer, BufferHeader(0, 0, 0, 0, UInt64(sequence)))
            source.publication = Publication(endpoint, active)
            _publication_valid!(source) || throw(something(source.revoked))
            queue_buffer!(buffer, stream)
            queued = true
            source.sequence = sequence
            source.phase = SUBMITTED
        end
    finally
        if !queued
            with_thread_loop_lock(endpoint.loop) do _
                source.publication = nothing
                # An unlinked pool has already reclaimed its native handles.
                slot.pool == pool && return_buffer!(buffer, stream)
            end
        end
    end
    return source
end

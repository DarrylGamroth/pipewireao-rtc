"""Exact typed request and reply profile for the cold native RTC runner."""
module RunnerCodec

using PipeWireAO
using ..ControlCodec
import ..ControlCodec: _struct, _fields, _arity, _scalar, _id, _long, _bool

export RunnerCommand,
    RunnerScalar,
    ParameterNdArray,
    ParameterStream,
    RunnerResult,
    RunnerError,
    Completion,
    Rejection,
    Lifecycle,
    Outcome,
    GroupState,
    operation_id,
    encode_request,
    decode_completion,
    decode_rejection

public RecoveryClose

const SPA = PipeWireAO.SPA
const Envelope = ControlCodec
const Pod = PipeWireAO.Pod
const MAX_PROPERTIES = 42
const DEFAULT_PARAMETER_BYTES = 512 * 1024 * 1024

# Cold admission only. Each process enforces its own ceiling before allocating.
function _byte_limit(key, default)
    value = get(ENV, key, nothing)
    value === nothing && return default
    limit = tryparse(Int64, value)
    limit !== nothing && 0 < limit <= typemax(Int) ||
        throw(ArgumentError("invalid byte limit for $key"))
    return Int(limit)
end

_parameter_limit() = _byte_limit("PIPEWIREAO_RTC_PARAMETER_BYTES", DEFAULT_PARAMETER_BYTES)

function _parameter_bytes(shape, limit = _parameter_limit())
    bytes = sizeof(Float32)
    for axis in shape
        axis > 0 || throw(ArgumentError("zero parameter dimension"))
        bytes <= limit ÷ Int(axis) ||
            throw(ArgumentError("parameter extent exceeds $limit bytes"))
        bytes *= Int(axis)
    end
    return bytes
end
const PARAMETER_NDARRAY_OPERATION = Envelope.PARAMETER_NDARRAY_OPERATION
const SRTC_OPERATION = UInt32(18)
const SRTC_PROPERTY_OPERATION = UInt32(19)
# The parameter owner forward appends one SPA Struct with the original
# controller's Id and two Long Pods, each padded to 16 bytes.
const MAX_PARAMETER_NDARRAY_REQUEST_BYTES = Envelope._MAX_REQUEST - (8 + 3 * 16)
const MAX_ROWS = (64 * 1024) ÷ 40
const OPERATIONS = (
    :quit,
    :groups,
    :status,
    :properties,
    :property_generation,
    :parameter_generation,
    :stop_group,
    :start_group,
    :session_stop,
    :session_start,
    :source_ended,
    :reset,
    :properties_set,
    :parameter,
)

@enum Lifecycle::UInt32 Offline = 1 Configuring = 2 Ready = 3 Running = 4 Fault = 5
@enum Outcome::UInt32 Accepted = 1 Observed = 2 Requested = 3 Completed = 4 Active = 5 Submitted =
    6
@enum GroupState::UInt32 Stopped = 1 GroupRunning = 2

"""A scalar's SPA tag and exact bits. Float values use UInt32/UInt64 bits."""
struct RunnerScalar{T<:Union{Bool,Int32,Int64,UInt32,UInt64,String}}
    kind::Symbol
    value::T
    function RunnerScalar(kind::Symbol, value)
        _check_scalar_kind(kind, value)
        new{typeof(value)}(kind, value)
    end
end
_check_scalar_kind(kind, value) = throw(ArgumentError("invalid runner scalar kind/value"))
_check_scalar_kind(kind, value::Bool) =
    kind === :bool || throw(ArgumentError("invalid runner scalar kind/value"))
_check_scalar_kind(kind, value::Int32) =
    kind === :int || throw(ArgumentError("invalid runner scalar kind/value"))
_check_scalar_kind(kind, value::Int64) =
    kind === :long || throw(ArgumentError("invalid runner scalar kind/value"))
_check_scalar_kind(kind, value::UInt32) =
    kind in (:float, :id) || throw(ArgumentError("invalid runner scalar kind/value"))
_check_scalar_kind(kind, value::UInt64) =
    kind === :double || throw(ArgumentError("invalid runner scalar kind/value"))
function _check_scalar_kind(kind, value::String)
    kind === :string || throw(ArgumentError("invalid runner scalar kind/value"))
    _string_check(value; empty = true)
    return nothing
end

"""
    RecoveryClose(owner_instance, request_token, recovery_generation, release_generation, controllers)

Bind a recovery close to the graph owner, request token, scientific recovery
generation and adopted release property generation. Supply every controller
as a name => generation pair in graph order, including unselected controllers.
The precondition belongs to the session request, never to the graph's Props.
"""
struct RecoveryClose{N}
    owner_instance::Int64
    request_token::Int64
    recovery_generation::Int64
    release_generation::Int64
    controllers::NTuple{N,Pair{String,Int64}}

    function RecoveryClose(
        owner::Int64, request::Int64, recovery::Int64, release::Int64,
        controllers::NTuple{N,Pair{String,Int64}},
    ) where {N}
        min(owner, request, recovery, release) > 0 ||
            throw(ArgumentError("invalid recovery close identity or generation"))
        1 <= N <= 16 && allunique(first, controllers) ||
            throw(ArgumentError("invalid recovery close controller scope"))
        for (name, generation) in controllers
            occursin(r"\A[A-Za-z0-9_.-]+\z", name) && generation >= 0 ||
                throw(ArgumentError("invalid recovery close controller or generation"))
        end
        return new{N}(owner, request, recovery, release, controllers)
    end
end

"""Exact PipeWire output node and port incarnations for one ndarray payload."""
struct ParameterStream
    node::UInt32
    node_serial::UInt64
    port::UInt32
    port_serial::UInt64
    function ParameterStream(node::UInt32, node_serial::UInt64, port::UInt32, port_serial::UInt64)
        node != 0 && node != typemax(UInt32) && node_serial != 0 &&
            port != 0 && port != typemax(UInt32) && port_serial != 0 ||
            throw(ArgumentError("parameter output node/port identities must be assigned"))
        new(node, node_serial, port, port_serial)
    end
end

# Keep the validated metadata and its owned data behind one reference. Native
# RTC effects can then retain a parameter of any rank in a fixed-size ticket.
struct ParameterContents{N,T<:Union{Vector{Float32},ParameterStream}}
    format::NdArrayFormat{N}
    schema::Union{Nothing,String}
    data::T
    function ParameterContents(
        format::NdArrayFormat{N}, schema::Union{Nothing,String}, data::T
    ) where {N,T<:Union{Vector{Float32},ParameterStream}}
        format.element_type == NdArray.F32_LE && format.rate === nothing ||
            throw(ArgumentError("parameter ndarray requires sparse F32_LE format"))
        _parameter_bytes(format.shape)
        schema == "" && (schema = nothing)
        schema === nothing || _string_check(schema; limit = 16 * 1024)
        _validate_parameter_data(format, data)
        new{N,T}(format, schema, data)
    end
end

"""Declared packed parameter format and bounded inline or streamed payload."""
struct ParameterNdArray{N,T<:Union{Vector{Float32},ParameterStream}}
    contents::ParameterContents

    ParameterNdArray(p::ParameterContents{N,T}) where {N,T} = new{N,T}(p)
end
ParameterNdArray(format::NdArrayFormat, schema, data) =
    ParameterNdArray(ParameterContents(format, schema, data))

@inline function Base.getproperty(p::ParameterNdArray{N,T}, name::Symbol) where {N,T}
    return getproperty(getfield(p, :contents)::ParameterContents{N,T}, name)
end
Base.propertynames(::ParameterNdArray, private::Bool = false) = (:format, :schema, :data)

_validate_parameter_data(_, ::ParameterStream) = nothing
function _validate_parameter_data(format, data::Vector{Float32})
    length(data) == element_count(format) && all(isfinite, data) ||
        throw(ArgumentError("parameter ndarray data does not match its finite extent"))
    return nothing
end

"""Closed runner operation with typed tuple arguments; encoding checks exact arity."""
struct RunnerCommand{O,T<:Tuple}
    args::T
end
function RunnerCommand(operation::Symbol, args...)
    operation in OPERATIONS || operation in (:parameter_ndarray, :srtc, :srtc_property) ||
        throw(ArgumentError("unknown runner operation"))
    return RunnerCommand{operation,typeof(args)}(args)
end

const StatusDetails = @NamedTuple begin
    running::Bool
    owned_nodes::UInt64
    owned_links::UInt64
    discarded_buffers::UInt64
    discarded_by_sink::Dict{String,UInt64}
end

struct RunnerResult{O,T<:NamedTuple}
    outcome::Outcome
    details::T
end
struct RunnerError
    field::String
    message::String
end
struct Completion
    header::ReplyHeader
    lifecycle::Lifecycle
    result::Union{Nothing,RunnerResult}
    error::Union{Nothing,RunnerError}
end
struct Rejection
    header::ReplyHeader
    lifecycle::Lifecycle
    error::RunnerError
end

_op(::RunnerCommand{O}) where {O} = UInt32(findfirst(==(O), OPERATIONS)::Int)
_op(::RunnerCommand{:parameter_ndarray}) = PARAMETER_NDARRAY_OPERATION
_op(::RunnerCommand{:srtc}) = SRTC_OPERATION
_op(::RunnerCommand{:srtc_property}) = SRTC_PROPERTY_OPERATION
function _operation(id)
    id == SRTC_PROPERTY_OPERATION && return :srtc_property
    id == SRTC_OPERATION && return :srtc
    id == PARAMETER_NDARRAY_OPERATION && return :parameter_ndarray
    1 <= id <= length(OPERATIONS) || throw(ArgumentError("unknown runner operation"))
    return OPERATIONS[Int(id)]
end
"""
    operation_id(command)

Return the native operation identifier for a runner command.
"""
operation_id(command::RunnerCommand) = _op(command)
_pod(x) = Pod(x)
function _string(pod)
    PipeWireAO.pod_type(pod) == SPA.POD_STRING ||
        throw(ArgumentError("expected String POD"))
    value = PipeWireAO.pod_value(String, pod)
    _string_check(value; empty = true)
    return value
end
function _string_check(value::AbstractString; empty::Bool = false, limit::Int = 64 * 1024)
    (empty || !isempty(value)) &&
    ncodeunits(value) <= limit &&
    !occursin('\0', value) &&
    isvalid(value) || throw(ArgumentError("invalid runner string or name"))
    return String(value)
end
_name(pod) = _string_check(_string(pod))
function _rows(pod)
    rows = _fields(pod)
    length(rows) <= MAX_ROWS || throw(ArgumentError("runner catalog cannot fit reply"))
    return rows
end
function _unique_rows(parse, ::Type{T}, rows) where {T}
    output = Dict{String,T}()
    for row in rows
        key, value = parse(row)
        haskey(output, key) && throw(ArgumentError("duplicate runner catalog name"))
        output[key] = value
    end
    return output
end
_lifecycle(pod) =
    try
        Lifecycle(_id(pod))
    catch
        throw(ArgumentError("unknown lifecycle Id"))
    end
_outcome(pod) =
    try
        Outcome(_id(pod))
    catch
        throw(ArgumentError("unknown outcome Id"))
    end
_group(pod) =
    try
        GroupState(_id(pod))
    catch
        throw(ArgumentError("unknown group Id"))
    end
function _optional_long(pod)
    _is_none(pod) && return nothing
    return _long(pod)
end
function _optional_group(pod)
    _is_none(pod) && return nothing
    return _group(pod)
end
function _is_none(pod)
    PipeWireAO.pod_type(pod) == SPA.POD_NONE || return false
    sizeof(pod) == 8 || throw(ArgumentError("wrong None POD width"))
    return true
end
function _scalar_value(pod; finite::Bool)
    kind = PipeWireAO.pod_type(pod)
    scalar = if kind == SPA.POD_BOOL
        RunnerScalar(:bool, _bool(pod))
    elseif kind == SPA.POD_INT
        RunnerScalar(:int, _scalar(pod, SPA.POD_INT, Int32))
    elseif kind == SPA.POD_LONG
        RunnerScalar(:long, _long(pod))
    elseif kind == SPA.POD_FLOAT
        RunnerScalar(:float, reinterpret(UInt32, _scalar(pod, SPA.POD_FLOAT, Float32)))
    elseif kind == SPA.POD_DOUBLE
        RunnerScalar(:double, reinterpret(UInt64, _scalar(pod, SPA.POD_DOUBLE, Float64)))
    elseif kind == SPA.POD_ID
        RunnerScalar(:id, _id(pod))
    elseif kind == SPA.POD_STRING
        RunnerScalar(:string, _string(pod))
    else
        throw(ArgumentError("property must be a native scalar"))
    end
    if finite && scalar.kind === :float
        isfinite(reinterpret(Float32, scalar.value::UInt32)) ||
            throw(ArgumentError("nonfinite property request"))
    elseif finite && scalar.kind === :double
        isfinite(reinterpret(Float64, scalar.value::UInt64)) ||
            throw(ArgumentError("nonfinite property request"))
    end
    return scalar
end
function _scalar_pod(value::RunnerScalar; finite::Bool)
    k, v = value.kind, value.value
    if k === :float
        f = reinterpret(Float32, v::UInt32)
        finite && !isfinite(f) && throw(ArgumentError("nonfinite property request"))
        return _pod(f)
    elseif k === :double
        f = reinterpret(Float64, v::UInt64)
        finite && !isfinite(f) && throw(ArgumentError("nonfinite property request"))
        return _pod(f)
    elseif k === :id
        return _pod(SPA.Id(v::UInt32))
    elseif k === :string
        return _pod(
            _string_check(v::String; empty = true, limit = finite ? 16 * 1024 : 64 * 1024)
        )
    end
    return _pod(v)
end
_parameter_shape(shape) = throw(ArgumentError("parameter shape must be UInt32 dimensions"))
function _parameter_shape(shape::AbstractVector{UInt32})
    0 < length(shape) <= 4096 || throw(ArgumentError("invalid parameter rank"))
    _parameter_bytes(shape)
    return shape
end

# Vectors and matrices cover mirror offsets and calibration parameters.
const PARAMETER_NDARRAY_PRECOMPILE_RANKS = (1, 2)

# Small representatives of both op17 payload types. Cold preparation uses
# these codecs without opening a command endpoint or publishing a parameter.
function parameter_ndarray_workload(rank::Int)
    format = NdArrayFormat(NdArray.F32_LE, ntuple(_ -> 1, rank); layout = NdArray.ROW_MAJOR)
    stream = ParameterStream(UInt32(3), UInt64(4), UInt32(5), UInt64(6))
    schemas = (nothing, "pipewireao/precompile-parameter/1")
    return (ParameterNdArray(format, schema, data) for data in (Float32[0], stream) for schema in schemas)
end

function _parameter_format(pod::Pod)
    PipeWireAO.pod_type(pod) == SPA.POD_OBJECT ||
        throw(ArgumentError("expected parameter ndarray SPA Format"))
    object = PipeWireAO.pod_value(SPA.Object, pod)
    object.type == PipeWireAO.LibPipeWire.SPA_TYPE_OBJECT_Format &&
        object.id == SPA.PARAM_FORMAT || throw(ArgumentError("expected parameter ndarray SPA Format"))
    required = (
        SPA.FORMAT_MEDIA_TYPE, SPA.FORMAT_MEDIA_SUBTYPE, SPA.FORMAT_NDARRAY_ELEMENT_TYPE,
        SPA.FORMAT_NDARRAY_LAYOUT, SPA.FORMAT_NDARRAY_SHAPE,
    )
    keys = map(property -> property.key, object.properties)
    all(in(keys), required) && all(in((required..., SPA.FORMAT_NDARRAY_SCHEMA)), keys) &&
        allunique(keys) ||
        throw(ArgumentError("unexpected or duplicate parameter ndarray format field"))
    return NdArrayFormat(pod; require_fixed = true), ndarray_schema(pod)
end

function _parameter_payload(pod::Pod)
    if PipeWireAO.pod_type(pod) == SPA.POD_ARRAY
        return PipeWireAO.pod_value(SPA.Array{Float32}, pod).values
    end
    fields = _arity(_fields(pod), 4)
    return ParameterStream(
        _id(fields[1]), reinterpret(UInt64, _long(fields[2])),
        _id(fields[3]), reinterpret(UInt64, _long(fields[4])),
    )
end

_parameter_payload_pod(data::Vector{Float32}) = _pod(SPA.Array(data))
function _parameter_payload_pod(data::ParameterStream)
    return _pod(_struct(
        _pod(SPA.Id(data.node)), _pod(reinterpret(Int64, data.node_serial)),
        _pod(SPA.Id(data.port)), _pod(reinterpret(Int64, data.port_serial)),
    ))
end

# Inspect borrowed command fields before creating any variable-size PODs. The
# empty common envelope already includes the eight-byte payload Struct header;
# every additional child is padded to eight bytes by SPA.
function _checked_add(total::Int, amount::Int, limit::Int)
    0 <= amount <= limit - total || throw(ArgumentError("runner request exceeds 16 KiB"))
    return total + amount
end
_pod_size(body::Int) = (body + 15) & -8
_string_size(value; empty::Bool = false) =
    throw(ArgumentError("runner field must be a String"))
function _string_size(value::AbstractString; empty::Bool = false)
    (empty || !isempty(value)) &&
    ncodeunits(value) <= 16 * 1024 &&
    !occursin('\0', value) &&
    isvalid(value) || throw(ArgumentError("invalid runner string or name"))
    return _pod_size(ncodeunits(value) + 1)
end
_scalar_size(value) = throw(ArgumentError("property must be RunnerScalar"))
function _scalar_size(value::RunnerScalar)
    if value.kind === :string
        return _string_size(value.value; empty = true)
    elseif value.kind === :float
        isfinite(reinterpret(Float32, value.value::UInt32)) ||
            throw(ArgumentError("nonfinite property request"))
    elseif value.kind === :double
        isfinite(reinterpret(Float64, value.value::UInt64)) ||
            throw(ArgumentError("nonfinite property request"))
    end
    return 16
end
_check_properties(properties) =
    throw(ArgumentError("properties must be a typed String=>RunnerScalar dictionary"))
_check_properties(properties::AbstractDict{String,<:RunnerScalar}) = nothing
# Operation 13 has an exact two-field form for ordinary writes. A recovery
# close appends one mandatory Struct. Older two-field decoders reject it.
function _close_size(close::RecoveryClose)
    total = 4 * _pod_size(sizeof(Int64))
    for (name, _) in close.controllers
        row = _pod_size(_string_size(name) + _pod_size(sizeof(Int64)))
        total = _checked_add(total, row, 16 * 1024)
    end
    return _pod_size(total)
end

function _close_pod(close::RecoveryClose)
    rows = map(close.controllers) do (name, generation)
        _pod(_struct(_pod(name), _pod(generation)))
    end
    return _pod(_struct(
        _pod(close.owner_instance), _pod(close.request_token),
        _pod(close.recovery_generation), _pod(close.release_generation),
        rows...,
    ))
end

function _decode_close(pod)
    fields = _fields(pod)
    1 <= length(fields) - 4 <= 16 || throw(ArgumentError("invalid recovery close size"))
    controllers = ntuple(length(fields) - 4) do index
        name, generation = _arity(_fields(fields[4 + index]), 2)
        _name(name) => _long(generation)
    end
    return RecoveryClose(
        _long(fields[1]), _long(fields[2]), _long(fields[3]), _long(fields[4]), controllers
    )
end

function _check_close(graph, properties, close)
    close isa RecoveryClose && graph ∉ ("@session", "@source") ||
        throw(ArgumentError("expected a recovery close on a graph"))
    for (name, value) in properties
        value.kind === :bool && value.value &&
        any(pair -> name == first(pair) * ":closed", close.controllers) ||
            throw(ArgumentError("recovery close requires only scoped close requests"))
    end
    return close
end

function _preflight_request(command::RunnerCommand{O}, base::Int) where {O}
    args = command.args
    total = base
    if O in (:quit, :groups, :status, :session_stop, :session_start, :source_ended, :reset)
        _arity(args, 0)
    elseif O in (:properties, :stop_group, :start_group)
        _arity(args, 1)
        total = _checked_add(total, _string_size(args[1]), 16 * 1024)
    elseif O in (:property_generation, :parameter_generation)
        _arity(args, 2)
        for value in args
            total = _checked_add(total, _string_size(value), 16 * 1024)
        end
    elseif O === :properties_set
        length(args) in (2, 3) || throw(ArgumentError("invalid property request arity"))
        graph, properties = args
        total = _checked_add(total, _string_size(graph), 16 * 1024)
        _check_properties(properties)
        1 <= length(properties) <= MAX_PROPERTIES ||
            throw(ArgumentError("invalid property count"))
        rows = 0
        for (name, value) in properties
            row = _pod_size(
                _checked_add(_string_size(name), _scalar_size(value), 16 * 1024)
            )
            rows = _checked_add(rows, row, 16 * 1024)
        end
        total = _checked_add(total, _pod_size(rows), 16 * 1024)
        if length(args) == 3
            close = _check_close(graph, properties, args[3])
            total = _checked_add(total, _close_size(close), 16 * 1024)
        end
    elseif O in (:srtc, :srtc_property)
        _arity(args, 4)
        # Reserve the original controller identity for MediaSession forwarding.
        total = _checked_add(total, _pod_size(3 * 16), 16 * 1024)
        for value in args[1:3]
            total = _checked_add(total, _string_size(value), 16 * 1024)
        end
        total = _checked_add(total, _pod_size(sizeof(Int64)), 16 * 1024)
    elseif O === :parameter_ndarray
        _arity(args, 3)
        graph, inlet, parameter = args
        parameter isa ParameterNdArray || throw(ArgumentError("expected a parameter ndarray"))
        limit = MAX_PARAMETER_NDARRAY_REQUEST_BYTES
        total = _checked_add(total, _string_size(graph), limit)
        total = _checked_add(total, _string_size(inlet), limit)
        if parameter.data isa Vector{Float32}
            length(parameter.data) <= limit ÷ sizeof(Float32) ||
                throw(ArgumentError("inline parameter exceeds its request byte limit"))
            _validate_parameter_data(parameter.format, parameter.data)
            total = _checked_add(total, _pod_size(8 + sizeof(parameter.data)), limit)
        else
            total = _checked_add(total, _pod_size(64), limit)
        end
        format = ndarray_format(parameter.format; id = SPA.PARAM_FORMAT, schema = parameter.schema)
        total = _checked_add(total, (sizeof(format) + 7) & -8, limit)
    elseif O === :parameter
        _arity(args, 6)
        graph, parameter, element_type, shape, schema, path = args
        element_type == "F32_LE" ||
            throw(ArgumentError("unsupported parameter element type"))
        _parameter_shape(shape)
        length(shape) <= (16 * 1024) ÷ 4 ||
            throw(ArgumentError("parameter rank exceeds request"))
        array_bytes = _pod_size(8 + 4 * length(shape))
        total = _checked_add(total, array_bytes, 16 * 1024)
        for (value, empty) in (
            (graph, false),
            (parameter, false),
            (element_type, true),
            (schema, true),
            (path, false),
        )
            total = _checked_add(total, _string_size(value; empty), 16 * 1024)
        end
    else
        throw(ArgumentError("unknown runner operation"))
    end
    return total
end
function _request_fields(::RunnerCommand{O}, args) where {O}
    if O in (:quit, :groups, :status, :session_stop, :session_start, :source_ended, :reset)
        _arity(args, 0)
        return _struct()
    elseif O in (:properties, :stop_group, :start_group)
        _arity(args, 1)
        return _struct(_pod(_string_check(args[1]; limit = 16 * 1024)))
    elseif O in (:property_generation, :parameter_generation)
        _arity(args, 2)
        return _struct(
            _pod(_string_check(args[1]; limit = 16 * 1024)),
            _pod(_string_check(args[2]; limit = 16 * 1024)),
        )
    elseif O === :properties_set
        length(args) in (2, 3) || throw(ArgumentError("invalid property request arity"))
        graph, properties = args
        _string_check(graph; limit = 16 * 1024)
        _check_properties(properties)
        1 <= length(properties) <= MAX_PROPERTIES ||
            throw(ArgumentError("invalid property count"))
        rows = Pod[]
        for name in sort!(collect(keys(properties)))
            push!(
                rows,
                _pod(
                    _struct(
                        _pod(_string_check(name; limit = 16 * 1024)),
                        _scalar_pod(properties[name]; finite = true),
                    ),
                ),
            )
        end
        fields = (_pod(String(graph)), _pod(_struct(rows)))
        return length(args) == 2 ? _struct(fields...) : _struct(fields..., _close_pod(args[3]))
    elseif O in (:srtc, :srtc_property)
        graph, inlet, recipe, previous = args
        previous isa Int64 && 0 <= previous < typemax(Int64) ||
            throw(ArgumentError("invalid previous SRTC sequence"))
        return _struct(_pod(_string_check(graph)), _pod(_string_check(inlet)),
            _pod(_string_check(recipe; limit = 128)), _pod(previous))
    elseif O === :parameter_ndarray
        graph, inlet, parameter = args
        return _struct(
            _pod(String(graph)), _pod(String(inlet)),
            ndarray_format(parameter.format; id = SPA.PARAM_FORMAT, schema = parameter.schema),
            _parameter_payload_pod(parameter.data),
        )
    elseif O === :parameter
        _arity(args, 6)
        graph, parameter, element_type, shape, schema, path = args
        _string_check(graph; limit = 16 * 1024)
        _string_check(parameter; limit = 16 * 1024)
        _string_check(path; limit = 16 * 1024)
        _string_check(element_type; empty = true, limit = 16 * 1024)
        _string_check(schema; empty = true, limit = 16 * 1024)
        element_type == "F32_LE" ||
            throw(ArgumentError("unsupported parameter element type"))
        _parameter_shape(shape)
        return _struct(
            _pod(String(graph)),
            _pod(String(parameter)),
            _pod(String(element_type)),
            _pod(SPA.Array(SPA.Id.(shape))),
            _pod(String(schema)),
            _pod(String(path)),
        )
    end
    throw(ArgumentError("unknown runner operation"))
end

"""
    encode_request(header, command)

Encode one exact runner command under the common 16 KiB request envelope.
"""
function encode_request(header::RequestHeader, command::RunnerCommand)
    header.operation == _op(command) ||
        throw(ArgumentError("header/command operation mismatch"))
    base = sizeof(Envelope.encode_request(header, _struct()))
    _preflight_request(command, base)
    return Envelope.encode_request(header, _request_fields(command, command.args))
end

"Decode the closed runner request schema without preparing artifacts or applying effects."
function decode_request(header::RequestHeader, payload::SPA.Struct)
    op = Int(header.operation)
    operation = _operation(op)
    f = payload.values
    command = if op in (1, 2, 3, 9, 10, 11, 12)
        _arity(f, 0)
        RunnerCommand(operation)
    elseif op in (4, 7, 8)
        _arity(f, 1)
        RunnerCommand(operation, _name(f[1]))
    elseif op in (5, 6)
        _arity(f, 2)
        RunnerCommand(operation, _name(f[1]), _name(f[2]))
    elseif op == 13
        length(f) in (2, 3) || throw(ArgumentError("invalid property request arity"))
        rows = _fields(f[2])
        1 <= length(rows) <= MAX_PROPERTIES ||
            throw(ArgumentError("invalid property count"))
        properties = Dict{String,RunnerScalar}()
        for row in rows
            r = _arity(_fields(row), 2)
            name = _name(r[1])
            haskey(properties, name) && throw(ArgumentError("duplicate property name"))
            properties[name] = _scalar_value(r[2]; finite = true)
        end
        graph = _name(f[1])
        if length(f) == 2
            RunnerCommand(operation, graph, properties)
        else
            RunnerCommand(operation, graph, properties, _decode_close(f[3]))
        end
    elseif op in (SRTC_OPERATION, SRTC_PROPERTY_OPERATION)
        _arity(f, 4)
        RunnerCommand(operation, _name(f[1]), _name(f[2]), _name(f[3]), _long(f[4]))
    elseif op == PARAMETER_NDARRAY_OPERATION
        _arity(f, 4)
        format, schema = _parameter_format(f[3])
        RunnerCommand(
            operation, _name(f[1]), _name(f[2]),
            ParameterNdArray(format, schema, _parameter_payload(f[4])),
        )
    else
        _arity(f, 6)
        PipeWireAO.pod_type(f[4]) == SPA.POD_ARRAY ||
            throw(ArgumentError("expected dimension Array"))
        array = PipeWireAO.pod_value(SPA.Array{SPA.Id}, f[4])
        shape = UInt32[x.value for x in array.values]
        RunnerCommand(
            operation,
            _name(f[1]),
            _name(f[2]),
            _string(f[3]),
            shape,
            _string(f[5]),
            _name(f[6]),
        )
    end
    # Share the request bounds, exact scalar and parameter checks with encoding.
    _preflight_request(command, sizeof(Envelope.encode_request(header, _struct())))
    _request_fields(command, command.args)
    return command
end
function decode_request(input::Union{Pod,AbstractVector{UInt8}})
    header, payload = Envelope.decode_request(input)
    return header, decode_request(header, payload)
end

function _generation_pair(row)
    fields = _arity(_fields(row), 2)
    return (_long(fields[1]), _long(fields[2]))
end
function _result(operation::UInt32, outcome::Outcome, details::NamedTuple)
    symbol = _operation(operation)
    return RunnerResult{symbol,typeof(details)}(outcome, details)
end
function _decode_details(operation::UInt32, fields, state::Lifecycle)
    _operation(operation)
    if operation == 1
        _arity(fields, 1)
        _bool(fields[1]) === true || throw(ArgumentError("quit must be true"))
        return _result(operation, Accepted, (shutdown = true,))
    elseif operation == 2
        _arity(fields, 1)
        groups = _unique_rows(GroupState, _rows(fields[1])) do row
            r = _arity(_fields(row), 2)
            (_name(r[1]), _group(r[2]))
        end
        return _result(operation, Observed, (groups = groups,))
    elseif operation == 3
        _arity(fields, 5)
        sinks = _unique_rows(UInt64, _rows(fields[5])) do row
            r = _arity(_fields(row), 2)
            (_name(r[1]), reinterpret(UInt64, _long(r[2])))
        end
        details = StatusDetails((
            _bool(fields[1]),
            reinterpret(UInt64, _long(fields[2])),
            reinterpret(UInt64, _long(fields[3])),
            reinterpret(UInt64, _long(fields[4])),
            sinks,
        ))
        return _result(operation, Observed, details)
    elseif operation == 4
        _arity(fields, 2)
        properties = _unique_rows(RunnerScalar, _rows(fields[2])) do row
            r = _arity(_fields(row), 2)
            (_name(r[1]), _scalar_value(r[2]; finite = false))
        end
        return _result(
            operation, Observed, (graph = _name(fields[1]), properties = properties)
        )
    elseif operation == 5
        _arity(fields, 4)
        return _result(
            operation,
            Observed,
            (
                graph = _name(fields[1]),
                node = _name(fields[2]),
                requested = _long(fields[3]),
                active = _optional_long(fields[4]),
            ),
        )
    elseif operation == 6
        _arity(fields, 4)
        return _result(
            operation,
            Observed,
            (
                graph = _name(fields[1]),
                node = _name(fields[2]),
                requested = _long(fields[3]),
                active = _long(fields[4]),
            ),
        )
    elseif operation in (7, 8)
        _arity(fields, 3)
        requested = _group(fields[2])
        requested == (operation == 7 ? Stopped : GroupRunning) ||
            throw(ArgumentError("requested group state mismatches operation"))
        return _result(
            operation,
            Requested,
            (
                group = _name(fields[1]),
                requested = requested,
                observed = _optional_group(fields[3]),
            ),
        )
    elseif operation in (9, 10, 11, 12)
        _arity(fields, 1)
        expected = operation == 10 ? Running : Ready
        _lifecycle(fields[1]) == expected == state ||
            throw(ArgumentError("completed lifecycle mismatches operation/header"))
        return _result(operation, Completed, (state = state,))
    elseif operation in (13, SRTC_PROPERTY_OPERATION)
        _arity(fields, 3)
        rows = _rows(fields[2])
        names = Set{String}()
        generations = NamedTuple[]
        for row in rows
            r = _arity(_fields(row), 3)
            name = _name(r[1])
            name in names && throw(ArgumentError("duplicate generation node"))
            push!(names, name)
            requested = _optional_long(r[2])
            active = _optional_long(r[3])
            requested === nothing &&
                active !== nothing &&
                throw(ArgumentError("partial absent generation"))
            push!(generations, (node = name, requested = requested, active = active))
        end
        adopted = _bool(fields[3])
        if operation == SRTC_PROPERTY_OPERATION
            adopted && length(generations) == 1 &&
                something(only(generations).active, 0) > 0 ||
                throw(ArgumentError("SRTC property requires one active generation"))
        end
        if adopted
            state == Running &&
            !isempty(generations) &&
            all(g -> g.requested !== nothing && g.active == g.requested, generations) ||
                throw(ArgumentError("active adoption lacks Running observations"))
        end
        return _result(
            operation,
            adopted ? Active : Submitted,
            (
                graph = _name(fields[1]),
                generations = generations,
                active_adoption_observed = adopted,
            ),
        )
    elseif operation == SRTC_OPERATION
        _arity(fields, 4)
        sequence = _long(fields[3])
        sequence > 0 && !_bool(fields[4]) || throw(ArgumentError("invalid SRTC receipt"))
        return _result(operation, Submitted, (
            graph = _name(fields[1]), parameter = _name(fields[2]), sequence = sequence,
            active_adoption_observed = false,
        ))
    elseif operation in (14, PARAMETER_NDARRAY_OPERATION)
        _arity(fields, 4)
        generation = _is_none(fields[3]) ? nothing : _generation_pair(fields[3])
        _bool(fields[4]) === false ||
            throw(ArgumentError("parameter adoption flag must be false"))
        return _result(
            operation,
            Submitted,
            (
                graph = _name(fields[1]),
                parameter = _name(fields[2]),
                generation = generation,
                active_adoption_observed = false,
            ),
        )
    end
    throw(ArgumentError("unknown runner operation"))
end
function _error(fields)
    _arity(fields, 3)
    return RunnerError(_string(fields[1]), _string(fields[2])), _lifecycle(fields[3])
end

"""
    decode_completion(input)

Decode an exact typed successful or failed runner completion.
"""
function decode_completion(input::Union{Pod,AbstractVector{UInt8}})
    header, payload = Envelope.decode_completion(input; endpoint = :lifecycle)
    header.controller === nothing &&
        throw(ArgumentError("initial sentinel is not a fresh completion"))
    _operation(header.operation)
    fields = _fields(payload)
    if header.result < 0
        error, state = _error(fields)
        return Completion(header, state, nothing, error)
    end
    _arity(fields, 3)
    state = _lifecycle(fields[1])
    outcome = _outcome(fields[2])
    result = _decode_details(header.operation, _fields(fields[3]), state)
    result.outcome == outcome ||
        throw(ArgumentError("runner outcome mismatches operation/details"))
    return Completion(header, state, result, nothing)
end

"""
    decode_rejection(input)

Decode an independent admission rejection, including the zero sentinel.
"""
function decode_rejection(input::Union{Pod,AbstractVector{UInt8}})
    header, payload = Envelope.decode_rejection(input; endpoint = :lifecycle)
    error, state = _error(_fields(payload))
    return Rejection(header, state, error)
end

end # module RunnerCodec

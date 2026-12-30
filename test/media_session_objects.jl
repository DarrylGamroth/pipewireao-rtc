using Test, PipeWireAO, PipeWireAORTC

module MediaSessionObjectsTests
using Test, PipeWireAO
import Clocks
import PipeWireAORTC.MediaSession as S
import PipeWireAORTC.Common
import PipeWireAORTC.MediaSession: Job, Owner, QUIT_OPERATION, WithdrawLinks, submitted!
using PipeWireAORTC.SessionConfiguration: link_order as _link_order, link_prerequisites
import PipeWireAORTC:
    OwnerBootstrapCodec, ControlClient, AcquisitionLifecycleCodec, DeploymentConfiguration,
    ParameterSource, SourceControl
struct ViewerRegistry
    objects::Dict{UInt32,PipeWireAO.Global}
end
PipeWireAO.find_global(registry::ViewerRegistry, id::Integer) = get(registry.objects, id, nothing)

@testset "Initial viewer activation uses receipt time" begin
    selection = ntuple(4) do i
        kind = isodd(i) ? PipeWireAO.NODE_INTERFACE : PipeWireAO.PORT_INTERFACE
        PipeWireAO.Global(i, 0, kind, 3, Dict("object.serial" => string(i + 100)))
    end
    registry = ViewerRegistry(Dict(o.id => o for o in selection))
    stream = selection[3]
    deadline = S.VIEWER_SETUP_NS
    for at in (deadline - 1, deadline, deadline + 1)
        viewer = S.Viewer(stream, deadline, selection, nothing, false, false)
        access = (; viewers = Dict(stream.id => viewer))
        cached = Clocks.CachedNanoClock(at < deadline ? deadline + 1 : deadline - 1)
        session = (; access, registry, clock = cached)
        S.update!(session, S.ViewerChanged(stream.id, 102, true, deadline - 1))
        @test !viewer.active && !viewer.retired
        S.update!(session, S.ViewerChanged(stream.id, 103, true, at))
        @test viewer.active == (at < deadline)
        @test viewer.retired == (at >= deadline)
        S.update!(session, S.ViewerChanged(stream.id, 103, true, deadline + 2))
        @test viewer.active == (at < deadline)
        @test viewer.retired == (at >= deadline)
    end
end

const PolicySPA = PipeWireAO.SPA
const PolicyPod = PipeWireAO.Pod
const SECOND = Int64(1_000_000_000)
const CLOCK = Clocks.SystemNanoClock()
abstract type AbstractEvent end
mutable struct Machine
    losses::Vector{String}
end
required_lost!(machine::Machine, message) = push!(machine.losses, String(message))
stage!(queue::Vector{AbstractEvent}, event::AbstractEvent) =
    (length(queue) < 256 || error("test event queue full"); push!(queue, event); nothing)
struct ParameterReceived <: AbstractEvent
    object::UInt32
    sequence::Cint
    parameter::UInt32
    pod::Union{Nothing,Pod}
end
param_callback(queue, id) =
    (_, sequence, param, index, next, pod) ->
        stage!(queue, ParameterReceived(id, sequence, param, pod))
parameter_error!(runtime, id, sequence, message) = false
include(joinpath(@__DIR__, "..", "src", "media_session", "objects.jl"))

mutable struct TestProxy
    closed::Bool
end
Base.close(proxy::TestProxy) = (proxy.closed = true; nothing)
mutable struct TestRuntime{C,R,L,F}
    core::C
    registry::R
    loop::L
    configuration::F
    declared_links::Vector{DeploymentConfiguration.LinkDeclaration}
    objects::Dict{UInt32,Object}
    globals::Vector{Global}
    captured::Dict{UInt32,Captured}
    retired::Dict{UInt32,UInt64}
    graphs::Dict{String,UInt64}
    groups::Dict{String,Group}
    links::Vector{LinkRecord}
    queue::Vector{AbstractEvent}
    machine::Machine
    core_info::Union{Nothing,CoreInfo}
    client_id::UInt32
    withdrawing::Bool
    done::Set{Cint}
    cancel_creation::Bool
end
function TestRuntime(
    core = nothing,
    registry = nothing,
    loop = nothing;
    configuration = Dict{String,String}(),
    queue = AbstractEvent[],
)
    return TestRuntime(
        core,
        registry,
        loop,
        configuration,
        DeploymentConfiguration.session_links(get(configuration, "session", Dict())),
        Dict{UInt32,Object}(),
        Global[],
        Dict{UInt32,Captured}(),
        Dict{UInt32,UInt64}(),
        Dict{String,UInt64}(),
        Dict{String,Group}(),
        LinkRecord[],
        queue,
        Machine(String[]),
        nothing,
        UInt32(0),
        false,
        Set{Cint}(),
        false,
    )
end
execution_groups(runtime::TestRuntime) = DeploymentConfiguration.execution_groups(
    runtime.configuration["session"], runtime.declared_links
)
const LocalRuntime = TestRuntime{Nothing,Nothing,Nothing}
function registry_serial(runtime::LocalRuntime, id)
    object = find_object(runtime, id)
    return object === nothing ? nothing : object.serial
end
bind_object!(runtime::LocalRuntime, id::UInt32, ::AbstractString) =
    find_object(runtime, id)
function named_node!(runtime::LocalRuntime, name)
    matches = filter(object -> _named_node(object, name), collect(values(runtime.objects)))
    length(matches) <= 1 || throw(ArgumentError("ambiguous declared node: $name"))
    return isempty(matches) ? nothing : only(matches)
end
registry_links(runtime::LocalRuntime) = runtime.globals

const SPA = PolicySPA
const CONTRACT = PortContract(
    "F32_LE",
    Int32[2],
    "org.pipewireao.test.media-session/1",
    "ROW_MAJOR",
    SPA.Fraction(100, 1),
)
const FORMAT = NdArrayFormat(
    NdArray.F32_LE, (2,); layout = NdArray.ROW_MAJOR, rate = SPA.Fraction(100, 1)
)
native_format() = ndarray_format(FORMAT; schema = CONTRACT.schema)
function link_record(sequence = UInt64(1))
    output = Endpoint(UInt32(11), UInt32(12), UInt32(10), CONTRACT)
    input = Endpoint(UInt32(21), UInt32(22), UInt32(20), CONTRACT)
    return LinkRecord(
        sequence,
        "pipewireao/session/test/1",
        output,
        input,
        false,
        nothing,
        nothing,
        nothing,
        nothing,
        nothing,
        false,
        true,
        false,
        false,
        false,
        nothing,
    )
end
function link_info(
    record;
    id = UInt32(31),
    state = PipeWireAO.LINK_STATE_PAUSED,
    format = native_format(),
    mask = UInt64(7),
)
    properties = Dict(
        "client.id" => "7",
        "object.path" => record.path,
        "object.linger" => "false",
        "link.passive" => "false",
    )
    return LinkInfo(
        id,
        record.output.node,
        record.output.port,
        record.input.node,
        record.input.port,
        mask,
        state,
        nothing,
        format,
        properties,
    )
end

@testset "Exact ndarray Format contract and selected fixed choices" begin
    @test validate_format(native_format(), CONTRACT) === nothing
    @test_throws ArgumentError validate_format(
        native_format(),
        PortContract("F64_LE", Int32[2], CONTRACT.schema, "ROW_MAJOR", CONTRACT.rate),
    )
    @test_throws ArgumentError validate_format(
        native_format(),
        PortContract("F32_LE", Int32[3], CONTRACT.schema, "ROW_MAJOR", CONTRACT.rate),
    )
    @test_throws ArgumentError validate_format(
        native_format(),
        PortContract("F32_LE", Int32[2], "different/1", "ROW_MAJOR", CONTRACT.rate),
    )
    @test_throws ArgumentError validate_format(
        native_format(),
        PortContract("F32_LE", Int32[2], CONTRACT.schema, "COLUMN_MAJOR", CONTRACT.rate),
    )
    @test_throws ArgumentError validate_format(
        native_format(),
        PortContract(
            "F32_LE", Int32[2], CONTRACT.schema, "ROW_MAJOR", SPA.Fraction(101, 1)
        ),
    )
    @test validate_format(
        native_format(),
        PortContract(
            "F32_LE", Int32[2], CONTRACT.schema, "ROW_MAJOR", SPA.Fraction(200, 2)
        ),
    ) === nothing
    object = pod_value(SPA.Object, native_format())
    properties = copy(object.properties)
    duplicate = Pod(
        SPA.Parameter(SPA.Object(object.type, object.id, vcat(properties, properties[1:1])))
    )
    @test_throws ArgumentError validate_format(duplicate, CONTRACT)
    index = findfirst(
        property -> property.key == SPA.FORMAT_NDARRAY_ELEMENT_TYPE, properties
    )
    choices = Pod(
        SPA.Choice(
            SPA.CHOICE_ENUM,
            [SPA.Id(UInt32(NdArray.F32_LE)), SPA.Id(UInt32(NdArray.F64_LE))],
        ),
    )
    properties[index] = SPA.Property(SPA.FORMAT_NDARRAY_ELEMENT_TYPE, choices)
    @test_throws ArgumentError validate_format(
        Pod(SPA.Parameter(SPA.Object(object.type, object.id, properties))), CONTRACT
    )
    # Wire fixed None can retain alternatives. Only its complete default is
    # selected; the original native record remains byte-for-byte unchanged.
    choices.data[9:12] .= reinterpret(UInt8, UInt32[UInt32(SPA.CHOICE_NONE)])
    properties[index] = SPA.Property(SPA.FORMAT_NDARRAY_ELEMENT_TYPE, choices)
    fixed = Pod(SPA.Parameter(SPA.Object(object.type, object.id, properties)))
    before = copy(fixed.data)
    @test validate_format(fixed, CONTRACT) === nothing
    @test ParameterSource._validate_format(fixed, FORMAT, CONTRACT.schema) === nothing
    @test fixed.data == before
end

@testset "RTC admission of decoded ndarray formats" begin
    object = pod_value(SPA.Object, native_format())
    with_extra(extra) = Pod(SPA.Object(object.type, object.id, [object.properties; extra]))
    unknown = SPA.Property(0x70000001, Pod(SPA.Choice(SPA.CHOICE_ENUM, Int32[1, 2])))
    @test validate_format(with_extra([unknown]), CONTRACT) === nothing
    @test_throws ArgumentError ParameterSource._validate_format(
        with_extra([unknown]), FORMAT, CONTRACT.schema
    )
    @test_throws ArgumentError validate_format(with_extra([unknown, unknown]), CONTRACT)
    oversized = SPA.Property(0x70000002, Pod(SPA.Bytes(zeros(UInt8, 65_536))))
    @test_throws ArgumentError validate_format(with_extra([oversized]), CONTRACT)
    extras = [
        SPA.Property(0x70000000 + UInt32(i), Pod(Int32(i))) for
        i in 1:(33-length(object.properties))
    ]
    @test validate_format(with_extra(extras[1:end-1]), CONTRACT) === nothing
    @test_throws ArgumentError validate_format(with_extra(extras), CONTRACT)
    higher_rank = ndarray_format(
        NdArrayFormat(NdArray.F32_LE, ntuple(_ -> 1, 80); layout = NdArray.ROW_MAJOR);
        schema = CONTRACT.schema,
    )
    @test_throws ArgumentError validate_format(higher_rank, CONTRACT)
    @test_throws ArgumentError ParameterSource._validate_format(
        higher_rank, FORMAT, CONTRACT.schema
    )
    @test_throws ArgumentError validate_format(
        Pod(SPA.Object(object.type, SPA.PARAM_BUFFERS, object.properties)), CONTRACT
    )
    for schema in (repeat("a", 4096), repeat("a", 4097), String(UInt8[0xff]))
        declaration = PortContract("F32_LE", Int32[2], schema, CONTRACT.layout, CONTRACT.rate)
        pod = ndarray_format(FORMAT; schema)
        if ncodeunits(schema) == 4096
            @test validate_format(pod, declaration) === nothing
        else
            @test_throws ArgumentError validate_format(pod, declaration)
        end
    end

    unconstrained = NdArrayFormat(NdArray.F32_LE, (2,); layout = NdArray.ROW_MAJOR)
    @test ParameterSource._validate_format(
        native_format(), unconstrained, CONTRACT.schema
    ) === nothing
    @test ParameterSource._validate_format(ndarray_format(FORMAT), FORMAT, "") === nothing
    @test_throws ArgumentError ParameterSource._validate_format(
        native_format(), FORMAT, "other/1"
    )
    for declared in (
        NdArrayFormat(NdArray.F64_LE, (2,); layout = NdArray.ROW_MAJOR),
        NdArrayFormat(NdArray.F32_LE, (3,); layout = NdArray.ROW_MAJOR),
        NdArrayFormat(NdArray.F32_LE, (2,); layout = NdArray.COLUMN_MAJOR),
        NdArrayFormat(
            NdArray.F32_LE, (2,); layout = NdArray.ROW_MAJOR, rate = SPA.Fraction(101, 1)
        ),
    )
        @test_throws ArgumentError ParameterSource._validate_format(
            native_format(), declared, CONTRACT.schema
        )
    end
end

@testset "Owned sparse object updates preserve identity and detect deletion" begin
    runtime = TestRuntime()
    properties = Dict(
        "object.serial" => "18446744073709551614",
        "node.name" => "science",
        "client.id" => "10",
    )
    info = NodeInfo(
        UInt32(11),
        UInt32(1),
        UInt32(1),
        UInt64(31),
        UInt32(1),
        UInt32(1),
        PipeWireAO.NODE_STATE_IDLE,
        nothing,
        copy(properties),
        ParamInfo[],
    )
    object = Object{TestProxy,NodeInfo}(
        UInt32(11),
        UInt64(18446744073709551614),
        copy(properties),
        TestProxy(false),
        info,
        false,
    )
    runtime.objects[object.id] = object
    capture!(runtime, UInt64(11))
    @test assert_identity!(runtime, UInt64(11)) === nothing
    state = NodeInfo(
        UInt32(11),
        UInt32(1),
        UInt32(1),
        PipeWireAO.NODE_CHANGE_STATE,
        UInt32(0),
        UInt32(0),
        PipeWireAO.NODE_STATE_RUNNING,
        nothing,
        Dict{String,String}(),
        ParamInfo[],
    )
    update!(runtime, ObjectUpdated(UInt32(11), object.serial, state))
    @test object.info.n_input_ports == 1 && object.info.n_output_ports == 1
    @test object.info.properties == properties && isempty(runtime.machine.losses)
    removed = copy(properties)
    delete!(removed, "client.id")
    changed = NodeInfo(
        UInt32(11),
        UInt32(1),
        UInt32(1),
        PipeWireAO.NODE_CHANGE_PROPERTIES,
        UInt32(0),
        UInt32(0),
        PipeWireAO.NODE_STATE_CREATING,
        nothing,
        removed,
        ParamInfo[],
    )
    update!(runtime, ObjectUpdated(UInt32(11), object.serial, changed))
    @test !isempty(runtime.machine.losses)
    @test_throws ArgumentError assert_identity!(runtime, UInt64(11))
    @test property(runtime, UInt64(11), "client.id") == "10" # global fallback cannot conceal native deletion
    stale = ObjectUpdated(UInt32(11), UInt64(123), state)
    before = object.info
    update!(runtime, stale)
    @test object.info === before
    remove_object!(runtime, UInt32(11))
    @test object.proxy.closed && find_object(runtime, 11) === nothing
    @test isempty(runtime.captured)
    runtime.objects[object.id] = object
    object.removed = false
    update!(runtime, ObjectError(object.id, object.serial, "binding failed before capture"))
    @test object.removed
    @test_throws ArgumentError find_object(runtime, "science", getpid())
end

@testset "Every Link event is validated; bad then good cannot erase failure" begin
    runtime = TestRuntime()
    runtime.client_id = UInt32(7)
    record = link_record()
    push!(runtime.links, record)
    bad = link_info(
        record;
        format = ndarray_format(
            NdArrayFormat(
                NdArray.F32_LE,
                (3,);
                layout = NdArray.ROW_MAJOR,
                rate = SPA.Fraction(100, 1),
            );
            schema = CONTRACT.schema,
        ),
    )
    update!(runtime, LinkUpdated(record.sequence, bad))
    @test record.failure !== nothing && !isempty(runtime.machine.losses)
    first = record.failure
    update!(runtime, LinkUpdated(record.sequence, link_info(record)))
    @test record.failure == first
    record = link_record(UInt64(2))
    push!(runtime.links, record)
    update!(runtime, LinkUpdated(record.sequence, link_info(record)))
    @test record.negotiated && record.failure === nothing
    update!(
        runtime,
        LinkUpdated(
            record.sequence,
            link_info(
                record;
                state = PipeWireAO.LINK_STATE_NEGOTIATING,
                mask = PipeWireAO.LINK_CHANGE_STATE,
            ),
        ),
    )
    @test record.failure !== nothing
    record.retiring = true
    update!(runtime, LinkDestroyed(record.sequence))
    @test record.destroyed && !record.pending
    before = length(runtime.machine.losses)
    update!(runtime, LinkDestroyed(UInt64(999)))
    @test length(runtime.machine.losses) == before
end

@testset "Bound and observed Link IDs agree in both callback orders" begin
    runtime = TestRuntime()
    runtime.client_id = UInt32(7)
    record = link_record()
    push!(runtime.links, record)
    update!(runtime, LinkBound(record.sequence, UInt32(31)))
    update!(runtime, LinkUpdated(record.sequence, link_info(record; id = UInt32(32))))
    @test record.failure !== nothing && !record.negotiated
    @test record.info === nothing
    failure = record.failure
    update!(runtime, LinkUpdated(record.sequence, link_info(record)))
    @test record.failure === failure

    record = link_record(UInt64(2))
    push!(runtime.links, record)
    update!(runtime, LinkUpdated(record.sequence, link_info(record)))
    @test record.negotiated && record.failure === nothing
    update!(runtime, LinkBound(record.sequence, UInt32(32)))
    @test record.failure !== nothing && record.id === nothing
    failure = record.failure
    update!(runtime, LinkBound(record.sequence, UInt32(31)))
    @test record.failure === failure

    record = link_record(UInt64(3))
    push!(runtime.links, record)
    update!(runtime, LinkBound(record.sequence, UInt32(31)))
    update!(runtime, LinkUpdated(record.sequence, link_info(record)))
    update!(
        runtime,
        LinkUpdated(
            record.sequence, link_info(record; mask = PipeWireAO.LINK_CHANGE_STATE)
        ),
    )
    @test record.negotiated && record.failure === nothing
    before = record.info
    # The sparse merger retains current.id, so reject this raw event first.
    update!(
        runtime,
        LinkUpdated(
            record.sequence,
            link_info(record; id = UInt32(32), mask = PipeWireAO.LINK_CHANGE_STATE),
        ),
    )
    @test record.failure !== nothing && record.info === before
    @test_throws ArgumentError _validate_link!(
        runtime, record, link_info(record; id = UInt32(32))
    )

    record = link_record(UInt64(4))
    push!(runtime.links, record)
    update!(runtime, LinkUpdated(record.sequence, link_info(record)))
    before = record.info
    update!(
        runtime,
        LinkUpdated(
            record.sequence,
            link_info(record; id = UInt32(32), mask = PipeWireAO.LINK_CHANGE_STATE),
        ),
    )
    @test record.failure !== nothing && record.info === before
    failure = record.failure
    update!(runtime, LinkUpdated(record.sequence, link_info(record)))
    @test record.failure === failure
end

@testset "Clientless nodes require exact core and typed SPA factory provenance" begin
    configuration = Dict{String,Any}(
        "core.owner" => Dict("pid" => 991, "nodes" => ["core-source"])
    )
    runtime = TestRuntime(; configuration)
    runtime.core_info = CoreInfo(
        UInt32(0),
        UInt32(19),
        "user",
        "host",
        "version",
        "private-core",
        UInt64(1),
        Dict("application.process.id" => "991"),
    )
    factory_properties = Dict("object.serial" => "10")
    factory = Object{TestProxy,FactoryInfo}(
        UInt32(10),
        UInt64(10),
        factory_properties,
        TestProxy(false),
        FactoryInfo(
            UInt32(10),
            "spa-node-factory",
            "PipeWire:Interface:Node",
            UInt32(3),
            UInt64(1),
            factory_properties,
        ),
        false,
    )
    properties = Dict(
        "object.serial" => "11", "node.name" => "core-source", "factory.id" => "10"
    )
    node = Object{TestProxy,NodeInfo}(
        UInt32(11),
        UInt64(11),
        properties,
        TestProxy(false),
        NodeInfo(
            UInt32(11),
            UInt32(0),
            UInt32(1),
            UInt64(31),
            UInt32(0),
            UInt32(1),
            PipeWireAO.NODE_STATE_IDLE,
            nothing,
            properties,
            ParamInfo[],
        ),
        false,
    )
    runtime.objects[factory.id] = factory
    runtime.objects[node.id] = node
    @test find_object(runtime, "core-source", 991) === node
    @test_throws ArgumentError find_object(runtime, "core-source", 992)
    capture!(runtime, UInt64(node.id); core = _core_identity(runtime))
    @test assert_identity!(runtime, UInt64(node.id)) === nothing
    # A fresh copied CoreInfo with the same values is the same incarnation.
    runtime.core_info = CoreInfo(
        UInt32(0),
        UInt32(19),
        "user",
        "host",
        "version",
        String(collect(codeunits("private-core"))),
        UInt64(1),
        Dict("application.process.id" => "991"),
    )
    @test assert_identity!(runtime, UInt64(node.id)) === nothing
    runtime.core_info = CoreInfo(
        UInt32(0),
        UInt32(20),
        "user",
        "host",
        "version",
        "private-core",
        UInt64(1),
        Dict("application.process.id" => "991"),
    )
    @test_throws ArgumentError assert_identity!(runtime, UInt64(node.id))
end


struct Removed <: AbstractEvent
    id::UInt32
end
struct CoreUpdated <: AbstractEvent
    info::CoreInfo
end
struct Done <: AbstractEvent
    sequence::Cint
end
update!(runtime, event::Removed) = remove_object!(runtime, event.id)
update!(runtime, event::CoreUpdated) = (runtime.core_info = event.info; nothing)
update!(runtime, event::Done) = (push!(runtime.done, event.sequence); nothing)
update!(runtime, event::ParameterReceived) = nothing
now(runtime)::Int64 = Clocks.time_nanos(CLOCK)
function pump!(runtime)
    # Public native loop ABI, owned by this sticky test task. Native callbacks
    # only enqueue copied observations; update! runs after iterate returns.
    handle = PipeWireAO.LibPipeWire.pw_main_loop_get_loop(runtime.loop.handle)
    result = PipeWireAO.LibPipeWire.pw_loop_iterate(handle, 0)
    result >= 0 || error("private loop iteration failed")
    while !isempty(runtime.queue)
        update!(runtime, popfirst!(runtime.queue))
    end
    return nothing
end
function pump!(runtime::TestRuntime{Nothing,Nothing,Nothing})
    while !isempty(runtime.queue)
        update!(runtime, popfirst!(runtime.queue))
    end
    return nothing
end
job_time(runtime, job) = haskey(job, :clock) ? job.clock() : now(runtime)
effect_request!(runtime::TestRuntime, job, request::WithdrawLinks) =
    apply_effect_request!(runtime, job, request)
function check_job(runtime::TestRuntime, job)
    job_time(runtime, job) < job.ticket.deadline || error("private object gate expired")
    return nothing
end
function await_condition!(f, runtime, job)
    while true
        runtime.cancel_creation &&
            any(record -> record.pending && record.proxy !== nothing, runtime.links) &&
            error("cancelled before Link binding")
        pump!(runtime)
        value = f()
        value === nothing || return value
        check_job(runtime, job)
        sleep(0.001)
    end
end
function synchronize!(runtime, job)
    sequence = sync!(runtime.core)
    await_condition!(runtime, job) do
        sequence in runtime.done ? true : nothing
    end
    return nothing
end
function synchronize!(runtime::TestRuntime{Nothing,Nothing,Nothing}, job)
    push!(runtime.done, Cint(1))
    return nothing
end

function shutdown_cohort(; shared_client = false, graph_client = UInt32(10))
    declaration = Dict{String,Any}(
        "pid" => 19, "bootstrap-node" => "bootstrap", "bootstrap-instance" => "17"
    )
    configuration = Dict{String,Any}(
        "owners" => [declaration], "node.pids" => Dict("science" => 19, "foreign" => 29)
    )
    runtime = TestRuntime(; configuration)
    function client(id, serial, pid)
        properties = Dict(
            "object.serial" => string(serial), "application.process.id" => string(pid)
        )
        runtime.objects[UInt32(id)] = Object{TestProxy,ClientInfo}(
            UInt32(id),
            UInt64(serial),
            copy(properties),
            TestProxy(false),
            ClientInfo(UInt32(id), UInt64(1), properties),
            false,
        )
    end
    function node(id, serial, name, parent; properties = Dict{String,String}())
        values = merge(
            Dict(
                "object.serial" => string(serial),
                "node.name" => name,
                "client.id" => string(parent),
            ),
            properties,
        )
        runtime.objects[UInt32(id)] = Object{TestProxy,NodeInfo}(
            UInt32(id),
            UInt64(serial),
            copy(values),
            TestProxy(false),
            NodeInfo(
                UInt32(id),
                UInt32(0),
                UInt32(0),
                UInt64(31),
                UInt32(0),
                UInt32(0),
                PipeWireAO.NODE_STATE_IDLE,
                nothing,
                values,
                ParamInfo[],
            ),
            false,
        )
    end
    client(10, 100, 19)
    client(20, 200, 29)
    node(
        11,
        110,
        "bootstrap",
        10;
        properties = Dict(
            "pipewireao.rtc-control.protocol" => ControlClient.PROTOCOL,
            "pipewireao.rtc-control.profile" =>
                ControlClient.profile_name(OwnerBootstrapCodec.PROFILE),
            "pipewireao.rtc-control.instance" => "17",
            "pipewireao.rtc-control.owner-pid" => "19",
        ),
    )
    node(12, 120, "science", graph_client)
    node(21, 210, "foreign", 20)
    shared_client && node(13, 130, "unrelated", 10)
    port_properties = Dict(
        "object.serial" => "140",
        "node.id" => "12",
        "port.name" => "science-output",
        "port.direction" => "out",
    )
    runtime.objects[UInt32(14)] = Object{TestProxy,PortInfo}(
        UInt32(14),
        UInt64(140),
        copy(port_properties),
        TestProxy(false),
        PortInfo(
            UInt32(14), PipeWireAO.DIRECTION_OUTPUT, UInt64(3), port_properties, ParamInfo[]
        ),
        false,
    )
    for id in keys(runtime.objects)
        capture!(runtime, UInt64(id))
    end
    owner = Owner(
        OwnerBootstrapCodec.PROFILE,
        ControlClient.Observation(OwnerBootstrapCodec.PROFILE, Int64(17), UInt32(19)),
        UInt64(11),
        UInt32(19),
        Int64(17),
        false,
    )
    return runtime, owner
end

@testset "Link withdrawal preserves unrelated required-loss observations" begin
    runtime, _ = shutdown_cohort()
    runtime.withdrawing = true
    remove_object!(runtime, UInt32(12))
    @test length(runtime.machine.losses) == 1
    @test occursin("id=12", only(runtime.machine.losses))

    runtime, _ = shutdown_cohort()
    runtime.withdrawing = true
    object = runtime.objects[UInt32(12)]
    update!(runtime, ObjectError(object.id, object.serial, "required graph failed"))
    @test runtime.machine.losses == ["required graph failed"]

    runtime, _ = shutdown_cohort()
    runtime.withdrawing = true
    object = runtime.objects[UInt32(12)]
    info = object.info
    properties = copy(info.properties)
    properties["client.id"] = "20"
    changed = NodeInfo(
        info.id,
        info.max_input_ports,
        info.max_output_ports,
        PipeWireAO.NODE_CHANGE_PROPERTIES,
        info.n_input_ports,
        info.n_output_ports,
        info.state,
        info.error,
        properties,
        info.params,
    )
    update!(runtime, ObjectUpdated(object.id, object.serial, changed))
    @test length(runtime.machine.losses) == 1
    @test occursin("Required object changed", only(runtime.machine.losses))


end

@testset "Quit allows data Nodes to close before the bootstrap receipt" begin
    runtime, owner = shutdown_cohort()
    before = copy(runtime.captured)
    remove_links!(runtime, (; ticket = (; deadline = now(runtime) + SECOND)))
    @test runtime.captured == before
    @test assert_identity!(runtime, owner.handle) === nothing
    @test isempty(runtime.machine.losses)
    @test retire_owner!(runtime, owner) do
        @test haskey(runtime.captured, UInt32(owner.handle))
        remove_object!(runtime, UInt32(14))
        remove_object!(runtime, UInt32(12))
        @test isempty(runtime.machine.losses)
        owner.retired = true
    end === nothing
    @test runtime.retired == Dict(
        UInt32(10) => UInt64(100),
        UInt32(11) => UInt64(110),
        UInt32(12) => UInt64(120),
        UInt32(14) => UInt64(140),
    )
    @test Set(keys(runtime.captured)) == Set(UInt32[20, 21])
    for id in UInt32[14, 12, 11, 10]
        remove_object!(runtime, id)
    end
    @test isempty(runtime.machine.losses)
    @test length(runtime.retired) == 4
    remove_object!(runtime, UInt32(21))
    @test length(runtime.machine.losses) == 1
    @test occursin("id=21", only(runtime.machine.losses))
end

@testset "Retirement cannot weaken unacknowledged or foreign ownership proofs" begin
    runtime, owner = shutdown_cohort()
    @test_throws ArgumentError retire_owner!(() -> nothing, runtime, owner)
    @test haskey(runtime.captured, UInt32(11))
    @test !haskey(runtime.retired, UInt32(11))
    remove_object!(runtime, UInt32(11))
    @test length(runtime.machine.losses) == 1
    @test !haskey(runtime.retired, UInt32(11))
    runtime, owner = shutdown_cohort(; graph_client = UInt32(20))
    before = copy(runtime.captured)
    owner.retired = true
    @test_throws ArgumentError retire_owner!(() -> nothing, runtime, owner)
    @test runtime.captured == before && isempty(runtime.retired)
    runtime, owner = shutdown_cohort(; shared_client = true)
    owner.retired = true
    retire_owner!(() -> nothing, runtime, owner)
    @test haskey(runtime.captured, UInt32(10)) && haskey(runtime.captured, UInt32(13))
    @test !haskey(runtime.retired, UInt32(10))
    remove_object!(runtime, UInt32(13))
    @test length(runtime.machine.losses) == 1
    runtime, owner = shutdown_cohort()
    owner.retired = true
    runtime.configuration["owners"][1]["bootstrap-instance"] = "18"
    @test_throws ArgumentError retire_owner!(() -> nothing, runtime, owner)
    @test isempty(runtime.retired) && haskey(runtime.captured, UInt32(11))
    acquisition = Owner(
        AcquisitionLifecycleCodec.CALIBRATION_PROFILE,
        ControlClient.Observation(
            AcquisitionLifecycleCodec.CALIBRATION_PROFILE, Int64(17), UInt32(19)
        ),
        UInt64(11),
        UInt32(19),
        Int64(17),
        true,
    )
    @test_throws ArgumentError retire_owner!(() -> nothing, runtime, acquisition)
end

struct BootstrapShutdownRuntime{R}
    cohort::R
    captured::Dict{UInt32,Captured}
    machine::S.Machine{Clocks.CachedNanoClock}
    owner::Task
    active_job::Job
end
S.property(runtime::BootstrapShutdownRuntime, id::UInt64, key::AbstractString) =
    property(runtime.cohort, id, key)
S.retire_owner!(quit, runtime::BootstrapShutdownRuntime, owner::Owner{OwnerBootstrapCodec.Profile}) =
    retire_owner!(quit, runtime.cohort, owner)
S.effect_request!(runtime::BootstrapShutdownRuntime, job::Job, request::S.EffectRequest) =
    S.request_effect!(runtime, job, request)
S.apply_effect_request!(runtime::BootstrapShutdownRuntime, job, ::S.SetParam) =
    submitted!(runtime.machine, job.ticket)
function S.request_owner!(
    runtime::BootstrapShutdownRuntime, job, owner::Owner, command::OwnerBootstrapCodec.Command{:quit}
)
    # Simulate a correlated native reply after the owner sends the request.
    S.effect_request!(runtime, job, S.SetParam(owner.handle, SPA.PARAM_PROPS, Pod(nothing)))
    job.cancelled && throw(S.Cancelled())
    controller = S.ControlCodec.ControllerIdentity(UInt32(1), UInt64(1), Int64(1))
    operation = ControlClient.operation_id(owner.profile, command)
    header = S.ControlCodec.ReplyHeader(controller, owner.instance, Int64(1), operation, Int32(0))
    return OwnerBootstrapCodec.Completion(header, OwnerBootstrapCodec.Stopped, "")
end

@testset "Bootstrap withdrawal before and after Stopped" begin
    for acknowledged in (false, true)
        cohort, owner = shutdown_cohort()
        id = UInt32(owner.handle)
        serial = cohort.captured[id].serial
        machine = S.Machine(1; clock = Clocks.CachedNanoClock(Int64(0)), installed = true)
        for _ in 1:10
            S.complete!(machine, S.current_effect(machine))
        end
        S.submit!(machine, S.Request(S.Quit()))
        for _ in 1:8
            ticket = S.current_effect(machine)
            ticket.effect isa S.ShutdownOwners && break
            S.complete!(machine, ticket)
        end
        ticket = S.current_effect(machine)
        @test ticket.effect isa S.ShutdownOwners
        job = Job(ticket, false)
        runtime = BootstrapShutdownRuntime(cohort, cohort.captured, machine, current_task(), job)
        worker = @async try
            S._shutdown_bootstrap!(runtime, job, owner)
        catch error
            error
        end
        try
            yield()
            @test S.service_effect_request!(runtime, true) == 1
            yield()
            @test S.service_effect_request!(runtime) == 1
            @test haskey(cohort.captured, id) && !owner.retired
            if acknowledged
                yield()
                @test S.service_effect_request!(runtime, true) == 1
                @test owner.retired && get(cohort.retired, id, nothing) == serial
            end
            @test only(machine.quit_targets).acknowledged == acknowledged

            # Process the registry removal in the same owner turn as the acknowledgement.
            remove_object!(cohort, id)
            for loss in cohort.machine.losses
                S.required_lost!(machine, loss)
                @test S.take_cancelled!(machine) === ticket
                S.cancel_job!(job)
            end
            timedwait(() -> istaskdone(worker), 5) === :ok || error("bootstrap worker stayed blocked")
            if acknowledged
                @test fetch(worker) === nothing
                @test isempty(cohort.machine.losses) && machine.quit_failure === nothing
                S.complete!(machine, ticket)
                @test S.current_effect(machine).effect isa S.RemoveControls
                S.complete!(machine, S.current_effect(machine))
                @test only(S.take_replies!(machine)).error === nothing
                S.complete!(machine, S.current_effect(machine))
                @test !S.effect_pending(machine)
            else
                @test fetch(worker) isa S.Cancelled
                @test length(cohort.machine.losses) == 1 && machine.quit_failure !== nothing
                @test S.current_effect(machine).effect isa S.Disconnect
            end
        finally
            S.cancel_job!(job)
        end
    end
end

@testset "Execution-group grants, passive boundaries and graph coverage" begin
    graph = Dict{String,Any}(
        "node.name" => "science",
        "factory" => "test-graph",
        "ownership" => "external",
        "run-control" => "session",
    )
    sink = Dict("node.name" => "science-output", "ownership" => "runner")
    spec = Dict{String,Any}(
        "sources" => [],
        "graphs" => [graph],
        "sinks" => [sink],
        "execution-groups" =>
            [Dict("name" => "science", "nodes" => ["science", "science-output"])],
        "links" => [Dict("output" => "science:output", "input" => "science-output:input")],
    )
    configuration = Dict{String,Any}(
        "session" => spec, "node.pids" => Dict("science" => getpid())
    )
    runtime = TestRuntime(; configuration)
    properties = Dict(
        "object.serial" => "11", "node.name" => "science", "client.id" => "10"
    )
    runtime.objects[UInt32(10)] = Object{TestProxy,ClientInfo}(
        UInt32(10),
        UInt64(10),
        Dict("object.serial" => "10"),
        TestProxy(false),
        ClientInfo(
            UInt32(10), UInt64(1), Dict("application.process.id" => string(getpid()))
        ),
        false,
    )
    runtime.objects[UInt32(11)] = Object{TestProxy,NodeInfo}(
        UInt32(11),
        UInt64(11),
        properties,
        TestProxy(false),
        NodeInfo(
            UInt32(11),
            UInt32(0),
            UInt32(1),
            UInt64(31),
            UInt32(0),
            UInt32(1),
            PipeWireAO.NODE_STATE_IDLE,
            nothing,
            properties,
            ParamInfo[],
        ),
        false,
    )
    job = (; ticket = (; deadline = now(runtime) + 30 * SECOND))
    discover_graphs!(runtime, job)
    @test runtime.graphs["science"] == 11
    @test runtime.groups["science"].nodes == ["science"] &&
        !runtime.groups["science"].running
    empty!(runtime.groups)
    empty!(runtime.graphs)
    spec["execution-groups"][1]["nodes"] = ["science"]
    @test_throws DeploymentConfiguration.DeploymentError discover_graphs!(runtime, job)
    @test isempty(runtime.groups) && isempty(runtime.graphs)
end

@testset "Empty registry cannot bypass pending creation or exact absence fence" begin
    runtime = TestRuntime()
    record = link_record()
    record.creation_pending = true
    push!(runtime.links, record)
    expired_job = (; ticket = (; deadline = Int64(0)), clock = () -> Int64(0))
    @test_throws ErrorException remove_links!(runtime, expired_job)
    @test !runtime.withdrawing && !record.retiring
    job = (; ticket = (; deadline = Int64(1)), clock = () -> Int64(runtime.withdrawing))
    @test_throws ErrorException remove_links!(runtime, job)
    @test isempty(runtime.objects) && length(runtime.links) == 1 && runtime.withdrawing
    @test isempty(runtime.done)
    record.creation_pending = false
    properties = Dict("object.serial" => "31", "object.path" => record.path)
    push!(runtime.globals, Global(31, 0, "PipeWire:Interface:Link", 3, properties))
    @test_throws ArgumentError remove_links!(
        runtime, (; ticket = (; deadline = now(runtime) + SECOND))
    )
    @test Cint(1) in runtime.done && !isempty(runtime.links) && runtime.withdrawing
    empty!(runtime.globals)
    remove_links!(runtime, (; ticket = (; deadline = now(runtime) + SECOND)))
    @test isempty(runtime.links) && !runtime.withdrawing
end

@testset "Downstream and shared-port Link negotiation prerequisites" begin
    endpoint(node, port) = Endpoint(UInt32(node), UInt32(port), UInt32(100), CONTRACT)
    rows = [
        (endpoint(1, 11), endpoint(2, 21), false), # detector to controller
        (endpoint(2, 22), endpoint(3, 31), false), # controller result
        (endpoint(1, 11), endpoint(4, 41), true),  # tap on detector's output
        (endpoint(5, 51), endpoint(6, 61), false), # independent detector
        (endpoint(6, 62), endpoint(7, 71), false), # independent result
        (endpoint(2, 23), endpoint(8, 81), true),  # second controller result
        (endpoint(9, 91), endpoint(3, 31), false), # shares the input of Link 2
    ]
    prerequisites = link_prerequisites(rows, _link_order(rows))
    @test prerequisites == [[2, 3, 6], [], [], [5], [], [], [2]]
    address(port) = DeploymentConfiguration.PortAddress(string(port.node), string(port.port))
    declarations = [(address(output), address(input), passive) for (output, input, passive) in rows]
    @test _link_order(declarations) == _link_order(rows)
    @test link_prerequisites(declarations, _link_order(declarations)) == prerequisites
    @test_throws "scheduling cycle" _link_order(
        [rows[1], (endpoint(2, 23), endpoint(1, 12), false)]
    )
end

include("media_session_events.jl")
include("control_private_core.jl")
@testset "Private core exact Link ownership and acknowledged withdrawal" begin
    with_control_private_core() do socket, directory, daemon
        queue = AbstractEvent[]
        loop = MainLoop()
        native_loop = PipeWireAO.LibPipeWire.pw_main_loop_get_loop(loop.handle)
        PipeWireAO.LibPipeWire.pw_loop_enter(native_loop)
        context = Context(loop)
        core = CoreConnection(
            context;
            properties = Dict("remote.name" => socket),
            on_info = (_, info) -> stage!(queue, CoreUpdated(info)),
            on_done = (_, id, sequence) -> stage!(queue, Done(sequence)),
        )
        registry = Registry(core)
        declaration(name, direction, port) = Dict(
            "node.name" => name,
            "ownership" => "external",
            "run-control" => "application",
            "ports" => [
                Dict(
                    "name" => port,
                    "direction" => direction,
                    "element-type" => "F32_LE",
                    "shape" => [2],
                    "schema" => CONTRACT.schema,
                    "layout" => "ROW_MAJOR",
                    "rate" => "100/1",
                ),
            ],
        )
        configuration = Dict{String,Any}(
            "node.pids" => Dict(
                name => getpid()
                for name in ("objects-source", "objects-sink", "guide-source", "guide-sink")
            ),
            "session" => Dict(
                "sources" => [
                    declaration(name, "output", "output_1") for name in ("objects-source", "guide-source")
                ],
                "sinks" => [
                    declaration(name, "input", "input_1") for name in ("objects-sink", "guide-sink")
                ],
                "graphs" => [],
                "links" => [
                    Dict(
                        "output" => "objects-source:output_1",
                        "input" => "objects-sink:input_1",
                    ),
                    Dict("output" => "guide-source:output_1", "input" => "guide-sink:input_1"),
                ],
            ),
        )
        runtime = TestRuntime(core, registry, loop; configuration, queue)
        added = UInt32[]
        listener = add_listener!(
            registry;
            on_global_added = (_, object) -> begin
                object.type == PipeWireAO.LINK_INTERFACE && push!(added, object.id)
                nothing
            end,
            on_global_removed = (_, id) -> begin
                haskey(runtime.objects, id) && stage!(queue, Removed(id))
                nothing
            end,
        )
        source = NdArraySource(
            core, "objects-source", zeros(Float32, 2), FORMAT; schema = CONTRACT.schema
        )
        sink = NdArraySink(
            core, "objects-sink", zeros(Float32, 2), FORMAT; schema = CONTRACT.schema
        )
        guide_source = NdArraySource(
            core, "guide-source", zeros(Float32, 2), FORMAT; schema = CONTRACT.schema
        )
        guide_sink = NdArraySink(
            core, "guide-sink", zeros(Float32, 2), FORMAT; schema = CONTRACT.schema
        )
        unrelated = NdArraySource(
            core,
            "unrelated-objects-source",
            zeros(Float32, 2),
            FORMAT;
            schema = CONTRACT.schema,
        )
        job = (;
            ticket = (;
                session = UInt64(101),
                epoch = UInt64(1),
                serial = UInt64(10),
                deadline = now(runtime) + 300 * SECOND,
            )
        )
        try
            start!(source)
            start!(sink)
            start!(guide_source)
            start!(guide_sink)
            start!(unrelated)
            synchronize!(runtime, job)
            runtime.client_id = PipeWireAO.LibPipeWire.pw_proxy_get_bound_id(
                Ptr{PipeWireAO.LibPipeWire.pw_proxy}(
                    PipeWireAO.LibPipeWire.pw_core_get_client(core.handle)
                ),
            )
            @test runtime.client_id != typemax(UInt32)
            @test node!(runtime, job, "objects-source", getpid()) == UInt64(node_id(source))
            @test_throws ArgumentError find_object(runtime, "objects-source", getpid() + 1)
            discover_graphs!(runtime, job)
            create_links!(runtime, job)
            @test length(runtime.links) == 2 && all(link -> link.negotiated, runtime.links)
            @test all(link -> link.serial !== nothing, runtime.links)
            @test verify_held_links!(runtime) === nothing
            record = first(runtime.links)
            serial = record.serial
            record.serial += 1
            @test_throws "Link incarnation changed" verify_held_links!(runtime)
            record.serial = serial
            @test isempty(runtime.machine.losses)
            source_object = something(find_object(runtime, node_id(source)))
            old_proxy = source_object.proxy
            replacement = refresh_object!(runtime, source_object.id)
            @test !isopen(old_proxy) && replacement.serial == source_object.serial
            synchronize!(runtime, job)
            @test assert_identity!(runtime, UInt64(replacement.id)) === nothing
            retained = node_id(unrelated)
            old = copy(runtime.links)
            remove_links!(runtime, job)
            @test isempty(runtime.links) &&
                !isempty(runtime.captured) &&
                !runtime.withdrawing
            @test PipeWireAO.find_global(registry, retained) !== nothing
            @test find_object(runtime, retained) === nothing
            @test !any(object -> _correlated_link(object, old), registry_links(runtime))
            @test length(runtime.objects) == 9
            # Cancel before bound/Format events are consumed. Local destruction
            # receipts plus the server sync must fence pending creation.
            fresh = (;
                ticket = (;
                    session = UInt64(101),
                    epoch = UInt64(2),
                    serial = UInt64(11),
                    deadline = now(runtime) + 300 * SECOND,
                )
            )
            runtime.cancel_creation = true
            @test_throws ErrorException create_links!(runtime, fresh)
            # Both branch requests must already be in flight before the first binding.
            @test length(runtime.links) == 2
            @test all(link -> link.pending && link.id === nothing, runtime.links)
            runtime.cancel_creation = false
            pending = copy(runtime.links)
            remove_links!(runtime, fresh)
            @test all(link -> link.destroyed && !link.pending, pending)
            @test !any(object -> _correlated_link(object, pending), registry_links(runtime))
            @test isempty(runtime.links) && isopen(unrelated)

            create_links!(runtime, fresh)
            @test verify_held_links!(runtime) === nothing
            remove_links!(runtime, fresh)

            # Hold the guide request behind the first negotiation, as for
            # dependent rows. Replace its source before admitting that row.
            row(record) = (record.output, record.input, record.passive)
            first_row = only(row(r) for r in pending if r.output.node == node_id(source))
            delayed = only(row(r) for r in pending if r.output.node == node_id(guide_source))
            original = registry[delayed[1].node]
            original_port = registry[delayed[1].port]
            prefix = "pipewireao/session/101/3/"
            empty!(added)
            lost = request_link!(runtime, fresh, prefix, 1, first_row)
            close(guide_source)
            await_condition!(runtime, fresh) do
                link_negotiated!(runtime, lost) &&
                    find_global(registry, original.id) === nothing ? true : nothing
            end
            guide_source = NdArraySource(
                core, "guide-source", zeros(Float32, 2), FORMAT; schema = CONTRACT.schema
            )
            start!(guide_source)
            successor = await_condition!(runtime, fresh) do
                ports = find_globals(
                    registry;
                    interface = PipeWireAO.PORT_INTERFACE,
                    properties = ("node.id" => string(node_id(guide_source)),),
                )
                isempty(ports) ? nothing : only(ports)
            end
            @test node_id(guide_source) == original.id
            @test registry[original.id].properties["object.serial"] !=
                original.properties["object.serial"]
            @test successor.id == original_port.id
            @test successor.properties["object.serial"] !=
                original_port.properties["object.serial"]
            @test_throws ArgumentError request_link!(runtime, fresh, prefix, 2, delayed)
            synchronize!(runtime, fresh)
            @test only(added) == lost.id
            @test_throws ArgumentError verify_held_links!(runtime)

            close(sink)
            await_condition!(runtime, fresh) do
                lost.failure
            end
            @test occursin("Link", lost.failure)
        finally
            runtime.withdrawing = true
            for record in runtime.links
                _destroy_created!(core, record.proxy)
                _close_listener!(record.listener)
            end
            close(source)
            close(sink)
            close(guide_source)
            close(guide_sink)
            close(unrelated)
            dispose_objects!(runtime)
            close(listener)
            close(registry)
            close(core)
            close(context)
            PipeWireAO.LibPipeWire.pw_loop_leave(native_loop)
            close(loop)
        end
    end
end
end

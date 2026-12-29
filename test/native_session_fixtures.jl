module NativeSessionFixtures

using PipeWireAO, PipeWireAORTC, SHA, Test

const Codec = PipeWireAORTC.ControlCodec
const Session = PipeWireAORTC.SessionCodec
const Runner = PipeWireAORTC.RunnerCodec
const Client = PipeWireAORTC.ControlClient
const Command = Runner.RunnerCommand
const SPA = PipeWireAO.SPA
const DIRECTORY = joinpath(@__DIR__, "data", "native-session-v1")
const OWNER = Int64(24)
const OWN = Codec.ControllerIdentity(UInt32(42), typemax(UInt64), Int64(13))
const OTHER = Codec.ControllerIdentity(UInt32(9), 0x8000000000000011, Int64(13))
request(op) = Codec.RequestHeader(OWN, OWNER, Int64(11), UInt32(op), Int64(10^9))
reply(op; controller = OTHER, token = 25, endpoint = OWNER, result = 0) =
    Codec.ReplyHeader(controller, Int64(endpoint), Int64(token), UInt32(op), Int32(result))
id(value) = Pod(SPA.Id(UInt32(value)))
fields(values...) = SPA.Struct(Pod[values...])
success(state, outcome, details...) =
    fields(id(state), id(outcome), Pod(fields(details...)))
failure(message = "failed") = fields(Pod("runner"), Pod(message), id(Runner.Fault))

function cases()
    records = NamedTuple[]
    function add(name, kind, op, verdict, pod)
        push!(records, (; name, kind, op, verdict, bytes = pod.data))
    end
    # The verdicts are specified here, independently of both readers.
    commands = (
        Command(:quit),
        Command(:groups),
        Command(:status),
        Command(:properties, "g"),
        Command(:property_generation, "g", "n"),
        Command(:parameter_generation, "g", "n"),
        Command(:stop_group, "x"),
        Command(:start_group, "x"),
        Command(:session_stop),
        Command(:session_start),
        Command(:source_ended),
        Command(:reset),
        Command(
            :properties_set, "g", Dict("n:gain" => Runner.RunnerScalar(:float, 0x80000000))
        ),
        Command(
            :parameter,
            "g",
            "n:matrix",
            "F32_LE",
            UInt32[277, 221],
            "",
            "/path/not/opened/by/codec",
        ),
        Session.WarmupCommand(),
        Session.AdmitCommand(),
    )
    for (op, command) in enumerate(commands)
        add(
            "request-$op",
            :request,
            op,
            op <= 14 ? :send : :unavailable,
            Session.encode_request(request(op), command),
        )
    end
    guard = Runner.RecoveryClose(17, 7, 3, 5, ("loop1" => Int64(6),))
    closed = Dict("loop1:closed" => Runner.RunnerScalar(:bool, true))
    add(
        "guarded-close",
        :request,
        13,
        :unavailable,
        Session.encode_request(request(13), Command(:properties_set, "g", closed, guard)),
    )
    golden = joinpath(@__DIR__, "data", "native-parameter-ndarray")
    add("inline", :request, 17, :unavailable, Pod(read(joinpath(golden, "request.pod"))))
    format = NdArrayFormat(NdArray.F32_LE, (2, 3); layout = NdArray.COLUMN_MAJOR)
    stream = Runner.ParameterStream(UInt32(30), typemax(UInt64), UInt32(31), OTHER.serial)
    parameter = Runner.ParameterNdArray(format, nothing, stream)
    add(
        "stream",
        :request,
        17,
        :unavailable,
        Session.encode_request(
            request(17), Command(:parameter_ndarray, "graph", "reference", parameter)
        ),
    )
    for (op, name) in ((18, :srtc), (19, :srtc_property))
        add(
            "request-$op",
            :request,
            op,
            :unavailable,
            Session.encode_request(
                request(op), Command(name, "graph", "reference", "recipe", Int64(2))
            ),
        )
    end

    submit = success(
        Runner.Ready,
        Runner.Submitted,
        Pod("graph"),
        Pod("reference"),
        Pod(nothing),
        Pod(false),
    )
    rows = Pod(fields(Pod(fields(Pod("loop1"), Pod(Int64(4)), Pod(Int64(4))))))
    active = success(Runner.Running, Runner.Active, Pod("graph"), rows, Pod(true))
    array = success(
        Runner.Ready,
        Runner.Submitted,
        Pod("graph"),
        Pod("reference"),
        Pod(Int64(3)),
        Pod(false),
    )
    for (op, payload) in (
        (14, submit),
        (15, fields(id(Runner.Configuring), Pod(true))),
        (16, fields(id(Runner.Ready), Pod(true))),
        (17, submit),
        (18, array),
        (19, active),
    )
        pod = Codec.encode_completion(reply(op), payload)
        if op == 17
            @test pod.data == read(joinpath(golden, "completion.pod"))
        end
        add("foreign-$op", :completion, op, op == 19 ? :active : :observe, pod)
        add(
            "foreign-error-$op",
            :completion,
            op,
            :error,
            Codec.encode_completion(reply(op; result = -5), failure()),
        )
    end
    add(
        "false-adoption",
        :completion,
        17,
        :invalid,
        Codec.encode_completion(
            reply(17),
            success(
                Runner.Running,
                Runner.Submitted,
                Pod("graph"),
                Pod("reference"),
                Pod(nothing),
                Pod(true),
            ),
        ),
    )
    add(
        "zero-sequence",
        :completion,
        18,
        :invalid,
        Codec.encode_completion(
            reply(18),
            success(
                Runner.Ready,
                Runner.Submitted,
                Pod("graph"),
                Pod("reference"),
                Pod(Int64(0)),
                Pod(false),
            ),
        ),
    )
    add(
        "inactive-property",
        :completion,
        19,
        :invalid,
        Codec.encode_completion(
            reply(19), success(Runner.Ready, Runner.Active, Pod("graph"), rows, Pod(true))
        ),
    )
    status = success(
        Runner.Running,
        Runner.Observed,
        Pod(true),
        Pod(Int64(-1)),
        Pod(Int64(2)),
        Pod(Int64(3)),
        Pod(fields()),
    )
    own = reply(3; controller = OWN, token = 11)
    add("own-status", :completion, 3, :match, Codec.encode_completion(own, status))
    add(
        "other-status",
        :completion,
        3,
        :observe,
        Codec.encode_completion(reply(3; token = 11), status),
    )
    add(
        "older-status",
        :completion,
        3,
        :observe,
        Codec.encode_completion(reply(3; controller = OWN, token = 10), status),
    )
    add(
        "stale-endpoint",
        :completion,
        3,
        :invalid,
        Codec.encode_completion(
            reply(3; controller = OWN, token = 11, endpoint = 23), status
        ),
    )
    add(
        "malformed-status",
        :completion,
        3,
        :invalid,
        Codec.encode_completion(
            own, success(Runner.Running, Runner.Observed, Pod(Int32(1)))
        ),
    )
    header = Codec._header_values(own)
    header[1] = Pod(Int32(2))
    add(
        "wire-version",
        :completion,
        3,
        :invalid,
        Codec._envelope(:completion, header, status, 65536),
    )
    negative = reply(3; controller = OWN, token = 11, result = -5)
    add(
        "conflicting-status",
        :completion,
        3,
        :conflict,
        Codec.encode_completion(negative, failure()),
    )
    add("rejection", :rejection, 3, :reject, Codec.encode_rejection(negative, failure()))
    add(
        "completion-sentinel",
        :completion,
        0,
        :sentinel,
        Codec.encode_completion(Codec.ReplyHeader(OWNER, Int32(0)), fields()),
    )
    add(
        "rejection-sentinel",
        :rejection,
        0,
        :sentinel,
        Codec.encode_rejection(Codec.ReplyHeader(OWNER, Int32(-22)), failure()),
    )

    # Grow a single string by an integral number of aligned SPA slots.
    for (kind, op, bound, header, payload) in (
        (:request, 4, 16384, request(4), text -> fields(Pod(text))),
        (:completion, 14, 65536, reply(14; result = -5), failure),
    )
        encode(text) =
            Codec._envelope(kind, Codec._header_values(header), payload(text), bound + 8)
        n = bound - sizeof(encode("a")) + 1
        for (size, verdict) in ((n, kind == :request ? :send : :error), (n + 8, :invalid))
            record = encode(repeat("a", size))
            @test sizeof(record) == bound + size - n
            add("$kind-$(sizeof(record))", kind, op, verdict, record)
        end
    end
    return records
end

function decode_request(bytes)
    header, payload = Codec.decode_request(bytes)
    command = PipeWireAORTC.MediaSession.Ingress._command(header, payload)
    @test Session.operation_id(command) == header.operation
    @test Session.encode_request(header, command).data == bytes
    return header, command
end

function check_request(case)
    if case.verdict == :invalid
        @test_throws ArgumentError Codec.decode_request(case.bytes)
        return nothing
    end
    header, command = decode_request(case.bytes)
    @test header.operation == case.op
    @test header == (
        case.name == "inline" ?
        Codec.RequestHeader(OTHER, OWNER, 25, UInt32(17), 5_000_000_000) : request(case.op)
    )
    if case.name == "guarded-close"
        @test command.args[3].controllers == ("loop1" => Int64(6),)
    elseif case.name == "stream"
        @test command.args[3].data.port_serial == OTHER.serial
    elseif case.name == "inline"
        @test signbit(first(command.args[3].data))
    end
end

function check_reply(case, status)
    for pending in (false, true)
        state = Client.Observation(PipeWireAORTC.SessionProfile.Profile(), OWNER, UInt32(1))
        pending && (state.pending = request(3))
        if case.verdict == :conflict
            Client.observe!(state, Pod(copy(status)); at = 1)
        end
        Client.observe!(state, Pod(copy(case.bytes)); at = 2)
        if case.verdict in (:invalid, :conflict)
            @test state.failure !== nothing || state.fatal_failure !== nothing
            continue
        end
        @test isnothing(state.failure) && isnothing(state.fatal_failure)
        @test !isnothing(state.matched_completion) == (pending && case.verdict == :match)
        @test !isnothing(state.matched_rejection) == (pending && case.verdict == :reject)
        if case.verdict == :sentinel
            @test state.max_accepted == 0
        else
            value =
                case.kind == :completion ? Session.decode_completion(case.bytes) :
                Session.decode_rejection(case.bytes)
            @test value.header.operation == case.op
            @test (value.header.result < 0) == (case.verdict in (:error, :reject))
            if case.op in (14, 17, 18, 19) && case.verdict != :error
                active = case.verdict == :active
                @test value.result.outcome == (active ? Runner.Active : Runner.Submitted)
                @test value.result.details.active_adoption_observed == active
            end
        end
        if pending &&
            case.verdict in (:observe, :error, :active, :sentinel) &&
            case.name != "other-status"
            Client.observe!(state, Pod(copy(status)); at = 3)
            @test state.matched_completion !== nothing
        end
    end
end

function check_fixtures(args)
    @test Session.PROFILE == "pipewireao.rtc.session/1"
    @test Base.ENDIAN_BOM == 0x04030201
    records = cases()
    index = IOBuffer()
    data = IOBuffer()
    println(
        index,
        "native-session-v1\t",
        Session.PROFILE,
        "\tlittle\t6997ad8a6a957026ba2e46c107acd6824772c5ab",
    )
    for case in records
        println(
            index,
            join(
                (
                    case.name,
                    case.kind,
                    case.op,
                    case.verdict,
                    length(case.bytes),
                    bytes2hex(sha256(case.bytes)),
                ),
                '\t',
            ),
        )
        write(data, case.bytes)
    end
    for (name, bytes) in (("index.tsv", take!(index)), ("records.bin", take!(data)))
        path = joinpath(DIRECTORY, name)
        if args == ["--write-golden"]
            mkpath(DIRECTORY)
            write(path, bytes)
        end
        @test read(path) == bytes
    end
    status = only(c.bytes for c in records if c.name == "own-status")
    @testset "$(case.name)" for case in records
        case.kind == :request ? check_request(case) : check_reply(case, status)
    end
    if !isempty(args) && args != ["--write-golden"]
        length(args) == 2 && first(args) == "--verify-rust" ||
            error("Expected --write-golden or --verify-rust FILE")
        bytes = read(last(args))
        header, _ = decode_request(bytes)
        @test header == request(3)
        @test bytes == only(c.bytes for c in records if c.name == "request-3")
    end
end

@testset "Native session interoperability" begin
    check_fixtures(abspath(PROGRAM_FILE) == (@__FILE__) ? ARGS : String[])
end
end

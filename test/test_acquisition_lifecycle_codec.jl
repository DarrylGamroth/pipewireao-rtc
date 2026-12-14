module AcquisitionLifecycleCodecTests

using Test
using PipeWireAO
using PipeWireAORTC

const Codec = PipeWireAORTC.AcquisitionLifecycleCodec
const Client = PipeWireAORTC.ControlClient
const Envelope = PipeWireAORTC.ControlCodec
const SPA = PipeWireAO.SPA
const Pod = PipeWireAO.Pod
const identity = Envelope.ControllerIdentity(UInt32(7), typemax(UInt64), Int64(11))
request(op) =
    Envelope.RequestHeader(identity, Int64(42), Int64(op), UInt32(op), Int64(1_000_000))
reply(op; result = Int32(0)) =
    Envelope.ReplyHeader(identity, Int64(42), Int64(op), UInt32(op), result)
ps(fields...) = SPA.Struct(Pod[fields...])
id(value) = Pod(SPA.Id(UInt32(value)))

@testset "Acquisition instrument IDs" begin
    for n in (1, 2, 42017, typemax(UInt32))
        instrument = Codec.Instrument(n)
        @test UInt32(instrument) == Int(instrument) == n
        @test string(instrument) == string(n)
        @test Codec.declared_instrument(n) === instrument
        @test Codec.declared_instrument(string(n)) === nothing
        @test Codec.declared_instrument(string(n); allow_wire_value = true) === instrument
    end
end

@testset "Invalid acquisition IDs" begin
    for value in (0, -1, true, Int64(typemax(UInt32)) + 1)
        @test_throws ArgumentError Codec.Instrument(value)
        @test Codec.declared_instrument(value) === nothing
    end
    for value in (
        nothing,
        1.0,
        "classic",
        "copper",
        "Classic",
        "Copper",
        "0",
        "01",
        "+1",
        "4294967296",
    )
        @test Codec.declared_instrument(value; allow_wire_value = true) === nothing
    end
end

@testset "Phases belong to their lifecycle profile" begin
    @test "held" in Codec._phases(Codec.CALIBRATION_PROFILE)
    @test !("held" in Codec._phases(Codec.CORRECTION_PROFILE))
    @test "correcting" in Codec._phases(Codec.CORRECTION_PROFILE)
    @test !("correcting" in Codec._phases(Codec.CALIBRATION_PROFILE))
end

for (profile, prefix, phase, window) in (
    (Codec.CALIBRATION_PROFILE, "pipewireao.rtc.calibration-lifecycle", "held", nothing),
    (
        Codec.CORRECTION_PROFILE,
        "pipewireao.rtc.correction-lifecycle",
        "correcting",
        UInt64(2),
    ),
)
    @testset "Lifecycle capabilities for $phase" begin
        @test Client.profile_name(profile) == prefix * "/1"
        @test Client.capability_names(profile) == Tuple(
            prefix * "." * suffix for suffix in
            ("version", "instance", "owner-pid", "lifecycle", "last-token", "controllers")
        )
        @test Client.reply_endpoint(profile) == :lifecycle
        @test Client.lifecycle_type(profile) == Codec.ColdLifecycle
    end

    @testset "Command round trips for $phase" begin
        cursor = Codec.AcquisitionCursor(
            typemax(UInt64), UInt64(1) << 63, typemax(UInt64), UInt64(1) << 63
        )
        report_cursor = Codec.AcquisitionCursor(
            UInt64(1) << 63, typemax(UInt64), UInt64(1) << 63, typemax(UInt64)
        )
        instrument = Codec.Instrument(typemax(UInt32))
        snapshot = Codec.Snapshot(
            instrument, cursor, report_cursor, false, true, phase, true, false, window
        )
        for (op, name) in enumerate((:status, :pause, :resume, :reset, :connect, :shutdown))
            command = Codec.LifecycleCommand(name)
            bytes = Client.encode_request(profile, request(op), command)
            @test sizeof(bytes) <= 16 * 1024
            @test isempty(Envelope.decode_request(bytes)[2].values)
            @test Client.decode_request(profile, bytes)[2] == command
            completion = Client.encode_completion(
                profile, reply(op), Codec.Connected, snapshot, "ok"
            )
            @test sizeof(completion) <= 64 * 1024
            decoded = Client.decode_completion(profile, completion)
            @test decoded.header.operation == UInt32(op)
            @test decoded.snapshot.instrument === instrument
            @test decoded.snapshot.cursor == cursor
            @test decoded.snapshot.report_cursor == report_cursor
            @test decoded.snapshot.window == window
            @test decoded.snapshot.phase == phase
        end
    end

    @testset "Preparation without a cursor for $phase" begin
        preparing = Codec.Snapshot(
            Codec.Instrument(1),
            nothing,
            nothing,
            false,
            false,
            "initial",
            false,
            false,
            nothing,
        )
        @test Client.decode_completion(
            profile,
            Client.encode_completion(profile, reply(1), Codec.Preparing, preparing, ""),
        ).snapshot == preparing
        @test Client.decode_completion(
            profile,
            Client.encode_completion(profile, reply(1), Codec.Prepared, preparing, ""),
        ).snapshot == preparing
    end

    @testset "Failure replies for $phase" begin
        failed = Client.decode_completion(
            profile,
            Client.encode_failure(profile, reply(1; result = Int32(-22)), Codec.Fault),
        )
        @test failed.snapshot === nothing
        @test failed.message == "request expired or controller removed"
    end

    @testset "Rejection replies for $phase" begin
        rejected = Client.decode_rejection(
            profile,
            Client.encode_rejection(profile, reply(1; result = Int32(-22)), Codec.Fault),
        )
        @test rejected.lifecycle == Codec.Fault
        @test rejected.message == "request rejected"
    end

    @testset "Successful replies require a snapshot for $phase" begin
        @test_throws ArgumentError Client.encode_completion(
            profile, reply(1), Codec.Fault, nothing, ""
        )
        @test_throws ArgumentError Client.decode_completion(
            profile,
            Envelope.encode_completion(
                reply(1), ps(id(4), Pod(nothing), Pod("")); endpoint = :lifecycle
            ),
        )
    end

    @testset "Invalid lifecycle commands for $phase" begin
        @test_throws ArgumentError Client.encode_request(
            profile, request(1), Codec.LifecycleCommand(:pause)
        )
        @test_throws ArgumentError Client.decode_request(profile, request(1), ps(id(1)))
        @test_throws ArgumentError Client.decode_request(profile, request(7), ps())
        @test_throws ArgumentError Client.operation_id(
            profile, Codec.LifecycleCommand{:unknown}()
        )
    end

end

@testset "Unknown lifecycle operation" begin
    @test_throws ArgumentError Codec.LifecycleCommand(:unknown)
end

@testset "Conflicting snapshot states" begin
    @test_throws ArgumentError Codec.Snapshot(
        Codec.Instrument(1), nothing, nothing, true, true, "initial", false, false, nothing
    )
end

@testset "Snapshot phase encoding" begin
    @test_throws ArgumentError Codec.Snapshot(
        Codec.Instrument(1), nothing, nothing, false, false, "x"^65, false, false, nothing
    )
    @test_throws ArgumentError Codec.Snapshot(
        Codec.Instrument(1), nothing, nothing, false, false, "héld", false, false, nothing
    )
end

function snapshot(;
    cursor = Codec.AcquisitionCursor(1, 1, 0, 0), phase = "held", window = nothing
)
    return Codec.Snapshot(
        Codec.Instrument(1), cursor, nothing, false, false, phase, true, false, window
    )
end

connected(profile, sample) =
    Client.encode_completion(profile, reply(1), Codec.Connected, sample, "")

@testset "Connected acquisition needs a cursor with a generation" begin
    for cursor in (nothing, Codec.AcquisitionCursor(0, 0, 0, 0))
        @test_throws ArgumentError connected(Codec.CALIBRATION_PROFILE, snapshot(; cursor))
    end
end

@testset "Calibration has no run window" begin
    @test_throws ArgumentError connected(
        Codec.CALIBRATION_PROFILE, snapshot(; window = UInt64(1))
    )
end

@testset "Connected correction needs a positive run window" begin
    for window in (nothing, UInt64(0))
        sample = snapshot(; phase = "initial", window)
        @test_throws ArgumentError connected(Codec.CORRECTION_PROFILE, sample)
    end
end

@testset "Correction rejects a calibration phase" begin
    @test_throws ArgumentError connected(
        Codec.CORRECTION_PROFILE, snapshot(; window = UInt64(1))
    )
end

@testset "Missing report cursor stays absent" begin
    profile = Codec.CALIBRATION_PROFILE
    decoded = Client.decode_completion(profile, connected(profile, snapshot()))
    @test decoded.snapshot.report_cursor === nothing
end

function decode(body; profile = Codec.CALIBRATION_PROFILE, header = reply(1))
    bytes = Envelope.encode_completion(header, body; endpoint = :lifecycle)
    return Client.decode_completion(profile, bytes)
end

completion_body(fields) = ps(id(3), Pod(ps(fields...)), Pod(""))

@testset "Malformed lifecycle completion" begin
    fields = Codec._fields(Codec._snapshot_pod(snapshot()))
    for body in
        (ps(id(3)), ps(id(99), Pod(ps(fields...)), Pod("")), completion_body(fields[1:7]))
        @test_throws ArgumentError decode(body)
    end
end

@testset "Mismatched completion profile" begin
    fields = Codec._fields(Codec._snapshot_pod(snapshot()))
    @test_throws ArgumentError decode(
        completion_body(fields); profile = Codec.CORRECTION_PROFILE
    )
end

@testset "Unknown completion operation" begin
    fields = Codec._fields(Codec._snapshot_pod(snapshot()))
    header = Envelope.ReplyHeader(identity, Int64(42), Int64(1), UInt32(99), Int32(0))
    @test_throws ArgumentError decode(completion_body(fields); header)
end

@testset "Invalid snapshot field $index" for (index, replacement) in (
    (1, Pod(Int32(1))), (1, id(0)), (4, Pod(Int32(0))), (6, Pod("x"^65)), (9, Pod(Int64(1)))
)
    fields = Codec._fields(Codec._snapshot_pod(snapshot()))
    fields[index] = replacement
    @test_throws ArgumentError decode(completion_body(fields))
end

@testset "Malformed lifecycle cursor" begin
    valid = snapshot()
    cursor = Codec._fields(Codec._cursor_pod(valid.cursor))
    for (index, body) in (
        (2, ps(Pod(Int32(1)), cursor[2:4]...)),
        (2, ps(cursor[1:3]..., id(1))),
        (2, ps(cursor[1:3]...)),
        (3, ps(Pod(Int32(1)), cursor[2:4]...)),
    )
        fields = Codec._fields(Codec._snapshot_pod(valid))
        fields[index] = Pod(body)
        @test_throws ArgumentError decode(completion_body(fields))
    end
end

@testset "Lifecycle reply message limit" begin
    valid = snapshot()
    @test_throws ArgumentError Client.encode_completion(
        Codec.CALIBRATION_PROFILE, reply(1), Codec.Connected, valid, "x"^8193
    )
end

@testset "Lifecycle packet limits" begin
    @test_throws ArgumentError Client.decode_request(
        Codec.CALIBRATION_PROFILE, fill(UInt8(0), 16 * 1024 + 1)
    )
    @test_throws ArgumentError Client.decode_completion(
        Codec.CALIBRATION_PROFILE, fill(UInt8(0), 64 * 1024 + 1)
    )
end

end # module AcquisitionLifecycleCodecTests

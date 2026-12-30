module SessionClientTests
using Test, PipeWireAORTC
import Clocks
const S = PipeWireAORTC.SessionClient
const D = PipeWireAORTC.SessionDiscovery
const E = PipeWireAORTC.ControlCodec
const R = PipeWireAORTC.RunnerCodec
const C = PipeWireAORTC.SessionCodec
const identity = E.ControllerIdentity(UInt32(7), UInt64(8), Int64(9))

function completion(state; result = Int32(0), operation = UInt32(3))
    details = (
        running = state === R.Running,
        owned_nodes = UInt64(0),
        owned_links = UInt64(3),
        discarded_buffers = UInt64(0),
        discarded_by_sink = Dict{String,UInt64}(),
    )
    status = R.RunnerResult{:status,typeof(details)}(R.Observed, details)
    return C.Completion(
        E.ReplyHeader(identity, Int64(10), Int64(11), operation, result),
        state,
        status,
        nothing,
    )
end

@testset "fresh direct session lifecycle" begin
    for (state, expected) in (
        (R.Offline, :offline),
        (R.Configuring, :configuring),
        (R.Ready, :ready),
        (R.Running, :running),
        (R.Fault, :fault),
    )
        @test S.lifecycle(completion(state)) === expected
    end
    @test_throws ArgumentError S.lifecycle(completion(R.Ready; result = Int32(-1)))
    @test_throws ArgumentError S.lifecycle(completion(R.Ready; operation = UInt32(2)))
end

session_record() = D.SessionRecord(
    "Test session",
    "01234567-89ab-cdef-0123-456789abcdef",
    UInt32(getpid()),
    Int64(1),
    "/run/user/1000/absent",
    "rtc.session",
)

@testset "Invalid listings never initiate native selection" begin
    record = session_record()
    malformed = D.DiscoveryEntry(nothing, D.Malformed, "broken record")
    @test S.select_session(malformed; deadline_ns = Int64(0)).verification === D.Malformed
    retired = D.DiscoveryEntry(record, D.Replaced, "explicit new selection required")
    @test S.select_session(retired; deadline_ns = Int64(0)) === retired
    unverified = D.DiscoveryEntry(record, D.Unverified, "hint")
    @test S.select_session(unverified; deadline_ns = Int64(0)).verification ===
        D.Inaccessible
end

@testset "Selection checks its deadline" begin
    record = session_record()
    unverified = D.DiscoveryEntry(record, D.Unverified, "hint")
    @test_throws TypeError S.select_session(unverified; deadline_ns = 1.0)
    @test_throws OverflowError S.select_session(
        record.session_id; clock = Clocks.CachedNanoClock(typemax(Int64))
    )
end

@testset "Invalid session ID" begin
    @test_throws ArgumentError S.select_session("not-a-uuid")
end

@testset "Recovery inherits the verified session and token" begin
    record = session_record()
    status = D.FreshSessionStatus(
        record.session_id,
        record.owner_pid,
        record.incarnation,
        record.remote,
        record.node_name,
        UInt32(3),
        UInt64(7),
        Int64(11),
        :running,
        :rtc_session,
    )
    connection = S.Connection(D.SelectedSession(record, status), nothing)
    @test S.selected_status(connection) === status
    command = C.RunnerCommand(:session_start)
    op = C.operation_id(command)
    reply = completion(R.Running; operation = op)
    @test_throws ArgumentError S.check_step(connection, reply, command, R.Running)
    details = (state = R.Running,)
    valid = C.Completion(
        E.ReplyHeader(identity, record.incarnation, Int64(11), op, Int32(0)),
        R.Running, R.RunnerResult{:session_start,typeof(details)}(R.Completed, details), nothing,
    )
    @test S.check_step(connection, valid, command, R.Running) === nothing
    @test_throws ArgumentError S.check_step(connection, valid, command, R.Ready)
    @test_throws ArgumentError S.check_step(connection, valid, C.RunnerCommand(:reset), R.Running)
    @test S.render_direct(connection, valid)["state"] == "Running"
    recovery = PipeWireAORTC.CorrectionRecovery
    transport = recovery.SessionTransport(connection)
    @test recovery.transport_instance(transport) == status.incarnation
    @test recovery.transport_initial_token(transport) == status.query_token
end

@testset "Canonical UUIDs across locator, configuration and live profile" begin
    configuration = PipeWireAORTC.SessionConfiguration
    profile = PipeWireAORTC.SessionProfile
    id = "01234567-89ab-cdef-0123-456789abcdef"
    zero = "00000000-0000-0000-0000-000000000000"
    for parse_id in (configuration.session_uuid, profile._session_uuid, D._session_id)
        @test parse_id(id) == id
        for invalid in (id * "\n", id * "x", uppercase(id), replace(id, 'a' => '\0'))
            @test_throws Exception parse_id(invalid)
        end
    end
    @test configuration.session_uuid(zero) == D._session_id(zero) == zero
    @test_throws ArgumentError profile._session_uuid(zero)
end

@testset "Status command" begin
    @test S.parse_command(["status"]) isa S.RunnerCommand
end

@testset "Documented session client API" begin
    for name in
        (:select_session, :selected_status, :parse_command, :request!, :retryable_rejection)
        @test Base.ispublic(S, name)
        @test Docs.hasdoc(S, name)
    end
end

@testset "Retry only pre-dispatch refusals" begin
    header(code) = E.ReplyHeader(Int64(10), Int32(-code))
    for (code, message, retry) in (
        (Base.Libc.EBUSY, "Session operation already pending", true),
        (Base.Libc.ESTALE, "Session token already used or superseded", true),
        (Base.Libc.EBUSY, "Calibration reservation conflict", false),
        (Base.Libc.ESTALE, "Stale endpoint/controller incarnation", false),
    )
        failure = R.RunnerError("session", message)
        refusal = R.Rejection(header(code), R.Running, failure)
        @test S.retryable_rejection(refusal) == retry
    end
end

@testset "A failed completion cannot be retried" begin
    failure = R.RunnerError("session", "Session operation already pending")
    header = E.ReplyHeader(Int64(10), Int32(-Base.Libc.EBUSY))
    @test !S.retryable_rejection(R.Completion(header, R.Running, nothing, failure))
end

@testset "operator discovery never creates its registry" begin
    mktempdir() do directory
        chmod(directory, 0o700)
        withenv("XDG_RUNTIME_DIR" => directory) do
            @test D.existing_registry_directory() === nothing
            @test isempty(readdir(directory))
            app = joinpath(directory, "pipewireao-rtc")
            mkdir(app; mode = 0o700)
            @test D.existing_registry_directory() === nothing
            registry = D.registry_directory()
            before = sort(readdir(registry))
            @test isempty(D.list_sessions(registry))
            @test readdir(registry) == before
            @test !ispath(joinpath(registry, ".lock"))
            chmod(registry, 0o755)
            @test_throws ArgumentError D.existing_registry_directory()
            chmod(registry, 0o700)
        end
    end
end
end

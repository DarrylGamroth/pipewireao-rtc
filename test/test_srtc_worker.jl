module SRTCWorkerTests

using Test, PipeWireAO, PipeWireAORTC

const P = PipeWireAORTC.ParameterSource
const E = PipeWireAORTC.ControlCodec
const R = PipeWireAORTC.RunnerCodec
const S = PipeWireAORTC.MediaSession
const CLI = PipeWireAORTC.RunnerCommands

@testset "Native scalar proposals have no publication or adoption receipt" begin
    controller = E.ControllerIdentity(UInt32(3), UInt64(4), Int64(5))
    cmd = CLI.parse(["srtc-property", "science", "loop:gain", "select", "2"])
    op = R.operation_id(cmd)
    @test op == UInt32(19)
    header = E.RequestHeader(controller, Int64(1), Int64(2), op, Int64(1_000_000))
    @test R.decode_request(R.encode_request(header, cmd))[2].args == cmd.args
    request = S.Request(op; payload = cmd.args, controller = S.Identity(3, 4, 5, 42))
    forwarded = S.parameter_request(request)
    @test forwarded.property && forwarded.controller == controller
    @test P.Client.decode_request(P.PROFILE, P.Client.encode_request(P.PROFILE, header, forwarded)) ==
        (header, forwarded)
    for x in (-0.25f0, -0.25)
        reply = E.ReplyHeader(controller, Int64(1), Int64(2), op, Int32(0))
        encode(v) = P.Client.encode_completion(P.PROFILE, reply, "science", "loop:gain",
            Int64(0), false, false, "", v)
        @test P.Client.decode_completion(P.PROFILE, encode(x)).proposal === x
        @test_throws ArgumentError encode(nothing)
        @test_throws ArgumentError encode(NaN)
    end
    row = Dict("graph" => "science", "property" => "loop:gain", "type" => "Float32",
        "minimum" => -0.5, "maximum" => -0.01, "srtc" => Dict("provider" => "Provider"))
    slot = only(P.property_slots([row]))
    @test P.check_proposal(slot, -0.5f0) === -0.5f0
    for bad in (0.0f0, NaN32, Inf32, -0.6f0, -0.25)
        @test_throws ArgumentError P.check_proposal(slot, bad)
    end
    @test_throws ArgumentError P.property_slots([row, row])
    magnitude = merge(row, Dict("minimum" => 0.0, "maximum" => 0.5, "polarity" => -1))
    @test P.property_value(slot, -0.25f0) === -0.25f0
    for T in (Float32, Float64), polarity in (-1, 1)
        binding = merge(magnitude, Dict("type" => string(T), "polarity" => polarity))
        calibrated = only(P.property_slots([binding]))
        @test P.check_proposal(calibrated, T(0.25)) === T(0.25)
        @test P.property_value(calibrated, T(0.25)) === T(polarity * 0.25)
        @test P.property_value(calibrated, -zero(T)) === zero(T)
        for invalid in (T(-0.25), T(0.6), T(NaN), T(Inf))
            @test_throws ArgumentError P.property_value(calibrated, invalid)
        end
    end
    for polarity in (true, false, 0, 2, -2, -1.0, "1", nothing)
        @test_throws ArgumentError P.property_slots([merge(magnitude, Dict("polarity" => polarity))])
    end
    @test_throws ArgumentError P.property_slots([merge(row, Dict("polarity" => -1))])
    mktempdir() do dir
        launch = PipeWireAORTC.SessionLaunch
        write(joinpath(dir, "client.conf"), "{}")
        spec = Dict("client" => Dict("rtc" => "client.conf"))
        session = Dict("srtc-properties" => [magnitude], "graphs" => [Dict("node.name" => "science")])
        function generate(name)
            return launch.write_parameter_config!(joinpath(dir, name), dir, spec, session,
                [], Dict{String,String}(), [])
        end
        properties = P.PropertySlot[]
        @test isempty(P.read_declarations(generate("scalar"), Base.Event(true); properties))
        @test only(properties).property == "loop:gain"
        @test only(properties).lower === 0f0
        @test only(properties).polarity === Int8(-1)
        empty!(session["graphs"])
        @test_throws launch.LaunchError generate("missing")
    end
    for (key, value) in (("graph", "@source"), ("property", "gain"), ("type", "Bool"),
        ("minimum", 1), ("maximum", Inf), ("extra", true))
        @test_throws ArgumentError P.property_slots([merge(row, Dict(key => value))])
    end
end

@testset "SRTC command and parameter declarations" begin
    controller = E.ControllerIdentity(UInt32(3), UInt64(4), Int64(5))
    command = P.SRTCRequest("project", "matrix", "elevated", 1)
    operation = P.Client.operation_id(P.PROFILE, command)
    header = E.RequestHeader(controller, Int64(1), Int64(2), operation, Int64(1_000_000))
    wire = P.Client.encode_request(P.PROFILE, header, command)
    @test P.Client.decode_request(P.PROFILE, wire) == (header, command)
    @test_throws ArgumentError P.SRTCRequest("project", "matrix", "", 1)
    @test_throws ArgumentError P.SRTCRequest("project", "matrix", "a", -1)
    @test_throws ArgumentError P.SRTCRequest("project", "matrix", "a", true)
    receipt = [R._pod("project"), R._pod("matrix"), R._pod(Int64(2)), R._pod(false)]
    submitted = R._decode_details(operation, receipt, R.Running)
    @test CLI._render_result(submitted, R.Running)["sequence"] == 2
    @test !submitted.details.active_adoption_observed
    receipt[3] = R._pod(Int64(0))
    @test_throws ArgumentError R._decode_details(operation, receipt, R.Running)
    @test_throws ArgumentError P.SRTCRequest("project", "matrix", "x"^129, 1)
    @test_throws ArgumentError P.Client.decode_request(P.PROFILE, header, P._struct())
    runner = CLI.parse(["srtc", "project", "matrix", "elevated", "1"])
    @test R.operation_id(runner) == operation
    @test R.decode_request(R.encode_request(header, runner))[2].args == runner.args
    @test_throws ArgumentError CLI.parse(["srtc", "project", "matrix", "cold", "-1"])
    @test_throws ArgumentError CLI.parse(["srtc", "project", "matrix", "x"^129, "0"])
    @test_throws ArgumentError S.parameter_request(S.Request(operation; payload=runner.args))
    origin = S.Identity(3, 4, 5, 42)
    request = S.Request(operation; payload=runner.args, controller=origin)
    @test S.operation(request) == operation
    forwarded = S.parameter_request(request)
    @test forwarded.controller == controller
    native = P.Client.encode_request(P.PROFILE, header, forwarded)
    @test P.Client.decode_request(P.PROFILE, native) == (header, forwarded)
    @test_throws ArgumentError R.decode_request(native)
    mktempdir() do dir
        path = joinpath(dir, "sources.json")
        function read_sources(rows...)
            P.Common.write_json(path, Dict("version" => 2, "sources" => collect(rows)))
            P.read_declarations(path, Base.Event(true))
        end
        file = (; node_name="test.file", graph="project", inlet="file", shape=[2, 3],
            element_type="F32_LE", layout="column-major", schema="test/calibration")
        row = (; file..., node_name="test.worker", inlet="matrix",
            srtc=(; provider="TestProvider", settings=Dict("key" => 3)))
        withenv("PIPEWIREAO_RTC_PARAMETER_BYTES" => "48",
                "PIPEWIREAO_RTC_PARAMETER_LIVE_BYTES" => "120") do
            a, b = read_sources(file, row)
            @test length(a.bytes) == 24 && isnothing(a.srtc)
            @test isempty(b.bytes) && b.srtc.provider == :TestProvider
            @test b.srtc.worker === nothing
            @test b.format.shape == (2, 3)
            @test b.stride == 8
            withenv("PIPEWIREAO_RTC_PARAMETER_LIVE_BYTES" => "119") do
                @test_throws ArgumentError read_sources(row, file)
                @test_throws ArgumentError read_sources(file, row)
            end
            @test_throws ArgumentError read_sources((; row..., initial_artifact=(; path="x")))
            for srtc in (nothing, "pkg", (; provider="bad.name"), (; provider="X", bogus=1),
                    (; provider="X", settings=true))
                @test_throws ArgumentError read_sources((; row..., srtc))
            end
        end
    end
end

end

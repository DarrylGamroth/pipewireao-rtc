using Test, PipeWireAORTC, PipeWireAO
using FilterGraphPipeWire, FilterGraphs

include("control_private_core.jl")
include("helpers/analysis_capture_fixture.jl")

const Common = PipeWireAORTC.Common
const Store = PipeWireAORTC.ConfigurationStore

@testset "Finite native analysis registers FITS products with explicitly linked outputs" begin
    with_control_private_core(; telemetry_loop = true) do remote, directory, _
        name = "capture-explicit"
        output_links = [
            Dict("output" => "$name:$port", "input" => "analysis-explicit-$port:input_1")
            for port in OUTPUTS
        ]
        path = analysis_capture_configuration(directory, name; output_links)
        formats = capture_output_formats(directory)

        log_path = joinpath(directory, "analysis.log")
        receipt_path = joinpath(ENV["PIPEWIREAO_RUNTIME_DIR"], "$name-capture.json")
        state = joinpath(directory, "state")
        expected_mean = Float32[1 2; 2 4]
        frame = vec(expected_mean)
        metadata_seen = Threads.Atomic{Bool}(false)
        loop = ThreadLoop("analysis.capture.explicit")
        context, core, registry = with_thread_loop_lock(loop) do _
            context = Context(loop)
            core = CoreConnection(context; properties = Dict("remote.name" => remote))
            context, core, Registry(core)
        end
        start!(loop)
        source = child = nothing
        sinks = Stream[]
        open(log_path, "w+") do log
            try
                with_thread_loop_lock(loop) do _
                    for (port, descriptor) in pairs(formats)
                        seen = port === Symbol("sample-count") ? metadata_seen : nothing
                        connect_analysis_sink!(sinks, core, port, descriptor, seen)
                    end
                end
                format = NdArrayFormat(
                    NdArray.F32_LE, (2, 2);
                    layout = NdArray.ROW_MAJOR, rate = SPA.Fraction(1000, 1),
                )
                source = NdArraySource(
                    core, "analysis-test-source", zeros(Float32, 4), format;
                    schema = "test/analysis-samples-f32/1",
                    properties = Dict("node.loop.name" => "telemetry-loop"),
                )
                start!(source)
                child = start_analysis_capture(path, remote, state, log)
                wait_proof(180, "finite analysis readiness"; check = () -> begin
                    process_exited(child) && error("analysis exited before input")
                end) do
                    occursin("PIPEWIREAO_ANALYSIS_READY name=$name links=7", read(log_path, String))
                end

                for sequence in UInt64(1):UInt64(80)
                    (isfile(receipt_path) || process_exited(child)) && break
                    try
                        token = submit_capture_frame!(source, frame, sequence)
                        wait_array_source!(source, token; timeout_ns = 2_000_000_000)
                    catch
                        # A submit racing the completed capture can lose its Link.
                        wait_proof(() -> process_exited(child), 10, "analysis exit after input withdrawal")
                        break
                    end
                    sleep(0.02)
                end
                wait_proof(() -> process_exited(child), 30, "finite analysis completion")
                @test success(child)
                receipt = Common.read_json(receipt_path)
                @test receipt["state"] == "registered"
                roundtrip(registry)
                @test isempty(nodes(registry, name))
                @test isempty(nodes(registry, "$name.discard."; prefix = true))
                @test metadata_seen[]
                store = Store.Store(joinpath(state, "pipewireao/configuration"))
                for (port, expected, units) in (
                    ("mean", expected_mean, "adu"),
                    ("variance", zeros(Float32, 2, 2), "adu^2"),
                    ("stddev", zeros(Float32, 2, 2), "adu"),
                )
                    artifact = receipt["artifacts"][port]
                    @test artifact["manifest"]["metadata"]["sample_count"] == 8
                    @test artifact["manifest"]["preparation"]["BUNIT"] == units
                    PipeWireAORTC.Artifacts.FITS(Store.read_artifact(store, artifact["id"])) do fits
                        @test read(fits[1]) == expected
                    end
                end
            catch
                flush(log)
                for line in last(split(read(log_path, String), '\n'), 30)
                    println(stderr, first(line, min(length(line), 400)))
                end
                rethrow()
            finally
                child === nothing || stop_proof_child!(child, "finite analysis child")
                source === nothing || close(source)
                with_thread_loop_lock(loop) do _
                    foreach(close, sinks)
                    close(registry)
                    close(core)
                    close(context)
                end
                close(loop)
            end
        end
    end
end

@testset "Finite capture records an incomplete outcome if its discard factory is absent" begin
    check_missing_discard_factory()
end

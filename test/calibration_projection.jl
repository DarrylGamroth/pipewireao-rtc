using Sockets, Test
using PipeWireAORTC, FilterGraphAlgorithms, FilterGraphPipeWire, FilterGraphs
using AdaptiveOpticsCalibration, AdaptiveOpticsSim, AdaptiveOpticsSimPipeWireHIL

const Calibration = PipeWireAORTC.InstrumentCalibration
const Control = PipeWireAORTC.ControlClient

include("helpers/calibration_application.jl")

@testset "Calibration execution consumes manifest-verified graph and FITS snapshots" begin
    extension = Base.get_extension(PipeWireAORTC, :PipeWireAORTCGraphExt)
    document = Dict("filter.graph" => Dict(
        "nodes" => [Dict(
            "type" => "ndarray", "name" => "pixels", "label" => "pixel-calibration-u16-f32",
            "config" => Dict(
                "image_size" => [2, 3],
                "initial_flat" => nothing, "initial_background" => nothing,
            ),
        )],
        "inputs" => ["pixels:raw", "pixels:background"],
        "outputs" => ["pixels:calibrated"],
    ))
    report = Dict(
        "recipe" => Dict("kind" => "pixel-calibration"),
        "source_prescription_identity" => "pixel-calibration-fixture",
        "source_graph_sha256" => repeat("a", 64),
    )
    background = Float32[1 2 3; 4 5 6]
    raw = fill(UInt16(10), size(background))
    function calibrated(graph; background_override = nothing)
        try
            background_override === nothing ||
                FilterGraphs.replace_parameters!(graph, :background => background_override)
            outputs = (; calibrated = zeros(Float32, size(background)))
            @test FilterGraphs.process!(outputs, graph, (; raw)) == (; calibrated = true)
            return outputs.calibrated
        finally
            FilterGraphPipeWire.close_execution(graph)
        end
    end

    mktempdir() do root
        bundle = joinpath(root, "calibration")
        tagged = merge(report, Dict("method" => "test-background"))
        Calibration.write_bundle(
            bundle, tagged, Dict(), document, Dict(:background => background)
        )
        @test_throws r"requires an instrument validator" Calibration.prepare_bundle_graph(
            bundle
        )
        @test_throws r"instrument rejected" Calibration.prepare_bundle_graph(
            bundle; validate = Returns(false)
        )
        function validate(verified, graph, prepared)
            @test verified.report["method"] == "test-background"
            @test graph == document
            return Dict(prepared)[:background].data == background
        end
        @test calibrated(Calibration.prepare_bundle_graph(bundle; validate)) ==
            raw .- background
    end

    mktempdir() do root
        bundle = joinpath(root, "calibration")
        Calibration.write_bundle(bundle, report, Dict(), document, Dict(:background => background))
        @test calibrated(Calibration.prepare_bundle_graph(bundle)) == raw .- background
        @test calibrated(
            Calibration.prepare_bundle_graph(bundle); background_override = zeros(Float32, size(background)),
        ) == raw

        verified = PipeWireAORTC.CalibrationBundles.read_snapshot(bundle)
        path = verified.bundle.graph
        replacement = deepcopy(document)
        replacement["filter.graph"]["outputs"] = [
            Dict("name" => "different", "endpoint" => "pixels:calibrated"),
        ]
        PipeWireAORTC.ScienceExport.write_spa_config(path, replacement)
        @test_throws r"graph_sha256 mismatch" Calibration.prepare_bundle_graph(bundle)
        @test calibrated(extension.prepare_bundle_graph(verified)) == raw .- background
    end

    mktempdir() do root
        bundle = joinpath(root, "calibration")
        Calibration.write_bundle(bundle, report, Dict(), document, Dict(:background => background))
        verified = PipeWireAORTC.CalibrationBundles.read_snapshot(bundle)
        replacement = joinpath(root, "replacement.fits")
        Calibration.write_fits(replacement, fill(7f0, size(background)))
        mv(replacement, verified.bundle.artifacts["background.fits"]; force = true)
        @test_throws r"artifact hash mismatch: background.fits" extension.prepare_bundle_graph(verified)
    end

    mktempdir() do root
        bundle = joinpath(root, "composition")
        Calibration.write_bundle(
            bundle, report, Dict(), Dict("filter.composition" => Dict("shared" => "shared.conf")),
            Dict(),
        )
        @test_throws r"composition files are outside its manifest" Calibration.prepare_bundle_graph(bundle)
    end
end

@testset "Calibration projections retain the controller's FITS authority" begin
    mktempdir() do application
        background = reshape(Float32.(1:24), 4, 6)
        graph = write_calibration_controller(application, background)
        rtc = dirname(graph)
        replacement = joinpath(rtc, "captured-background.fits")
        Calibration.write_fits(replacement, 2 .* background)
        source = PipeWireAORTC.Artifacts.FITSArtifact(replacement; axes = (2, 1))
        input = (raw = "pixels:raw",)
        output = (calibrated = "pixels:calibrated",)

        @test_throws r"cannot be a probe/data cut" Calibration.calibration_graph(
            application;
            inputs = merge(input, (; background = "pixels:background")),
            outputs = output,
        )
        @test_throws r"does not reach a selected output" Calibration.calibration_graph(
            application;
            inputs = merge(input, (; extra = "conditioner:requested")),
            outputs = output,
        )
        @test_throws r"unknown external Parameter Port override" Calibration.calibration_graph(
            application;
            inputs = input,
            outputs = output,
            parameter_sources = Dict(:missing => source),
        )

        frontend = command = nothing
        try
            frontend = Calibration.calibration_graph(
                application;
                inputs = input,
                outputs = output,
                parameter_sources = Dict(:background => source),
            )
            command = Calibration.calibration_graph(
                application;
                inputs = (; requested = "conditioner:requested"),
                outputs = (:demanded, Symbol("constraint-feedback")),
            )
            format = FilterGraphs.output_formats(frontend.graph).calibrated
            @test format.element_type === Float32 && format.shape == size(background)
            @test frontend.parameters[:background] == 2 .* background
            @test frontend.parameter_sha256[:background] == Calibration.digest(replacement)
            @test frontend.source_graph_sha256 ==
                command.source_graph_sha256 == Calibration.digest(graph)
            @test Calibration.read_parameters(application)[:background] == background
            @test isempty(command.parameters)

            # A private path passes admission. The changed FITS snapshot must
            # be detected before starting a core connection or simulator.
            Calibration.write_fits(replacement, 3 .* background)
            chmod(application, 0o700)
            remote = joinpath(application, "unused.sock")
            socket = listen(remote)
            try
                @test_throws r"source changed after projection preparation" Calibration.prepare_initial_calibration(
                    application,
                    remote,
                    frontend,
                    command;
                    reference = zeros(Float32, 2),
                    name = "test.stale-calibration",
                    instance = Int64(81),
                    deadline = Control.monotonic() + 60,
                )
            finally
                close(socket)
            end
        finally
            frontend === nothing || close(frontend)
            command === nothing || close(command)
        end
    end
end

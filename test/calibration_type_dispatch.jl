# Optional CPU interface checks using real prepared graph types, without a
# PipeWire core, optical propagation or device.
module CalibrationTypeDispatchTests
using Test, PipeWireAO, PipeWireAORTC, FilterGraphAlgorithms, FilterGraphPipeWire
using FilterGraphs
using AdaptiveOpticsSim, AdaptiveOpticsSimPipeWireHIL, AdaptiveOpticsCalibration
using AdaptiveOpticsSim.AlgorithmGraphs: hil_boundary_status, hil_frame_buffer

include("aos_graph_documents.jl")
include("independent_camera_configuration.jl")
const C = Base.get_extension(PipeWireAORTC, :PipeWireAORTCCalibrationExt)
const G = Base.get_extension(PipeWireAORTC, :PipeWireAORTCGraphExt)
const FGA = FilterGraphAlgorithms

@testset "calibration rates dispatch without changing native fractions or admission" begin
    format = NdArrayFormat(
        PipeWireAO.NdArray.F32_LE, (3,); layout = PipeWireAO.NdArray.ROW_MAJOR
    )
    fraction = PipeWireAO.SPA.Fraction(500, 1)
    @test C.calibration_rate(fraction) === fraction
    for rate in (fraction, 500//1, (500, 1), [500, 1])
        actual = C.calibration_probe_format(format, rate)
        @test (actual.rate.num, actual.rate.denom) == (500, 1)
        @test actual.shape == (3,) && actual.layout == PipeWireAO.NdArray.ROW_MAJOR
    end
    @test_throws ArgumentError C.calibration_probe_format(format, 0//1)
    @test_throws ArgumentError C.calibration_probe_format(
        NdArrayFormat(
            PipeWireAO.NdArray.F32_LE, (2, 3); layout = PipeWireAO.NdArray.ROW_MAJOR
        ),
        fraction,
    )
    @test_throws ArgumentError C.calibration_probe_format(
        NdArrayFormat(
            PipeWireAO.NdArray.I32_LE, (3,); layout = PipeWireAO.NdArray.ROW_MAJOR
        ),
        fraction,
    )
end

@testset "composition warmup dispatch preserves independent and simultaneous arrivals" begin
    mktempdir() do directory
        composition = FilterGraphs.prepare_composition(
            independent_camera_configuration(directory; closed = true); algorithms = FGA.algorithms()
        )
        try
            @test G.validate_owner_feedback(composition, nothing) === nothing
            @test_throws ArgumentError G.validate_owner_feedback(
                composition, :left_feedback => :right_feedback
            )
            formats = FilterGraphs.input_formats(composition)
            input = Symbol("left-image")
            other = Symbol("right-image")
            options = (;
                execution = "complete-frame", feedback = nothing, capture_backend = nothing
            )
            warmup = (;
                input, exposure_duration_ns = 10_000_000, trigger_high_is_fringed = true
            )
            @test G.chopped_warmup_input(composition, formats, input)
            @test !G.chopped_warmup_input(composition.graph, formats, input)
            samples = G.chopped_warmup_samples(composition, options, warmup)
            @test length(samples) == 5
            @test all(sample -> keys(sample.inputs) == (input,), samples[1:3])
            @test keys(samples[4].inputs) == (other,)
            @test keys(samples[5].inputs) == keys(formats)
            @test all(image -> image == ones(Float32, 2, 3), values(samples[5].inputs))
            @test samples[1].expected === FGA.SccPixelResidualIncompletePair
            @test samples[5].expected === nothing
            @test getproperty(samples[5].metadata, input).sequence == 4
            @test getproperty(samples[5].metadata, other).sequence == 2
            @test getproperty(samples[5].metadata, input).chopped_image_kind ==
                FGA.ChoppedImageUnfringed
            @test_throws ArgumentError G.chopped_warmup_samples(
                composition, options, merge(warmup, (; input = :absent))
            )
        finally
            FilterGraphPipeWire.close_execution(composition)
        end
    end
end

function first_camera_outputs(composition)
    camera = Symbol("left-image")
    inputs = NamedTuple{(camera,)}((ones(Float32, 2, 3),))
    acquisition = FGA.SampleAcquisitionIdentity(ntuple(_ -> UInt8(1), 16), 1, 1)
    metadata = NamedTuple{(camera,)}((FGA.SampleMetadata(1; terminal = true,
        acquisition_identity = acquisition,
        reference_timestamp = FGA.SampleReferenceTimestamp(UInt64(1))),))
    outputs = map(format -> zeros(format.element_type, format.shape),
        FilterGraphs.output_formats(composition))
    available = FilterGraphs.process!(outputs, composition, inputs, metadata)
    @test available.command
    @test outputs.command == zeros(Float32, 6)
    return (; available, outputs)
end

function retained_graph_files()
    filter(readdir("/proc/self/fd"; join = true)) do path
        islink(path) && startswith(readlink(path), "/memfd:pipewireao-retained-graph ")
    end
end

@testset "retained composition has sealed declarations and fresh open controllers" begin
    mktempdir() do directory
        path = independent_camera_configuration(directory; closed = false)
        prefix = String(PipeWireAO.LibPipeWire.PipeWireAO_jll.artifact_dir)
        withenv("PIPEWIREAO_PREFIX" => prefix, "TMPDIR" => "/proc") do
            document = G.persistent_graph_document(path)
            files = PipeWireAORTC.GraphOwner.composition_files(document, path)
            shared = read(last(files))
            existing = retained_graph_files()
            write(last(files), read(path))
            @test_throws "persistent composition members must be ordinary graphs" G.retain_graph_configuration(path)
            @test retained_graph_files() == existing
            write(last(files), shared)

            configuration = G.retain_graph_configuration(path)
            try
                @test length(setdiff(retained_graph_files(), existing)) == length(files) + 1
                branch_path = G.configuration_path(first(configuration.files))
                @test_throws SystemError open(branch_path, "r+") do file
                    write(file, UInt8(0))
                    flush(file)
                end
                algorithms = FGA.algorithms()
                properties = ("left-integrator:closed", "right-integrator:closed")
                first_attachment = G.prepare_persistent_graph(configuration, algorithms)
                expected, identity = try
                    @test G.check_persistent_corrections(first_attachment, properties) === nothing
                    @test_throws "composition does not support single-frame ingress" FilterGraphPipeWire.PipeWireNode(
                        first_attachment; connect = false, ingress = (; var"left-image" = Base.identity)
                    )
                    observer = Returns(nothing)
                    node = FilterGraphPipeWire.PipeWireNode(
                        first_attachment; connect = false, frame_observer = observer
                    )
                    try
                        @test node.owner.frame_observer.callback === observer
                    finally
                        close(node)
                    end
                    outputs = first_camera_outputs(first_attachment)
                    FilterGraphs.replace_properties!(first_attachment, first(properties) => true)
                    @test_throws ArgumentError G.check_persistent_corrections(first_attachment, properties)
                    outputs, FilterGraphs.composition_observation(first_attachment).identity
                finally
                    FilterGraphPipeWire.close_execution(first_attachment)
                end

                write(first(files), "replaced branch")
                foreach(rm, [path; files[2:end]])
                next_attachment = G.prepare_persistent_graph(configuration, algorithms)
                try
                    @test G.check_persistent_corrections(next_attachment, properties) === nothing
                    @test FilterGraphs.composition_observation(next_attachment).sequence == 0
                    @test first_camera_outputs(next_attachment) == expected
                    @test FilterGraphs.composition_observation(next_attachment).identity.domain != identity.domain
                finally
                    FilterGraphPipeWire.close_execution(next_attachment)
                end
            finally
                PipeWireAORTC.GraphOwner.close_persistent_owner((; configuration))
            end
            @test retained_graph_files() == existing
        end
    end
end

@testset "detector warmup publishes a priming result" begin
    mktempdir() do directory
        path = joinpath(directory, "detector-difference.conf")
        write(
            path,
            """
            filter.graph = {
                nodes = [
                    { name = pair type = ndarray label = chopped-detector-difference-f32
                      config = { image_size = [ 2 3 ] input_schema = "test/image/1" } }
                ]
                inputs = [ { name = image endpoint = "pair:image" } ]
                outputs = [
                    { name = difference endpoint = "pair:difference" }
                    { name = pair-status endpoint = "pair:pair-status" }
                ]
            }
            """,
        )
        graph = FilterGraphPipeWire.prepare_service_graph(path; algorithms = FGA.algorithms())
        try
            options = (;
                execution = "complete-frame", feedback = nothing, capture_backend = nothing
            )
            warmup = (;
                input = :image, exposure_duration_ns = 10_000_000, trigger_high_is_fringed = true
            )
            samples = G.chopped_warmup_samples(graph, options, warmup)
            @test length(samples) == 3
            @test all(sample -> sample.expected === nothing, samples)
        finally
            FilterGraphPipeWire.close_execution(graph)
        end
    end
end

function named_calibration_document!(path, secondary_basis)
    common = PipeWireAORTC.Common
    document = common.read_yaml(path)
    graph = document["graphs"]["calibration"]
    secondary = deepcopy(only(graph["nodes"]))
    secondary["name"] = "secondary"
    secondary["config"]["mode_count"] = 1
    push!(graph["nodes"], secondary, Dict(
        "name" => "combined", "type" => "pupil_opd_composition_f32",
        "config" => Dict(
            "resolution" => 2, "uncompensated_opd_schema" => "test.export.opd/1",
            "surface_opd_schema" => "test.export.opd/1",
            "pupil_opd_schema" => "test.export.opd/1",
        ),
    ))
    push!(graph["inputs"], Dict(
        "name" => "secondary", "binding" => "secondary_command",
        "destination" => "secondary.coefficients",
    ))
    append!(graph["parameters"], [
        Dict("destination" => "secondary.basis", "binding" => "secondary_basis"),
        Dict("destination" => "secondary.pupil_support", "binding" => "support"),
    ])
    graph["links"] = [
        Dict("source" => "modal.opd", "destination" => "combined.uncompensated_opd"),
        Dict("source" => "secondary.opd", "destination" => "combined.surface_opd"),
    ]
    only(graph["outputs"])["source"] = "combined.pupil_opd"
    document["graphs"]["production"] = deepcopy(graph)
    document["hil"] = Dict(
        "command" => ["modal.coefficients", "secondary.coefficients"],
        "frame" => "combined.pupil_opd",
    )
    wire = only(document["wire_contracts"])
    for field in ("command_schema", "command_scale")
        wire[field] = Dict("command" => wire[field], "secondary" => wire[field])
    end
    bindings = document["bindings"]
    bindings["secondary_command"] = merge(bindings["command"], Dict("shape" => [1]))
    bindings["secondary_basis"] = merge(bindings["basis"], Dict(
        "path" => "secondary.fits", "shape" => [2, 2, 1],
    ))
    fits_path = joinpath(dirname(dirname(path)), "secondary.fits")
    PipeWireAORTC.Artifacts.FITSIO.FITS(fits_path, "w") do fits
        write(fits, secondary_basis)
    end
    common.write_yaml(path, document)
end

@testset "offline HIL calibration frames adopt scalar and named figures" begin
    mktempdir() do directory
        (; path, basis) = modal_simulation_source(directory)
        configuration = PipeWireAORTC.InstrumentConfiguration
        calibration_frame! = PipeWireAORTC.InstrumentCalibration.calibration_frame!
        support = Bool[1 0; 1 1]
        primary(figure) = (basis[:, :, 1] .* figure[1] .+ basis[:, :, 2] .* figure[2]) .* support
        first = Float32[1, -2]
        second = Float32[-3, 4]

        scalar = configuration.prepare_system(path; calibration = true)
        @test_throws "first calibration frame must be flat" calibration_frame!(scalar, first)
        @test hil_boundary_status(scalar.boundary).frame_sequence == 0
        flat = calibration_frame!(scalar, zeros(Float32, 2))
        @test flat === hil_frame_buffer(scalar.boundary) && all(iszero, flat)
        for (sequence, figure) in enumerate((first, second))
            frame = calibration_frame!(scalar, figure)
            @test frame === flat && frame == primary(figure)
            status = hil_boundary_status(scalar.boundary)
            @test (status.frame_sequence, status.active_command_sequence) == (sequence + 1, sequence)
        end

        secondary_basis = -2 .* basis[:, :, 1:1]
        named_calibration_document!(path, secondary_basis)
        named = configuration.prepare_system(path; calibration = true)
        @test_throws "initial calibration frame must be flat" calibration_frame!(
            named, (command = zeros(Float32, 2), secondary = Float32[1]),
        )
        @test hil_boundary_status(named.boundary).frame_sequence == 0
        flat = calibration_frame!(named, (command = zeros(Float32, 2), secondary = Float32[0]))
        @test flat === hil_frame_buffer(named.boundary) && all(iszero, flat)
        for (sequence, figure, secondary) in ((1, first, 2f0), (2, second, -1f0))
            # Reverse the literal field order to prove the boundary adopts by name.
            frame = calibration_frame!(named, (secondary = [secondary], command = figure))
            expected = primary(figure) .+ secondary .* secondary_basis[:, :, 1] .* support
            @test frame === flat && frame == expected
            status = hil_boundary_status(named.boundary)
            @test (status.frame_sequence, status.active_command_sequence) == (sequence + 1, sequence)
        end
    end
end
end

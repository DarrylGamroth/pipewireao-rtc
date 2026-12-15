module ModalControlTests

using Test, LinearAlgebra, PipeWireAORTC, FilterGraphAlgorithms, FilterGraphs
using AdaptiveOpticsCalibration
using FilterGraphPipeWire

const K = PipeWireAORTC.InstrumentCalibration
const SH = AdaptiveOpticsCalibration.ShackHartmann
const Common = PipeWireAORTC.Common

branch(n, limit; pole = 0) = Dict{String,Any}(
    "gain" => 1, "pole" => pole, "lower" => fill(-limit, n), "upper" => fill(limit, n)
)
function recipe()
    modes = [
        Dict{String,Any}(
            "id" => name, "units" => "rad", "removal" => "full", "allocation" => "exclusive"
        ) for name in ("tip", "tilt", "focus")
    ]
    modes[3]["removal"] = Dict("lowpass_hz" => 125)
    modes[3]["low_input"] = Dict("lowpass_hz" => 125)
    return Dict{String,Any}(
        "version" => 1,
        "frame_period_s" => 0.001,
        "measurement_units" => "px",
        "tsvd_rtol" => 1e-6,
        "roundtrip_atol" => 1e-5,
        "modes" => modes,
        "high" => branch(4, 8),
        "low" => branch(3, 2),
    )
end

function with_graph(f, spec; R = Matrix{Float64}(I, 4, 4), B = R[:, 1:3], A = B')
    (; document, parameters) = K.modal_control_graph(spec, R, A, B)
    graph = FilterGraphs.prepare_graph(
        document; algorithms = FilterGraphAlgorithms.algorithms()
    )
    try
        FilterGraphs.replace_parameters!(
            graph, (Symbol(k) => v for (k, v) in parameters)...
        )
        f(graph)
    finally
        FilterGraphPipeWire.close_execution(graph)
    end
end

function frame(graph, slopes, low_modes)
    slopes = permutedims(reshape(slopes, 2, :))
    outputs = (;
        stage = zeros(Float32, 3),
        stage_feedback = zeros(Float32, 3),
        dm = zeros(Float32, 4),
        dm_feedback = zeros(Float32, 4),
        dm_modes = zeros(Float32, 3),
    )
    result = FilterGraphs.process!(outputs, graph, (; slopes, low_modes))
    @test all(values(result))
    return outputs
end

@testset "Simultaneous LGS, natural guide and focus channels" begin
    with_graph(recipe()) do graph
        first = frame(graph, Float32[2, 3, 1, 4], Float32[3, -4, 1])
        @test first.stage[1:2] == [2, -2]
        @test first.stage_feedback[1:2] == [1, -2]
        @test first.dm[[1, 2, 4]] == [0, 0, 4]
        @test first.dm[3] ≈ sqrt(0.5) atol = 2e-7
        @test first.dm[3] + first.stage[3] ≈ 1
        for i in 2:64
            y = frame(graph, Float32[2, 3, 1, 4], Float32[3, -4, 1])
            @test y.dm[3] + y.stage[3] ≈ 1
            i == 64 && @test abs(y.dm[3]) < 2e-6
        end
        FilterGraphs.reset!(graph)
        @test frame(graph, Float32[2, 3, 1, 4], Float32[3, -4, 1]) == first
    end
end

function warmed_bytes(graph, outputs, inputs)
    FilterGraphs.process!(outputs, graph, inputs)
    return @allocated FilterGraphs.process!(outputs, graph, inputs)
end

function cascade_recipe()
    r = recipe()
    sections = [
        [0.0625, 0.125, 0.0625, -1, 0.25], [0.140625, 0.28125, 0.140625, -0.5, 0.0625]
    ]
    r["modes"][3]["removal"] = Dict("biquads" => sections)
    r["modes"][3]["low_input"] = Dict("biquads" => copy(sections))
    return r
end

@testset "Cascaded biquads on independent modal paths" begin
    r = cascade_recipe()
    tilt = r["modes"][2]
    tilt["allocation"] = "complementary"
    tilt["split"] = deepcopy(r["modes"][3]["removal"])
    R = Matrix{Float32}(I, 4, 4)
    B = R[:, 1:3]
    (; parameters) = K.modal_control_graph(r, R, B', B)
    @test size(parameters["removal"]) == (5, 2, 3)
    @test parameters["removal"][:, :, 3] == hcat(r["modes"][3]["removal"]["biquads"]...)
    @test parameters["removal"][:, 2, 1] == [1, 0, 0, 0, 0]
    # First terms of (9/1024)(1 + z⁻¹)⁴ / ((1 - z⁻¹/2)²(1 - z⁻¹/4)²).
    impulse = (9 / 1024) .* [1, 11 / 2, 215 / 16, 159 / 8, 5353 / 256, 9037 / 512]
    with_graph(r) do graph
        for (i, response) in enumerate(impulse)
            x = i == 1 ? 1.0f0 : 0.0f0
            y = frame(graph, Float32[1, 0, x, 0], Float32[x, x, x])
            @test y.stage ≈ [x, response, response] atol = 1e-7
            @test y.dm ≈ [0, x - response, x - response, 0] atol = 1e-7
        end
        FilterGraphs.reset!(graph)
        out = frame(graph, zeros(Float32, 4), zeros(Float32, 3))
        @test all(iszero, values(out))
        inputs = (; slopes = Float32[1 0; 1 0], low_modes = ones(Float32, 3))
        @test warmed_bytes(graph, out, inputs) == 0
    end
end

@testset "Focus band separation and failed-frame recovery" begin
    with_graph(recipe()) do graph
        out = frame(graph, zeros(Float32, 4), zeros(Float32, 3))
        inputs = (; slopes = Float32[0 0; 0 0], low_modes = zeros(Float32, 3))
        @test warmed_bytes(graph, out, inputs) == 0
        # A Nyquist-rate alternating disturbance on the LGS and a distinct
        # constant disturbance on the SFS exercise both ends independently.
        for i in 1:64
            inputs.slopes[2, 1] = isodd(i) ? -1 : 1
            inputs.low_modes[3] = 0.25
            @test all(values(FilterGraphs.process!(out, graph, inputs)))
        end
        @test out.dm[3] ≈ 1 atol = 2e-6
        @test out.stage[3] ≈ 0.25 atol = 2e-6
        previous = deepcopy(out)
        inputs.low_modes[1] = NaN32
        @test FilterGraphs.process!(out, graph, inputs) isa Enum
        @test previous == out
        FilterGraphs.reset!(graph)
        y = frame(graph, zeros(Float32, 4), zeros(Float32, 3))
        @test all(iszero, values(y))
    end
end

@testset "Coupled unit-response plant with one sample of feedback delay" begin
    r = recipe()
    for name in ("high", "low")
        r[name]["gain"] = 0.25
        r[name]["pole"] = 1
    end
    with_graph(r) do graph
        # A common focus error is seen on both paths. Tilt is sensed only
        # through the natural guide star, with spurious tilt on the LGS.
        target = Float32[0.5, -0.25, 1, 0.75]
        residual = copy(target)
        y = nothing
        for i in 1:80
            y = frame(graph, Float32[10, -10, residual[3], residual[4]], residual[1:3])
            residual .= target .- y.dm
            residual[1:3] .-= y.stage
        end
        @test norm(residual) < 2e-6
        @test norm(y.dm_modes[1:2]) == 0
        @test y.stage[1:2] ≈ target[1:2] atol = 2e-6
        @test abs(y.dm_modes[3]) < 2e-6
    end
end

@testset "Exclusive, complementary and residual saturation" begin
    r = recipe()
    for (i, policy) in enumerate(("exclusive", "complementary", "residual"))
        r["modes"][i]["allocation"] = policy
        r["modes"][i]["low_input"] = "full"
        i == 1 || (r["modes"][i]["split"] = Dict("lowpass_hz" => 125))
    end
    with_graph(r) do graph
        y = frame(graph, zeros(Float32, 4), fill(8.0f0, 3))
        @test y.stage == [2, 2, 2]
        @test y.dm[1] == 0
        @test y.dm[2] ≈ 8sqrt(0.5) atol = 2e-6
        @test y.dm[3] == 6
        @test y.dm[3] + y.stage[3] == 8
    end
end

@testset "Post-limit modal leakage and real SH slope order" begin
    # All three calibrated modes are orthogonal to [2,2,-4,0].
    B = Float32[1 1 0; 1 -1 0; 1 0 0; 0 0 1]
    A = Float32[1 / 3 1 / 3 1 / 3 0; 0.5 -0.5 0 0; 0 0 0 1]
    r = recipe()
    r["high"] = branch(4, 2)
    with_graph(r; A, B) do graph
        y = frame(graph, Float32[2, 2, -4, 0], zeros(Float32, 3))
        @test y.dm == [2, 2, -2, 0]
        @test y.dm_modes ≈ [2 / 3, 0, 0] atol = 1e-6
        @test iszero(y.stage)
    end
end

@testset "Independent decay and slew" begin
    r = recipe()
    r["high"]["pole"] = 0.5
    r["low"]["pole"] = 0.25
    r["low"]["slew"] = [0.5, 1, 1]
    with_graph(r) do graph
        first = frame(graph, Float32[0, 0, 0, 12], Float32[2, 1, 0])
        @test first.stage[1] == 0.5
        @test first.dm[4] == 8 && first.dm_feedback[4] == 4
        second = frame(graph, zeros(Float32, 4), zeros(Float32, 3))
        @test second.dm[4] == 6 && second.stage[2] == 0.25
    end
end

@testset "Invalid contracts" begin
    R = Matrix{Float64}(I, 4, 4)
    B = R[:, 1:3]
    for change in (
        r -> r["modes"][1]["removal"] = Dict("lowpass_hz" => 500),
        r -> r["modes"][1]["allocation"] = "complementary",
        r -> r["modes"][1]["allocation"] = "unknown",
        r -> r["modes"][1]["id"] = "focus",
        r -> r["low"]["pole"] = 1.5,
        r -> r["high"]["upper"][1] = -2,
        r -> r["high"]["slew"] = zeros(4),
        r -> r["frame_period_s"] = false,
    )
        spec = recipe()
        change(spec)
        @test_throws ArgumentError K.modal_control_graph(spec, R, B', B)
    end
    @test_throws ArgumentError K.modal_control_graph(recipe(), R, -B', B)
    @test_throws DimensionMismatch K.modal_control_graph(recipe(), R, B, B')
    for invalid in (
        Dict("biquads" => []),
        Dict("biquads" => [1, 0, 0, 0, 0]),
        Dict("biquads" => [[1, 0, 0, 0]]),
        Dict("biquads" => [[1, 0, 0, 1, 0, 0]]),
        Dict("biquads" => [Any[true, 0, 0, 0, 0]]),
        Dict("biquads" => [[Inf, 0, 0, 0, 0]]),
        Dict("biquads" => [[1, 0, 0, 0, 0], [1, 0, 0, 0, 1.1]]),
        Dict("biquads" => [[1, 0, 0, -1 + 1e-9, 0]]),
        Dict("biquads" => [[1, 0, 0, 0, 0]], "lowpass_hz" => 125),
    )
        r = recipe()
        r["modes"][3]["low_input"] = invalid
        @test_throws ArgumentError K.modal_control_graph(r, R, B', B)
    end
end

function synthetic_bundle(root, spec, first_focus)
    D = Matrix{Float64}(I, 6, 4)
    B = Matrix{Float64}(I, 4, 3)
    noise = SH.SlopeNoiseInputs(
        [250, 200, 150], fill(1.0, 3), fill(4, 3), fill(2.0, 3), trues(3)
    )
    bundle = joinpath(root, "calibration")
    report = K.write_modal_bundle(
        bundle,
        spec,
        D,
        noise,
        D[:, 1:2];
        calibration_slopes = D * B,
        source_prescription_identity = "synthetic",
        source_graph_sha256 = repeat("a", 64),
        acquisition_id = 52,
    )
    @test report["retained_rank"] == 2
    @test report["sample_rate_hz"] == 1000
    @test K.read_bundle(bundle).context["modal_control"] == spec
    html_path = joinpath(bundle, "diagnostics.html")
    @test occursin("Modal response", read(html_path, String))
    @test K.digest(html_path) == report["diagnostics_sha256"]
    graph = K.prepare_bundle_graph(bundle)
    try
        y = frame(graph, Float32[10, 20, 1, 3, 0, 0], Float32[1, 2, 1])
        @test y.dm[[1, 2, 4]] ≈ [0, 0, 3] atol = 1e-6
        @test y.stage[1:2] == [1, 2]
        @test y.stage[3] ≈ first_focus atol = 1e-6
        @test y.dm[3] + y.stage[3] ≈ 1
    finally
        FilterGraphPipeWire.close_execution(graph)
    end
    html = joinpath(root, "inspection.html")
    K.write_modal_diagnostics(html, bundle; pixels = [2 3; 1 5], slopes = collect(1:6))
    text = read(html, String)
    @test occursin("Modal response", text)
    @test occursin("WFS slopes", text)
    @test !occursin("__CALIBRATION_DATA__", text)
    @test_throws ArgumentError K.write_modal_diagnostics(html, bundle)
    @test_throws ArgumentError K.write_modal_diagnostics(
        joinpath(root, "invalid.html"), bundle; slopes = [1, 2]
    )
    return bundle
end

function export_controller(root, bundle, spec)
    rtc = mkdir(joinpath(root, "rtc"))
    graph = joinpath(rtc, "graph.conf")
    bindings = joinpath(rtc, "parameters.conf")
    policy = joinpath(root, "control.yaml")
    template = Dict("node.name" => "coupled", "graph.rate" => "1000/1")
    Common.write_json(graph, template)
    Common.write_json(bindings, Dict("parameters" => []))
    Common.write_json(
        joinpath(root, "instrument.json"),
        Dict("wavefront_sensors" => Dict(), "deformable_mirrors" => Dict()),
    )
    result = joinpath(bundle, "result.yaml")
    selection = Dict{String,Any}(
        "result" => relpath(result, root),
        "result_sha256" => K.digest(result),
        "policy" => "control.yaml",
        "bindings" => "rtc/parameters.conf",
        "source_prescription_identity" => "synthetic",
        "source_graph_sha256" => repeat("a", 64),
    )
    entry = Dict("path" => "rtc/graph.conf", "modal-control" => selection)
    function materialize(count = 4)
        return PipeWireAORTC.InstrumentExport.prepare_graph_configurations!(
            root,
            [entry],
            "instrument.json",
            ENV["PIPEWIREAO_PREFIX"];
            dimensions = Dict("controller_command_count" => count),
        )
    end
    Common.write_yaml(policy, recipe())
    @test_throws r"declared modal policy" materialize()
    Common.write_yaml(policy, spec)
    @test_throws DimensionMismatch materialize(5)
    for key in ("source_prescription_identity", "source_graph_sha256")
        expected = selection[key]
        selection[key] = repeat("b", 64)
        @test_throws r"differs from declared" materialize()
        selection[key] = expected
    end
    Common.write_json(graph, merge(template, Dict("graph.rate" => "500/1")))
    @test_throws r"graph rate differs" materialize()
    Common.write_json(graph, template)
    selection["result_sha256"] = repeat("0", 64)
    @test_throws r"result hash mismatch" materialize()
    selection["result_sha256"] = K.digest(result)
    @test Common.read_json(graph) == template
    @test isempty(Common.read_json(bindings)["parameters"])
    @test isempty(materialize())
    function check_rates(session)
        return PipeWireAORTC.InstrumentExport.validate_modal_rates(
            root, [entry], session, ENV["PIPEWIREAO_PREFIX"]
        )
    end
    @test isnothing(check_rates(Dict("rate" => "2000/2")))
    @test_throws r"session rate differs" check_rates(Dict("rate" => "500/1"))
    @test_throws r"session graph rate differs" check_rates(
        Dict(
            "rate" => "1000/1", "graphs" => [merge(template, Dict("graph.rate" => "50/1"))]
        ),
    )
    @test_throws r"cannot override pinned" K.controller_graph(
        root; overrides = Dict(:monitor => zeros(Float32, 3, 4))
    )
    controller = K.controller_graph(root)
    try
        y = frame(controller, Float32[0, 0, 1, 0, 0, 0], Float32[0, 0, 1])
        @test y.stage[3] ≈ 9 / 1024
        @test y.dm[3] + y.stage[3] ≈ 1
        @test y.dm_modes[3] ≈ y.dm[3]
    finally
        FilterGraphPipeWire.close_execution(controller)
    end
    monitor = joinpath(bundle, "artifacts", "monitor.fits")
    source = read(monitor)
    try
        K.write_fits(monitor, zeros(Float32, 3, 4))
        @test_throws r"FITS snapshot hash mismatch" K.controller_graph(root)
    finally
        write(monitor, source)
    end
end

if !isdefined(SH, :SlopeNoise)
    @test_skip isdefined(SH, :SlopeNoise)
else
    @testset "Projected calibration through FITS and a real CPU graph" begin
        mktempdir() do root
            spec = cascade_recipe()
            bundle = synthetic_bundle(root, spec, 9 / 1024)
            export_controller(root, bundle, spec)
            result = joinpath(bundle, "result.yaml")
            report = Common.read_yaml(result)
            for key in ("method", "diagnostics_sha256", "acquisition_id", "mode_source")
                Common.write_yaml(result, delete!(copy(report), key))
                @test_throws ArgumentError K.prepare_bundle_graph(bundle)
            end
            for (key, value) in (("method", "unweighted"), ("sample_rate_hz", 10))
                Common.write_yaml(result, merge(report, Dict(key => value)))
                @test_throws ArgumentError K.prepare_bundle_graph(bundle)
            end
            Common.write_yaml(result, report)
            write(joinpath(bundle, "diagnostics.html"), "stale")
            @test_throws r"diagnostics_sha256 mismatch" K.read_bundle(bundle)
            # Early standalone bundles kept the policy in the report alone.
            rm(joinpath(bundle, "diagnostics.html"))
            delete!(report, "diagnostics_sha256")
            context = joinpath(bundle, "context.yaml")
            Common.write_yaml(context, Dict())
            report["context_sha256"] = K.digest(context)
            Common.write_yaml(result, report)
            FilterGraphPipeWire.close_execution(K.prepare_bundle_graph(bundle))
            delete!(report, "method")
            delete!(report, "mode_source")
            Common.write_yaml(result, report)
            @test_throws r"invalid modal method" K.prepare_bundle_graph(bundle)
        end
        mktempdir() do root
            bundle = synthetic_bundle(root, recipe(), 1 - sqrt(0.5))
            # A stale monitor can have a correct individual hash.
            monitor = joinpath(bundle, "artifacts", "monitor.fits")
            K.write_fits(monitor, zeros(Float32, 3, 4))
            result = joinpath(bundle, "result.yaml")
            report = PipeWireAORTC.Common.read_yaml(result)
            report["artifact_sha256"]["monitor.fits"] = K.digest(monitor)
            PipeWireAORTC.Common.write_yaml(result, report)
            @test_throws r"derived calibration" K.prepare_bundle_graph(bundle)
            open(joinpath(bundle, "artifacts", "analysis.fits"), "a") do io
                write(io, "invalid")
            end
            @test_throws ArgumentError K.prepare_bundle_graph(bundle)
            @test_throws ArgumentError K.write_modal_diagnostics(
                joinpath(root, "bad.html"), bundle
            )
        end
    end
end
end

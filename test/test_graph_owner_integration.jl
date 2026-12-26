# Optional science boundary check; run in an environment containing
# FilterGraphs.
using Test
using PipeWireAORTC

@test !any(
    id -> id.name in ("FilterGraphPipeWire", "FilterGraphs", "CUDA"),
    keys(Base.loaded_modules),
)

using FilterGraphPipeWire
using FilterGraphs
using FilterGraphAlgorithms
using PipeWireAO: PipeWireAO, Pod, SPA

@test Base.get_extension(PipeWireAORTC, :PipeWireAORTCGraphExt) !== nothing
@test hasmethod(PipeWireAORTC.GraphOwner.run_owner, Tuple{Any,Any,Any})
@test hasmethod(PipeWireAORTC.InstrumentCalibration.controller_graph, (String,))
@test hasmethod(PipeWireAORTC.InstrumentCalibration.prepare_bundle_graph, (String,))
@test Base.get_extension(PipeWireAORTC, :PipeWireAORTCCalibrationExt) === nothing
@test !any(
    id -> id.name in ("AdaptiveOpticsSim", "AdaptiveOpticsSimPipeWireHIL", "CUDA", "AMDGPU"),
    keys(Base.loaded_modules),
)

module GraphOwnerStartupProbe
using PipeWireAORTC, FilterGraphPipeWire

const Extensions = Base.get_extension(PipeWireAORTC, :PipeWireAORTCGraphExt)
const Bootstrap = PipeWireAORTC.OwnerBootstrapRuntime
const StartupTiming = PipeWireAORTC.Common.StartupTiming

struct Runtime{T}
    transport::T
    events::Vector{Symbol}
    persistent::Bool
end

struct Graph
    events::Vector{Symbol}
end

Extensions.graph_node(options, graph::Graph, instance, ::Union{Nothing,StartupTiming}) =
    (; node = graph, observer = nothing, offset_receiver = nothing,
       offset_clock = nothing, display = nothing)
Bootstrap.preparation_check!(::Runtime) = nothing
Bootstrap.prepared!(runtime::Runtime) = push!(runtime.events, :prepared)
Bootstrap.take_connect!(::Runtime) = :connect_ticket
Bootstrap.connecting!(::Runtime, ticket; ready, quit) = nothing
Bootstrap.check_connect!(::Runtime, ticket) = nothing
Bootstrap.fault!(runtime::Runtime, ::Exception) = push!(runtime.events, :faulted)
Bootstrap.finishing!(runtime::Runtime) = push!(runtime.events, :finishing)
FilterGraphPipeWire.prepare!(::Graph; kwargs...) = error("synthetic frames reached the live owner")
FilterGraphPipeWire.connect!(graph::Graph) = push!(graph.events, :connect)
FilterGraphPipeWire.run!(graph::Graph) = push!(graph.events, :run)
Base.close(graph::Graph) = push!(graph.events, :close)
end

@testset "Live graph owners connect with no synthetic scientific frames" begin
    P = GraphOwnerStartupProbe
    for execution in ("complete-frame", "row-block")
        events = Symbol[]
        runtime = P.Runtime((; endpoint = (; instance = Int64(1))), events, false)
        options = (; name = "live-owner", capture_backend = nothing, execution,
                   qualify_at_install = false, warmup_outputs = (:residual,))
        @test P.Extensions.run_prepared(options, runtime, P.Graph(events), nothing) === nothing
        @test events == [:prepared, :connect, :run, :finishing, :close]
    end
end

@testset "Managed captures reject before graph preparation" begin
    P = GraphOwnerStartupProbe
    runtime = P.Runtime((; endpoint = (; instance = Int64(1))), Symbol[], false)
    for capture_backend in ("cuda", "amdgpu")
        options = (; capture_backend, check = false, session_run_control = true)
        @test_throws "managed RTC does not start captured controller graphs" begin
            PipeWireAORTC.GraphOwner.run_owner(options, runtime, ())
        end
        @test isempty(runtime.events)
    end
end

function priming_graph_document()
    return Dict(
        "filter.graph" => Dict(
            "nodes" => [Dict(
                "name" => "correction",
                "type" => "ndarray",
                "label" => "leaky-integrator-f32",
                "config" => Dict(
                    "extent" => 2,
                    "initial_state" => 0,
                    "input_schema" => "test/cal2-residual/1",
                    "output_schema" => "test/cal2-command/1",
                ),
                "props" => Dict{String,Any}("gain" => -0.05, "pole" => 1, "closed" => false),
            )],
            "links" => Dict{String,String}[],
            "inputs" => [Dict("name" => "residual", "endpoint" => "correction:input")],
            "outputs" => [Dict("name" => "offset", "endpoint" => "correction:output")],
        ),
    )
end

@testset "Correction priming observes accepted open-loop acquisitions" begin
    extension = Base.get_extension(PipeWireAORTC, :PipeWireAORTCGraphExt)
    graph = mktemp() do path, io
        close(io)
        PipeWireAORTC.ScienceExport.write_spa_config(path, priming_graph_document())
        FilterGraphs.prepare_graph(path; algorithms = FilterGraphAlgorithms.algorithms())
    end
    try
        @test extension.check_persistent_corrections(graph, ["correction:closed"]) === nothing
        @test_throws ArgumentError extension.check_persistent_corrections(graph, [])
        options = (;
            prime_on_output = :offset, session_run_control = true,
            capture_backend = nothing, execution = "complete-frame",
            correction_properties = ["correction:closed"],
        )
        observer = only(extension.prepare_priming(options, graph))
        @test !observer.ready[]
        @test_throws ArgumentError extension.prepare_priming(
            merge(options, (; prime_on_output = :absent)), graph,
        )
        @test_throws ArgumentError extension.prepare_priming(
            merge(options, (; local_output = (; port = :offset))), graph,
        )
        domain = ntuple(index -> UInt8(index), 16)
        identity = FilterGraphAlgorithms.SampleAcquisitionIdentity(domain, 1, 1)
        sample = FilterGraphAlgorithms.SampleMetadata(
            1; exposure_duration_nanoseconds = 2_000_000, acquisition_identity = identity,
        )
        observe(sample, offset = zeros(Float32, 2); present = true) =
            observer(Val(:frame), (; offset), (;
                offset = FilterGraphAlgorithms.AdmittedSampleMetadata(present, sample),
            ))
        observe(sample; present = false)
        @test !observer.ready[]
        observe(sample, Float32[NaN, 0])
        @test !observer.ready[]
        observe(sample)
        @test observer.ready[]
        @test !observer.controller.plan.closed
        @test !extension.priming_measurement(Float32[0, 0], Val(true))
        @test !extension.priming_measurement(Float32[1, -1], Val(true))
        @test !extension.priming_measurement(Float32[1, NaN], Val(true))
        @test extension.priming_measurement(Float32[1, 0], Val(true))
        @test extension.priming_measurement(Float32[0, 0], Val(false))
        @test !extension.active_subaperture_valid([false, true, true], [true, false, false])
        @test extension.active_subaperture_valid([false, true, true], [false, false, true])
        low_order = extension.CorrectionPriming{
            :offset, :low_order, :valid, false, typeof(observer.controller), Nothing
        }(observer.controller, nothing, "primed", Threads.Atomic{Bool}(false))
        outputs = (; offset = zeros(Float32, 2), valid = [true])
        receipt = FilterGraphAlgorithms.AdmittedSampleMetadata(true, sample)
        metadata = (; offset = receipt, valid = receipt)
        available = (; offset = true, valid = true)
        low_order(Val(:frame), outputs, metadata, (; low_order = true), available)
        @test low_order.ready[]
        low_order(Val(:frame), outputs, metadata, (; low_order = false), (; offset = false, valid = false))
        @test low_order.ready[]
        FilterGraphs.replace_properties!(graph, Symbol("correction:closed") => true)
        low_order(Val(:frame), outputs, metadata, (; low_order = false), (; offset = false, valid = false))
        @test !low_order.ready[]
        FilterGraphs.replace_properties!(graph, Symbol("correction:closed") => false)
        low_order(Val(:frame), outputs, metadata, (; low_order = true), available)
        @test low_order.ready[]
        outputs.valid[1] = false
        low_order(Val(:frame), outputs, metadata, (; low_order = true), available)
        @test !low_order.ready[]
        outputs.valid[1] = true
        other = FilterGraphAlgorithms.SampleMetadata(
            2; exposure_duration_nanoseconds = 2_000_000,
            acquisition_identity = FilterGraphAlgorithms.SampleAcquisitionIdentity(domain, 1, 2),
        )
        stale = (; offset = receipt, valid = FilterGraphAlgorithms.AdmittedSampleMetadata(true, other))
        low_order(Val(:frame), outputs, stale, (; low_order = true), available)
        @test !low_order.ready[]
        low_order(Val(:frame), outputs, metadata, (; low_order = true), available)
        @test low_order.ready[]
        low_order(Val(:frame), outputs, metadata, (; low_order = true), (; offset = false, valid = false))
        @test !low_order.ready[]
        native_storage = zeros(Float32, 2)
        metadata = (; offset = FilterGraphAlgorithms.AdmittedSampleMetadata(true, sample))
        check_allocations(observer, storage, metadata) = GC.@preserve storage begin
            offset = FilterGraphPipeWire.RowMajorBorrowedArray{Float32,1,false}(
                pointer(storage), size(storage), length(storage),
            )
            observer(Val(:frame), (; offset), metadata)
            return @allocated observer(Val(:frame), (; offset), metadata)
        end
        @test check_allocations(observer, native_storage, metadata) == 0
        loops = PipeWireAORTC.CorrectionLoops.Observer(options.correction_properties, Int64(1))
        try
            observation = extension.correction_observation(loops, nothing, (observer,))
            callback = observation.frame_observer
            canonical = "correction:closed.primed"
            alias = PipeWireAORTC.CorrectionLoops.STATUS_PREFIX * canonical
            for name in (canonical, alias)
                info = only(filter(item -> item.name == name, observation.property_info))
                @test info.flags & SPA.PROPERTY_READONLY != 0
                @test PipeWireAO.pod_type(info.type) == SPA.POD_BOOL
            end
            open = SPA.Props("correction:closed" => false, "correction:requested-generation" => Int64(0),
                "correction:active-generation" => Int64(0))
            for (available, health, expected) in (
                (true, "active", true), (true, "failed", false), (true, nothing, false),
                (false, "active", false),
            )
                props = SPA.Props(copy(open.values))
                isnothing(health) || push!(props.values, "pipewireao.frame-observer.state" => Pod(health))
                status = Dict(observation.property_getter(props, available).values)
                @test PipeWireAO.pod_value(Bool, status[canonical]) === expected
                @test status[canonical].data == status[alias].data
            end
            @test check_allocations(callback, native_storage, metadata) == 0
            observe_properties = observation.property_observer
            closure_props(closed, requested, active) = SPA.Props(
                "correction:closed" => closed, "correction:requested-generation" => Int64(requested),
                "correction:active-generation" => Int64(active))
            observe_properties(Val(:observed), open)
            observe_properties(Val(:requested), closure_props(true, 1, 0))
            observe_properties(Val(:observed), closure_props(true, 1, 1))
            @test !observer.ready[]
            observe_properties(Val(:requested), closure_props(false, 2, 1))
            observe_properties(Val(:observed), closure_props(false, 2, 2))
            @test !observer.ready[]
            observe(sample)
            @test observer.ready[]
        finally
            close(loops)
        end
        observe(FilterGraphAlgorithms.SampleMetadata(sample; corrupted = true))
        @test !observer.ready[]
        observe(sample)
        observer(Val(:invalidated))
        @test !observer.ready[]
        observe(sample)
        observer(Val(:reset))
        @test !observer.ready[]
        observe(sample)
        FilterGraphs.replace_properties!(graph, "correction:closed" => true)
        observe(sample)
        @test !observer.ready[]
        @test check_allocations(observer, native_storage, metadata) == 0
        @test_throws ArgumentError extension.prepare_priming(options, graph)
    finally
        FilterGraphPipeWire.close_execution(graph)
    end
end

@testset "Plain graph priming follows each controller's camera" begin
    extension = Base.get_extension(PipeWireAORTC, :PipeWireAORTCGraphExt)
    fga = FilterGraphAlgorithms
    cameras = ("left", "right")
    graph = mktemp() do path, io
        nodes = join(map(cameras) do camera
            """
            { type = ndarray name = $(camera)-sensor label = shack-hartmann-image-f32
              config = { image_size = [ 2 2 ] image_schema = test/detector/1
                subaperture_size = [ 2 2 ] subaperture_count = 1
                initial_subaperture_origins = [ [ 0 0 ] ] coordinate_scale = 1
                pixel_threshold = 0 flux_threshold = 0 reference_slopes = null active = [ true ] } }
            { type = ndarray name = $(camera)-reconstructor label = dense-vector-reconstructor-f32
              config = { input_count = 1 output_count = 2
                input_schema = pipewireao/shack-hartmann-flux-f32/1
                reconstructor_schema = test/flux-projection/1
                initial_reconstructor = [ 1 -1 ] output_schema = test/residual/1 } }
            { type = ndarray name = $camera label = leaky-integrator-f32
              config = { extent = 2 initial_state = 0
                input_schema = test/residual/1 output_schema = test/command/1 }
              props = { gain = -0.05 pole = 1 closed = false } }
            """
        end)
        links = join(map(cameras) do camera
            """
            { output = "$(camera)-sensor:flux" input = "$(camera)-reconstructor:ordered-input" }
            { output = "$(camera)-reconstructor:output" input = "$camera:input" }
            """
        end)
        write(io, """
        filter.graph = {
            nodes = [ $nodes
                { type = ndarray name = mixed label = vector-linear-combination-f32
                  config = { extent = 2 left_scale = 1 right_scale = 1 schema = test/residual/1 } }
            ]
            links = [ $links
                { output = "left-reconstructor:output" input = "mixed:left" }
                { output = "right-reconstructor:output" input = "mixed:right" }
            ]
            inputs = [
                { name = left endpoint = "left-sensor:image" }
                { name = right endpoint = "right-sensor:image" }
            ]
            outputs = [
                { name = left_residual endpoint = "left-reconstructor:output" }
                { name = left_validity endpoint = "left-sensor:validity" }
                { name = right_residual endpoint = "right-reconstructor:output" }
                { name = right_validity endpoint = "right-sensor:validity" }
                { name = mixed_residual endpoint = "mixed:output" }
            ]
        }
        """)
        close(io)
        FilterGraphs.prepare_graph(path; algorithms = fga.algorithms())
    end
    try
        options = (;
            session_run_control = true, capture_backend = nothing, execution = "complete-frame",
            correction_properties = ["left:closed", "right:closed"],
        )
        left_ports = (:left_residual, :left_validity)
        right_ports = (:right_residual, :right_validity)
        priming(left, right) = extension.prepare_priming(
            merge(options, (; prime_on_output = ("left:closed" => left, "right:closed" => right))),
            graph,
        )
        @test_throws r"controller's camera" priming(right_ports, right_ports)
        @test_throws r"controller's camera" priming(left_ports, left_ports)
        @test_throws r"controller's camera" priming((:left_residual, :right_validity), right_ports)
        @test_throws r"controller's camera" priming(left_ports, (:right_residual, :left_validity))
        @test_throws r"controller's camera" priming((:mixed_residual, :left_validity), right_ports)
        left, right = priming(left_ports, right_ports)
        @test !left.controller.plan.closed && !right.controller.plan.closed
        outputs = (;
            left_residual = zeros(Float32, 2), left_validity = [false],
            right_residual = zeros(Float32, 2), right_validity = [false],
            mixed_residual = zeros(Float32, 2),
        )
        sample(camera) = fga.SampleMetadata(
            1; exposure_duration_nanoseconds = 2_000_000,
            acquisition_identity = fga.SampleAcquisitionIdentity(ntuple(_ -> UInt8(camera), 16), 1, 1),
        )
        availability = FilterGraphs.process!(
            outputs, graph, (; left = ones(Float32, 2, 2), right = ones(Float32, 2, 2)),
            (; left = sample(1), right = sample(2)),
        )
        @test all(availability)
        @test only(outputs.left_validity) && only(outputs.right_validity)
        metadata = map(
            receipt -> fga.AdmittedSampleMetadata(true, receipt), FilterGraphs.output_metadata(graph),
        )
        absent = fga.AdmittedSampleMetadata(false, fga.SampleMetadata(0))
        left_metadata = merge(metadata, (; right_residual = absent, right_validity = absent))
        right_metadata = merge(metadata, (; left_residual = absent, left_validity = absent))
        session = PipeWireAORTC.MediaSession
        runtime = (;
            configuration = Dict(
                "node.pids" => Dict("graph" => 19),
                "owners" => [Dict("pid" => 19, "bootstrap-node" => "bootstrap", "bootstrap-instance" => "17")],
            ),
            groups = ((; nodes = ("graph",), running = true),),
        )
        for (observer, own, other, property) in (
            (left, left_metadata, right_metadata, "left:closed"),
            (right, right_metadata, left_metadata, "right:closed"),
        )
            name = first(split(property, ':'))
            status = session.CORRECTION_PREFIX * property
            values = Dict(
                "pipewireao.correction-control.version" => Pod(Int32(1)),
                "pipewireao.correction-control.owner-instance" => Pod(Int64(17)),
                "pipewireao.run-control.actual-state" => Pod("running"),
                status * ".state" => Pod("Open"), status * ".fault" => Pod(""),
                status * ".requested" => Pod(false), property => Pod(false),
                name * ":requested-generation" => Pod(Int64(0)),
                name * ":active-generation" => Pod(Int64(0)),
            )
            declarations = Dict(observer.property => session.PropertyDeclaration(SPA.POD_BOOL, false))
            updates = Dict(property => Pod(true))
            function check_close()
                values[observer.property] = Pod(observer.ready[])
                return session.check_correction!(
                    runtime, session.RunningOrigin(), "graph", values, updates, declarations,
                )
            end

            observer(Val(:frame), outputs, other)
            @test !observer.ready[]
            @test_throws r"requires a valid live open-loop measurement" check_close()
            observer(Val(:frame), outputs, own)
            @test observer.ready[]
            @test !observer.controller.plan.closed
            @test check_close() === nothing
            FilterGraphs.replace_properties!(graph, property => true)
            observer(Val(:frame), outputs, own)
            @test observer.controller.plan.closed && !observer.ready[]
        end
    finally
        FilterGraphPipeWire.close_execution(graph)
    end
end

@testset "Plain graph priming distinguishes acquisition from graph-local feedback" begin
    extension = Base.get_extension(PipeWireAORTC, :PipeWireAORTCGraphExt)
    graph = mktemp() do path, io
        write(io, """
        filter.graph = {
            nodes = [
                { type = ndarray name = correction label = closed-loop-integrator-f32
                  config = { state_length = 2 } props = { closed = false } }
                { type = ndarray name = allocation label = corrector-allocation-f32
                  config = { controller_command_count = 2 stage_command_counts = [ 2 ]
                    update_periods = [ 1 ] command_projection = [ 1 0 0 1 ]
                    realization_projection = [ 1 0 0 1 ] section_count = 1
                    initial_coefficients = null command_limits = [ [ -1 -1 ] [ 1 1 ] ]
                    slew_limits = null command_schema = test/corrector-command/1 } }
            ]
            links = [ { output = "correction:correction" input = "allocation:controller-command" } ]
            inputs = [ "correction:residual-error" "correction:constraint-feedback" ]
            outputs = [ "correction:correction" "allocation:controller-constraint-feedback" ]
        }
        """)
        close(io)
        FilterGraphs.prepare_graph(path; algorithms = FilterGraphAlgorithms.algorithms())
    end
    try
        options = (;
            prime_on_output = :correction, session_run_control = true,
            capture_backend = nothing, execution = "complete-frame",
            correction_properties = ["correction:closed"],
        )
        @test_throws r"one acquisition input" extension.prepare_priming(options, graph)
        local_feedback = (Symbol("constraint-feedback"), Symbol("controller-constraint-feedback"))
        @test !only(extension.prepare_priming(merge(options, (; feedback = local_feedback)), graph)).ready[]
    finally
        FilterGraphPipeWire.close_execution(graph)
    end
end

@testset "FITS graph initial parameters adopt before node publication" begin
    mktempdir() do directory
        background = reshape(Float32.(1:48), 8, 6)
        path = joinpath(directory, "background.fits")
        PipeWireAORTC.Artifacts.FITS(path, "w") do fits
            PipeWireAORTC.Artifacts.write(fits, permutedims(background))
        end
        manifest = joinpath(directory, "bindings.conf")
        write(
            manifest,
            """
parameters = [
    { port = background path = background.fits hdu = 1
      axes = [ 2 1 ] }
]
""",
        )
        entries = PipeWireAORTC.GraphOwner.bindings(manifest)
        graph_path = joinpath(directory, "graph.conf")
        write(
            graph_path,
            """
filter.graph = {
    nodes = [ { type = ndarray name = calibrate
        label = pixel-calibration-row-u16-f32
        config = { image_size = [ 8 6 ] row_block_rows = 2
            initial_flat = null initial_background = null } } ]
    links = []
    inputs = [ "calibrate:raw" "calibrate:background" "calibrate:flat" ]
    outputs = [ "calibrate:calibrated" ]
}
""",
        )
        for execution in ("complete-frame", "row-block")
            options = FilterGraphPipeWire.parse_arguments([
                "--graph", graph_path, "--check", "--execution", execution
            ])
            arrays = Ref{Any}(nothing)
            graph = FilterGraphPipeWire.prepare_service_graph(
                options.graph;
                execution = execution == "row-block" ? :row_block : :complete_frame,
                initial_parameters = formats -> begin
                    arrays[] = PipeWireAORTC.GraphOwner.prepare_bindings(entries, formats)
                    arrays[]
                end,
            )
            try
                checked = execution == "row-block" ? graph.graph : graph
                @test checked.nodes[1].prepared.plan.background == background
                last(only(arrays[]))[1] = -1
                @test checked.nodes[1].prepared.plan.background[1] == 1
                @test FilterGraphs.parameter_formats(graph).background.shape == (8, 6)
                if execution == "complete-frame" && hasproperty(options, :parameter_layouts)
                    extension = Base.get_extension(PipeWireAORTC, :PipeWireAORTCGraphExt)
                    function construct(port)
                        opts = PipeWireAORTC.GraphOwner.graph_options(
                            FilterGraphPipeWire,
                            [
                                "--graph", graph_path, "--rate", "500", "--name", "test.layout",
                                "--boundary-layout", "row-major", "--parameter-layout", port, "column-major",
                            ],
                            String[], 1000, String[], nothing, nothing, (; at_install = false),
                        )
                        return extension.graph_node(opts, graph, Int64(1)).node
                    end
                    @test_throws "unknown Parameter Port" construct("raw")
                    node = construct("background")
                    try
                        @test node.owner.parameter_bindings.background isa
                            FilterGraphPipeWire.PortBinding{Float32,2,ColumnMajorLayout}
                        @test node.owner.parameter_bindings.flat isa
                            FilterGraphPipeWire.PortBinding{Float32,2,RowMajorLayout}
                    finally
                        close(node)
                    end
                end
                outputs = (; calibrated = zeros(Float32, 2, 6))
                inputs = (; raw = fill(UInt16(100), 2, 6))
                for block in 0:3
                    metadata = (;
                        raw = FilterGraphAlgorithms.SampleMetadata(
                            0, 2block; terminal = block == 3
                        )
                    )
                    FilterGraphs.process!(outputs, graph, inputs, metadata)
                    @test outputs.calibrated ==
                        100.0f0 .- background[(2block+1):(2block+2), :]
                end
            finally
                FilterGraphPipeWire.close_execution(graph)
            end
        end
        @test PipeWireAORTC.GraphOwner.read_bindings(graph_path, manifest)[:background] ==
            background
        options = FilterGraphPipeWire.parse_arguments(["--graph", graph_path, "--check"])
        for (array, axes) in (
            (zeros(Float32, 8, 5), (2, 1)),
            (background, (1, 2)),
            (fill(Inf32, 8, 6), (2, 1)),
        )
            PipeWireAORTC.InstrumentCalibration.write_fits(path, array)
            source = PipeWireAORTC.Artifacts.FITSArtifact(path; axes)
            invalid = [PipeWireAORTC.GraphOwner.FITSBinding(:background, source)]
            expected = all(isfinite, array) ? DimensionMismatch : ArgumentError
            @test_throws expected FilterGraphPipeWire.prepare_service_graph(
                options.graph;
                initial_parameters = formats ->
                    PipeWireAORTC.GraphOwner.prepare_bindings(invalid, formats),
            )
        end
        @test sort(readdir(directory)) == ["background.fits", "bindings.conf", "graph.conf"]
    end
end

@testset "typed Boolean and integer FITS initialization" begin
    mktempdir() do directory
        graph_path = joinpath(directory, "graph.conf")
        write(
            graph_path,
            """
filter.graph = {
    nodes = [
        { type = ndarray name = select label = pixel-selection-f32
          config = { image_size = [ 2 3 ]
            mask = [ true false true false true false ]
            input_schema = pipewireao/calibrated-pixels-f32/1
            output_schema = pipewireao/test.selected-pixels/1 } }
        { type = ndarray name = extract label = region-extraction-f32
          config = { image_size = [ 2 3 ] region_size = [ 1 1 ]
            origins = [ [ 0 0 ] ] } }
    ]
    links = []
    inputs = [ "select:image" "select:mask" "extract:calibrated" "extract:origins" ]
    outputs = [ "select:selected-pixels" "extract:regions" ]
}
""",
        )
        manifest = joinpath(directory, "parameters.conf")
        write(
            manifest,
            """
parameters = [
    { port = mask path = mask.fits axes = [ 2 1 ] }
    { port = origins path = origins.fits axes = [ 2 1 ] }
]
""",
        )
        entries = PipeWireAORTC.GraphOwner.bindings(manifest)
        mask = Bool[false true false; true false true]
        mask_path = joinpath(directory, "mask.fits")
        origins_path = joinpath(directory, "origins.fits")
        write_fits = PipeWireAORTC.InstrumentCalibration.write_fits
        write_fits(mask_path, mask)
        write_fits(origins_path, UInt32[0 0])
        options = FilterGraphPipeWire.parse_arguments(["--graph", graph_path, "--check"])
        prepare() = FilterGraphPipeWire.prepare_service_graph(
            options.graph;
            initial_parameters = formats ->
                PipeWireAORTC.GraphOwner.prepare_bindings(entries, formats),
        )
        graph = prepare()
        try
            image = Float32[1 2 3; 4 5 6]
            selected = zeros(Float32, 3)
            regions = zeros(Float32, 1, 1, 1)
            outputs = NamedTuple{(Symbol("selected-pixels"), :regions)}((selected, regions))
            @test all(
                values(FilterGraphs.process!(outputs, graph, (; image, calibrated = image)))
            )
            @test selected == Float32[2, 4, 6]
            @test regions == ones(Float32, 1, 1, 1)
        finally
            FilterGraphPipeWire.close_execution(graph)
        end
        @test eltype(
            PipeWireAORTC.GraphOwner.read_bindings(graph_path, manifest)[:mask]
        ) === Bool
        write_fits(mask_path, UInt8[0 2 0; 1 0 1])
        @test_throws ArgumentError prepare()
        write_fits(mask_path, mask)
        write_fits(origins_path, Float32[0.5 0])
        @test_throws ArgumentError prepare()
    end
end

@testset "Generated install workload qualifies an unpublished graph with FITS calibration" begin
    startup = PipeWireAORTC.GraphStartup
    write_graph = PipeWireAORTC.ScienceExport.write_spa_config
    write_fits = PipeWireAORTC.InstrumentCalibration.write_fits
    mktempdir() do directory
        package = mkdir(joinpath(directory, "export"))
        document = priming_graph_document()
        graph = document["filter.graph"]
        correction = only(graph["nodes"])
        push!(
            graph["nodes"],
            Dict(
                "name" => "calibration",
                "type" => "ndarray",
                "label" => "vector-offset-f32",
                "config" => Dict("extent" => 2, "schema" => correction["config"]["input_schema"]),
            ),
        )
        push!(graph["links"], Dict("output" => "calibration:output", "input" => "correction:input"))
        only(graph["inputs"])["endpoint"] = "calibration:requested"
        push!(graph["inputs"], Dict("name" => "initial-offset", "endpoint" => "calibration:offset"))
        write_graph(joinpath(package, "controller.conf"), document)
        calibration = Float32[0.25, -0.5]
        write_fits(joinpath(package, "offset.fits"), calibration)
        write(
            joinpath(package, "parameters.conf"),
            "parameters = [{ port = initial-offset path = offset.fits hdu = 1 }]\n",
        )
        base_args = [
            "--graph", "@PACKAGE@/controller.conf",
            "--fits-bindings", "@PACKAGE@/parameters.conf",
            "--name", "test.qualification",
            "--remote", "@PACKAGE@/no-core.sock",
            "--bootstrap-node", "test.qualification.bootstrap",
            "--bootstrap-instance", "@BOOTSTRAP_INSTANCE_CONTROLLER@",
            "--session-run-control",
        ]
        args = [
            base_args;
            "--qualify-at-install";
            "--correction-property"; "correction:closed";
            "--prime-on-output"; "offset";
            "--warmup-output"; "offset"
        ]
        owner = Dict(
            "role" => "controller",
            "argv" => [first(Base.julia_cmd().exec); "-e"; startup.ENTRY; "--"; args],
        )
        PipeWireAORTC.Common.write_json(
            joinpath(package, "deployment.conf"), Dict("owners" => [owner])
        )
        for file in ("Project.toml", "Manifest.toml")
            cp(joinpath(dirname(Base.active_project()), file), joinpath(package, file))
        end

        startup.stage!(package, [owner])
        installed = joinpath(directory, "installed")
        mv(package, installed)
        workload = startup.workload_directory(installed, owner)
        sandbox = Module(gensym(:QualificationTest))
        Base.include(
            sandbox, joinpath(workload, "ExportedGraphWarmup", "src", "ExportedGraphWarmup.jl")
        )
        qualify(values...) = Base.invokelatest(() -> sandbox.ExportedGraphWarmup.qualify(values...))

        @test !ispath(joinpath(installed, "no-core.sock"))
        @test qualify() === nothing

        for (option, message) in (
            ("--prime-on-output", r"correction priming output 'absent' is absent"),
            ("--warmup-output", r"Graph has no output Port 'absent'"),
        )
            invalid = copy(args)
            invalid[findfirst(==(option), invalid) + 1] = "absent"
            @test_throws message qualify(invalid)
        end

        graph_path = joinpath(installed, "controller.conf")
        correction["props"]["closed"] = true
        write_graph(graph_path, document)
        @test_throws r"requires an initially open correction loop" qualify()
        correction["props"]["closed"] = false
        write_graph(graph_path, document)

        calibration_path = joinpath(installed, "offset.fits")
        write_fits(calibration_path, Float32[1, 2, 3])
        @test_throws DimensionMismatch qualify()
        write_fits(calibration_path, calibration)
        @test qualify() === nothing

        # An unsupported non-qualified owner must bypass scientific preparation.
        # Parsing the invalid graph would fail if the workload tried to prepare it.
        write(joinpath(installed, "unsupported.conf"), "not a graph\n")
        unsupported = copy(base_args)
        unsupported[2] = "@PACKAGE@/unsupported.conf"
        for mode in (["--execution", "row-block"], ["--capture-backend", "cuda"])
            @test qualify([unsupported; mode]) === nothing
            @test_throws r"install qualification requires a complete-frame CPU graph" qualify(
                [unsupported; mode; "--qualify-at-install"]
            )
        end
        @test !any(id -> id.name in ("CUDA", "AMDGPU"), keys(Base.loaded_modules))
    end
end

const OUTPUTS = ("mean", "variance", "stddev", "sample-count", "complete", "variance-valid")

function analysis_capture_configuration(directory, name; output_links = ())
    graph = Dict(
        "filter.graph" => Dict(
            "nodes" => [
                Dict(
                    "type" => "ndarray",
                    "name" => "statistics",
                    "label" => "array-statistics-f32",
                    "config" => Dict(
                        "size" => [2, 2],
                        "mode" => "finite",
                        "window_samples" => 8,
                        "input_schema" => "test/analysis-samples-f32/1",
                        "mean_schema" => "test/analysis-mean-f32/1",
                        "variance_schema" => "test/analysis-variance-f32/1",
                        "stddev_schema" => "test/analysis-stddev-f32/1",
                    ),
                ),
            ],
            "inputs" => ["statistics:sample"],
            "outputs" => ["statistics:" * port for port in OUTPUTS],
            "links" => [],
        ),
    )
    PipeWireAORTC.ScienceExport.write_spa_config(joinpath(directory, "graph.conf"), graph)
    links = [
        Dict("output" => "analysis-test-source:output_1", "input" => name * ":sample"),
        output_links...,
    ]
    config = Dict(
        "name" => name,
        "graph" => "graph.conf",
        "rate" => "1000/1",
        "links" => links,
        "capture" => Dict(
            "label" => "Native finite capture",
            "scope" => Dict(
                "session_label" => "native-test",
                "graph" => "controller",
                "parameter" => "reference",
            ),
            "products" => Dict(port => port for port in ("mean", "variance", "stddev")),
            "units" => Dict("mean" => "adu", "variance" => "adu^2", "stddev" => "adu"),
            "sample-count" => "sample-count",
            "complete" => "complete",
            "variance-valid" => "variance-valid",
        ),
    )
    path = joinpath(directory, "analysis.conf")
    PipeWireAORTC.ScienceExport.write_spa_config(path, config)
    return path
end

function nodes(registry, name; prefix = false)
    filter(find_globals(registry; interface = "PipeWire:Interface:Node")) do item
        value = get(item.properties, "node.name", "")
        prefix ? startswith(value, name) : value == name
    end
end

function start_analysis_capture(path, remote, state, log)
    project = dirname(Base.active_project())
    entry = "using PipeWireAORTC; exit(PipeWireAORTC.Analysis.main(ARGS))"
    command = `$(Base.julia_cmd()) --startup-file=no --threads=3 --project=$project -e $entry -- --config $path --remote $remote`
    return run(
        pipeline(addenv(command, "XDG_STATE_HOME" => state); stdout = log, stderr = log);
        wait = false,
    )
end

const DOMAIN = AcquisitionDomain(ntuple(UInt8, 16))
const PERIOD_NS = UInt64(1_000_000)

function capture_output_formats(directory)
    graph = FilterGraphPipeWire.prepare_service_graph(joinpath(directory, "graph.conf"))
    try
        return FilterGraphs.output_formats(graph)
    finally
        FilterGraphPipeWire.close_execution(graph)
    end
end

function submit_capture_frame!(source, frame, sequence; flags = UInt32(0))
    stamp = sequence * PERIOD_NS
    header = BufferHeader(flags, UInt32(0), Int64(stamp), Int64(0), sequence)
    return submit_array!(
        source, frame, header;
        identity = AcquisitionIdentity(DOMAIN, UInt64(1), sequence),
        exposure_duration_ns = PERIOD_NS,
        reference_timestamp = ReferenceTimestamp(stamp; duration_nanoseconds = PERIOD_NS),
    )
end

wire_type(::Type{Float32}) = NdArray.F32_LE
wire_type(::Type{UInt64}) = NdArray.U64_LE
wire_type(::Type{Bool}) = NdArray.BOOL8

function connect_analysis_sink!(sinks, core, port, descriptor, seen)
    format = NdArrayFormat(
        wire_type(descriptor.element_type), descriptor.shape;
        layout = NdArray.ROW_MAJOR, rate = SPA.Fraction(1000, 1),
    )
    buffer = StreamBuffer()
    name = "analysis-explicit-$port"
    sink = Stream(
        core, name;
        properties = Dict("node.name" => name, "node.reliable" => "true"),
        on_process = stream -> begin
            dequeue_buffer!(buffer, stream) || return nothing
            try
                if seen !== nothing
                    header = buffer_header(buffer)
                    identity = acquisition_identity(metadata_records(buffer))
                    exposure = exposure_timing(buffer)
                    timestamp = reference_timestamp(buffer)
                    if header !== nothing && identity !== nothing &&
                        exposure !== nothing && timestamp !== nothing
                        sequence = header.sequence
                        expected = AcquisitionIdentity(DOMAIN, UInt64(1), sequence)
                        seen[] |= identity == expected && exposure.has_duration &&
                            exposure.duration_nanoseconds == PERIOD_NS &&
                            timestamp.timestamp_nanoseconds == sequence * PERIOD_NS &&
                            timestamp.duration_nanoseconds == PERIOD_NS
                    end
                end
            finally
                queue_buffer!(buffer, stream)
            end
            return nothing
        end,
    )
    push!(sinks, sink)
    connect!(
        sink, :input;
        flags = STREAM_MAP_BUFFERS | STREAM_DONT_RECONNECT | STREAM_NO_CONVERT,
        params = (
            ndarray_format(format; schema = descriptor.schema),
            Pod(buffers_param(size = payload_size(format), buffers = 2)),
            Pod(header_metadata_param()),
            (
                Pod(metadata_param(MetadataRequirement(kind))) for kind in (
                    SPA.META_ACQUISITION_IDENTITY,
                    SPA.META_EXPOSURE_TIMING,
                    SPA.META_REFERENCE_TIMESTAMP,
                )
            )...,
        ),
    )
end

function check_missing_discard_factory()
    with_control_private_core(;
        modules = "{ name = libpipewire-module-spa-node-factory }"
    ) do remote, directory, _
        loop = ThreadLoop("analysis.capture.missing-factory")
        context, core = with_thread_loop_lock(loop) do _
            context = Context(loop)
            context, CoreConnection(context; properties = Dict("remote.name" => remote))
        end
        start!(loop)
        format = NdArrayFormat(
            NdArray.F32_LE, (2, 2); layout = NdArray.ROW_MAJOR, rate = SPA.Fraction(1000, 1)
        )
        source = NdArraySource(
            core,
            "analysis-test-source",
            zeros(Float32, 4),
            format;
            schema = "test/analysis-samples-f32/1",
        )
        start!(source)
        name = "capture-missing-factory"
        path = analysis_capture_configuration(directory, name)
        log_path = joinpath(directory, "analysis.log")
        log = open(log_path, "w+")
        child = nothing
        state = joinpath(directory, "state")
        try
            child = start_analysis_capture(path, remote, state, log)
            # Cold compilation is included in this bound; endpoint discovery's
            # unchanged 120s timeout cannot satisfy the required early failure.
            wait_proof(
                () -> Base.process_exited(child),
                90,
                "missing native discard factory failure",
            )
            @test !success(child)
            text = read(log_path, String)
            @test occursin("pw_", text) && occursin("failed:", text)
            @test !occursin("endpoint discovery timed out", text)
            receipt = PipeWireAORTC.Common.read_json(
                joinpath(ENV["PIPEWIREAO_RUNTIME_DIR"], name * "-capture.json")
            )
            @test receipt["state"] == "incomplete"
            @test !ispath(joinpath(state, "pipewireao/configuration"))
        finally
            child === nothing || stop_proof_child!(child, "missing-factory analysis child")
            close(log)
            close(source)
            with_thread_loop_lock(loop) do _
                close(core)
                close(context)
            end
            close(loop)
        end
    end
    return nothing
end

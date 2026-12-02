# Pace actual exposures from an independently running CAL2 optical simulator.
using PipeWireAO, PipeWireAO_jll, PipeWireAORTC
using AdaptiveOpticsSimPipeWireHIL: drain_pipewire_array!

const RTC = PipeWireAORTC
include("sealed_cal2_pupil.jl")

function camera_options(session, name; chopped, buffers)
    camera = only(source for source in session["sources"] if source["node.name"] == name)
    port = only(camera["ports"])
    @assert port["element-type"] == "F32_LE" && port["layout"] == "ROW_MAJOR" port
    rate = SPA.Fraction(parse.(Int, split(port["rate"], '/'))...)
    format = NdArrayFormat(NdArray.F32_LE, Tuple(Int.(port["shape"]));
        layout = NdArray.ROW_MAJOR, rate)
    metadata = if chopped
        (RTC.Common.ACQUISITION_METADATA...,
            MetadataRequirement(SPA.META_OPTICAL_CHOPPING; required = true),
            MetadataRequirement(SPA.META_ELECTRICAL_TRIGGER; required = true))
    else
        RTC.Common.ACQUISITION_METADATA
    end
    return PipeWireArrayStreamOptions(;
        node_name = "cal2-priming-tap-$name", media_name = "CAL2 priming camera observation",
        schema = port["schema"], format, metadata, buffers,
    )
end

function port_endpoint(registry, name, direction)
    nodes = find_globals(registry; interface = "PipeWire:Interface:Node",
        properties = ("node.name" => name,))
    isempty(nodes) && return nothing
    node = only(nodes)
    ports = find_globals(registry; interface = "PipeWire:Interface:Port",
        properties = ("node.id" => string(node.id), "port.direction" => direction))
    isempty(ports) && return nothing
    return (; node = string(node.id), port = string(only(ports).id))
end

function camera_link(owner, registry, source, sink)
    endpoints = Ref{Any}(nothing)
    timedwait(60; pollint = 0.02) do
        with_array_stream(owner, 1) do _
            output = port_endpoint(registry, source, "out")
            input = port_endpoint(registry, sink, "in")
            (output === nothing || input === nothing) && return false
            endpoints[] = (output, input)
            return true
        end
    end == :ok || error("Camera observation endpoints did not appear for $source")
    return with_array_stream(owner, 1) do _
        output, input = endpoints[]
        create_object(owner.core, "link-factory", Link; properties = Dict(
            "link.output.node" => output.node, "link.output.port" => output.port,
            "link.input.node" => input.node, "link.input.port" => input.port,
            "link.passive" => "false", "object.linger" => "false",
        ))
    end
end

function wait_for(check, label; seconds = 360)
    timedwait(check, seconds; pollint = 0.015) == :ok ||
        error("Timed out waiting for $label")
end

function pace_cameras(publisher, pupil, observer, images, stage)
    control = joinpath(stage, "control")
    save(directory, name, record) = RTC.Common.write_json(
        joinpath(directory, name * ".json"), record; atomic = true,
    )
    acknowledged(phase) = wait_for(
        () -> isfile(joinpath(control, phase * ".json")), phase; seconds = 600,
    )
    last_frame = Union{Nothing,NamedTuple}[nothing, nothing]
    function drain()
        trigger_process!(publisher)
        for (index, image) in pairs(images)
            receipt = drain_pipewire_array!(image, observer, index)
            receipt === nothing && continue
            @assert all(isfinite, image) && receipt.duration > 0 receipt
            identity = something(receipt.identity)
            frame = (; sequence = identity.sequence, generation = identity.generation,
                domain = bytes2hex(collect(identity.domain.bytes)), model_ns = receipt.pts,
                duration_ns = receipt.duration,
                optical = string(receipt.optical_classification),
                electrical = string(receipt.trigger_state))
            previous = last_frame[index]
            if previous !== nothing
                @assert frame.domain == previous.domain &&
                    frame.generation == previous.generation (previous, frame)
                @assert frame.sequence > previous.sequence &&
                    frame.model_ns > previous.model_ns (previous, frame)
            end
            last_frame[index] = frame
        end
        return nothing
    end
    function await_exposure(index, sequence)
        wait_for("camera $index exposure $sequence") do
            drain()
            frame = last_frame[index]
            frame === nothing && return false
            @assert frame.sequence <= sequence frame
            return frame.sequence == sequence
        end
        return something(last_frame[index])
    end
    uuid = uuid4().value
    domain = AcquisitionDomain(ntuple(i -> UInt8((uuid >> (8 * (i - 1))) & 0xff), 16))
    duration = UInt64(2_000_000)
    previous = 0
    function publish_through(limit)
        for sequence in (previous + 1):limit
            identity = AcquisitionIdentity(domain, UInt64(1), UInt64(sequence))
            pts = Int64(sequence - 1) * Int64(duration)
            stage_pipewire_array!(publisher, 1, pupil; identity, pts, duration) ||
                error("CAL2 simulator did not accept pupil $sequence")
            await_exposure(1, sequence)
        end
        previous = limit
        return something(last_frame[1])
    end

    llowfs = publish_through(6)
    scc = await_exposure(2, 1)
    save(stage, "source-ready", (; llowfs, scc))
    acknowledged("running")
    llowfs = publish_through(9)
    @assert last_frame[2] == scc last_frame[2]
    save(control, "llowfs-only.input", (; camera = llowfs))
    acknowledged("llowfs-only")
    publish_through(11)
    first = await_exposure(2, 2)
    save(control, "incomplete-scc.input", (; camera = first))
    acknowledged("incomplete-scc")
    publish_through(16)
    second = await_exposure(2, 3)
    @assert Set((first.optical, second.optical)) ==
        Set(("OPTICAL_FRINGED", "OPTICAL_UNFRINGED"))
    @assert Set((first.electrical, second.electrical)) ==
        Set(("ACQUISITION_TRIGGER_HIGH", "ACQUISITION_TRIGGER_LOW"))
    @assert second.duration_ns == first.duration_ns == 10_000_000
    @assert second.model_ns - first.model_ns == first.duration_ns
    save(control, "paired-scc.input", (; first, second))
    acknowledged("complete")
    llowfs = publish_through(17)
    save(stage, "source-after-quit", (; llowfs))
    return nothing
end

function run_pupil(application, remote, directory)
    mkdir(directory)
    deployment = RTC.Common.read_json(joinpath(application, "deployment.conf"))
    @assert deployment["name"] == "cal2" deployment["name"]
    session = RTC.DeploymentConfiguration.decode(
        joinpath(application, deployment["session"]), PipeWireAO_jll.artifact_dir,
    )
    simulation = RTC.Common.read_json(joinpath(application, "simulation.conf"))
    names = (simulation["sensor_nodes"]["llowfs"], simulation["sensor_nodes"]["scc"])
    buffers = Int(simulation["sensor_buffers"])
    options = (camera_options(session, names[1]; chopped = false, buffers),
        camera_options(session, names[2]; chopped = true, buffers))
    with_array_streams(options; remote, input = (true, true)) do observer
        registry = with_array_stream(_ -> Registry(observer.core), observer, 1)
        links = Link[]
        try
            for (name, option) in zip(names, options)
                push!(links, camera_link(observer, registry, name, option.node_name))
            end
            images = map(option -> zeros(Float32, option.format.shape), options)
            with_pupil_source(application, session, remote) do publisher, pupil
                pace_cameras(publisher, pupil, observer, images, directory)
            end
        finally
            with_array_stream(observer, 1) do _
                foreach(close, reverse(links))
                close(registry)
            end
        end
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    length(ARGS) == 3 ||
        error("usage: cal2_priming_pupil.jl APPLICATION PRIVATE_SOCKET FRESH_DIRECTORY")
    run_pupil(ARGS...)
end

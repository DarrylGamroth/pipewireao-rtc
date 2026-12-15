"""
    modal_control_graph(recipe, reconstructor, analysis, synthesis)

Build a CPU FilterGraphs document and its Float32 parameter bindings from
a modal recipe and matched calibration. Inputs are synchronous residual
`slopes` and independent `low_modes` in declared order. The reconstructor
maps slopes to metres OPD before command-space cleanup. Analysis converts
metres to native mode units, synthesis converts back. Return fresh arrays.
Load the calibration science extension before calling this function.
"""
function modal_control_graph end

"""
    write_modal_bundle(directory, recipe, interaction, noise, nuisance;
        command_modes=nothing, calibration_slopes=nothing,
        source_prescription_identity, source_graph_sha256, acquisition_id)

Prepare weighted calibration and write a new hash-verified modal graph bundle.
Supply accepted measurement-by-command derivatives per metre OPD, a
ShackHartmann.SlopeNoiseInputs, and independent nuisance columns in interleaved
x,y order. Supply one command basis or its sensor responses. Load the
calibration science extension with projected reconstruction support.
"""
function write_modal_bundle end

"""
    write_modal_diagnostics(path, directory; pixels=nothing, slopes=nothing)

Write a fresh, self-contained interactive HTML inspection of a verified modal
bundle. Supply optional finite WFS image and interleaved slope snapshots in
acquisition order. Run outside the frame processing thread.
"""
function write_modal_diagnostics(
    path::AbstractString, directory::AbstractString; pixels = nothing, slopes = nothing
)
    target = require_fresh_output((directory,), path)
    bundle = read_bundle(directory)
    report = bundle.report
    get(report, "method", nothing) == "projected-centroid-ls-v1" ||
        throw(ArgumentError("expected a projected centroid calibration"))
    m, n = report["measurement_count"], report["command_count"]
    modes = [mode["id"] for mode in report["recipe"]["modes"]]
    k = length(modes)
    function artifact(name, shape)
        filename = name * ".fits"
        source = Artifacts.FITSArtifact(
            bundle.artifacts[filename]; axes = length(shape) == 2 ? (2, 1) : nothing
        )
        bytes = Artifacts.snapshot(source.path; check = Returns(nothing))
        bytes2hex(sha256(bytes)) == report["artifact_sha256"][filename] ||
            throw(ArgumentError("diagnostic artifact changed during loading"))
        return Artifacts.prepare_snapshot(source, Float64, shape, bytes).data
    end
    function image(values, rows, columns)
        return (;
            height = size(values, 1),
            width = size(values, 2),
            values = vec(values),
            rows,
            columns,
        )
    end
    matrices = Dict{String,Any}(
        "Interaction" => image(artifact("interaction", (m, n)), "Slope", "Command"),
        "Recovery" => image(artifact("recovery", (n, n)), "Recovered", "Injected"),
        "Modal response" => image(artifact("modal_response", (k, k)), "Mode", "Injection"),
        "Projected covariance" =>
            image(artifact("projected_covariance", (m, m)), "Slope", "Slope"),
    )
    if !isnothing(pixels)
        pixels isa AbstractMatrix{<:Real} && !isempty(pixels) && all(isfinite, pixels) ||
            throw(ArgumentError("expected a finite WFS image"))
        matrices["WFS pixels"] = image(Matrix{Float64}(pixels), "Row", "Column")
    end
    if !isnothing(slopes)
        slopes isa AbstractVector{<:Real} && length(slopes) == m && all(isfinite, slopes) ||
            throw(ArgumentError("expected one finite sample per slope"))
        matrices["WFS slopes"] = image(
            reshape(collect(Float64, slopes), 2, :), "Axis", "Subaperture"
        )
    end
    data = (;
        matrices,
        modes,
        rank = report["retained_rank"],
        acquisition = string(report["acquisition_id"]),
        units = report["recipe"]["measurement_units"],
        spectrum = artifact(
            "singular_values",
            (min(n, count(!iszero, artifact("valid", (m,))) - report["nuisance_count"]),),
        ),
        weights = artifact("weight", (m,)),
    )
    template = read(joinpath(@__DIR__, "modal_diagnostics.html"), String)
    payload = replace(JSON.json(data), "<" => "\\u003c")
    html = replace(template, "__CALIBRATION_DATA__" => payload)
    mktemp(dirname(target)) do temporary, io
        write(io, html)
        close(io)
        mv(temporary, target; force = false)
    end
    return target
end

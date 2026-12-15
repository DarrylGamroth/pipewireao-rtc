module PipeWireAORTCReconstructionExt

import PipeWireAORTC
import AdaptiveOpticsCalibration as AOC
import LinearAlgebra as LA

const IC = PipeWireAORTC.InstrumentConfiguration
const Calibration = PipeWireAORTC.InstrumentCalibration

function Calibration.write_modal_bundle(
    directory,
    recipe,
    interaction,
    noise,
    nuisance;
    command_modes = nothing,
    calibration_slopes = nothing,
    source_prescription_identity,
    source_graph_sha256,
    acquisition_id,
)
    isdefined(AOC.Reconstructors, :ProjectedReconstructor) || throw(
        ArgumentError(
            "load AdaptiveOpticsCalibration with projected reconstruction support"
        ),
    )
    IC.ispositive_integer(acquisition_id) && acquisition_id <= typemax(Int64) ||
        throw(ArgumentError("a positive Int64 acquisition ID is required"))
    m, n = size(interaction)
    for shape in ((m, m), (n, n), (m, n))
        PipeWireAORTC.Artifacts.checked_shape(shape, sizeof(Float64))
    end
    iseven(m) || throw(DimensionMismatch("expected interleaved x,y slopes"))
    isnothing(command_modes) != isnothing(calibration_slopes) ||
        throw(ArgumentError("supply command modes or calibration slopes"))
    k = size(isnothing(command_modes) ? calibration_slopes : command_modes, 2)
    Calibration._modal_recipe(recipe, n, k)
    errors = AOC.process(AOC.prepare(AOC.ShackHartmann.SlopeNoise(), m ÷ 2), noise)
    fit = AOC.Reconstructors.ProjectedReconstructor(; rtol = Float64(recipe["tsvd_rtol"]))
    spec = AOC.Reconstructors.ReconstructorSpecification(m, n)
    inputs = AOC.Reconstructors.ProjectedReconstructorInputs(
        interaction,
        Matrix(LA.Diagonal(errors.variance)),
        nuisance;
        valid = errors.valid,
        command_modes,
        calibration_slopes,
    )
    product = AOC.process(AOC.prepare(fit, spec), inputs)
    (; document, parameters) = Calibration.modal_control_graph(
        recipe, product.matrix, product.analysis, product.synthesis
    )
    report = Dict(
        "recipe" => recipe,
        "source_prescription_identity" => source_prescription_identity,
        "source_graph_sha256" => source_graph_sha256,
        "acquisition_id" => Int64(acquisition_id),
        "method" => Calibration.MODAL_METHOD,
        "slope_order" => "interleaved-xy",
        "measurement_count" => m,
        "command_count" => n,
        "nuisance_count" => size(nuisance, 2),
        "retained_rank" => product.rank,
        "sample_rate_hz" => inv(Float64(recipe["frame_period_s"])),
        "mode_source" => isnothing(command_modes) ? "calibration_slopes" : "command_modes",
    )
    diagnostics = Dict{String,Any}(
        "interaction" => Matrix{Float64}(interaction),
        "flux" => errors.flux,
        "inverse_gain" => errors.inverse_gain,
        "pixels" => collect(Int64, noise.pixels),
        "read_noise" => collect(Float64, noise.read_noise),
        "enabled" => collect(Bool, noise.enabled),
        "snr" => errors.snr,
        "variance" => errors.variance,
        "weight" => errors.weight,
        "valid" => collect(errors.valid),
        "projector" => product.projector,
        "projected_covariance" => product.projected_covariance,
        "unsuppressed" => product.unsuppressed,
        "folded" => product.folded,
        "recovery" => product.recovery,
        "modal_response" => product.modal_response,
        "singular_values" => product.singular_values,
    )
    diagnostics[report["mode_source"]] = Matrix{Float64}(
        isnothing(command_modes) ? calibration_slopes : command_modes
    )
    isempty(nuisance) || (diagnostics["nuisance"] = Matrix{Float64}(nuisance))
    units = recipe["measurement_units"]
    return Calibration.write_bundle(
        directory,
        report,
        Dict("modal_control" => recipe),
        document,
        parameters;
        diagnostics,
        artifact_units = Dict(
            "flux" => "electron",
            "read_noise" => "electron",
            "inverse_gain" => units,
            "variance" => "($units)^2",
            "weight" => "1/($units)^2",
            "projected_covariance" => "($units)^2",
            "interaction" => "$units/m",
            "reconstructor" => "m/$units",
            "folded" => "m/$units",
        ),
    )
end

end

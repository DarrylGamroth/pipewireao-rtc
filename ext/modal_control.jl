# Cold graph composition. Scientific state belongs to the graph algorithms.
const MODAL_METHOD = "projected-centroid-ls-v1"
const MODAL_SCHEMA = FGA.RECONSTRUCTED_MODES_V1
const MODAL_MATRIX = "pipewireao/modal-linear-map-f32/1"

function modal_number(value, label)
    IC.isfinite_real(value) && isfinite(Float32(value)) ||
        throw(ArgumentError("$label must be finite in Float32"))
    return Float64(value)
end

function modal_sections(filter, rate)
    filter == "full" && return reshape(Float32[1, 0, 0, 0, 0], 5, 1)
    filter == "none" && return zeros(Float32, 5, 1)
    IC.fields(filter, ("lowpass_hz", "biquads"), (), "modal filter")
    length(filter) == 1 || throw(ArgumentError("select either lowpass_hz or biquads"))
    if haskey(filter, "lowpass_hz")
        section = Calibration.lowpass_coefficients(
            Float32; cutoff_frequency_hz = filter["lowpass_hz"], sample_rate_hz = rate
        )
        return reshape(section, 5, 1)
    end
    sections = IC._declaration_array(filter["biquads"], "biquads"; nonempty = true)
    coefficients = Matrix{Float32}(undef, 5, length(sections))
    for (j, section) in enumerate(sections)
        row = IC._declaration_array(section, "biquad section")
        length(row) == 5 || throw(ArgumentError("expected [b0, b1, b2, a1, a2]"))
        for (i, value) in enumerate(row)
            coefficients[i, j] = modal_number(value, "biquad coefficient")
        end
    end
    return coefficients
end

function modal_bank(modes, key, rate)
    regions = map(enumerate(modes)) do (i, mode)
        (i:i) => modal_sections(get(mode, key, "full"), rate)
    end
    depth = maximum(region -> size(last(region), 2), regions)
    PipeWireAORTC.Artifacts.checked_shape((5, depth, length(modes)), sizeof(Float32))
    # FGA pads shorter cascades with identity sections and checks Float32 poles.
    return FGA.BiquadCascadePlan(regions, length(modes)).coefficients
end

function modal_branch(branch, n)
    names = ("gain", "pole", "lower", "upper")
    IC.fields(branch, (names..., "slew"), names, "modal controller")
    gain = modal_number(branch["gain"], "gain")
    pole = modal_number(branch["pole"], "pole")
    0 <= pole <= 1 || throw(ArgumentError("controller pole must be in [0,1]"))
    function limits(key)
        values = IC._declaration_array(branch[key], key)
        length(values) == n || throw(DimensionMismatch("modal $key length"))
        return [modal_number(value, key) for value in values]
    end
    lower, upper = limits("lower"), limits("upper")
    all(
        i ->
            Float32(lower[i]) <= 0 <= Float32(upper[i]) &&
            Float32(lower[i]) < Float32(upper[i]),
        1:n,
    ) || throw(ArgumentError("command limits must bracket zero"))
    slew = haskey(branch, "slew") ? limits("slew") : nothing
    isnothing(slew) ||
        all(s -> Float32(s) > 0, slew) ||
        throw(ArgumentError("slew limits must be positive"))
    return (; gain, pole, limits = [lower, upper], slew)
end

function modal_recipe(recipe, n, k)
    keys = (
        "version",
        "frame_period_s",
        "measurement_units",
        "tsvd_rtol",
        "roundtrip_atol",
        "modes",
        "high",
        "low",
    )
    IC.fields(recipe, keys, keys, "modal recipe")
    Calibration._recipe_version(recipe["version"])
    IC._declaration_text(recipe["measurement_units"], "measurement units")
    period = modal_number(recipe["frame_period_s"], "frame period")
    period > 0 && isfinite(inv(period)) || throw(ArgumentError("invalid frame period"))
    for key in ("tsvd_rtol", "roundtrip_atol")
        0 < modal_number(recipe[key], key) < 1 || throw(ArgumentError("invalid $key"))
    end
    modes = IC._declaration_array(recipe["modes"], "modes"; nonempty = true)
    length(modes) == k || throw(DimensionMismatch("mode order and basis differ"))
    required = ("id", "units", "removal", "allocation")
    for mode in modes
        IC.fields(mode, (required..., "low_input", "split"), required, "mode")
        IC._declaration_identifier(mode["id"], "mode id")
        IC._declaration_text(mode["units"], "mode units")
        policy = mode["allocation"]
        policy in ("exclusive", "complementary", "residual") ||
            throw(ArgumentError("unknown corrector allocation"))
        policy == "exclusive" &&
            haskey(mode, "split") &&
            throw(ArgumentError("exclusive allocation cannot split correction"))
        policy == "complementary" &&
            !haskey(mode, "split") &&
            throw(ArgumentError("complementary allocation requires a split filter"))
        haskey(mode, "split") &&
            !(mode["split"] isa AbstractDict) &&
            throw(ArgumentError("expected a split filter mapping"))
    end
    allunique(mode["id"] for mode in modes) || throw(ArgumentError("duplicate mode id"))
    return (;
        modes,
        rate = inv(period),
        high = modal_branch(recipe["high"], n),
        low = modal_branch(recipe["low"], k),
    )
end

function Calibration.modal_control_graph(recipe, reconstructor, analysis, synthesis)
    n, m = size(reconstructor)
    k = size(analysis, 1)
    0 < k <= n &&
    m > 0 &&
    iseven(m) &&
    size(analysis) == (k, n) &&
    size(synthesis) == (n, k) || throw(DimensionMismatch("incompatible modal calibration"))
    (; modes, rate, high, low) = modal_recipe(recipe, n, k)
    R, A, B = map(x -> Matrix{Float32}(x), (reconstructor, analysis, synthesis))
    all(x -> all(isfinite, x), (R, A, B)) ||
        throw(ArgumentError("nonfinite Float32 calibration"))
    LA.opnorm(A * B - LA.I, Inf) <= recipe["roundtrip_atol"] ||
        throw(ArgumentError("modal round trip exceeds tolerance at graph precision"))

    nodes = Dict{String,Any}[]
    links = Dict{String,String}[]
    inputs = Dict{String,String}[]
    outputs = Dict{String,String}[]
    parameters = Dict{String,Array{Float32}}()
    port(name, endpoint) = Dict("name" => name, "endpoint" => endpoint)
    function connect(source, destination)
        if contains(source, ':')
            push!(links, Dict("output" => source, "input" => destination))
        else
            push!(inputs, port(source, destination))
        end
    end
    function node(name, label, config; props = nothing)
        entry = Dict{String,Any}(
            "name" => name, "type" => "ndarray", "label" => label, "config" => config
        )
        isnothing(props) || (entry["props"] = props)
        push!(nodes, entry)
        return name * ":output"
    end
    function project(name, source, matrix, from, to)
        parameters[name] = matrix
        connect(name, name * ":reconstructor")
        connect(source, name * ":ordered-input")
        return node(
            name,
            "dense-vector-reconstructor-f32",
            Dict(
                "input_count" => size(matrix, 2),
                "output_count" => size(matrix, 1),
                "initial_reconstructor" => nothing,
                "input_schema" => from,
                "output_schema" => to,
                "reconstructor_schema" => MODAL_MATRIX,
            ),
        )
    end
    function filter_modes(key, source, from, to)
        parameters[key] = modal_bank(modes, key, rate)
        connect(key, key * ":coefficients")
        connect(source, key * ":input")
        return node(
            key,
            "biquad-cascade-f32",
            Dict(
                "extent" => k,
                "section_count" => size(parameters[key], 2),
                "per_mode" => true,
                "initial_coefficients" => nothing,
                "input_schema" => from,
                "output_schema" => to,
            ),
        )
    end
    function combine(name, left, right, count, schema, sign)
        connect(left, name * ":left")
        connect(right, name * ":right")
        return node(
            name,
            "vector-linear-combination-f32",
            Dict(
                "extent" => count,
                "left_scale" => 1,
                "right_scale" => sign,
                "schema" => schema,
            ),
        )
    end
    function integrate(name, source, count, schema, branch)
        connect(source, name * ":input")
        return node(
            name,
            "leaky-integrator-f32",
            Dict(
                "extent" => count,
                "initial_state" => 0,
                "input_schema" => schema,
                "output_schema" => schema,
            );
            props = Dict("gain" => branch.gain, "pole" => branch.pole),
        )
    end
    function condition(name, source, count, schema, branch)
        connect(source, name * ":requested")
        node(
            name,
            "pdm-command-f32",
            Dict(
                "actuator_count" => count,
                "command_limits" => branch.limits,
                "slew_limit" => branch.slew,
                "initial_current" => nothing,
                "demanded_schema" => schema,
            ),
        )
        push!(outputs, port(name, name * ":demanded"))
        push!(outputs, port(name * "_feedback", name * ":constraint-feedback"))
    end

    opd = FGA.REQUESTED_PDM_COMMAND_OPD_M_V1
    native = FGA.REQUESTED_NATIVE_PDM_COMMAND_V1
    parameters["reconstructor"] = R
    connect("slopes", "reconstruction:slopes")
    connect("reconstructor", "reconstruction:reconstructor")
    node(
        "reconstruction",
        "shwfs-reconstructor-f32",
        Dict(
            "subaperture_count" => m ÷ 2,
            "reconstructed_count" => n,
            "initial_reconstructor" => nothing,
            "reconstructed_schema" => opd,
        ),
    )
    raw = "reconstruction:reconstructed"
    measured = project("analysis", raw, A, opd, MODAL_SCHEMA)
    removed = filter_modes("removal", measured, MODAL_SCHEMA, MODAL_SCHEMA)
    lifted = project("synthesis", removed, B, MODAL_SCHEMA, opd)
    cleaned = combine("cleanup", raw, lifted, n, opd, -1)
    demand = integrate("high", cleaned, n, opd, high)
    sensed = filter_modes("low_input", "low_modes", MODAL_SCHEMA, native)
    integrated = integrate("low", sensed, k, native, low)
    requested = filter_modes("split", integrated, native, native)
    condition("stage", requested, k, FGA.NATIVE_PDM_COMMAND_V1, low)

    # Complementary and residual modes transfer the frequency complement.
    # Only residual modes also transfer the stage's requested-minus-demanded error.
    share = [mode["allocation"] != "exclusive" for mode in modes]
    spill = [mode["allocation"] == "residual" for mode in modes]
    if any(share)
        difference = combine("complement", integrated, requested, k, native, -1)
        transfer = project("sharing", difference, B .* share', native, opd)
        demand = combine("shared", demand, transfer, n, opd, 1)
    end
    if any(spill)
        residual = project(
            "spill",
            "stage:constraint-feedback",
            B .* spill',
            FGA.NATIVE_PDM_CONSTRAINT_FEEDBACK_V1,
            opd,
        )
        demand = combine("residual", demand, residual, n, opd, 1)
    end
    condition("dm", demand, n, FGA.ACTUATOR_COMMAND_OPD_M_V1, high)
    # Per-actuator clipping can reintroduce modes even with no stage spill.
    observed = project(
        "monitor", "dm:demanded", copy(A), FGA.ACTUATOR_COMMAND_OPD_M_V1, MODAL_SCHEMA
    )
    push!(outputs, port("dm_modes", observed))
    graph = Dict(
        "nodes" => nodes, "links" => links, "inputs" => inputs, "outputs" => outputs
    )
    return (; document = Dict("filter.graph" => graph), parameters)
end

# A bundle can have internally consistent hashes and still mix calibration
# generations. Recheck every derived binding against its cold inputs.
function validate_modal_bindings(report, document, prepared)
    data = Dict(String(port) => artifact.data for (port, artifact) in prepared)
    all(name -> haskey(data, name), ("reconstructor", "analysis", "synthesis")) ||
        throw(ArgumentError("incomplete modal calibration"))
    expected = Calibration.modal_control_graph(
        report["recipe"], data["reconstructor"], data["analysis"], data["synthesis"]
    )
    expected.document == document && expected.parameters == data ||
        throw(ArgumentError("modal graph or derived calibration differs from the recipe"))
    return nothing
end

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
    modal_recipe(recipe, n, k)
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
        "method" => MODAL_METHOD,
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
        Dict(),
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

function independent_camera_configuration(directory; closed)
    FGA = FilterGraphAlgorithms
    node(name, label, config) =
        Dict("name" => name, "type" => "ndarray", "label" => label, "config" => config)
    port(name, endpoint) = Dict("name" => name, "endpoint" => endpoint)
    link(output, input) = Dict("output" => output, "input" => input)
    combination(name, schema, left, right) = node(
        name,
        "vector-linear-combination-f32",
        Dict(
            "extent" => 6,
            "schema" => schema,
            "left_scale" => left,
            "right_scale" => right,
        ),
    )
    command_map(name, input_schema, output_schema) = node(
        name,
        "dense-vector-reconstructor-f32",
        Dict(
            "input_count" => 6,
            "output_count" => 6,
            "initial_reconstructor" => [Float32(row == column) for row in 1:6 for column in 1:6],
            "input_schema" => input_schema,
            "output_schema" => output_schema,
            "reconstructor_schema" => "test/coordinate-map/1",
        ),
    )
    for name in ("left", "right")
        feedback_schema = FGA.CONTROLLER_CONSTRAINT_FEEDBACK_V1
        pixels = node(
            name * "-pixels",
            "pixel-selection-f32",
            Dict(
                "image_size" => [2, 3],
                "mask" => fill(true, 6),
                "input_schema" => "test/image/1",
                "output_schema" => closed === nothing ? feedback_schema :
                                   FGA.CONTROLLER_RESIDUAL_ERROR_V1,
            ),
        )
        selected_pixels = name * "-pixels:selected-pixels"
        if closed === nothing
            combine = name * "-combine"
            command = name * "-command"
            nodes = [pixels, combination(combine, feedback_schema, 1, 0),
                command_map(command, feedback_schema, FGA.CONTROLLER_COMMAND_V1)]
            links = [link(selected_pixels, combine * ":left"),
                link(combine * ":output", command * ":ordered-input")]
            feedback, correction = combine * ":right", command * ":output"
        else
            controller = name * "-integrator"
            integrator = node(
                controller, "closed-loop-integrator-f32", Dict("state_length" => 6)
            )
            integrator["props"] = Dict("closed" => closed)
            nodes = [pixels, integrator]
            links = [link(selected_pixels, controller * ":residual-error")]
            feedback, correction = controller * ":constraint-feedback", controller * ":correction"
        end
        document = Dict(
            "filter.graph" => Dict(
                "nodes" => nodes,
                "links" => links,
                "inputs" => [
                    port(name * "-image", name * "-pixels:image"),
                    port(name * "-feedback", feedback),
                ],
                "outputs" => [port(name * "-correction", correction)],
            ),
        )
        PipeWireAORTC.ScienceExport.write_spa_config(joinpath(directory, name * ".conf"), document)
    end
    shared = Dict(
        "filter.graph" => Dict(
            "nodes" => [
                combination("sum", FGA.CONTROLLER_COMMAND_V1, 1, 1),
                command_map(
                    "to-pdm", FGA.CONTROLLER_COMMAND_V1, FGA.REQUESTED_PDM_COMMAND_V1
                ),
                node(
                    "conditioner",
                    "pdm-command-f32",
                    Dict(
                        "actuator_count" => 6,
                        "command_limits" => [-1, 1],
                        "slew_limit" => nothing,
                        "initial_current" => nothing,
                        "quantization_origin" => nothing,
                        "quantization_step" => nothing,
                        "dither_seed" => nothing,
                    ),
                ),
                command_map(
                    "to-controller",
                    FGA.PDM_CONSTRAINT_FEEDBACK_V1,
                    FGA.CONTROLLER_CONSTRAINT_FEEDBACK_V1,
                ),
                combination("left-return", FGA.CONTROLLER_CONSTRAINT_FEEDBACK_V1, 0.5, 0),
                combination("right-return", FGA.CONTROLLER_CONSTRAINT_FEEDBACK_V1, 0.5, 0),
            ],
            "links" => [
                link("sum:output", "to-pdm:ordered-input"),
                link("to-pdm:output", "conditioner:requested"),
                link("conditioner:constraint-feedback", "to-controller:ordered-input"),
                (
                    link("to-controller:output", name * ":" * side) for
                    name in ("left-return", "right-return") for
                    side in ("left", "right")
                )...,
            ],
            "inputs" =>
                [port("left-command", "sum:left"), port("right-command", "sum:right")],
            "outputs" => [
                port("command", "conditioner:demanded"),
                port("left-returned", "left-return:output"),
                port("right-returned", "right-return:output"),
            ],
        ),
    )
    PipeWireAORTC.ScienceExport.write_spa_config(joinpath(directory, "shared.conf"), shared)
    path = joinpath(directory, "composition.conf")
    PipeWireAORTC.ScienceExport.write_spa_config(
        path,
        Dict(
            "filter.composition" => Dict(
                "branches" => [
                    Dict(
                        "name" => name,
                        "graph" => name * ".conf",
                        "input" => name * "-image",
                        "correction" => name * "-correction",
                        "feedback" => name * "-feedback",
                        "shared-input" => name * "-command",
                        "shared-feedback" => name * "-returned",
                    ) for name in ("left", "right")
                ],
                "shared" => "shared.conf",
            ),
        ),
    )
    return path
end

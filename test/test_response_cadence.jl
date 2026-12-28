# Optional AOS contract selector: no optical preparation or native core.
using Test, PipeWireAORTC, AdaptiveOpticsSim
const AG = AdaptiveOpticsSim.AlgorithmGraphs
const X = Base.get_extension(PipeWireAORTC, :PipeWireAORTCOpticsExt)
@testset "response cadence admission" begin
    config = AG.second_order_response_node(
        :response;
        natural_frequency_hz = 250,
        damping_ratio = 0.7,
        sample_period_s = 0.0005,
        count = 2,
        schema = "test/stage-opd-f32/1",
    ).config
    @test X.validate_sample_period(config, 0.0005) === nothing
    @test_throws ArgumentError X.validate_sample_period(config, 0.001)
end

@testset "configured response precedes its optical consumer" begin
    K = PipeWireAORTC.InstrumentConfiguration
    schema = "test/stage-opd-f32/1"
    node = Dict(
        "name" => "stage",
        "type" => "modal_opd_expansion_f32",
        "config" => Dict(
            "pupil_rows" => 2,
            "pupil_columns" => 2,
            "mode_count" => 2,
            "coefficients_schema" => schema,
            "opd_schema" => "test/opd-f32/1",
            "basis_schema" => "test/basis-f32/1",
            "pupil_support_schema" => "test/support/1",
        ),
    )
    document = Dict(
        "responses" => Dict(
            "command" => Dict(
                "kind" => "second_order",
                "natural_frequency_hz" => 250,
                "damping_ratio" => 0.7,
                "schema" => schema,
            ),
        ),
        "frame_period_s" => 0.0005,
        "bindings" =>
            Dict("command" => Dict("kind" => "zeros", "type" => "Float32", "shape" => [2])),
    )
    instrument = (;
        document = Dict("deformable_mirrors" => Dict(), "wavefront_sensors" => Dict()),
        directory = ".",
    )
    declaration = (; document, instrument)
    graph = Dict{String,Any}(
        "schema_version" => 1,
        "name" => "response_optics",
        "nodes" => [node],
        "inputs" => [
            Dict(
                "name" => "command",
                "binding" => "command",
                "destination" => "stage.coefficients",
            ),
        ],
        "parameters" => [
            Dict("binding" => "basis", "destination" => "stage.basis"),
            Dict("binding" => "pupil", "destination" => "stage.pupil_support"),
        ],
        "outputs" => [Dict("name" => "frame", "source" => "stage.opd")],
    )
    K.apply_responses!(graph, declaration, Dict{String,Any}())
    @test [n["name"] for n in graph["nodes"]] == ["command_response", "stage"]
    input = Float32[1e-6, -0.5e-6]
    basis = reshape(Float32.(1:8), 2, 2, 2)
    prepared = AG.prepare_algorithm_graph(
        AG.load_algorithm_graph(
            graph; bindings = (command = input, basis, pupil = fill(true, 2, 2))
        ),
    )
    AG.step_graph!(prepared)
    response = AG.prepared_graph_node(prepared, :command_response).prepared
    optical = AG.prepared_graph_node(prepared, :stage)
    @test optical.coefficients === response.output
    @test AG.graph_output(prepared, :frame) ≈
        basis[:, :, 1] .* response.output[1] .+ basis[:, :, 2] .* response.output[2]
    AG.reset_graph!(prepared)
    @test all(iszero, response.state.position) && all(iszero, response.state.velocity)
end

if isdefined(AG, :TemporalMirrorConfig)
    @testset "temporal DM expansion and calibration bindings" begin
        K = PipeWireAORTC.InstrumentConfiguration
        response = Dict{String,Any}(
            "kind" => "temporal_dm",
            "ticks_per_frame" => 2,
            "shaping" => [1, 1, 2],
            "stroke" => Dict("commands" => [-1, 0, 1], "coefficients" => [-2, 0, 2]),
            "creep" => [Dict("time_constant_s" => 0.001, "fraction" => 0.1)],
            "thermal" => Dict(
                "time_constant_s" => 0.001,
                "power_weights" => "weights",
                "opd_per_power" => "pattern",
            ),
        )
        document = Dict(
            "responses" => Dict("command" => response),
            "frame_period_s" => 0.002,
            "bindings" => Dict("weights" => Dict(), "pattern" => Dict()),
        )
        @test isnothing(K.validate_responses(document, ["command"]))
        for (key, value) in (
            ("ticks_per_frame", true),
            ("ticks_per_frame", 0),
            ("sample_period_s", 0.001),
            ("natural_frequency_hz", 1),
            ("damping_ratio", 0),
            ("shaping", [0, 0]),
            ("creep", Dict("time_constant_s" => 1, "fraction" => "missing")),
            ("thermal", []),
            ("stroke", Dict("commands" => [1, 1], "coefficients" => [1, 2])),
        )
            invalid = deepcopy(document)
            invalid["responses"]["command"][key] = value
            @test_throws ArgumentError K.validate_responses(invalid, ["command"])
        end
        node = Dict{String,Any}(
            "name" => "dm",
            "type" => "deformable_mirror_surface_f32",
            "config" => Dict(
                "actuator_count" => 1,
                "resolution" => 2,
                "telescope_diameter_m" => 1,
                "pdm_command_schema" => "test.command/1",
                "surface_opd_schema" => "test.opd/1",
                "actuator_coordinates_schema" => "test.xy/1",
                "influence_functions_schema" => "test.maps/1",
            ),
        )
        graph = Dict{String,Any}(
            "schema_version" => 1,
            "name" => "mirror",
            "nodes" => [node],
            "inputs" => [
                Dict(
                    "name" => "command",
                    "binding" => "command",
                    "destination" => "dm.pdm_command",
                ),
            ],
            "parameters" => [
                Dict("binding" => "xy", "destination" => "dm.actuator_coordinates"),
                Dict("binding" => "maps", "destination" => "dm.influence_functions"),
            ],
            "outputs" => [Dict("name" => "surface", "source" => "dm.surface_opd")],
        )
        declaration = (; document)
        wrong = deepcopy(graph)
        only(wrong["nodes"])["type"] = "modal_opd_expansion_f32"
        @test_throws ArgumentError K.apply_responses!(wrong, declaration, Dict())
        film = deepcopy(graph)
        loaded = deepcopy(graph)
        spatial = deepcopy(graph)
        original = deepcopy(document)
        K.apply_responses!(graph, declaration, Dict())
        @test document == original
        @test_throws ArgumentError K.apply_responses!(graph, declaration, Dict())
        factories = X.configured_graph_node_types(".")
        @test Set(X.configuration_binding_names(graph, factories)) ==
            Set((:pattern, :weights))
        bindings = (;
            command = Float32[1],
            weights = [2.0],
            pattern = [1.0 0; 0 0],
            xy = zeros(Float32, 2, 1),
            maps = ones(Float32, 4, 1),
        )
        definition = AG.load_algorithm_graph(graph; bindings, node_types = factories)
        config = only(definition.nodes).config
        @test X.validate_sample_period(config, 0.002) === nothing
        @test_throws ArgumentError X.validate_sample_period(config, 0.001)
        prepared = AG.prepare_algorithm_graph(definition)
        AG.step_graph!(prepared)
        # At 1 ms and 2 ms the shaped drives are 1/4 and 1/2.
        a = exp(-1)
        expected = fill(1 + 0.1 * (1 - a) * (1 + a / 2), 2, 2)
        expected[1, 1] += 2 * (1 - a) * (1 / 4 + a / 16)
        @test AG.graph_output(prepared, :surface) ≈ expected rtol = 1e-6

        if isdefined(AG, :mirror_tick_node)
            mode = Dict(
                "shape" => "focus", "natural_frequency_hz" => 100, "damping_ratio" => 1
            )
            document["bindings"]["focus"] = Dict()
            for bad in (
                [],
                [Dict()],
                merge(mode, Dict("shape" => "missing")),
                merge(mode, Dict("damping_ratio" => 0)),
                merge(mode, Dict("natural_frequency_hz" => true)),
            )
                response["settling_modes"] = bad
                @test_throws ArgumentError K.validate_responses(document, ["command"])
            end
            response["settling_modes"] = [mode]
            @test isnothing(K.validate_responses(document, ["command"]))
            K.apply_responses!(spatial, declaration, Dict())
            @test Set(X.configuration_binding_names(spatial, factories)) ==
                Set((:pattern, :weights, :focus))
            definition = AG.load_algorithm_graph(
                spatial;
                bindings = merge(bindings, (; focus = [-2.0])),
                node_types = factories,
            )
            modal = AG.prepare_algorithm_graph(definition)
            AG.step_graph!(modal)
            # Superpose two half-stroke increments, leaving creep and heat
            # on the original shaped drive and static stroke clocks.
            step(t) = 1 - (1 + 200π * t) * exp(-200π * t)
            expected .+= (step(0.001) + step(0.002)) / 2 - 1
            @test AG.graph_output(modal, :surface) ≈ expected rtol = 1e-6

            if isdefined(AdaptiveOpticsSim.Optics, :gas_damping)
                component = Dict(
                    "molar_mass_kg_mol" => 0.004003,
                    "mole_fraction" => 1,
                    "collision_diameter_m" => 2.6e-10,
                )
                response["gas"] = Dict(
                    "model" => "kinetic",
                    "pressure_pa" => 5,
                    "temperature_k" => 300,
                    "components" => component,
                )
                @test_throws ArgumentError K.validate_responses(document, ["command"])
                mode["gas_geometry"] = Dict(
                    "normal_area_m2" => 2e-6,
                    "effective_mass_kg" => 1e-9,
                    "characteristic_length_m" => 8e-6,
                )
                mode["damping_ratio"] = 0.02
                @test isnothing(K.validate_responses(document, ["command"]))
                K.apply_responses!(loaded, declaration, Dict())
                @test Set(X.configuration_binding_names(loaded, factories)) ==
                    Set((:pattern, :weights, :focus))
                def = AG.load_algorithm_graph(
                    loaded;
                    bindings = merge(bindings, (; focus = [-2.0])),
                    node_types = factories,
                )
                g = AG.prepare_algorithm_graph(def)
                AG.step_graph!(g)
                speed = sqrt(8 * 8.31446261815324 * 300 / (π * 0.004003))
                ratio = 0.02 + 4e-5 * (1 + π / 4) / (π * speed * 4π * 100 * 1e-9)
                q = sqrt(1 - ratio^2)
                motion(x) = 1 - exp(-ratio * x) * (cos(q * x) + ratio / q * sin(q * x))
                expected .+= (motion(0.2π) + motion(0.4π) - step(0.001) - step(0.002)) / 2
                @test AG.graph_output(g, :surface) ≈ expected rtol = 1e-6

                if pkgversion(AdaptiveOpticsSim) >= v"0.7.4"
                    air = Dict(
                        "mole_fraction" => 1,
                        "molar_mass_kg_mol" => 0.02897,
                        "collision_diameter_m" => 3.8e-10,
                        "dynamic_viscosity_pa_s" => 1.81e-5,
                    )
                    response["gas"] = Dict(
                        "model" => "reynolds",
                        "pressure_pa" => 101325,
                        "temperature_k" => 293.15,
                        "components" => air,
                    )
                    mode["gas_geometry"] = Dict(
                        "effective_mass_kg" => 1e-6,
                        "motion" => "piston",
                        "gaps" =>
                            Dict("length_m" => 5e-4, "width_m" => 5e-4, "gap_m" => 13e-6),
                    )
                    # Independent square piston integrals for ambient and resistive edges.
                    loads = [("reynolds", 101325, 0.1670307369)]
                    if pkgversion(AdaptiveOpticsSim) >= v"0.7.5"
                        push!(loads, ("reynolds_edge", 300, 0.01275059834))
                    end
                    for (name, pressure, loss) in loads
                        response["gas"]["model"] = name
                        response["gas"]["pressure_pa"] = pressure
                        test_graph = deepcopy(film)
                        @test isnothing(K.validate_responses(document, ["command"]))
                        K.apply_responses!(test_graph, declaration, Dict())
                        @test Set(X.configuration_binding_names(test_graph, factories)) ==
                            Set((:pattern, :weights, :focus))
                        model = AG.load_algorithm_graph(
                            test_graph;
                            bindings = merge(bindings, (; focus = [-2.0])),
                            node_types = factories,
                        )
                        optical = AG.prepare_algorithm_graph(model)
                        AG.step_graph!(optical)
                        previous = (motion(0.2π) + motion(0.4π)) / 2
                        ratio = 0.02 + loss
                        q = sqrt(1 - ratio^2)
                        expected .+= (motion(0.2π) + motion(0.4π)) / 2 - previous
                        @test AG.graph_output(optical, :surface) ≈ expected rtol = 1e-6
                    end
                end
            end
        end
    end
end

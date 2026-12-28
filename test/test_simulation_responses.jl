# Cold response configuration and graph compilation; no AOS/GPU or live core.
using Test, PipeWireAORTC
const IC = PipeWireAORTC.InstrumentConfiguration

@testset "plant response declarations" begin
    response = Dict(
        "kind" => "second_order",
        "natural_frequency_hz" => 250,
        "damping_ratio" => 0.7,
        "schema" => "test/stage-opd-f32/1",
    )
    doc = Dict("responses" => Dict("stage" => response))
    @test IC.validate_responses(doc, Set(["stage"])) === nothing
    @test IC.validate_responses(Dict(), Set{String}()) === nothing
    @test_throws ArgumentError IC.validate_responses(doc, Set(["other"]))
    for name in ("natural_frequency_hz", "damping_ratio"), value in (0, -1, NaN, Inf, true)
        bad = deepcopy(doc)
        bad["responses"]["stage"][name] = value
        @test_throws ArgumentError IC.validate_responses(bad, Set(["stage"]))
    end
    for (key, value) in (("unknown", 1), ("kind", "unrecognised"), ("schema", ""))
        bad = deepcopy(doc)
        bad["responses"]["stage"][key] = value
        @test_throws ArgumentError IC.validate_responses(bad, Set(["stage"]))
    end
end

@testset "response compilation distinguishes ordinary and ideal calibration graphs" begin
    response = Dict(
        "kind" => "second_order",
        "natural_frequency_hz" => 250,
        "damping_ratio" => 0.7,
        "schema" => "test/stage-opd-f32/1",
    )
    document = Dict(
        "responses" => Dict("stage" => response),
        "frame_period_s" => 0.0005,
        "bindings" =>
            Dict("stage" => Dict("kind" => "zeros", "type" => "Float32", "shape" => [2])),
        "profiles" => Dict("test" => Dict("nodes" => [], "parameters" => [])),
        "settings_bindings" => [],
    )
    graph = Dict{String,Any}(
        "name" => "optics",
        "nodes" => [Dict{String,Any}("name" => "mirror", "type" => "declared")],
        "inputs" => [
            Dict(
                "name" => "stage",
                "binding" => "stage",
                "destination" => "mirror.command",
            ),
        ],
        "links" => [],
        "outputs" => [Dict("name" => "frame", "source" => "mirror.frame")],
    )
    original = deepcopy(graph)
    instrument = (;
        document = Dict("deformable_mirrors" => Dict(), "wavefront_sensors" => Dict()),
        directory = ".",
    )
    declaration = (;
        document, instrument, graphs = Dict("production" => graph, "calibration" => graph)
    )
    configured = Dict("profile" => "test")
    compiled = IC.graph_document(declaration, configured)
    @test graph == original
    @test only(compiled["inputs"])["name"] == "stage"
    @test only(compiled["inputs"])["destination"] == "stage_response.input"
    @test first(compiled["nodes"])["name"] == "stage_response"
    @test only(compiled["links"]) ==
        Dict("source" => "stage_response.output", "destination" => "mirror.command")
    node = only(n for n in compiled["nodes"] if n["name"] == "stage_response")
    @test node["type"] == "second_order_response_f32"
    @test node["config"]["count"] == 2
    @test node["config"]["sample_period_s"] == document["frame_period_s"]
    @test node["config"]["schema"] == response["schema"]
    calibration = IC.graph_document(declaration, configured; calibration = true)
    @test calibration["nodes"] == compiled["nodes"]
    @test calibration["inputs"] == compiled["inputs"]
    @test calibration["links"] == compiled["links"]
    hil = merge(declaration, (; document = merge(document, Dict("hil" => Dict()))))
    ideal = IC.graph_document(hil, configured; calibration = true)
    @test ideal["nodes"] == original["nodes"]
    @test ideal["inputs"] == original["inputs"]
    @test isempty(ideal["links"])
    delete!(document, "responses")
    without_response = IC.graph_document(declaration, configured)
    @test without_response["nodes"] == original["nodes"]
    @test without_response["inputs"] == original["inputs"]
    document["responses"] = Dict("stage" => response)
    document["bindings"]["stage"]["shape"] = [2, 1]
    @test_throws ArgumentError IC.graph_document(declaration, configured)
    document["bindings"]["stage"]["shape"] = [2]
    push!(graph["nodes"], Dict("name" => "stage_response", "type" => "declared"))
    @test_throws ArgumentError IC.graph_document(declaration, configured)
end

@testset "molecular damping stays separate from construction bindings" begin
    helium = Dict(
        "molar_mass_kg_mol" => 0.004,
        "collision_diameter_m" => 2.6e-10,
        "mole_fraction" => 1,
    )
    gas = Dict(
        "model" => "squeeze_film",
        "pressure_pa" => 1,
        "temperature_k" => 300,
        "components" => [helium],
    )
    gap = Dict("area_m2" => 1e-6, "gap_m" => 8e-6, "escape_length_m" => 1e-4)
    geometry = Dict(
        "effective_mass_kg" => 1e-8,
        "normal_area_m2" => 2e-6,
        "characteristic_length_m" => 8e-6,
        "gaps" => gap,
    )
    response = Dict(
        "kind" => "temporal_dm",
        "gas" => gas,
        "gas_geometry" => geometry,
        "natural_frequency_hz" => 300,
        "damping_ratio" => 0.02,
    )
    check(r) = IC.validate_responses(Dict("responses" => Dict("dm" => r)), ["dm"])
    @test isnothing(check(response))
    @test isnothing(
        check(merge(response, Dict("gas" => merge(gas, Dict("pressure_pa" => 0)))))
    )
    for (key, bad) in (
        ("model", "fit"),
        ("temperature_k", 0),
        ("pressure_pa", true),
        ("pressure_pa", -1),
        ("components", []),
        ("components", merge(helium, Dict("mole_fraction" => 0.9))),
        ("components", merge(helium, Dict("collision_diameter_m" => 0))),
    )
        @test_throws ArgumentError check(
            merge(response, Dict("gas" => merge(gas, Dict(key => bad))))
        )
    end
    for (key, bad) in (
        ("normal_area_m2", -1),
        ("tangential_area_m2", Inf),
        ("gaps", []),
        ("gaps", merge(gap, Dict("escape_length_m" => 0))),
        ("mass", 1),
    )
        invalid = merge(geometry, Dict(key => bad))
        @test_throws ArgumentError check(merge(response, Dict("gas_geometry" => invalid)))
    end
    for key in ("gas", "gas_geometry")
        @test_throws ArgumentError check(delete!(copy(response), key))
    end
    @test_throws ArgumentError check(Dict("kind" => "temporal_dm", "gas" => gas))
    node = Dict(
        "name" => "m", "type" => "deformable_mirror_surface_f32", "config" => Dict()
    )
    IC.apply_temporal_dm!(node, "m.pdm_command", response, 0.001)
    @test !haskey(node, "bindings")
    gas["pressure_pa"] = 2
    @test node["config"]["temporal_response"]["gas"]["pressure_pa"] == 1
end

@testset "Reynolds geometry and bindings for $model" for model in
                                                         ("reynolds", "reynolds_edge")
    air = Dict(
        "molar_mass_kg_mol" => 0.02897,
        "collision_diameter_m" => 3.8e-10,
        "mole_fraction" => 1,
        "dynamic_viscosity_pa_s" => 1.81e-5,
    )
    gas = Dict(
        "model" => model,
        "pressure_pa" => 101325,
        "temperature_k" => 293.15,
        "components" => [air],
    )
    gap = Dict("length_m" => 5e-4, "width_m" => 4e-4, "gap_m" => 1.3e-5)
    geometry = Dict("motion" => "tilt", "effective_mass_kg" => 5.8e-9, "gaps" => [gap])
    shared = Dict(
        "natural_frequency_hz" => 13000, "damping_ratio" => 1e-4, "gas_geometry" => geometry
    )
    response = merge(shared, Dict("kind" => "temporal_dm", "gas" => gas))
    check(r) = IC.validate_responses(
        Dict("responses" => Dict("dm" => r), "bindings" => Dict("shape" => Dict())),
        ["dm"],
    )
    @test isnothing(check(response))
    for bad in (
        delete!(copy(air), "dynamic_viscosity_pa_s"),
        merge(air, Dict("dynamic_viscosity_pa_s" => 0)),
    )
        @test_throws ArgumentError check(
            merge(response, Dict("gas" => merge(gas, Dict("components" => bad))))
        )
    end
    for (key, bad) in (
        ("motion", "bend"),
        ("effective_mass_kg", true),
        ("gaps", []),
        ("gaps", merge(gap, Dict("length_m" => 0))),
        ("gaps", merge(gap, Dict("escape_length_m" => 1))),
        ("gaps", delete!(copy(gap), "width_m")),
    )
        broken = merge(geometry, Dict(key => bad))
        @test_throws ArgumentError check(merge(response, Dict("gas_geometry" => broken)))
    end
    mode = merge(shared, Dict("shape" => "shape"))
    modal = Dict("kind" => "temporal_dm", "gas" => gas, "settling_modes" => [mode])
    @test isnothing(check(modal))
    for spec in (response, modal)
        node = Dict(
            "name" => "m", "type" => "deformable_mirror_surface_f32", "config" => Dict()
        )
        IC.apply_temporal_dm!(node, "m.pdm_command", spec, 0.001)
        out = node["config"]["temporal_response"]
        @test out["gas"] == gas
        if haskey(spec, "settling_modes")
            @test only(out["settling_modes"])["gas_geometry"] == geometry
            @test only(values(node["bindings"])) == "shape"
        else
            @test out["gas_geometry"] == geometry
            @test !haskey(node, "bindings")
        end
    end
end

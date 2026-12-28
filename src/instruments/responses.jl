const TEMPORAL_MIRRORS = (
    "deformable_mirror_surface_f32",
    "gaussian_deformable_mirror_surface_f32",
    "grid_gaussian_deformable_mirror_surface_f32",
)

_response_number(x) = x isa Real && !(x isa Bool) && isfinite(x)
function _response_array(data, label)
    _declaration_array(data, label; nonempty = true)
    all(_response_number, data) || throw(ArgumentError("$label requires finite numbers"))
    return data
end

function _response_binding(document, name)
    _declaration_identifier(name, "temporal DM calibration binding")
    haskey(document["bindings"], name) ||
        throw(ArgumentError("undeclared temporal DM calibration binding: $name"))
end

function _gas_records(raw, label)
    return raw isa AbstractDict ? (raw,) : _declaration_array(raw, label; nonempty = true)
end

function _positive_gas_fields(value, names, label)
    _declaration_fields(value, names, names, label)
    all(k -> isfinite_positive(value[k]), names) ||
        throw(ArgumentError("$label requires finite positive quantities"))
end

const REYNOLDS_MODELS = ("reynolds", "reynolds_edge")

function _gas_model(response)
    haskey(response, "gas") || return nothing
    names = ("model", "pressure_pa", "temperature_k", "components")
    gas = _declaration_fields(response["gas"], names, names, "mirror gas")
    gas["model"] in ("kinetic", "squeeze_film", REYNOLDS_MODELS...) ||
        throw(ArgumentError("expected kinetic, squeeze_film, reynolds or reynolds_edge"))
    p = gas["pressure_pa"]
    _response_number(p) && p >= 0 && isfinite_positive(gas["temperature_k"]) ||
        throw(ArgumentError("expected nonnegative pressure and positive temperature"))
    species = ("mole_fraction", "molar_mass_kg_mol", "collision_diameter_m")
    if gas["model"] in REYNOLDS_MODELS
        species = (species..., "dynamic_viscosity_pa_s")
    end
    total = 0.0
    for entry in _gas_records(gas["components"], "gas components")
        _positive_gas_fields(entry, species, "gas component")
        total += Float64(entry["mole_fraction"])
    end
    abs(total - 1) <= 1e-8 || throw(ArgumentError("gas mole fractions must sum to one"))
    return gas["model"]
end

function _gas_geometry(response, model)
    required = !isnothing(model) && haskey(response, "natural_frequency_hz")
    haskey(response, "gas_geometry") == required ||
        throw(ArgumentError("supply gas_geometry for each gas-loaded resonance only"))
    required || return nothing
    if model in REYNOLDS_MODELS
        names = ("effective_mass_kg", "motion", "gaps")
        geometry = _declaration_fields(
            response["gas_geometry"], names, names, "Reynolds geometry"
        )
        isfinite_positive(geometry["effective_mass_kg"]) ||
            throw(ArgumentError("expected positive effective mass"))
        geometry["motion"] in ("piston", "tilt") ||
            throw(ArgumentError("Reynolds motion must be piston or tilt"))
        for gap in _gas_records(geometry["gaps"], "Reynolds gaps")
            _positive_gas_fields(gap, ("length_m", "width_m", "gap_m"), "Reynolds gap")
        end
        return nothing
    end
    names = ("effective_mass_kg", "normal_area_m2", "characteristic_length_m")
    allowed = (names..., "tangential_area_m2", "gaps")
    geometry = _declaration_fields(response["gas_geometry"], allowed, names, "gas geometry")
    all(k -> isfinite_positive(geometry[k]), names) ||
        throw(ArgumentError("expected positive modal mass, normal area and length"))
    side = get(geometry, "tangential_area_m2", 0)
    _response_number(side) && side >= 0 ||
        throw(ArgumentError("expected nonnegative tangential area"))
    if haskey(geometry, "gaps")
        for gap in _gas_records(geometry["gaps"], "gas gaps")
            _positive_gas_fields(gap, ("area_m2", "gap_m", "escape_length_m"), "gas gap")
        end
    elseif model == "squeeze_film"
        throw(ArgumentError("squeeze_film requires at least one gap"))
    end
    return nothing
end

function validate_temporal_dm(document, response)
    fields(
        response,
        (
            "kind",
            "ticks_per_frame",
            "shaping",
            "stroke",
            "settling_modes",
            "gas",
            "gas_geometry",
            "natural_frequency_hz",
            "damping_ratio",
            "creep",
            "thermal",
        ),
        ("kind",),
        "temporal DM response",
    )
    ispositive_integer(get(response, "ticks_per_frame", 1)) ||
        throw(ArgumentError("ticks_per_frame must be a positive integer"))
    if haskey(response, "natural_frequency_hz") || haskey(response, "damping_ratio")
        all(
            k -> isfinite_positive(get(response, k, nothing)),
            ("natural_frequency_hz", "damping_ratio"),
        ) || throw(ArgumentError("supply positive natural_frequency_hz and damping_ratio"))
    end
    model = _gas_model(response)
    if !isnothing(model)
        haskey(response, "natural_frequency_hz") ||
            haskey(response, "settling_modes") ||
            throw(ArgumentError("gas requires a shared or spatial resonance"))
    end
    _gas_geometry(response, model)
    if haskey(response, "shaping")
        taps = _response_array(response["shaping"], "shaping")
        all(>=(0), taps) && any(>(0), taps) ||
            throw(ArgumentError("shaping requires nonnegative taps with positive sum"))
    end
    if haskey(response, "stroke")
        keys = ("commands", "coefficients")
        stroke = _declaration_fields(response["stroke"], keys, keys, "DM stroke")
        x = _response_array(stroke["commands"], "stroke commands")
        length(x) >= 2 && all(i -> x[i] < x[i+1], 1:(length(x)-1)) ||
            throw(ArgumentError("stroke requires increasing command knots"))
        y = stroke["coefficients"]
        if y isa AbstractString
            _response_binding(document, y)
        else
            length(_response_array(y, "stroke coefficients")) == length(x) ||
                throw(ArgumentError("stroke requires one coefficient per knot"))
        end
    end
    if haskey(response, "settling_modes")
        raw = response["settling_modes"]
        modes =
            raw isa AbstractDict ? (raw,) :
            _declaration_array(raw, "settling_modes"; nonempty = true)
        names = ("shape", "natural_frequency_hz", "damping_ratio")
        for mode in modes
            _declaration_fields(mode, (names..., "gas_geometry"), names, "settling mode")
            _gas_geometry(mode, model)
            _response_binding(document, mode["shape"])
            all(isfinite_positive, (mode["natural_frequency_hz"], mode["damping_ratio"])) ||
                throw(
                    ArgumentError("settling modes require positive frequency and damping")
                )
        end
    end
    for key in ("creep", "thermal")
        haskey(response, key) || continue
        raw = response[key]
        modes =
            raw isa AbstractDict ? (raw,) : _declaration_array(raw, key; nonempty = true)
        thermal = key == "thermal"
        param = thermal ? "power_weights" : "fraction"
        names =
            thermal ? ("time_constant_s", param, "opd_per_power") :
            ("time_constant_s", param)
        for mode in modes
            _declaration_fields(mode, names, names, key)
            isfinite_positive(mode["time_constant_s"]) ||
                throw(ArgumentError("$key requires a positive time constant in seconds"))
            v = mode[param]
            if v isa AbstractString
                _response_binding(document, v)
            elseif !_response_number(v) || (thermal && v <= 0)
                throw(ArgumentError("invalid $key $param"))
            end
            thermal && _response_binding(document, mode["opd_per_power"])
        end
    end
    return nothing
end

# Turn calibration references into ordinary construction bindings so that
# artifact selection, identity and export see exactly the same arrays as AOS.
function _response_roles!(roles, value::AbstractString)
    role = "response_" * string(length(roles) + 1)
    roles[role] = value
    return role
end
_response_roles!(roles, object::AbstractDict) =
    Dict(k => _response_field!(roles, k, v) for (k, v) in object)
_response_roles!(roles, array::AbstractVector) = map(v -> _response_roles!(roles, v), array)
_response_roles!(roles, value) = value

# Model and motion names are literals, including geometry on spatial modes.
_response_field!(roles, key, value) =
    key in ("gas", "gas_geometry") ? deepcopy(value) : _response_roles!(roles, value)

function apply_temporal_dm!(node, destination, response, period)
    node["type"] in TEMPORAL_MIRRORS && destination == node["name"] * ".pdm_command" ||
        throw(ArgumentError("temporal_dm requires a mirror pdm_command input"))
    config = Dict{String,Any}(node["config"])
    haskey(config, "temporal_response") &&
        throw(ArgumentError("duplicate temporal DM response"))
    roles = Dict{String,String}()
    spec = Dict{String,Any}(
        k => _response_field!(roles, k, v) for (k, v) in response if k != "kind"
    )
    spec["frame_period_s"] = period
    config["temporal_response"] = spec
    node["config"] = config
    if !isempty(roles)
        haskey(node, "bindings") &&
            !isempty(node["bindings"]) &&
            throw(ArgumentError("unexpected existing mirror construction bindings"))
        node["bindings"] = roles
    end
    return nothing
end

# Cold expansion of declared plant response models into native AOS graph nodes.
function validate_responses(document, inputs; label = "production graph input")
    responses = get(document, "responses", Dict())
    _declaration_object(responses, "simulation responses")
    length(responses) <= 16 ||
        throw(ArgumentError("simulation allows at most 16 responses"))
    for (name, response) in responses
        name in inputs || throw(ArgumentError("response must name a $label"))
        _declaration_object(response, "plant response")
        if get(response, "kind", nothing) == "temporal_dm"
            validate_temporal_dm(document, response)
            continue
        end
        fields(
            response,
            ("kind", "natural_frequency_hz", "damping_ratio", "schema"),
            ("kind", "natural_frequency_hz", "damping_ratio", "schema"),
            "plant response",
        )
        response["kind"] == "second_order" ||
            throw(ArgumentError("unknown plant response kind"))
        all(
            isfinite_positive, (response["natural_frequency_hz"], response["damping_ratio"])
        ) || throw(
            ArgumentError("response frequency and damping must be finite and positive")
        )
        _declaration_text(response["schema"], "response schema")
    end
    return nothing
end

function apply_responses!(graph, declaration, configured)
    responses = get(declaration.document, "responses", Dict())
    isempty(responses) && return graph
    graph["nodes"] = Dict{String,Any}[node for node in graph["nodes"]]
    for (name, response) in responses
        input = only(entry for entry in graph["inputs"] if entry["name"] == name)
        if response["kind"] == "temporal_dm"
            destination = input["destination"]
            node = only(
                n for n in graph["nodes"] if n["name"] == first(split(destination, '.'))
            )
            apply_temporal_dm!(
                node, destination, response, declaration.document["frame_period_s"]
            )
            continue
        end
        values = binding_values(
            declaration, configured, declaration.document["bindings"][input["binding"]]
        )
        ndims(values) == 1 && eltype(values) === Float32 ||
            throw(ArgumentError("second-order response requires a Float32 vector input"))
        node_name = name * "_response"
        any(node -> node["name"] == node_name, graph["nodes"]) &&
            throw(ArgumentError("response node name collides with a declared node"))
        destination = input["destination"]
        destination_node = first(split(destination, '.'))
        index = findfirst(node -> node["name"] == destination_node, graph["nodes"])
        index === nothing &&
            throw(ArgumentError("response input destination must name a declared node"))
        input["destination"] = node_name * ".input"
        insert!(
            graph["nodes"],
            index,
            Dict(
                "name" => node_name,
                "type" => "second_order_response_f32",
                "config" => Dict(
                    "count" => length(values),
                    "schema" => response["schema"],
                    "natural_frequency_hz" => response["natural_frequency_hz"],
                    "damping_ratio" => response["damping_ratio"],
                    "sample_period_s" => declaration.document["frame_period_s"],
                ),
            ),
        )
        push!(
            get!(graph, "links", []),
            Dict("source" => node_name * ".output", "destination" => destination),
        )
    end
    return graph
end

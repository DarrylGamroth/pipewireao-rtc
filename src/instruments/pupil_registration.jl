# Keep this cold parser's owned tree separate from InstrumentDefinition's JSON
# publication representation. Objects become named tuples; arrays become tuples.
_instrument_seal(value::AbstractDict) = NamedTuple{Tuple(Symbol.(collect(keys(value))))}(
    Tuple(_instrument_seal(item) for item in values(value))
)
_instrument_seal(value::AbstractVector) = Tuple(_instrument_seal(item) for item in value)
_instrument_seal(value) = value

function _mirror_axis_count(description::NamedTuple)
    columns, rows = description.layout.grid_shape
    columns == rows && columns > 1 || throw(
        ArgumentError(
            "mirror geometry requires a square source grid with at least two positions per axis",
        ),
    )
    return columns
end

function _pupil_registration(registration::NamedTuple)
    haskey(registration, :actuator_pitch_pupil_radius) && all(
        key -> key in
        (:actuator_pitch_pupil_radius, :rotation_deg, :flip_y, :offset_actuators),
        keys(registration),
    ) || throw(
        ArgumentError(
            "pupil registration requires actuator_pitch_pupil_radius and optional rotation_deg, flip_y and offset_actuators",
        ),
    )
    pitch = registration.actuator_pitch_pupil_radius
    _valid_pitch(pitch) || throw(
        ArgumentError(
            "pupil registration actuator_pitch_pupil_radius must be finite and positive"
        ),
    )
    owned_pitch = Float64(pitch)
    pitch32 = Float32(owned_pitch)
    isfinite(owned_pitch) && owned_pitch > 0 && isfinite(pitch32) && pitch32 > 0 || throw(
        ArgumentError(
            "pupil registration actuator_pitch_pupil_radius must preserve finite positive Float64 and Float32 values",
        ),
    )
    rotation = get(registration, :rotation_deg, 0.0)
    finite_bound(rotation) && isfinite(Float64(rotation)) || throw(
        ArgumentError(
            "pupil registration rotation_deg must be a finite Float64 real number"
        ),
    )
    rotation_deg = rem(Float64(rotation), 360.0)
    flip_y = get(registration, :flip_y, false)
    registration_flip(flip_y)
    offsets = get(registration, :offset_actuators, (0.0, 0.0))
    registration_offsets(offsets)
    offset_actuators = map(Float64, Tuple(offsets))
    # Preserve the original value and fingerprint for omitted or explicit defaults.
    iszero(rotation_deg) &&
        !flip_y &&
        all(iszero, offset_actuators) &&
        return (; actuator_pitch_pupil_radius = owned_pitch)
    return (;
        actuator_pitch_pupil_radius = owned_pitch, rotation_deg, flip_y, offset_actuators
    )
end

_pupil_registration(registration) =
    throw(ArgumentError("pupil registration must be a NamedTuple"))

_valid_pitch(pitch::Real) = isfinite(pitch) && pitch > 0
_valid_pitch(::Bool) = false
_valid_pitch(pitch) = false

function _require_pupil_geometry(description::NamedTuple, registration::NamedTuple)
    axis_count = _mirror_axis_count(description)
    registration = _pupil_registration(registration)
    pitch = Float32(registration.actuator_pitch_pupil_radius)
    extent = Float32(axis_count - 1) / 2.0f0 * pitch
    isfinite(extent) ||
        throw(ArgumentError("pupil registration must preserve finite Float32 coordinates"))
    if haskey(registration, :rotation_deg)
        # Bound the whole source grid and both frame origins before coordinate
        # conversion. This also leaves headroom for native-axis GUI arithmetic.
        extent64 = (axis_count - 1) / 2 * registration.actuator_pitch_pupil_radius
        dx, dy = registration.actuator_pitch_pupil_radius .* registration.offset_actuators
        sine, cosine = sincosd(registration.rotation_deg)
        reflected_dy = registration.flip_y ? -dy : dy
        half_width = (abs(sine) + abs(cosine)) * extent64
        bounds = (
            registration.actuator_pitch_pupil_radius,
            extent64,
            dx,
            dy,
            half_width + abs(cosine * dx - sine * reflected_dy),
            half_width + abs(sine * dx + cosine * reflected_dy),
        )
        all(renderable_pupil_value, bounds) || throw(
            ArgumentError(
                "pupil registration must preserve Float32-renderable native and pupil coordinates",
            ),
        )
    end
    return nothing
end

registration_flip(value::Bool) = value
registration_flip(value) = throw(ArgumentError("pupil registration flip_y must be Boolean"))

registration_offsets(value) = throw(
    ArgumentError(
        "pupil registration offset_actuators must contain two finite Float64 real numbers",
    ),
)
function registration_offsets(value::Union{Tuple,AbstractVector})
    length(value) == 2 &&
    all(x -> finite_bound(x) && isfinite(Float64(x)), value) ||
        return registration_offsets(nothing)
    return value
end

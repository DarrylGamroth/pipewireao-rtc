"""
    read_mirror_description(path)

Read a bounded, generic physical mirror description into immutable values.
"""
function read_mirror_description(path::AbstractString)
    document = InstrumentDefinition._mirror_description(path).document
    return _instrument_seal(document)
end

read_mirror_description(path) =
    throw(ArgumentError("mirror description path must be a string"))

"Return the number of physical commands in a parsed mirror description."
command_count(description::NamedTuple) = length(description.layout.command_positions)

"Resolve an optional circular clear aperture in the registered pupil coordinates."
function clear_aperture(description::NamedTuple, registration::NamedTuple)
    hasproperty(description, :clear_aperture_diameter_m) || return NamedTuple()
    pitch = _pupil_registration(registration).actuator_pitch_pupil_radius
    radius =
        (
            Float64(description.clear_aperture_diameter_m) /
            Float64(description.actuator_pitch_m)
        ) * (pitch / 2)
    aperture = (; radius)
    InstrumentDefinition.validate_clear_aperture(json_value(aperture))
    return (; clear_aperture = aperture)
end

"""
    actuator_index_map(description)

Build a command-indexed source-grid map from a physical-order mirror description.
"""
function actuator_index_map(description::NamedTuple)
    columns, rows = description.layout.grid_shape
    index_map = zeros(UInt16, rows, columns)
    for (command_index, (column, row)) in pairs(description.layout.command_positions)
        index_map[row, column] = UInt16(command_index)
    end
    return index_map
end

"""
    actuator_coordinates(description, ::Type{T}=Float32; pupil_registration)

Return command-indexed normalized pupil x/y coordinates. Native mirror x points
right and y upward; registration subtracts the pupil-center offset, reflects y
when requested, then rotates counterclockwise. Command order is unchanged.
"""
function actuator_coordinates(
    description::NamedTuple, ::Type{T} = Float32; pupil_registration
) where {T<:AbstractFloat}
    registration = _pupil_registration(pupil_registration)
    _require_pupil_geometry(description, registration)
    index_map = actuator_index_map(description)
    coordinates = Matrix{T}(undef, 2, command_count(description))
    if haskey(registration, :rotation_deg)
        pitch = registration.actuator_pitch_pupil_radius
        centre = (_mirror_axis_count(description) + 1) / 2
        dx, dy = pitch .* registration.offset_actuators
        sine, cosine = sincosd(registration.rotation_deg)
        for source_row in axes(index_map, 1), column in axes(index_map, 2)
            command_index = Int(index_map[source_row, column])
            iszero(command_index) && continue
            x = (column - centre) * pitch - dx
            y = (centre - source_row) * pitch - dy
            registration.flip_y && (y = -y)
            coordinates[1, command_index] = T(cosine * x - sine * y)
            coordinates[2, command_index] = T(sine * x + cosine * y)
        end
        return coordinates
    end
    # Keep the established pitch-only arithmetic unchanged, including rounding.
    pitch = T(registration.actuator_pitch_pupil_radius)
    centre = T(_mirror_axis_count(description) + 1) / T(2)
    for source_row in axes(index_map, 1), column in axes(index_map, 2)
        command_index = Int(index_map[source_row, column])
        iszero(command_index) && continue
        coordinates[1, command_index] = T(column - centre) * pitch
        coordinates[2, command_index] = T(centre - source_row) * pitch
    end
    return coordinates
end

"""
    actuator_grid_indices(description, T=Int32)

Return one-based linear pupil-grid indices in physical command order, stored
as integers of type `T`. The grid's first dimension increases in x and its
second in y; source description rows are reversed to obtain increasing y.
Unoccupied grid positions contribute no command entry.
"""
function actuator_grid_indices(
    description::NamedTuple, ::Type{T} = Int32
) where {T<:Integer}
    axis_count = _mirror_axis_count(description)
    index_map = actuator_index_map(description)
    indices = Vector{T}(undef, command_count(description))
    linear_indices = LinearIndices((axis_count, axis_count))
    for source_row in axes(index_map, 1), column in axes(index_map, 2)
        command_index = Int(index_map[source_row, column])
        iszero(command_index) && continue
        increasing_y_index = axis_count + 1 - source_row
        indices[command_index] = T(linear_indices[column, increasing_y_index])
    end
    return indices
end

"""
    source_grid_coordinates(description)

Return normalized source-grid positions for Zernike and Fourier sampling.
"""
function source_grid_coordinates(description::NamedTuple)
    columns, rows = description.layout.grid_shape
    positions = description.layout.command_positions
    centre_column, centre_row = (columns + 1) / 2, (rows + 1) / 2
    zernike_positions = map(positions) do (column, row)
        ((column - centre_column) / (columns / 2), (row - centre_row) / (rows / 2))
    end
    fourier_positions = map(positions) do (column, row)
        (
            Float64(Float32(columns == 1 ? 0.0 : (column - centre_column) / (columns - 1))),
            Float64(Float32(rows == 1 ? 0.0 : (row - centre_row) / (rows - 1))),
        )
    end
    return (; zernike_positions, fourier_positions)
end

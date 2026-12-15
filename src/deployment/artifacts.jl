"""Prepare owned arrays and transient wire bytes from FITS image artifacts.

This module validates image selection, axis order, shape and element conversion.
It does not perform calibration, unit conversion or file publication.
"""
module Artifacts

using FITSIO
using SHA

public checked_shape

export FITSArtifact, PreparedArtifact, prepare, pack

const MAX_FITS_BYTES = 512 * 1024 * 1024
const MAX_IMAGE_BYTES = 256 * 1024 * 1024
const TARGET_TYPES = (Float32, Float64, UInt8, UInt16, UInt32, Int32, Bool)

"""
    FITSArtifact(path; hdu=1, axes=nothing, sha256=nothing)

Select a FITS image using a one-based HDU number. `axes` lists FITS NAXIS
dimensions in the owner's logical dimension order, as for `permutedims`.
For example, `axes=(2,1)` maps an image to logical row/column dimensions.
Multidimensional images require an explicit permutation, including square images.
Vectors may omit `axes` to select `(1,)`.
When supplied, `sha256` pins the exact file snapshot used for decoding.
"""
struct FITSArtifact
    path::String
    hdu::Int
    axes::Union{Nothing,Tuple{Vararg{Int}}}
    sha256::Union{Nothing,String}
    function FITSArtifact(path::AbstractString; hdu = 1, axes = nothing, sha256 = nothing)
        !isempty(path) && !occursin('\0', path) ||
            throw(ArgumentError("FITS artifact path must be nonempty and contain no NUL"))
        hdu = checked_hdu(hdu)
        permutation = checked_axes(axes)
        isnothing(sha256) ||
            (sha256 isa String && occursin(r"\A[0-9a-f]{64}\z", sha256)) ||
            throw(ArgumentError("expected a lowercase FITS SHA-256 digest"))
        new(abspath(path), Int(hdu), permutation, sha256)
    end
end

checked_hdu(value) = throw(ArgumentError("FITS HDU must be a positive one-based integer"))
checked_hdu(value::Bool) = checked_hdu(nothing)
function checked_hdu(value::Integer)
    1 <= value <= typemax(Int) || return checked_hdu(nothing)
    return value
end
checked_dimension(value) =
    throw(ArgumentError("artifact dimensions must be positive integers"))
checked_dimension(value::Bool) = checked_dimension(nothing)
function checked_dimension(value::Integer)
    1 <= value <= typemax(Int) || return checked_dimension(nothing)
    return value
end
checked_axes(::Nothing) = nothing
checked_axes(value) = throw(ArgumentError("FITS axes must be an integer permutation"))
function checked_axes(axes::Union{Tuple,AbstractVector})
    !isempty(axes) && all(valid_axis, axes) ||
        throw(ArgumentError("FITS axes must be positive integers"))
    values = Tuple(Int(x) for x in axes)
    sort(collect(values)) == collect(1:length(values)) ||
        throw(ArgumentError("FITS axes must be a permutation of 1:rank"))
    return values
end
valid_axis(value) = false
valid_axis(value::Bool) = false
valid_axis(value::Integer) = 1 <= value <= typemax(Int)

"""
Owned logical calibration data and provenance of its preparation. The hashes in
`provenance` describe the original FITS snapshot and the prepared values at return;
later caller mutations of `data` do not update that preparation record.
"""
struct PreparedArtifact{T,N}
    data::Array{T,N}
    provenance::Dict{String,Any}
end

"""Return validated dimensions, bounding decoded bytes using the element width."""
checked_shape(shape, width::Int) =
    throw(ArgumentError("artifact shape must be a nonempty tuple or vector"))
function checked_shape(shape::Union{Tuple,AbstractVector}, width::Int)
    !isempty(shape) ||
        throw(ArgumentError("artifact shape must be a nonempty tuple or vector"))
    count = 1
    for dimension in shape
        dimension = checked_dimension(dimension)
        dimension <= MAX_IMAGE_BYTES ÷ width ÷ count ||
            throw(ArgumentError("decoded artifact exceeds 256 MiB"))
        count *= Int(dimension)
    end
    return Tuple(Int(dimension) for dimension in shape)
end

function file_snapshot(path::String, maximum; check)
    check()
    isfile(path) && !islink(path) ||
        throw(ArgumentError("snapshot requires a regular file: $path"))
    before = lstat(path)
    isfile(before) && before.size <= maximum ||
        throw(ArgumentError("snapshot input exceeds size bound or is not regular: $path"))
    flags =
        Base.Filesystem.JL_O_RDONLY | Base.Filesystem.JL_O_NOFOLLOW |
        Base.Filesystem.JL_O_NONBLOCK
    file = Base.Filesystem.open(path, flags)
    try
        opened = stat(file)
        isfile(opened) &&
        opened.device == before.device &&
        opened.inode == before.inode &&
        opened.size == before.size &&
        opened.mtime == before.mtime &&
        opened.ctime == before.ctime ||
            throw(ArgumentError("snapshot input changed before open: $path"))
        bytes = Vector{UInt8}(undef, Int(opened.size))
        offset = 0
        while offset < length(bytes)
            check()
            count = min(1024 * 1024, length(bytes) - offset)
            read!(file, view(bytes, (offset+1):(offset+count)))
            offset += count
        end
        after = stat(file)
        after.size == opened.size &&
        after.mtime == opened.mtime &&
        after.ctime == opened.ctime ||
            throw(ArgumentError("snapshot input changed during capture: $path"))
        check()
        return bytes
    finally
        close(file)
    end
end

function snapshot(path::String; check)
    bytes = file_snapshot(path, MAX_FITS_BYTES; check)
    length(bytes) >= 9 && view(bytes, 1:9) == codeunits("SIMPLE  =") || throw(
        ArgumentError("artifact must be an uncompressed FITS file with a primary HDU")
    )
    return bytes
end

function image_axes(source::FITSArtifact, rank::Int)
    permutation = source.axes
    if permutation === nothing
        rank == 1 ||
            throw(ArgumentError("multidimensional FITS artifacts require explicit axes"))
        permutation = (1,)
    end
    length(permutation) == rank ||
        throw(ArgumentError("FITS axis permutation rank differs from image rank"))
    return permutation
end

function convert_value(::Type{Bool}, value)
    isfinite(value) && (value == 0 || value == 1) ||
        throw(ArgumentError("Bool artifact values must be exactly zero or one"))
    return value == 1
end

conversion_error(exception, T, value) = rethrow()
conversion_error(exception::InexactError, T, value) =
    throw(ArgumentError("artifact value $value is not exactly representable as $T"))

function convert_value(::Type{T}, value) where {T<:Union{Unsigned,Int32}}
    isfinite(value) || throw(ArgumentError("artifact contains a nonfinite value"))
    converted = try
        T(value)
    catch exception
        conversion_error(exception, T, value)
    end
    converted == value || throw(ArgumentError("artifact integer conversion must be exact"))
    return converted
end

function convert_value(::Type{T}, value) where {T<:AbstractFloat}
    isfinite(value) || throw(ArgumentError("artifact contains a nonfinite value"))
    converted = T(value)
    isfinite(converted) || throw(ArgumentError("artifact value overflows $T"))
    return converted
end

unsigned_word(value::Bool) = UInt8(value)
unsigned_word(value::Unsigned) = value
unsigned_word(value::Int32) = reinterpret(UInt32, value)
unsigned_word(value::Float32) = reinterpret(UInt32, value)
unsigned_word(value::Float64) = reinterpret(UInt64, value)

function packed_bytes(data::Array{T,N}; check = () -> nothing) where {T,N}
    check()
    checked_shape(size(data), sizeof(T))
    bytes = Vector{UInt8}(undef, length(data) * sizeof(T))
    # Iterating reversed logical dimensions gives last-index-contiguous order.
    storage = PermutedDimsArray(data, Tuple(reverse(1:N)))
    packed_bytes!(bytes, storage, check)
    check()
    return bytes
end

# Specialize iteration on the concrete permutation selected during setup.
function packed_bytes!(bytes::Vector{UInt8}, storage::AbstractArray{T}, check) where {T}
    position = 1
    for (index, value) in enumerate(storage)
        (index - 1) % 65536 == 0 && check()
        word = unsigned_word(value)
        for shift in 0:8:(8*sizeof(T)-1)
            bytes[position] = UInt8((word >> shift) & 0xff)
            position += 1
        end
    end
    return bytes
end

"""
    pack(artifact::PreparedArtifact; check=()->nothing)

Return transient little-endian, row-major bytes of the artifact's current data.
Bool values use zero/one bytes. This operation does not write files.
"""
pack(artifact::PreparedArtifact; check = () -> nothing) = pack(artifact.data; check)

"""
    pack(data::Array; check=()->nothing)

Return transient little-endian, row-major bytes of a logical array.
"""
pack(data::Array; check = () -> nothing) = packed_bytes(data; check)

"""
    prepare(source::FITSArtifact, ::Type{T}, shape; check=()->nothing)

Capture the original FITS in memory, validate its selected image and explicit axis
mapping, and return an owned `Array{T}` with logical `shape` plus provenance.
Supported targets are Float32, Float64, UInt8, UInt16, UInt32, Int32 and Bool. Integer
conversion is exact; Bool requires zero/one. Float rounding follows the target
type, with nonfinite values and overflow rejected. No calibration or unit
conversion is performed. Both the source image and target are limited to 256 MiB.
The optional `check` callback can cancel preparation by throwing; its exception
propagates, and no prepared result is returned. No file is written.
"""
function prepare(source::FITSArtifact, ::Type{T}, shape; check = () -> nothing) where {T}
    check()
    T in TARGET_TYPES || throw(ArgumentError("unsupported artifact target type: $T"))
    target_shape = checked_shape(shape, sizeof(T))
    original = snapshot(source.path; check)
    return prepare_snapshot(source, T, shape, original; check)
end

# Specialize conversion on the decoded array and selected logical permutation.
function convert_values!(data::Array{T}, logical::AbstractArray, check) where {T}
    for (position, index) in enumerate(CartesianIndices(logical))
        (position - 1) % 65536 == 0 && check()
        data[index] = convert_value(T, logical[index])
    end
    return data
end

checked_image(image::ImageHDU) = image
checked_image(image) = throw(ArgumentError("artifact HDU must contain an image"))

function read_fits_data(source::FITSArtifact, ::Type{T}, shape) where {T}
    check = Returns(nothing)
    original = snapshot(source.path; check)
    return decode_fits(source, T, shape, original; check) do data, _...
        data
    end
end

function decode_fits(
    f::F,
    source::FITSArtifact,
    ::Type{T},
    shape,
    original::Vector{UInt8};
    check,
    original_hash = nothing,
) where {F,T}
    check()
    if !isnothing(source.sha256)
        digest = isnothing(original_hash) ? bytes2hex(SHA.sha256(original)) : original_hash
        digest == source.sha256 ||
            throw(ArgumentError("FITS snapshot hash mismatch: $(source.path)"))
    end
    T in TARGET_TYPES || throw(ArgumentError("unsupported artifact target type: $T"))
    target_shape = checked_shape(shape, sizeof(T))
    # A byte-vector FITS handle has no filename parser and cannot reopen the source.
    return FITS(original, "r") do fits
        source.hdu <= length(fits) ||
            throw(ArgumentError("FITS HDU does not exist: $(source.hdu)"))
        image = fits[source.hdu]
        image = checked_image(image)
        header = read_header(image)
        haskey(header, "BLANK") &&
            throw(ArgumentError("FITS BLANK/null masks are not supported"))
        haskey(header, "ZIMAGE") &&
            throw(ArgumentError("compressed FITS images are not supported"))
        source_shape = checked_shape(size(image), sizeof(eltype(image)))
        permutation = image_axes(source, length(source_shape))
        logical_shape = Tuple(source_shape[axis] for axis in permutation)
        logical_shape == target_shape || throw(
            DimensionMismatch(
                "FITS logical shape $logical_shape differs from target $target_shape"
            ),
        )
        source_data = read(image)
        check()
        logical = PermutedDimsArray(source_data, permutation)
        data = Array{T}(undef, target_shape)
        convert_values!(data, logical, check)
        return f(data, image, header, permutation, source_shape, target_shape)
    end
end

# Internal shared preparation boundary: the catalog retains exactly these bytes.
function prepare_snapshot(
    source::FITSArtifact, ::Type{T}, shape, original::Vector{UInt8}; check = () -> nothing
) where {T}
    check()
    original_hash = bytes2hex(SHA.sha256(original))
    return decode_fits(
        source, T, shape, original; check, original_hash
    ) do data, image, header, permutation, source_shape, target_shape
        provenance = Dict{String,Any}(
            "source" => source.path,
            "original_sha256" => original_hash,
            "sha256" => bytes2hex(SHA.sha256(packed_bytes(data; check))),
            "hdu" => source.hdu,
            "axes" => collect(permutation),
            "source_type" => string(eltype(image)),
            "source_shape" => collect(source_shape),
            "target_type" => string(T),
            "target_shape" => collect(target_shape),
            "byte_order" => "little-endian",
            "storage_order" => "row-major",
            "conversion" => if T <: AbstractFloat
                "finite float conversion; target rounding allowed; overflow rejected"
            elseif T === Bool
                "exact zero/one conversion"
            else
                "exact integer conversion"
            end,
        )
        for key in ("BSCALE", "BZERO", "BUNIT")
            haskey(header, key) && (provenance[key] = header[key])
        end
        check()
        return PreparedArtifact(data, provenance)
    end
end

end

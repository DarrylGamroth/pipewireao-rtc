Base.include(@__MODULE__, joinpath(@__DIR__, "..", "..", "ext", "calibration_capture.jl"))
const CC = CalibrationCapture

function capture_declarations(prefix = "test.capture")
    descriptor(name, T, shape) = (;
        name = "$prefix.$name",
        format = NdArrayFormat(
            T, shape; layout = NdArray.ROW_MAJOR, rate = SPA.Fraction(1000, 1)
        ),
        schema = "test.capture.$name/1",
    )
    return (;
        raw = descriptor("raw", NdArray.U16_LE, (2, 3)),
        slopes = descriptor("slopes", NdArray.F32_LE, (2, 2)),
        flux = descriptor("flux", NdArray.F32_LE, (2,)),
        validity = descriptor("validity", NdArray.BOOL8, (2,)),
    )
end

const DOMAIN = AcquisitionDomain(ntuple(UInt8, 16))
identity(sequence = 1, generation = 1) =
    AcquisitionIdentity(DOMAIN, UInt64(generation), UInt64(sequence))
exposure(sequence = 1, generation = 1) = (;
    identity = identity(sequence, generation),
    start_model_ns = Int64(100 + (sequence - 1) * 10),
    exposure_duration_nanoseconds = UInt64(10),
)

arm_exposure!(capture, exposure) = CC.arm!(
    capture,
    exposure.identity,
    exposure.start_model_ns,
    exposure.exposure_duration_nanoseconds,
)

"""Compile instrument loading with the Radeon array methods in scope."""
module PipeWireAORTCOpticsAMDGPUExt

using PrecompileTools: @compile_workload
import AMDGPU
import AdaptiveOpticsSim
import PipeWireAORTC

const Instruments = PipeWireAORTC.InstrumentConfiguration
include("aos/configuration_workload.jl")

# GPU array methods invalidate validation and parsing compiled for abstract
# metadata arrays. Exercise those calls again without creating a device.
@compile_workload begin
    configuration_workload()
end

end

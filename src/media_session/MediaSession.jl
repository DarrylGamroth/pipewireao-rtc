"""The headless RTC's sole serialized session policy.

Hsm handlers own lifecycle decisions. The application executes their bounded
effects outside dispatch; native callbacks transfer owned observations only.
Scientific graphs retain their separate processes and PipeWire data threads.
"""
module MediaSession
# Reduce startup code generation cost in the session control process.
Base.Experimental.@optlevel 1

import Hsm
import Clocks
import Agent
using PrecompileTools: @compile_workload
using Hsm: @hsmdef, @statedef, @on_initial, @on_event, @on_exit
import ..PipeWireAORTC
import ..Common
import ..RunnerCodec
import ..SessionAdmission
import ..SystemdOwners
import ..SessionProfile
import ..SessionCodec
import ..ControlCodec
import ..ControlClient
import ..OwnerBootstrapCodec
import ..AcquisitionLifecycleCodec
import ..SourceControl
import ..ParameterSource
import ..DeploymentConfiguration
import ..SessionConfiguration
using ..SessionConfiguration: link_order as _link_order, link_prerequisites
using PipeWireAO

"""Owned observations, applied by the session task after native dispatch.

Queued records implement `update!(session, event)`; the machine's submission
and completion functions dispatch their shared records directly. Records contain
copied data and must not retain borrowed pointers or mutable producer state.
The bounded cold-control queue accounts for retained Julia size; it makes no
allocation-free or real-time callback claim.
"""
abstract type AbstractEvent end

include("readiness.jl")
include("stop.jl")
include("machine.jl")
include("controls.jl")
include("correction.jl")
include("transport.jl")
include("objects.jl")
include("ingress.jl")
include("effects.jl")
include("session.jl")

end

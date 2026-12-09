# Run in a fresh process with --threads=1,0 --compiled-modules=strict --pkgimages=existing.
using Test, Libdl, PipeWireAORTC
import Clocks, Hsm

const S = PipeWireAORTC.MediaSession

# Use the standalone method entry point. Inlining a call into this test would
# measure compilation of the test driver and could hide a missing cached method.
function first_call(@nospecialize(f), @nospecialize(args))
    measurement = @timed Base.invokelatest(f, args...)
    @test iszero(measurement.compile_time)
    return measurement.value
end

@testset "First session dispatch from the package image" begin
    cache = Base.pkgorigins[Base.PkgId(PipeWireAORTC)].cachepath
    @test Base.ocachefile_from_cachefile(cache) in Libdl.dllist()
    clock = Clocks.CachedNanoClock(Int64(0))
    options = (; clock, source_end_supported = true, installed = true,
               startup_timeout_ns = S.DEFAULT_STARTUP_TIMEOUT_NS)
    m = first_call(Core.kwcall, (options, S.Machine, Int64(101)))
    @test Hsm.current(m) === :Preparing
    for effect in (S.CaptureOwners, S.ConnectOwners, S.CaptureParameters, S.CaptureSources,
                   S.PrepareSources, S.DiscoverGraphs, S.HoldSources, S.ConnectLinks,
                   S.HoldGraphs, S.VerifyAdmission)
        ticket = S.current_effect(m)
        @test typeof(ticket.effect) === effect
        effect === S.VerifyAdmission && @test Hsm.current(m) === :AwaitingAdmission
        first_call(S.complete!, (m, S.EffectCompleted(ticket, nothing, Int64(0))))
    end
    @test Hsm.current(m) === :Ready && !S.effect_pending(m)
    gate = first_call(Core.kwcall, ((; clock), S.Ingress.Gate, Int64(101)))
    first_call(S.Ingress.tick!, (gate,))
    @test Hsm.current(gate) === :Open
    @test first_call(S.submit!, (m, S.Request(S.Quit()), Int64(0)))
    @test Hsm.current(m.retirement) === :ShuttingDown
end

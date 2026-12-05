# GPI2 and Copper retained graph startup

On 2026-12-05, both instruments ran on separate private PipeWire cores with
stock Julia 1.13.4, its default system image and optimization, and the
independent CPU AdaptiveOpticsSim source. Both controllers primed on live
simulator frames with correction open.

## Installed service timings

All durations are elapsed seconds. Simulator startup ends when the source
control probe confirms an advancing publication sequence. Controller startup
ends when the retained graph service signals Prepared. RTC attachment begins
after the simulator is publishing and the graph has confirmed Prepared, and
ends at the RTC service's Ready notification. Native readback confirmed Ready
and correction open before Run.

| Instrument | Simulator start to publishing | Controller start to Prepared | RTC first attach to Ready | RTC reattach to Ready | Native Quit, first / second |
| --- | ---: | ---: | ---: | ---: | ---: |
| GPI2 | 99.95 | 18.13 | 19.73 | 19.28 | 2.43 / 1.86 |
| REVOLT Copper | 60.37 | 10.35 | 10.12 | 9.37 | 1.18 / 0.98 |

The probe confirmed a fresh Prepared endpoint in the same graph process
4.19 s after the first GPI2 Quit completed, and 4.56 s after the first Copper
Quit completed. These intervals include the probe's Julia process startup and
native status query. Copper logged 25 ms for graph preparation and 66 ms for
node construction on that reprepare.

Each native Quit completed in the RTC process and removed the RTC-owned
Links. The retained controller and independent source kept the same process
identities across both RTC activations. Source publication sequences advanced
in the same generation across both Quits. The timings cover open-loop
priming and service lifecycle.

The preliminary GPI2 attach was excluded after the private test manager
failed to claim its D-Bus name. Reconnecting that manager resolved the
fixture failure. The separate source observer initially left its Node proxy
open during fixture teardown, after both timed RTC Quits. A source-only
regression confirmed clean observer teardown after closing the proxy.

The instruments came from revision `865b1113`. The disposable shared runtime
resolved the candidate RTC tree at `062e0f0`, PipeWireAO.jl at `6dbe2ef`, and
FilterGraphs and FilterGraphPipeWire at JuliaFilterGraph `e0e3849`. Its other
packages included PipeWireAO_jll 4.0.12+0, FilterGraphAlgorithms 0.13.10,
AdaptiveOpticsSim 0.3.33 and AdaptiveOpticsSimPipeWireHIL 0.5.14. Controller
and RTC service leaders used CPU 13, the private core used CPU 11, and the
simulator leader used CPU 4. Both source runs were separate from the host
Classic service.

## Earlier delays

The earlier GPI2 retained service was stopped after 571 s without reaching
Prepared. The earlier retained Copper service ended after 689 s including
cleanup, also without reaching Prepared. Both gates preceded RTC attachment.
An unconnected GPI2 probe reproduced the preparation delay after loading 33
FITS arrays. Julia stacks pinpointed compilation in NDArray Parameter and
property control callbacks, parameter transaction preparation, and recovery
setup.

The candidate bounds inference on setup and control-worker paths while
keeping the typed processing callbacks and exact admission checks. The
ordinary graph qualification cache built during installation is shared by
the retained owner. Installation, including graph package-image compilation,
took about 361 s for GPI2 and 137 s for Copper. Those are one-time installation
measurements. The successful GPI2 graph reported 20 ms for cached node
construction on its first retained start in the preliminary trial.

Copper's earlier 152.5 s reattach used managed controllers and started a
fresh graph process. Its simulator was already publishing. The journal shows
4.4 s to graph process launch and 148.1 s from that launch to RTC Ready. The
graph and RTC services consumed 9.6 s and 11.9 s of CPU time respectively
over their full lifetimes in that run. The sources of elapsed wait within
that interval were not resolved by the journal. Classic had already exited
when this particular Copper reattach started.

## Classic observation overflow

The host Classic RTC had already been restored when inspected. Native
status confirmed Ready with correction open. The later status confirmed
Running with correction still open, on the same RTC process.

The failed invocation reported an overflow of MediaSession's cold control
observation queue. The native core logged optical overruns, buffer
renegotiation warnings and a burst of broken-pipe errors near the failure.
The dropped event, the exhausted bound and the ordering between the
overflow and cleanup remain unresolved from those logs. The RTC now records
the first rejected event type and byte extent along with queue counts and
limits. The 2,048-record and 4 MiB bounds are retained.

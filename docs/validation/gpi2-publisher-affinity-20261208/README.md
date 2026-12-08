# GPI2 publisher CPU placement and RTC startup

This December 8, 2026 trial used RTC `main` at `3d12c62b795e5c5ab1b7816d9b54ef710efe1df4` and
instrument revision `865b1113b008ed150fe134a5a0cb5b988529d61a` on a Ryzen 7 6800H with
Linux 6.12.117+deb13-amd64. All services used Julia 1.13.4 with default
optimization and the standard system image. Installed dependencies included
Hsm 0.3.3, PipeWireAO 0.9.9, PipeWireAO_jll 4.0.12+0, FilterGraphs 0.11.2,
FilterGraphPipeWire 0.5.17, AdaptiveOpticsSim 0.3.33 and
AdaptiveOpticsSimPipeWireHIL 0.5.14.

## Start to Ready

| Placement | Fastest (s) | Median (s) | Slowest (s) | Over 10 s |
| --- | ---: | ---: | ---: | ---: |
| Shared, publisher on CPU 13 | 18.040 | 21.406 | 24.718 | 6/6 |
| Split, publisher on CPU 15 | 11.811 | 12.041 | 15.561 | 6/6 |

The median improvement within the six adjacent pairs was **8.51 s**.
The RTC leader stayed on CPU 13. CPU 15 is on a separate physical core.
Both placements used the same installed runtime, calibrations, graph, source,
activation checks and private core. The fixture regenerated the parameter
service fragment and sealed the matching CPU placement before starting.
Admission checked the service's actual placement and fragment on every run.
The order varied between pairs. The timing table includes all twelve
unprofiled trials.
The host also ran other workloads during the comparison.

The independent CPU simulator took **300.84 s** from process
launch to observed advancing publication at the requested 1 Hz pacing. The
retained graph took **36.29 s** from process launch to Prepared.
The timed RTC restarts each started with both owners active and the graph
reporting fresh native Prepared. Native controls verified Ready with the
integrator open, live priming after Run, and native Quit. Both owners retained
their identities and the source advanced in the same acquisition generation.

## RTC startup attribution

| Median interval or counter | Shared (s) | Split (s) |
| --- | ---: | ---: |
| RTC process launch to the dispatch preparation log | 14.942 | 6.443 |
| The logged control dispatch preparation call | 0.024 | 0.013 |
| Dispatch preparation complete to Ready | 6.293 | 5.714 |
| RTC main-thread CPU, sampled just after Ready | 9.716 | 8.949 |
| RTC main-thread runnable wait, sampled just after Ready | 9.371 | 0.276 |
| Remaining RTC main-thread elapsed time | 2.250 | 2.940 |
| Publisher main-thread CPU, sampled at RTC Ready | 7.983 | 7.401 |

The first interval includes Julia package loading, installed attachment checks
and initial session construction. The last interval includes the remaining
session setup, owner and Link admission, and publication of Ready. The journal
boundaries measure whole intervals, so they cannot isolate one Link or one
systemd request. The CPU counters cover the RTC's main thread. Remaining time
is elapsed time outside its measured CPU and runnable wait, which can include
blocking, idle polling and work performed by other threads. Medians of the
individual counters need not add to the median wall time.

An import-only process on CPU 13 with the same installed package cache took
2.46 s for `using PipeWireAORTC`, with 0.37 s
reported by Julia's cumulative compilation counter in that probe. It omitted
service setup and concurrent parameter startup.

The two separate `perf` trials sampled the RTC main thread in userspace at 199 Hz.
Sampling began about 0.30 s after process launch. The analysis includes only
samples through Ready. Categories use visible stack frames, and the Other
group includes partial stacks.

| Sample category | Shared (2202 samples) | Split (2203 samples) |
| --- | ---: | ---: |
| GC and allocation without a visible compiler frame | 5.0% | 4.9% |
| Julia inference and IR | 6.4% | 6.7% |
| LLVM and native code generation | 53.8% | 52.2% |
| Native PipeWire | 0.1% | 0.0% |
| Native systemd D-Bus | 0.1% | 0.1% |
| Other or partial stack | 33.8% | 35.6% |
| Package images and dynamic loader | 0.8% | 0.5% |

Julia inference and native code generation account for 60.2%
of shared and 58.8% of split on-CPU samples. In the split
profile their share was 61.0% before the dispatch
preparation log and 54.7% afterward. These are shares of sampled userspace CPU
time. The profiles leave off-CPU time unattributed.

## Individual unprofiled starts

| Trial | Publisher CPU | Ready (s) | RTC main CPU (s) | RTC runnable wait (s) |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 13 | 24.718 | 10.935 | 10.622 |
| 2 | 15 | 15.561 | 10.989 | 1.014 |
| 3 | 15 | 13.917 | 10.782 | 0.335 |
| 4 | 13 | 21.772 | 9.956 | 9.588 |
| 5 | 15 | 12.029 | 8.785 | 0.222 |
| 6 | 13 | 21.041 | 9.475 | 9.155 |
| 7 | 13 | 20.013 | 9.271 | 8.616 |
| 8 | 15 | 12.013 | 8.779 | 0.222 |
| 9 | 13 | 18.040 | 8.291 | 7.535 |
| 10 | 15 | 11.811 | 8.989 | 0.329 |
| 11 | 15 | 12.053 | 8.909 | 0.144 |
| 12 | 13 | 22.887 | 10.468 | 9.912 |

# CAL2 managed CPU startup, live priming and shutdown

Each timing trial started its own private PipeWire core, two controller processes and the CAL2 CPU simulator. The service reported Ready after MediaSession verified the installed topology, placement and held acquisition. A native client confirmed admission and read the LLOWFS and SCC integrator controls. Both were open and unprimed. The client then requested Running and confirmed both controls were still open.

| Installed application and stop path | Service start to held Ready (s) | Quit from Running to clean stop (s) |
| --- | ---: | ---: |
| 0.7.35, service stop | 332.438 | 10.620 |
| Candidate, service stop | 39.424 | 5.050 |
| Candidate, service stop after live priming | 40.286 | 6.753 |
| Candidate, native Quit | 29.581 | 3.922 |

The Ready interval starts at the service start request and ends when the admitted service signals readiness and that request returns. Quit timing covers the client call through confirmed process exit and cleanup. Each row is one run on a shared workstation. Installation and compilation of the installed package images occurred before timing. The baseline used the released RTC 0.7.35 and HIL 0.5.11. Its service stop took the native Quit path through a second Julia process. Its simulator spent 295.90 s performing ten flat-pupil optical steps, then discarded their output and reset the model. The baseline test supplied no upstream pupil. The candidate simulator prepared the optical model and transport before admission and computed its first exposures on live input.

## First usable outputs with the integrators open

A separate publisher delivered 40 distinct GPI2 CPU optical-model pupil packets to the running CAL2 source. Each contained the model's 240 × 240 OPD and amplitude fields for a 500 µs simulation interval. CAL2 computed the detector images live on its 4096 × 4096 propagation grid. To prevent input loss, the publisher waited for CAL2 to acknowledge each input before offering the next. This run measures the CPU simulator's wall time at that pace. The configured exposure durations use model time. From observing the completed camera exposure to observing all corresponding controller products, the intervals were 52 ms for LLOWFS and 44 ms for SCC. These include the two observers and transport.

| First usable controller output | Model coverage | Wall time from first pupil to observed output | Physical offset |
| --- | ---: | ---: | ---: |
| LLOWFS, first 2 ms exposure | 4 inputs | 175.450 s | 0 |
| SCC, first complete pair of 10 ms exposures | 40 inputs | 1196.813 s | 0 |

Each usable result had a finite nonzero modal residual and a matching all-zero physical offset. The SCC flagged its pair complete on the second image, after a fringed exposure with the trigger high and an unfringed exposure with the trigger low. Observations matched the camera's acquisition domain, generation, sequence and model PTS. Native controller properties reported primed and open for both branches at the end. The publisher recorded zero dropped, rejected or missing packets. Its first input was released 72.824 s after the service start request because the test attached its observers and explicitly requested Running after held Ready. The baseline has no first-frame timing for comparison.

## Shutdown ownership

The native Quit returned Offline. Both native Quit and service stop recorded the MediaSession PID as the process that completed cleanup, released the private socket and exited successfully. The normal systemd stop uses a small shell launcher to post an invocation-specific request and wait. Its post-stop check exits after verifying successful completion. A separate trial killed the admitted MediaSession process on its private core. systemd recorded a signal failure, the fallback cleanup ran under a different PID, and the test verified that all four owned processes and the private socket were gone.

## Build and measurement scope

The candidate used instrument commit `66a072d`, RTC `80136bb` and AdaptiveOpticsSimPipeWireHIL `f3acefe`. A local validation registry selected those two source trees. The other 189 manifest entries matched the released CAL2 environment. Both builds used Julia 1.13.4 with its standard sysimage, PipeWireAO.jl 0.9.6 and PipeWireAO_jll 4.0.10+0. The simulator configuration, generated optical definition, generated RTC definition and instrument declarations matched the baseline byte for byte. CPU affinity sets were 2–3 for the core, 6–7 for the simulator, 8–9 for LLOWFS and 10–11 for SCC. Other workstation activity varied during the runs.

[Timing, process identities, optical products and source-tree identities](results.json)

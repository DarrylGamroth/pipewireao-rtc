# GPI2 observation spectra, 2026-12-13

The local `codex/live-psd` changes were checked against the following clean
worktree bases. They require coordinated source revisions.

| Component | Base revision |
| --- | --- |
| PipeWireAORTC | `b35668d7` |
| JuliaFilterGraph | `42ffc51` |
| adaptive-optics-simulations | `0fc4d91` |
| pipewireao-gui-public | `0739583` |

The Julia environment used Julia 1.13.5, PipeWireAO 0.9.10,
PipeWireAO_jll 4.0.13+0, FFTW 1.10.0, AdaptiveOpticsSim 0.4.2,
AdaptiveOpticsCalibration 0.18.1 and AdaptiveOpticsSimPipeWireHIL 0.5.15.
The earlier offline Rust checks used the locally installed 4.0.12 SDK.

## Offline checks

- The [instrument export tests](../../../test/test_instrument_export.jl)
  passed 299 checks. A separate reduced fixture compared the default integrator
  with the vibration profile using the same prepared instrument and calibration.
  Removing the extra residual output left the same control graph. Only the
  selected mode added the three analysis services and views.
- A single full offline export with `tools/build.jl`,
  `gpi2/profiles/simulator/profile.vibration-analysis.yaml` and
  `host.cpu-vibration.example.yaml` passed the three ten-check graph cases in
  `test/gpi2_tiptilt_psd.jl`. The test used the controller's sealed projection
  for the residual and injected 9,216 samples per stream. At 2 kHz, the
  2,048-sample transform and 1,024-sample hop give eight complete windows.
  The power integrated over all bins matched A²/2 within 0.05% for each input.
- The Welch checks passed 336 algorithm, 19 graph and 158 native callback
  assertions, including discontinuity and reset cases. Warmed ingestion and
  FFT hops allocated zero Julia heap bytes in the focused test. The callback
  tests used synthetic buffer leases.
- The shared Rust panel decoded the three resulting 2,058-word fixture
  packets using the resolved operator views. Headless Chromium displayed the
  residual packet through a mock bridge. The browser `spectrum` case checked
  freeze, amplitude spectral density and CSV export in original power units.
  The TUI test exercised keyboard editing and export. The serial Rust workspace
  suite passed. Concurrent artifact-import tests had timed out on this host.

| Channel | Injected sine | Peak bin | Displayed band RMS |
| --- | --- | --- | --- |
| X | 93 Hz, 54 nm OPD peak | 92.7734375 Hz | 38.184 nm OPD |
| Y | 147 Hz, 46 nm OPD peak | 147.4609375 Hz | 32.527 nm OPD |

## Private GPI2 CPU comparison

The native lockstep test used two complete exports on separate private
PipeWireAO cores on rtc-devel. Both used the Julia packages above. The
bridge, web module and TUI in this run used the **4.0.13+0** SDK with
`BINDGEN_EXTRA_CLANG_ARGS=-DPW_ENABLE_DEPRECATED`. The two exports used
`gpi2/profiles/simulator/` with these inputs.

| Mode | Profile | Host |
| --- | --- | --- |
| Off | `profile.yaml` | `host.cpu.example.yaml` |
| On | `profile.vibration-analysis.yaml` | `host.cpu-vibration.example.yaml` |

The harness used `tools/build.jl`, the private-core helpers from
`test/native_rtc_fixture.jl` and the CPU plant pattern in
`test/gpi2_tiptilt_vibration_private_core.jl` in the simulations checkout.
Each mode used its own `rtc/graph.conf`, FITS bindings, core template,
three-buffer HIL streams and a closed correction loop. The harness linked
the camera, graph outputs and adopted commands to their declared destinations
(20 links off, 21 on). Only the second core had the extra residual output
and three `Analysis.run_graph` processes for residual, command and applied
tip/tilt. Each reported two negotiated links. This exercised real data
transport without installing services or running full session admission.

Both noisy plants used seed 83171. Exposure k + 1 used orthogonal
normalized pupil ramps at `uncompensated_opd` with X and Y coefficients
54 sin(2π · 93 k / 2000) and 46 sin(2π · 147 k / 2000) nm OPD.
The harness retained each mode's state while stepping one plant at a time.
It held the rtc-devel benchmark lock and kept both UIs closed during timing.
The plant leader used CPU 4, native HIL loops 6, core loops 10 and 11,
graph owner threads 12 and 13 and analysis 14 and 15. Other Julia jobs ran
intermittently on the host, including on sibling threads.

### Timing and loss

After 64 warm-up exposures per mode, four 512-frame blocks per mode
covered identical sequences 65–2112. Each exchange required a matching
sequence and common frame Header PTS on all three receipts. Latency is
the maximum of the three monotonic `frame_command_timing` intervals from
WFS publication to command receipt. It excludes optical simulation and
subsequent actuator adoption. Percentiles use nearest rank.

| Mode | Frames | Missed commands | Median ms | p95 ms | p99 ms | Maximum ms | Over 10 ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Off | 2,048 | 0 | 4.855 | 6.878 | 10.247 | 25.262 | 22 |
| On | 2,048 | 0 | 4.836 | 5.953 | 11.561 | 17.310 | 38 |

| Matching sequences | First mode | Off p99 ms | On p99 ms |
| --- | --- | ---: | ---: |
| 65–576 | Off | 8.818 | 11.507 |
| 577–1088 | On | 12.220 | 9.930 |
| 1089–1600 | On | 9.201 | 12.554 |
| 1601–2112 | Off | 9.720 | 11.923 |

Both modes returned all 6,144 expected branch receipts. The HIL applied
publication drop counters stayed at zero on all three branches. Every pair
of measured XY commands matched to the nearest picometre. Both cores logged
applied-observation overrun warnings around explicit garbage collection
between blocks. No logged overrun timestamp fell inside a measured block.

The pooled p99 increased 1.314 ms with PSD enabled. The difference varied
by block. The first transform fell at exposure 2,048, with 4.543 ms
command latency in the enabled run. Only one FFT hop occurred per enabled
stream during timing. The CPU plant delivered about 3.2 exposures per
wall-clock second. The 2 kHz model rate sets the spectral frequency axis.
These measurements cannot establish the cost of sustained 2 kHz processing,
a causal latency penalty, or a hardware deadline.

### Live client checks

After timing, the production TUI ran in a private tmux session. A standalone
MediaSession test endpoint provided native discovery and fresh status on the
same core. Its lifecycle remained separate from the harness that drove the
closed loop. Chromium used the WASM review build, a read-only loopback
bridge and the real web module. Both clients used the three exported
spectrum views with startup visibility enabled. The camera and command
streams continued during client verification.

| First window | X RMS, nm OPD | Y RMS, nm OPD | Strongest nonzero X / Y bins, Hz |
| --- | ---: | ---: | --- |
| Residual | 8.122 | 8.107 | 92.77 / 147.46 |
| Commanded | 14.988 | 9.539 | 0.98 / 0.98 |
| Applied | 14.988 | 9.539 | 0.98 / 0.98 |

All three browser CSVs had 1,025 bins from 0 to 1,000 Hz with spacing
0.9765625 Hz. The strongest lines in 80–160 Hz were 92.7734375 Hz on X
and 147.4609375 Hz on Y for every stream. Applied and commanded densities
were identical. A separate NumPy calculation used the first 2,048 recorded
XY commands, removed each mean, applied a periodic Hann window and scaled
one-sided power by 1 / (2000 Σ w²), doubling interior bins. The sum of
absolute differences divided by total exported density was below 0.0005%
on both channels.

All three panels in both clients showed one of eight averages with zero
estimator discontinuities. The native command, residual and applied
streams therefore completed their first windows. One discontinuity
can cover more than one missing sample. These counters
do not count browser presentation frames.

The 2,650 × 980 headless Chromium check rendered the residual spectrum
but lost the bridge connection during subsequent exports. The bridge
logged delivery and acknowledgement timeouts. The retry at 1,420 × 768
with more CPU threads completed all three exports. The cause of the
timeout remains unconfirmed. This display transport failure is distinct
from command and estimator input loss.

The simulator harness and analysis jobs exited with SIGTERM during the
additional viewing run. The origin of that signal is unknown. All eight
timed blocks and the first live spectra were already recorded. The TUI
continued showing the last spectrum after the producers disappeared while
the queue nodes remained. The client did not signal that the display was
stale in that interval.

### Producer exit and restart

A follow-up check kept a private queue, read-only loopback bridge, Chromium
and the production TUI connected. A synthetic Float64 Welch publisher sent
the same 250 Hz peak with advancing headers every 80 ms for more than three
seconds. Both clients kept the peak visible. After the publisher exited,
both showed **Data stale** and removed the peak. A fresh publisher linked to
the same queue. Both displayed **Collecting 1/4 samples** and then the new
500 Hz peak without reconnecting. The source advertised a 1 kHz sample rate.
The test exercised the display lifecycle independently of the optical plant.

Shared client tests cover the three-second monotonic deadline, duplicate
packets, acquisition generations, untimed sequence resets, frozen exports
and recovery. The mock bridge browser case failed to show the stale warning
before the change and passed afterwards. The serial workspace suite,
Clippy, WASM checks and browser checks passed with the 4.0.13 SDK.

### Separate refresh check

To exercise another hop, a private HIL source repeated the first 2,048
measured XY commands, rounded to picometres, through the command queue
and a fresh instance of the exported command analysis graph. This used
a 33 ms inter-publication sleep. Chromium and the TUI both showed the
following changes with zero gaps. A separate FFT calculation over those
same windows agreed at display precision.

| Replay samples | Averages | X RMS, nm OPD | Y RMS, nm OPD |
| ---: | ---: | ---: | ---: |
| 2,048 | 1 | 14.988 | 9.539 |
| 3,072 | 2 | 14.948 | 15.246 |

The repeat creates an artificial wrap in the second window. This check
covers graph and display updates only. It contributes no timing or
physical vibration evidence. A second live closed-loop update and the
full eight-window average remain unverified in this run.

## Deployment limits

The optional analysis processes consume queue playback. The selected mode
requires the residual capture link for session readiness. The producer repeats
the last complete bins between hops. At 2,000 arrivals per wall-clock second
the three 16,464-byte outputs would carry 98.784 MB/s of payload before
transport overhead and copies. Check queue losses, control latency and CPU use
under sustained load before deployment. The example CPU simulator requests
ten frames per second. The isolated optical plant ran below that rate.

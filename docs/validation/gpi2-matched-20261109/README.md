# Matched GPI2 timing through PipeWire — 2026-11-09

Selected historical excerpts. The [original record](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/validation/gpi2-matched-20261109/README.md) preserves the full context and the original scope of each measurement.

## Calibration and inputs

The parity gate used 400 consecutive frames at 100 Hz, including priming and
warmup. Each of the 400 returned all three command vectors. Every value was
within the 1 nm absolute gate, with a largest difference of 0.0094 nm.
Both paths had 218 frames with at least one tweeter actuator at its limit.
The woofer and tip/tilt commands stayed within their configured limits.

## Results at 2 kHz

| Controller | Complete sets, first receipt per sequence | Missed 500 µs slots | Release to all commands p50 | p99 | p99.9 | Maximum |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Captured Julia CUDA | 40,000 / 40,000 | 53 | 380.447 µs | 428.458 µs | 512.376 µs | 661.164 µs |

## RTX 3080 target

The earlier 60-second uninstrumented FIFO replay completed all 120,000
measured slots. Its release-to-command latency was 377.834 µs at p99 and
435.904 µs at maximum. The 40,000-slot traced run reached 505.661 µs and missed
one slot. These are finite-window measurements of a simulated high-order
command path with a complete detector image at release. [Connected replay record](../gpi2-connected-20261109/README.md)

The RTX 3080 is a candidate for target-host qualification. The measured
software boundary is narrower than the physical loop. Instrument selection
needs the timing budget from the qualified detector event to mirror and stage
latch, under real readout and full concurrent workload. Test thermal soak,
PCIe and interrupt placement, software telemetry, restart and driver/GPU
fault behavior on the target host. The tested board reports a 320 W power
limit. The instrument's readout choice and the CAL2 sensors are relevant to
the deployment workload. [GPI2 detector readout study](https://arxiv.org/abs/2410.01960)
[CAL2 integration design](https://repository.kaust.edu.sa/bitstreams/9fffe54c-decb-457f-81e0-272cfc1cdc1a/download)

## Evidence

Extract the archive in a fresh directory and run:

The launch scripts record the local SDK, source and corpus layout used for
this run. The CUDA package project and manifest identify the registered cohort.
The prerequisite [connected run](../gpi2-connected-20261109/README.md) retains
the detector source recipe and input corpus reference.

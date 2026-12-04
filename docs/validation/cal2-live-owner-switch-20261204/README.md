# Live CAL2 graph-owner switch

The RTC switched Julia → Rust → Julia on one private PipeWire core with the
same session declaration, fitted CAL2 graph and calibration. Each owner
started with fresh graph state. The RTC verified the new process identity,
readmitted the 11 declared Links and withdrew every Link on Quit before
starting the next owner. All processes and the private socket retired cleanly.

Julia used FilterGraphAlgorithms 0.13.9, FilterGraphs 0.11.2 and
FilterGraphPipeWire 0.5.17 from the [graph-owner lock](../../../test/graph/README.md).
The native host used the filtergraph-rs 0.3.4 FGN bundle at `c29246f`. Both ran
on the PipeWireAO 4.0.12 SDK. The RTC's renderer added the native bundle path
and transport rate. Decoding both configurations yielded the same scientific
graph, with the same metre OPD schemas and replay-only ±2 nm limiter as the
[detached replay](../cal2-mirror-command-replay-20261203/README.md).

All three runs confirmed adoption of the four fitted arrays before scoring.
Each published 174 payloads on 29 of 32 stepped exposures and withheld
exposures 1, 17 and 18. Publication resumed at 19. All payloads matched their
backend's detached reference bit for bit. Header sequence and timestamp,
acquisition identity, exposure duration, chop and trigger fields matched.
Each run clipped the same 24,694 actuator samples. The maximum Julia–Rust
difference was 1.55 × 10⁻¹⁵ m OPD for the demanded command and
1.78 × 10⁻¹⁵ m OPD for constraint feedback.

The links negotiated 100 Hz formats. This was a frame-by-frame replay with
a software sink and an orderly owner replacement, so it qualifies numerical
and transport compatibility at readmission. The
[paced CAL2 replay](../paced-cpu-owners-20261202/README.md) contains the separate
cadence measurements.

The local benchmark archive `cal2-live-owner-switch-20261204.tar.zst` retains
the session and graph digests, negotiated formats, calibration readbacks,
capture payloads and process receipts. Its SHA-256 is
`d929ffc21f8a556ec40d356d09aeea4a57c2da6ae28bdb767c47533e703f4884`.

## Simulator 0.3.33 replay

A second switch passed with camera inputs from the registered
AdaptiveOpticsSim 0.3.33 release. The fitted optical model produced
the base fringed and unfringed images from a stepped pupil. The
32-exposure test replayed those frames and their prescribed pixel
translations through the same authored graph and fitted calibration
on a private core. Priming used the calibrated flat pair.

All three owners again admitted 11 Links, published 29 exposures,
withheld 1, 17 and 18 and retired all Links on Quit. The two Julia
captures agreed bit for bit. The maximum Julia–Rust differences
were 1.55 × 10⁻¹⁵ m OPD in demanded commands and 1.78 × 10⁻¹⁵ m OPD
in constraint feedback. The archive
`cal2-live-owner-switch-aos033-20261204.tar.zst` records the raw payloads,
bindings digests, simulator source tree and receipts. Its SHA-256 is
`74bb6ba2f2af2c8e3f5d7ff8a191a5cd0c133154cd4d3db55ebbb5afc9b346e3`.

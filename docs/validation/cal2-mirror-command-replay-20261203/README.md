# Fitted CAL2 mirror-command replay

JuliaFilterGraph [`4aef4ee`](https://github.com/DarrylGamroth/JuliaFilterGraph/commit/4aef4ee369953cd458ea51d6f7bc497c549f4872) and filtergraph-rs [`a63f3a6`](https://github.com/DarrylGamroth/filtergraph-rs/commit/a63f3a6d536fc7245a7e96f4b0587a5400d04b2a) ran the same full-mask fitted SCC replay on CPU. Each used four identical FP32 calibration arrays, 65,536 selected pixels, eight modes, 2,304 actuator coordinates and 32 exposures.

The fitted projection already returns metres of wavefront OPD. The replay declared the metre request schema on its output and added a shared ±2 nm replay limiter to exercise clipping and constraint feedback. The limit applies only to this replay. The fit and its coefficients were used directly.

| Quantity | Maximum Julia–Rust difference in m OPD |
| --- | ---: |
| Requested mirror command | 1.78 × 10⁻¹⁵ |
| Demanded mirror command | 1.55 × 10⁻¹⁵ |
| Constraint feedback | 1.78 × 10⁻¹⁵ |

Both paths clipped the same 24,694 of 66,816 actuator samples. Each agreed bitwise with an independent FP32 clip and feedback calculation. Both published 29 complete output sets. Exposure 1 primed the chopped pair, and exposures 17 and 18 were rejected because each included the bad pixel. Publication resumed on exposure 19. The Julia PipeWire callback and Rust native host agreed on publication and acquisition metadata. Graph preparation rejected a µm request connected to the metre limiter in both backends. This test covers numerical and detached callback behavior. The [paced replay](../paced-cpu-owners-20261202/README.md) records the separate transport timing measurements.

The raw evidence is in `cal2-public-main-mirror-command-replay-20261203.tar.zst` in the FilterGraph benchmark archive. Its SHA-256 is `d2cd8f2ed87c4d8fac39006d9bc7e8fe07717bf6ee8451bb19ee247c7dc7d9da`. It contains the calibration digests, detached replay drivers, per-exposure results and binary traces.

# Fitted CAL2 at 100 Hz with Julia and Rust

The released RTC delivered 997 commands from 1,000 scheduled camera exposures in each of nine runs on a Ryzen 7 6800H. All four graph outputs withheld the first exposure and the two rolling pairs affected by a NaN on exposure 17. They resumed on exposures 2 and 19. All 9,000 camera slots were published. Every accepted command arrived within 10 ms of its scheduled camera slot and before the next actual camera publication when there was one.

## Time from camera publication to command receipt

Times are milliseconds. Each closed column range spans two fresh-process runs. Each open result is one run. Percentiles include all 997 commands from the first accepted pair onward.

| CPU graph owner | Correction | Median | p99 | Maximum |
| --- | --- | ---: | ---: | ---: |
| Registered Julia packages | Open | 0.730 | 2.128 | 6.159 |
| Rust 0.3.0 | Open | 0.734 | 0.890 | 2.797 |
| Registered Julia packages | Closed | 0.329–0.460 | 0.602–0.716 | 2.101 |
| Rust 0.3.0 | Closed | 0.596–0.601 | 0.765–0.858 | 1.406 |
| Julia source from the previous qualification | Open | 0.268 | 0.484 | 0.872 |
| Julia source from the previous qualification | Closed | 0.282–0.330 | 0.456–0.533 | 0.688 |

The common source repeated the eight fitted 256 × 256 full-mask detector images. It advanced by monotonic clock slots independently of command receipt. A missed source slot would remain visible in the ledger. The source stamped each publication after copying its pixels and metadata. The receiver stamped callback entry on the same clock. Each run verified nine active PipeWire links and retained the scheduled publication times, received exposure identities and full payloads on all four outputs. Each run used a fresh private core with a 1 ms driver quantum. Calibration and one open commissioning pair used a separate acquisition identity before scoring. The site was a shared workstation with ordinary Linux scheduling. Both backends had the same CPU affinity by role. These are software transport measurements and do not establish a hardware latency bound.

## Calibration and numerical agreement

The source scheduled a 0.125 increase in the fifth modal-reference coefficient halfway between exposures 500 and 501. It published the update 5.10–5.65 ms after the scheduled time for exposure 500. In every run the numerical residual first showed the new calibration on 501. Both requested and active calibration sequence read back as 2. Every accepted exposure produced exactly one command, one modal residual, one selected-pixel residual and one pair status, with exact metadata.

- With Julia source at the prior qualification revision, all four outputs matched the direct reference bitwise in all three runs. With Rust, the selected-pixel and modal residuals and pair status matched bitwise in all three. Open commands were exact. Closed commands differed by at most two FP32 ULPs measured at each frame's reference peak.
- Registered Julia matched its own direct reference bitwise in all three runs. Against the earlier Julia reference its largest modal difference was 8.65 × 10⁻¹³, and its largest closed-command difference was 2.98 × 10⁻⁸ m OPD. Those two Julia source trees carry different dense reconstructor code under the same FilterGraphAlgorithms version number, 0.13.5. Disabling only the newer FP32 row-packing preparation reproduced every registered reference payload over the 80-exposure control. The public package tree and the registered tree therefore matter for reproducing strict FP32 comparisons.

The RTC and native SDK were registered PipeWireAORTC 0.7.40 and PipeWireAO_jll 4.0.11+0. The registered Julia graph used FilterGraphs 0.10.9 and FilterGraphPipeWire 0.5.15. The source comparison used FilterGraphs 0.11.0 and FilterGraphPipeWire 0.5.16. The source and sink peers stayed on the same registered packages. The physical offsets include an exaggerated reference step to identify calibration adoption. [Earlier stepped replay and calibration](../shared-cpu-graph-20261202/README.md) · [Julia source revision](https://github.com/DarrylGamroth/JuliaFilterGraph/commit/4993cd22b5deff18f1d61e898e14a5f8161ef071) · [Rust release](https://github.com/DarrylGamroth/filtergraph-rs/releases/tag/v0.3.0)

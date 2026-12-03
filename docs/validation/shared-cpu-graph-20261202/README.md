# Running a CPU graph under either RTC owner

The Julia owner and the native PipeWireAO host with the Rust bundle ran the
same fitted full-mask CAL2 SCC graph over nine active links. The deployment
selected row-major arrays and a 100 Hz media rate for the image and four
outputs. Four sparse calibration ports carried no rate. The RTC rendered the
native plugin paths and `graph.rate = "100/1"` outside the authored science
configuration. The graph file retained SHA-256
`5902e123e7d12b6096a7200c4d3999f2f653726843c2a28088141200214f2933`.

| Comparison with the independent Julia reference | Julia owner | Native host with Rust bundle |
| --- | --- | --- |
| Open correction | All 116 payloads bitwise equal | All 116 payloads bitwise equal |
| Closed correction | All 116 payloads bitwise equal | All 87 residual and pair-status payloads bitwise equal. Physical offsets differed by at most 2 FP32 ULPs measured at each frame's peak. |
| Output metadata | All 116 records exact in each run | All 116 records exact in each run |
| Withheld sequences | 1, 17 and 18 | 1, 17 and 18 |

## Calibration and publication

Each run stepped through 32 exposures using eight recorded detector images.
Four fitted calibration arrays reached their active revisions before scoring.
The first exposure primed the chop. A NaN in one selected pixel on exposure
17 invalidated two rolling pairs. Both owners resumed on 19. Each published
all four outputs on 29 exposures, with the expected acquisition identities.

A deliberate 0.125 increment to the fifth modal reference component took
effect on exposure 25. With correction closed remotely through PipeWire Props,
the largest native command difference was 3.73 × 10⁻⁹ m OPD on exposure 30.
That is one FP32 ULP at that frame's 0.0323 m peak. This large reference step
made adoption visible. The source advanced one exposure at a time on an
isolated PipeWire core. The experiment qualifies numerical behavior and
publication under the negotiated format. Sustained cadence and mirror
hardware were outside its scope.

Sending a calibration buffer and observing its adoption are distinct events.
Starting the Julia run early changed the first two published residuals.
With the reconstructor withheld, a nonzero selected residual yielded a zero
modal estimate. The same selected residual yielded the fitted nonzero estimate
after matrix adoption.

## Native compatibility

The previous native host accepted the four calibration links and failed to
negotiate all five rated links. With unrated peers it stopped at the first
incomplete pair. The updated host advertises the deployment rate on unrated
data ports. The Rust residual identifies scientific rejections to the host,
which withholds all outputs for that sample and retains the last feedback.
An older host treats that outcome as a processing error. Ordinary conditional
outputs still defer only their dependent branches.

The earlier 577-frame direct closed-loop replay had a peak physical-offset
difference of 5.68 × 10⁻¹⁴ m OPD, with its original modal reference. RTC
graph-owner integration also passed with FilterGraphs 0.10.9 and 0.11.0.

The live runs used JuliaFilterGraph `4993cd2`, the PipeWireAO host change and the
Rust bundle below. The new native behavior requires both components.
[JuliaFilterGraph](https://github.com/DarrylGamroth/JuliaFilterGraph/commit/4993cd22b5deff18f1d61e898e14a5f8161ef071) ·
[PipeWireAO](https://github.com/DarrylGamroth/PipeWireAO/commit/2ce00a9ef70f240b68b47df7eadbddd2e318bed8) ·
[filtergraph-rs](https://github.com/DarrylGamroth/filtergraph-rs/commit/1cfd900ebad73822f511d420a96eb3ebb68bad55)

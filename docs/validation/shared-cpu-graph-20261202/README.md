# Running a CPU graph under either RTC owner

Julia and Rust execute the same fitted CAL2 scientific graph and register the
same nine authored port names with the candidate native host. Two differences
still prevent substituting native in the deployed session.

| Full-mask CAL2 check | Julia | Native with Rust bundle |
| --- | --- | --- |
| Links to row-major peers declaring the deployed 100 Hz data rate | All nine negotiated | Four sparse calibration links negotiated. All five data links failed format negotiation. |
| Incomplete first chopped pair on active links | Retained the half-pair and published the first result on frame 2 | With the wire rate omitted to allow all nine links to activate, the module latched a processing error on frame 1. Frame 2 produced no output. |
| Numerical replay through the graph API | Reference | Matched all rejection decisions. Peak physical-offset difference was 5.68 × 10⁻¹⁴ m OPD across 577 closed-loop frames. |

The native ports omitted the media rate on the image input and four outputs.
The core returned `EINVAL` for each data link, including when each was tried
on a fresh owner. A diagnostic native graph replay located the frame-1 error
in the SCC residual node with pair status zero. The direct caller could
continue after the rejected frame. The live module stopped processing.

## Calibration and publication

The source stepped through 32 recorded exposures, repeating eight detector
images. Frame 17 contained a NaN in one selected pixel. Julia's active links
used the deployment's row-major 100 Hz media format and the RTC owner's
metadata profiles. Four calibration ports reported their fitted values active
before scoring. A live update added 0.125 to modal reference coordinate 5
for frame 25.

Julia withheld all four outputs on frames 1, 17 and 18 and recovered on frame
19. In each of the open and closed runs, all 116 published payloads and their
metadata matched the in-process reference bit for bit. The closed run armed
the controller through its remote PipeWire property. The sources were stepped
by sequence, so the 100 Hz media format establishes no latency or throughput
measurement.

Starting images before the fitted reference difference became active changed
the first two published residuals. With the reconstructor deliberately
withheld, frame 3 had a nonzero pixel residual and an all-zero modal estimate.
After the fitted matrix became active, the same pixel residual on frame 4
produced a nonzero modal estimate. Read the active parameter revision before
using the result as a calibrated measurement.

For this correction graph, an expected scientific rejection should suppress
the frame's public outputs and leave the filter streaming. A conditional
branch can wait for input while independent branches continue. Malformed
buffers and plugin faults require separate error handling. Generic
`EINVAL` currently loses that distinction. [PipeWire filter API](https://docs.pipewire.org/group__pw__filter.html)

## Graph and package checks

RTC supplied the native plugin path outside the scientific file. The fitted
eight-node graph retained SHA-256
`5902e123e7d12b6096a7200c4d3999f2f653726843c2a28088141200214f2933`.
The stock 4.0.10 host rejected named exports. The candidate's named replay
reproduced the earlier endpoint-string traces byte for byte. In the two-node
leaky-integrator control, both owners matched the scalar recurrence, including
after reset.

The RTC's previous version bound excluded public FilterGraphs 0.11.0. The
graph-owner integration tests passed against both the pinned 0.10.9 science
environment and the public 0.11.0 stack with the widened bound. The RTC graph
extension inspected all nine fitted ports in the latter environment. The live
checks used Julia 1.13.4 and a private PipeWire core.
[JuliaFilterGraph](https://github.com/DarrylGamroth/JuliaFilterGraph/commit/4993cd22b5deff18f1d61e898e14a5f8161ef071) ·
[filtergraph-rs](https://github.com/DarrylGamroth/filtergraph-rs/commit/13e28c5d517fc2738a8f42882a75efbec7e15589) ·
[PipeWireAO named exports](https://github.com/DarrylGamroth/PipeWireAO/commit/26526fbba52f3662fec297a0c320d31440fad6b6)

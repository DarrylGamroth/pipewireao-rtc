# Running a CPU graph under either RTC owner

The Julia and Rust graph owners executed the same authored two-node scientific
graph. Switching a complete RTC session still requires owner-specific port
declarations and Links. The native host currently lacks named graph exports.

## One graph file, two owners

The input passed through two FP32 leaky integrators with two coordinates.
The first used gain 0.5 and pole 0.75, the second gain 0.25 and pole 0.5.
The graph exposed `first:input` and `second:output` as endpoint strings.
The Julia service loaded the graph directly. RTC 0.7.38 passed the native
host a graph with no plugin and preparation failed with `EINVAL`. With the
session's `plugin.path` binding, only the two plugin paths in the native
module arguments changed. The authored file retained SHA-256
`0d636b76ac37180f58675372c4f86768aafb89ff8ada97cded55478520b3c8a9`.

For inputs `[2, -4]`, `[0, 1]` and `[-1, 3]`, reset and repeated once,
both owners produced six identical FP32 arrays, publication sequences and
timestamps. The arrays also matched the two integrator recurrences. The
managed RTC private-core fixture separately loaded a plugin from the same
type of session binding, observed its parameter port and retired its systemd
owners. The two-owner numerical replay ran directly through the graph hosts.

## Fitted CAL2 SCC

The full-mask eight-node graph exposed nine named data, calibration and output
ports. Julia prepared the authored graph. PipeWireAO 4.0.10 rejected its named
exports after the RTC supplied the Rust plugin. Replacing a single string input
or output with a named export in the two-node control reproduced the rejection.

For a numerical check, the native replay used each export's endpoint string
and supplied the same four calibration buffers as Julia. At the authored
open-loop setting, both rejected the first of eight arrivals and published
identical bytes on all four outputs for the other seven. With correction
closed, both owners rejected frame 1 in the 577-frame ordinary replay, and
frames 1, 17 and 18 in the 24-frame invalid-pixel replay. On every published
frame, the pair status, modal residual and all 65,536 selected residuals agreed
bit for bit. The largest absolute physical-offset difference was
5.68 × 10⁻¹⁴ m OPD in the ordinary replay and 1.78 × 10⁻¹⁵ m OPD in the
invalid-pixel replay.

The endpoint substitution was diagnostic. On one isolated PipeWire core we
started each owner successively with the same two-node graph and inspected
its live registry ports. The Julia process registered `input` and `output`.
The native process loaded the Rust bundle and registered `first:input` and
`second:output`. The registry probe created no Links and retired each owner.
The RTC matches the entire port name.
Reusing an installed instrument's Link and parameter declarations therefore
requires the native host to preserve authored export names.

The checks used Julia 1.13.4, public JuliaFilterGraph [4993cd2](https://github.com/DarrylGamroth/JuliaFilterGraph/commit/4993cd22b5deff18f1d61e898e14a5f8161ef071), public filtergraph-rs [13e28c5](https://github.com/DarrylGamroth/filtergraph-rs/commit/13e28c5d517fc2738a8f42882a75efbec7e15589) and the [PipeWireAO 4.0.10 host](https://github.com/DarrylGamroth/PipeWireAO/tree/14a64e1db579b2d4e3d257ff7aa10b6a35de3f5f).

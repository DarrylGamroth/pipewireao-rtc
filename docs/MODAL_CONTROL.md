# Projected calibration and modal control

Use this opt-in CPU workflow to prepare a coupled high-order and low-order
correction graph from accepted calibration measurements. It uses the ordinary
[calibration bundle](CALIBRATION_METHOD_USAGE.md) and FilterGraphs execution
contracts. No instrument, installed service or external HEART process is
selected by this workflow. The example is synthetic and non-actuating.

## Inputs and coordinates

Use the [CPU science environment](../test/science/README.md#modal-control)
with the companion AdaptiveOpticsCalibration revision. Read the instrument's
recipe with `PipeWireAORTC.InstrumentConfiguration.bounded_yaml`. Supply the
source graph SHA-256, prescription identity and positive acquisition ID of the
accepted run. Keep identities and units consistent with the
[deployed calibration procedure](architecture.md#instrument-calibration-through-deployed-endpoints).

In D, each column is the push-minus-pull measurement divided by the signed
command separation in metres of wavefront OPD. For symmetric ±δ probes the
denominator is 2δ. Each pair of rows is x,y for one subaperture in WFS order.
The standard Shack–Hartmann graph port instead carries a Float32 matrix with
one row per subaperture and columns x,y. The FGA reconstructor packs these
rows. A second Float32 vector supplies reconstructed low-order residuals in
the declared order and units. Calibrate signs and reference offsets upstream.

Give each independent slope nuisance direction one column. To reject tilt
per sensor, supply separate x and y columns per sensor. For common tilt use
one pair spanning the combined measurement vector. Choose by calibration.
Use zero columns for no slope rejection.

For calibrated electron flux F, read noise σ per pixel, contributing pixel
count p and inverse optical gain g, the per-axis centroid variance estimate
is g²(F + pσ²)/F². Disabled and zero-flux rows are masked with zero weight.
The full covariance after rejection is P C Pᵀ. AdaptiveOpticsCalibration
whitens only the retained coordinates, fits by truncated SVD and embeds the
result R back in the original row order. Individual inverse variances in
the report describe the input noise model. The projected covariance can
have off-diagonal terms and a null space.

Supply either B directly as `command_modes` in metres OPD per native mode
unit or `calibration_slopes` in slope units per native mode unit. The latter
uses the **unsuppressed** weighted inverse to construct B. The same B and
its pseudoinverse A define the subtraction, corrector allocation and output
monitor. Basis rank and the Float32 round trip ‖A B − I‖∞ must pass. The
bundle retains (I − B A) R for static rejection of all declared modes.
The temporal graph takes R as its input matrix.

## Synthetic recipe

The following example deliberately uses simple normalized test values.
Select the actual rates, calibrations, gains, limits and tolerances from
instrument evidence before use. No mode name selects a control policy.

```yaml
version: 1
frame_period_s: 0.001
measurement_units: px
tsvd_rtol: 0.000001
roundtrip_atol: 0.00001
modes:
  - {id: tip, units: rad, removal: full, allocation: exclusive}
  - {id: tilt, units: rad, removal: full, allocation: exclusive}
  - id: focus
    units: rad
    removal: {lowpass_hz: 125}
    low_input: {lowpass_hz: 125}
    allocation: exclusive
high:
  gain: 1
  pole: 0
  lower: [-8, -8, -8, -8]
  upper: [8, 8, 8, 8]
low:
  gain: 1
  pole: 0
  lower: [-2, -2, -2]
  upper: [2, 2, 2]
```

With this YAML in `modal.yaml`, run the following in a fresh directory.

```julia
using LinearAlgebra, PipeWireAORTC, AdaptiveOpticsCalibration
using FilterGraphs, FilterGraphAlgorithms, FilterGraphPipeWire
using AdaptiveOpticsSim, AdaptiveOpticsSimPipeWireHIL

K = PipeWireAORTC.InstrumentCalibration
recipe = PipeWireAORTC.InstrumentConfiguration.bounded_yaml("modal.yaml")
D = Matrix{Float64}(I, 6, 4)
B = Matrix{Float64}(I, 4, 3)
noise = ShackHartmann.SlopeNoiseInputs(
    [250, 200, 150], ones(3), fill(4, 3), fill(2.0, 3), trues(3)
)
K.write_modal_bundle(
    "bundle", recipe, D, noise, D[:, 1:2];
    calibration_slopes = D * B, acquisition_id = 52,
    source_prescription_identity = "synthetic", source_graph_sha256 = repeat("a", 64),
)
K.write_modal_diagnostics("inspection.html", "bundle";
    pixels = [2 3; 1 5], slopes = collect(1:6))
graph = K.prepare_bundle_graph("bundle")
try
    inputs = (; slopes = Float32[10 20; 1 3; 0 0], low_modes = Float32[1, 2, 1])
    outputs = (;
        stage = zeros(Float32, 3), stage_feedback = zeros(Float32, 3),
        dm = zeros(Float32, 4), dm_feedback = zeros(Float32, 4),
        dm_modes = zeros(Float32, 3),
    )
    available = FilterGraphs.process!(outputs, graph, inputs)
    @assert available isa NamedTuple && all(values(available))
    @assert outputs.dm[3] + outputs.stage[3] ≈ 1
finally
    FilterGraphPipeWire.close_execution(graph)
end
```

For an already calibrated set of matrices, `K.modal_control_graph(recipe, R, A, B)`
returns a document and parameter bindings without writing files. Bind
the complete set together before starting. Keep them cold for the run.
On load, RTC reconstructs the expected graph, verifies the round trip and
checks the monitor, filters and allocation maps against the same inputs.
Independent replacement through raw graph parameter access would invalidate
that calibration.

## Cascaded biquads

Each mode can specify an ordered `biquads` list for `removal`, `low_input`
and, when the allocation permits it, `split`. Each list runs as a cascade
of second-order sections in one FilterGraphAlgorithms node per path.
The shorthand `lowpass_hz` still selects one first-order section. Use one
form per filter. For example, this synthetic focus mode gives both inputs
the same fourth-order low-pass response.

```yaml
- id: focus
  units: rad
  removal:
    biquads:
      - [0.0625, 0.125, 0.0625, -1, 0.25]
      - [0.140625, 0.28125, 0.140625, -0.5, 0.0625]
  low_input:
    biquads:
      - [0.0625, 0.125, 0.0625, -1, 0.25]
      - [0.140625, 0.28125, 0.140625, -0.5, 0.0625]
  allocation: exclusive
```

Each row is `[b0, b1, b2, a1, a2]` with a₀ = 1. Include each section's
gain in its numerator. For each row in order, the output becomes the next
section's input.

```text
H(z) = (b₀ + b₁ z⁻¹ + b₂ z⁻²) / (1 + a₁ z⁻¹ + a₂ z⁻²)
```

Preparation rejects empty cascades, nonfinite coefficients and poles on
or outside the unit circle after Float32 conversion. Within each path the
longest cascade sets the section count. Shorter cascades get trailing
identity sections. Reset clears each mode's filter state. Supply coefficients
designed for the declared frame period and verify gain, phase and closed-loop
stability before use. Changing the frame period does not retune explicit rows.

## Operation and saturation

On each accepted sample the high-order controller integrates
u − B H(z) A u, where u = R s. For each mode `removal` selects `full`,
`none`, a first-order `lowpass_hz` strictly below Nyquist or `biquads`. Subtracting
the low-pass focus estimate leaves fast focus on the LGS path. The separate
`low_input` filter defaults to full transmission. A matched low pass on the
SFS input supplies slow focus. Both controller branches start at zero and
use independent gains and poles. Each pole must lie in [0,1].
Gains may include the calibrated feedback sign.

Let l be the integrated low-order demand, q its optional low-pass split
and d the stage command after amplitude and optional per-update `slew`
limits. Project the following per-mode contributions through B and add
them to the high-order DM demand before its own limits.

| Allocation | Stage request | Contribution to DM | Effect of stage saturation |
| --- | --- | --- | --- |
| `exclusive` | l | 0 | The stage shortfall remains unserved |
| `complementary` | q | l − q | Only the frequency complement transfers |
| `residual` | q | l − d | The stage shortfall also transfers |

Supply a `split` filter such as `{lowpass_hz: 25}` for a complementary mode. Residual modes
default to q = l. Exclusive modes omit `split`. High limits are metres OPD
and low limits are in native mode units. Each optional `slew` array uses
the same order and units as its branch. Both feedback vectors are requested
minus demanded. They expose unserved demand without implicit anti-windup.
`dm_modes` reports A applied to the final limited DM command. Independent
actuator clipping can recreate a mode, even with exclusive stage routing.

Each graph step requires one aligned sample on **both** ports. Do not
re-integrate held slow-sensor residuals on every high-rate tick. A slower
source needs a qualified rate transition and native-rate integration upstream
before using a held command with unity gain, zero pole and full low input.
The recipe supplies no clock synchronizer. A failed frame can leave earlier
nodes advanced. Discard unpublished outputs and use the graph owner's stopped
reset and recovery procedure before resuming.

## Diagnostics and limits

Open the generated HTML locally. Select the signed interaction matrix,
recovery R D, modal response A R D B or projected covariance. Hover or choose
one-based row and column indices for both cuts. Click to hold a selection.
The singular spectrum is pre-truncation. The recovered modal response shows
in-calibration leakage before temporal filtering. Inspect independent probes
to assess optical cross-talk. Optional WFS images and slope vectors are
snapshots. For live inspection use the existing
[acquisition path](JULIA_CALIBRATION_ACQUISITION.md).

Preparation uses dense CPU matrices. Each decoded image must fit the
256 MiB artifact limit and several such arrays can coexist. The HTML embeds
its data and can require more memory. Timing, multirate stability, optical
alignment and hardware response need separate qualification.

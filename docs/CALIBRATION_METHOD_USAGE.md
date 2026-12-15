# Instrument calibration

## Built-application calibration bundles — 2026-10-26

The shared instrument tools select the offline procedure from the built
application's calibration recipe. Run `tools/calibrate.jl` to produce a fresh
bundle, `tools/validate-calibration.jl` to replay the calibrated model, and
`tools/stage-calibration.jl` to select the bundle for a fresh export. RTC supplies
the recipe, typed graph and bundle APIs and owns live acquisition.

Since RTC 0.2.51, optical interaction calibration accepts an explicit CUDA target.
The mirror and optical graphs use captured execution, with uploads and readback
in each prepared graph's device context. The chopped measurement frontend and
the separately qualified upstream expected-reference acquisition remain on Host.

The version-1 bundle contains `result.yaml`, `context.yaml`, concrete
`graph.conf` and typed FITS files in `artifacts/`. The result hashes context,
graph and artifacts. Pass `diagnostics_html` to `write_bundle` to include an
instrument-generated `diagnostics.html`. The reader checks its digest too.
Git retains earlier selections and provenance. Staging
does not copy archive directories or create `history_sha256` manifests.

`prepare_bundle_graph` builds a self-contained graph from the verified
`graph.conf` snapshot. Each runtime parameter comes from a FITS snapshot
whose SHA-256 matches the manifest. Graph compositions require separate
graph declarations outside the version-1 bundle manifest.

A `kind: fits` context entry declares `path`, `hdu`, `axes`, logical `shape`,
`type` and `storage_order: row-major`. Paths resolve inside the directory
containing `context.yaml`. A frozen bundle verifies each artifact against
`result.yaml` even when the context omits `sha256`. A supplied `sha256` must
match the selected file, including a retained input outside the artifact
manifest. References to files with identical bytes can use different paths.

When loading an RTC configuration, the FITS loader accepts an optional
lowercase SHA-256 field and resolves current file bytes to a flat typed
row-major vector. It checks the HDU, shape, axes and values. Boolean values
must be exactly zero or one. An installed application with a pinned Git
export verifies file integrity against that snapshot. GPI2 construction and
runtime use the same `pupil-mask.fits` input.
RTC configuration selects `calibration/context.yaml`, without a duplicate
`rtc/calibration.yaml`. The regular instrument graph still supplies topology.
Generated YAML writes short numeric vectors inline, including coordinate pairs,
shapes, axis orders, limits and filter sections. Vectors exceeding eight elements
or 80 characters remain block lists. This changes presentation and byte hashes,
not parsed values; bundle writers calculate hashes after serialization.

The current built-application procedures run simulation calibration in process;
they are not a deployed, native event-driven calibration campaign. That campaign
still needs a command-only probe input through the regular graph's existing
completion and constraint chain, plus confirmation of actual command adoption
before exposure. Frame-driven offset updates and their submission replies do not
supply that confirmation. GPI2 additionally needs coherent held probes across
named correctors; multi-WFS capture needs explicit association across required
sources. Existing bundle integrity and finite numerical checks do not qualify
those missing transport capabilities.

An explicit import retains its original source prescription under
`imported_source_prescription_identity` when adopting a changed model or metadata.
`source_prescription_identity` associates the selected, replay-verified bundle
with its current prescription. The receipt's origin and Git source record must
distinguish adoption/replay from a new acquisition; an identity update alone
does not establish scientific equivalence.
`read_bundle` verifies these bytes without loading a sensor or accelerator;
sensor procedures own array interpretation and optical checks. Authored recipes
live in the instrument source at `calibration/recipe.yaml`. Its `graph_source`
selects the retained graph template and `graph` selects the compiled execution
graph for typed contracts. Calibration consumes both from the built application.
Shack–Hartmann interaction calibration recompiles the application's declared
controller graph template when it updates controller dimensions or mirror limits.

Run the shared CLI commands from the
[adaptive-optics-simulations instrument repository](https://github.com/DarrylGamroth/adaptive-optics-simulations).
Its staging tool uses the RTC bundle graph and export APIs to validate a
candidate before writing a fresh authored source copy.

```sh
julia --project=/path/to/environment tools/calibrate.jl APPLICATION FRESH_BUNDLE [cpu|cuda|amdgpu]
julia --project=/path/to/environment tools/validate-calibration.jl APPLICATION BUNDLE FRESH_REPORT.yaml [cpu|cuda|amdgpu]
julia --project=/path/to/environment tools/stage-calibration.jl SOURCE APPLICATION BUNDLE FRESH_DESTINATION
```

Pyramid calibration and validation accept `execution=CapturedGraphExecution()`
from `AdaptiveOpticsSim.AlgorithmGraphs`; the existing default remains streamed
execution. The shared CLIs accept a final `capture` after the backend selection
for these procedures. This uses the same prepared command buffers and graph;
the receipt records the selected execution policy. CUDA calibration should use
the captured path explicitly rather than silently falling back to streamed work.

For a propagated-field plant, validation can additionally select
`pupil_field_output=:pwfs_pupil_field` (the CLI takes the output name after
`capture`). It compares the receiving field with a separately copied flat
reference using `|⟨E₀,E⟩|² / (‖E₀‖₂² ‖E‖₂²)`. This normalized coherent overlap
is invariant to piston and uniform attenuation. It tests phase and relative
amplitude profile, not total throughput or a phase-unwrapped wavefront.
Overlap loss must improve by 20% for each deterministic disturbance. When a field
output is selected, OPD RMS remains a diagnostic rather than an acceptance gate:
a common-pupil sum cannot represent propagation between distinct DM planes.
Without a field output, the existing 20% OPD-RMS improvement gate remains in force.
Failed validation retains the error
and collected case histories; no failed candidate is activated.

The `calibration` graph role still suppresses dynamic actuator responses. To
calibrate another sensing model, author its deterministic optical topology as
that role in a fresh candidate source, regenerate and build it, and bind the
new bundle to that source's prescription. Selecting a noisy production graph
does not turn it into a held-probe calibration graph.

The modal-only API names and CLIs and the active Classic TOML result loaders
have been removed. Imported selected bundles retain historical source identity
and support startup/integrity checks; import does not rebind them for the new
validation/staging sequence. Fresh acquisition supplies that sequence's
matching source and recipe. Staging requires the authored source separately:
expanded session, GUI and host files in a build are not reversible authoring. Use a source-validation environment containing the
matching RTC implementation until its coordinated registered release is
available. Application environments continue to use registered package
releases. The [2026-10-26 migration evidence](validation/standard-calibration-20261026/README.md)
records the validation results and limits.

## Export a calibrated graph

An instrument can declare a self-contained graph with a `calibration-bundle`
mapping under `graph-configurations`. Provide application-relative paths for
`policy` (the exact recipe), `result` (the bundle's `result.yaml`) and
`bindings` (an empty parameter template). Pin `result_sha256`,
`source_graph_sha256` and `source_prescription_identity` independently.
The graph template contains only `node.name` and `graph.rate`. The session
and graph rates must agree.

The instrument build tool supplies
`InstrumentExport.prepare(...; validate_bundle)`. The callback receives
`(bundle, document, prepared; dimensions, rate)` after the byte, manifest
and graph format checks. Inspect the graph and port-to-artifact pairs as
read-only inputs. Return `true` only when the instrument policy, topology
and calibration agree. Missing validation or rejection stops export before
publication. The exported FITS bindings pin the verified digests. Rebuild
the whole bundle to change a pinned parameter.

For offline execution, pass `validate` to `InstrumentCalibration.prepare_bundle_graph`.
This validator takes the same three positional arguments without
deployment keywords. A report declaring a `method` requires a validator.
The [instrument repository](https://github.com/DarrylGamroth/adaptive-optics-simulations)
owns the graph definitions, calibration workflows and scientific checks.

## Simulation modal temporal coefficients

The optional pyramid recipe `temporal` block selects a first-order low-pass
filter for the existing tip/tilt temporal cascade:

```yaml
temporal:
  tiptilt:
    kind: lowpass
    cutoff_frequency_hz: 25
```

Unknown fields in either temporal object are rejected. Omitting `temporal`
preserves the identity filter. Modal coefficients retain their identity default.
The command sample rate is `1 / frame_period_s` from the simulation declaration;
the stage and woofer execute at that common rate. The calibration receipt records
the declared period, derived sample rate and selected tip/tilt filter.

`InstrumentCalibration.lowpass_coefficients(Float32; cutoff_frequency_hz,
sample_rate_hz)` prepares coefficients without recalculating optical matrices.
`Float64` is also supported. It returns FGA's five normalized coefficients
`(b0, b1, b2, a1, a2)`, with denominator `1 + a1*z⁻¹ + a2*z⁻²` and `a0 = 1`.
For cutoff f꜀ and sample rate fₛ, the prewarped bilinear transform is:

```text
k = tan(π f꜀ / fₛ)
a1 = (k − 1) / (k + 1)
b0 = b1 = (1 + a1) / 2
b2 = a2 = 0
```

The numerator is normalized after the pole is rounded to the requested
precision, retaining unity DC gain. Before rounding, the magnitude at f꜀ is
1/√2 (−3.0103 dB). Both frequencies must be finite and positive, with f꜀ < fₛ/2;
a pole that rounds onto the unit circle is rejected. A representable pole near
that boundary can still shift the cutoff through finite precision.

The instrument graph owns command allocation: filtered tip/tilt correction is
clamped, its actual command minus its offset is projected into woofer coordinates,
and that projection is subtracted from the woofer demand. Before constraints,
the temporal paths sum as H(z) + (1 − H(z)) = 1; clipping spills unmet stage
correction into the woofer command. This command identity does not establish
optical equivalence, feedback stability or hardware bandwidth.

## Simulation command response

A simulation declaration may attach a response to an existing named vector
input. This compiles to an ordinary native AOS node before the original input
destination; it does not introduce another executor or a slower command loop.

```yaml
responses:
  tiptilt:
    kind: second_order
    natural_frequency_hz: 250
    damping_ratio: 0.7
    schema: {$ref: /schemas/tip_tilt_opd_coefficients_m/id}
```

The name selects a declared production graph input. Its binding supplies the
coordinate count; `frame_period_s` supplies the sample period. The vector must
be Float32 and retain the same scientific schema. Unknown fields, absent input
names and conflicting generated node names are rejected. Omitting `responses`
preserves the ideal plant. The example values are provisional assumptions,
not a measured transfer function or a generic instrument default.

AOS advances y″ + 2ζωₙ y′ + ωₙ²y = ωₙ²u using exact zero-order-hold
discretization. The output is the position at the end of each hold interval;
there is no additional pure delay. Position and velocity reset to zero without
replacing storage. The configured period must match the simulation and native
application cadence before execution.

The calibration graph deliberately retains its static optical response. This
reuses a unity-DC spatial calibration and does not measure temporal dynamics.
Production prescription identity includes the added response node; an old
calibration receipt must not be silently relabelled as a new measured model.
Controller command clipping bounds demanded inputs. Inertial overshoot of the
simulated response is distinct from command clipping and is not implicitly
clamped. Adopted-command observations also remain distinct from achieved
mechanical response; offline validation records both separately.

## Scope

`REVOLTRTC.jl/bin/calibration_method.jl` acquires one declared probe basis through the
same deployed, completion-driven Classic CPU DM/WFS path as the zonal campaign.
It publishes an **unaccepted response candidate**. It does not select a
reconstructor, update the controller or establish scientific equivalence.
AdaptiveOpticsCalibration owns probe construction and numerical estimation;
Julia owns export, session launch and evidence collection; WirePlumber owns
session lifecycle and systemd supervises processes. The former Python
entrypoint is retained only in [Git history](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6b893b7e98e474580f53ff913751963b62f8db2a/deployment/calibration_method.py);
historical evidence below retains its original producer.

The existing campaign recipe supplies reference, physical amplitudes, exposure
count, settling, detector seed/settings and timeouts. The input must be a
maintained recorded-input Classic CPU package with explicit finite background,
reference slopes and active mask. Retain the same qualified startup inputs when
comparing methods. No missing calibration input is replaced by zero.

## Method declaration

A version-1 JSON object requires `version`, positive integer `run`, and `order`
(`forward` or `reverse`). Optional `probe_basis` selects one of:

| Kind | Required additional fields | Estimated coordinates |
| --- | --- | --- |
| `zonal` | None | Physical actuators |
| `hadamard` | None; recipe supplies physical amplitudes | Physical actuators, complete decoder cycle |
| `modal` | `positive_commands`, `mode_amplitudes` | Supplied mode directions |
| `spatial_sine` | `actuator_positions`, `spatial_frequencies`, `mode_amplitudes`, `normalization`, `minimum_sampled_peak` | Sampled sine/cosine directions |

Omitting `probe_basis` preserves the original zonal client behavior. Modal
`positive_commands` is a JSON array of rows: one positive physical delta per
mode, in the exact 277-actuator command order. Values and mode amplitudes are
in µm OPD. Spatial geometry has 277 rows of two coordinates; frequency rows
contain two components in cycles per geometry coordinate unit. The public
constructor emits sine/cosine pairs in declared frequency order. Preserve the
geometry units and physical order in the input method file.

Example for complete Hadamard acquisition:

```json
{"version":1,"run":101,"order":"reverse","probe_basis":{"kind":"hadamard"}}
```

For Classic's 277 physical coordinates, a complete Hadamard decoder requires
512 positive and 512 negative batches. A partial set cannot use that decoder.
Modal/spatial outputs are measured directional secants. They are not a measured
full physical interaction matrix. Their actual rounded command basis and
coordinate labels accompany the result; rank, representation and linearity
checks remain separate scientific gates.

## Run

Use new output and runtime paths outside the source package and AOC checkout:

```sh
julia --startup-file=no --project=../REVOLTRTC.jl ../REVOLTRTC.jl/bin/calibration_method.jl \
  --base-package /path/to/qualified-classic-recorded-package \
  --recipe /path/to/shared-recipe.json \
  --method /path/to/method.json \
  --output /path/to/new-method-evidence \
  --runtime /path/to/new-runtime \
  --aoc-source /path/to/AdaptiveOpticsCalibration.jl
```

The maintained launcher currently uses `/opt/pipewireao`. Parent CPU affinity
must admit every configured process/thread placement. Exclude CPU 0/1 through
the deployment placement and an encompassing parent mask, rather than pinning
the whole launcher to one helper core. Cold reduction is outside the RTC path.

## Outputs and failure behavior

The owner copies input recipes, method declarations and orchestration sources;
it freezes source/package identities, canonical and chronological plans,
permutation and helper/client hashes before acquisition. It checks unchanged
identities again after restoration, release and public shutdown. Receipts are
validated in acquisition order before numerical response rows are reordered.

`method-result.json` retains preparation, startup readiness, acquisition,
shutdown, reduction and total durations. Failed preparation/acquisition remains
recorded and cannot publish a successful candidate. `candidate-response.json`
binds a measurement-by-estimated-coordinate ROW_MAJOR F32_LE payload, units,
actual basis, canonical order, source identities and completion records. It
labels acceptance as none. Matrix dimensions and a finite result alone are not
scientific acceptance.

[Method review and comparison design](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/CALIBRATION_METHOD_COMPARISON.md) records
software review, pilot evidence and the remaining method-selection gates.
[Quality validation](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/CALIBRATION_QUALITY_VALIDATION.md) records the independently
qualified baseline against which methods will be compared.

## Qualification record

This section records the earlier Python-owned workflow. Current Julia migration
qualification is tracked in the
[migration record](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/JULIA_CALIBRATION_MIGRATION_VALIDATION.md).

The maintained owner completed a Classic FGN CPU reverse-modal smoke on
2026-10-03: two declared physical directions, four signed batches, 16 accepted
frames per batch. Chronological order `[4,3,2,1]` was validated before canonical
estimation. The candidate is 376×2, explicitly `mode_direction`, and unaccepted.
Restoration, release, public shutdown and launcher exit 0 all passed.

Preparation took 5.861 s, startup readiness 49.269 s, acquisition 12.182 s,
shutdown 1.005 s and cold reduction 4.076 s (total 72.451 s). These are one
CPU simulation/integration run, not an estimator performance ranking or a
calibration cadence guarantee. Startup includes cold compilation. An earlier
attempt deliberately retained as failed evidence was rejected before launch
because the encompassing affinity mask admitted only CPU 5; it emitted no
frames. Eight focused Python tests and 56 Julia assertions passed independently;
the complete deployment suite ran 163 tests: 161 passed and two were skipped
because their external fixtures were unavailable.

Evidence is retained under `~/.cache/rtc-calibration-quality-20261003/` in
`method-smoke-reverse-v2/`, `method-smoke-reverse/` and `method-owner/`.
The evidence ledger binds their material inputs, outputs and failed prelaunch
record. This qualifies the finite workflow and ordering behavior. Subsequent two-sweep
zonal, complete Hadamard, 221-coordinate controller-modal and 64-mode spatial
runs also completed through this entry point. Their finite prediction, energy
and timing results are in [method measurements](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/CALIBRATION_METHOD_VALIDATION.md).
Candidate completion does not select a new method or inverse; fresh common
validation and a locked test remain necessary for that decision.

## Optical branch calibration and generated selection

The instrument repository’s `tools/calibrate-optical.jl` consumes built
applications. The shared `OpticalCalibration` module runs the offline campaign
against the declared recipe and uses RTC’s graph and export APIs. By default,
`configuration="calibration/materialize.yaml"` selects its `graphs` mapping of
branch names to retained authored templates; `graphs=...` can select that mapping
explicitly. After offline measurement, the shared tool resolves those templates
using actual measured masks, native sensor schemas and cold RTC dimensions. It
checks R/P shapes and prepares each published graph with its real typed FITS
parameters before publishing the index. Existing callers may still supply both
`concrete_graphs` and `contexts` NamedTuples through the module API.
AdaptiveOpticsCalibration supplies reconstruction and diagnostics. The callback
path uses the HIL pupil packer and packet `[quantity,y,x]` planes for the
external optical input. A direct GPI `[x,y]` copy is not equivalent.

The first optical build needs no controller calibration. Use an ordinary
`optical-calibration` application mode containing only the external-pupil source
owner and sensor contracts, with no controller graphs or FITS bindings. Its RTC
configuration retains the future controller dimensions and omits `calibration`
until selection. The default controller mode adds the controller declarations;
it rejects missing calibration rather than substituting zero R/P arrays.
Mode-selected runtime YAML is compiled after application composition. The
shared API accepts an explicit Host, AMDGPU or CUDA target. Offline measurement
runs without installing or starting a session. CPU graphs stream. Accelerator
mirror and optical F/U graphs require captured execution. Command
and pupil uploads and output readback use each graph's retained device context.
The chopped measurement frontend remains the authored CPU graph. The separate
upstream reference acquisition retains its existing target restrictions;
`host-expectation` still requires an explicit Host target.

Publication emits one standard bundle per branch and a `calibration.yaml` index.
The index hashes each branch result and the common command projection P, physical
to modal inverse Q, and optional upstream reconstructed-reference response C.
Each branch measures the full shared mode response before applying its authority.
A deployable result passes rank, derivative, reconstruction and held-out gates,
plus the native UInt16 upstream reference checks when selected. Diagnostic
results retain `diagnostic: true`, `deployable: false`; optical acceptance alone
does not produce a deployable matched-feedback calibration. Camera, ADC and
simulator effective settings are part of the selected C provenance. Changing
brightness, readout settings, frontend nodes or their FITS bindings requires
matching calibration. Neither a relaxed gate nor a diagnostic dither is an
implicit production selection.

When the optical source declares detector `observations`, optical calibration uses
that same external-pupil exposure owner and response graph. Held probes reset the
owner, integrate complete exposures and collect the actual F/U detector frames
before the authored measurement prefix. Detector photon/readout noise must be
disabled, with zero dark/glow rates; calibration does not silently change the
selected response. The scale, exposure, quantum efficiency and other deterministic
response settings remain part of the optical prescription identity. The retained
`relative-intensity-optical` recipe kind names this calibration method; declared
camera observations supply detector frames to it. Branch reports retain the
measurement units and frame schema, and the existing FITS writer records those
units on reference images, F/U differences and measured matrices.

A centroid branch selects `measurements: {llowfs: {kind: center-of-gravity}}`.
Its two measurements fit only its owned modes; every other mode is still probed
to measure cross-talk. Pupil tip/tilt orthogonality does not imply zero centroid
response to those other modes.

The explicit recipe option `measurement_nulling: [llowfs]` removes that branch's
measured linear response from unowned command modes. The initial implementation
supports one declared centroid branch. With normalized command projection P,
owned columns O and unowned columns U, it constructs:

```text
C = D_O⁺ D_U
P′_U = P_U − P_O C
```

Here D has units px/m OPD, C is dimensionless, and ⁺ is the AOC TSVD inverse
using the recipe cutoff. D_O must retain full row rank. Each proposed command
column is rescaled to unit maximum absolute value before the native-command
normalization probe is applied again. Calibration then remeasures pupil RMS,
full/half push-pull responses and held-out mixtures with the unchanged gates.
A rejected initial candidate supplies measurements, never accepted evidence.

When `tip_tilt: true` is also selected, measured pupil tip/tilt removal occurs
first and measurement nulling occurs second. The final unowned modes include
compensating owned components; they are not claimed to remain pure pupil
TT-orthogonal Fourier modes. Provenance retains the original basis order and
pupil removal, the candidate identity, D, C, units, column scales and final
normalization order. Omitting `measurement_nulling` preserves the original basis.

For a chopped branch, the bounded recipe selects
`measurements: {scc: {kind: chopped-pixel-residual}}`; its branch names must
exactly match the built source's `plant.chopping`. The initial supported frontend
is the retained authored pixel selection, finite-pixel validity, strict-identity
F/U pair and `scc-pixel-residual-f32` prefix with a full-image mask. Calibration
passes each static fringed/unfringed image pair through that exact prefix for
push/pull probes and held-out mixtures. Signed residuals are admitted only for
explicitly selected branches; ordinary intensity observations stay nonnegative.

The new bundle contains a real `scc-reference-difference.fits` parameter from
the flat fringed-minus-unfringed images, both flat images and their difference as
diagnostics, and a freshly measured SCC reconstructor. The frontend subtracts
that difference before reconstruction, so its modal reference is zero. Exact
frontend, source chopping and flat-difference identities enter calibration
provenance; typed FITS byte hashes remain in the standard result. Publication
rejects a different measurement prefix. Materialization and feedback preparation
reject an ordinary intensity bundle for chopped execution, including a changed
alternate graph or trigger polarity. The prior SCC calibration cannot transfer.

These probes qualify static matched F/U measurements. Rolling acquisition uses
adjacent alternating complete exposures after priming, preserving the declared
10 ms camera exposure; it does not assume that an exposure used the last issued
remote command. No phase-command feedforward, carrier/FIR/ROI choice, pipelined
closed-loop stability or noisy simultaneous-loop acceptance follows from the
static calibration tests.

An upstream optical reference takes its simulation and mirror from the optical
recipe. Its `upstream_reference` section declares the raw and residual
endpoints, probe amplitudes and derivative tolerance. The lower-level Julia
entry point requires the same inputs.

The optional `host-expectation` method estimates the mean residual of the
executed stochastic detector and frozen frontend. CAL2 declares the following
settings.

```yaml
upstream_reference:
  method: host-expectation
  raw_endpoint: pixel-calibration:raw
  residual_endpoint: reconstruction:reconstructed
  poke_amplitudes_m: [5.0e-9]
  derivative_tolerance: 0.05
  samples: 512
  rounding_samples: 128
  training_seed: 200002
  validation_seed: 400002
```

This method requires one explicit probe amplitude and a Host reference plant;
the optical consumer may use a separate CPU or AMDGPU target. Feedback
preparation rejects a non-CPU upstream producer for this calibration. The
default `held-frame` method retains its deterministic, twice-settled exposure
measurement and does not accept these sampling controls.

AOS `Detectors.emccd_mean` supplies expected output charge, including the
clipped-Gaussian multiplication model's positive mean shift. Actual native
UInt16 exposures supply the previous-frame normalization gain `g(S)`. An exact
linear affine raw flux `T` gives the control variate
`E[g(S)] = E[g(S) + (T − E[T]) / E[T]²]`. Independent temporal exposures imply
`E[z_current * g(S_previous)] = E[z_current] * E[g(S_previous)]`; a ratio of
means would change that expectation. Frozen R follows this linear expectation.
Expected arrays are internal statistics; camera and frontend transport remain
UInt16 with the original cold background, ADC and noise law.

The current arithmetic envelope admits only Float32, unsaturated linear EMCCD
acquisition with clipped-Gaussian multiplication, gain 5000, conditional factor
in `(0,1]`, read noise 678–679 electrons, nearest-even ADC scale 1/64 and bias
1024 with rails 0:16383, and per-pixel effective Poisson mean at most eight.
Actual sensor, ADC, direct photon/detector/ADC links, HIL frame output, and
constant pupil-rectangle flat/background assumptions are checked; unsupported
configurations reject rather than changing camera settings.

The gate combines independent training/held-out batch uncertainty, conditional
detector and pixel-calibration arithmetic envelopes, and paired native Float32
frontend versus Float64 linear-reference measurements. Every positive and
negative h/h2 training probe participates in the frontend check. The reported
three-vector-standard-error bounds are estimates under the declared ideal
independent Poisson/Gaussian simulation law represented by the Host PRNG. They
are neither deterministic support bounds nor finite-PRNG or hardware
certificates. Reports retain seeds, sample counts, observed flux/clipping,
individual error terms and positive-denominator checks. Acceptance covers the
listed finite mixtures with the upstream controller held; application,
simultaneous-loop and timing acceptance remain separate.

`InstrumentExport.materialize_calibration(source, built, accepted_bundle;
graphs, provenance, prefix, destination="generated/calibration",
rtc_configuration="rtc/configuration.yaml",
simulation_configuration="simulation.conf", recipe="calibration/optical.yaml",
zero_command="physical-offset-zero.fits")` selects those accepted bundles in
an authored instrument source. All validation precedes publication. It checks the
sealed built input, recipe/source/provenance hashes, branch acceptance and shared
identities, then verifies that the context reproduces each authored graph.
The only permitted graph difference is appended named exports of existing
`node:port` outputs. Original exports remain an exact ordered prefix; all other
decoded fields and scalar types remain exact. The existing owner compiler checks
added names, endpoints and formats. Nodes, links, inputs, parameters, execution
settings and optical/recipe/provenance hash checks retain their strict checks.

The generated selection records `graph_exports` with the frozen
`calibrated_graph_sha256`, `authored_graph_sha256` and `added_outputs`. Ordinary
builds using that optical selection recheck the frozen bundle hashes and the
same graph rule, including selections written before this metadata existed.
They generate a separate `graph-exports.yaml` receipt with the calibrated and
`executed_graph_sha256` hashes and added exports. Frozen bundle files and the
authored selection remain untouched. The declared graph paths must exactly match
the selected branches; missing or extra graphs reject.

These checks preserve calibration provenance, not application or timing
qualification. Added native outputs require real consumers and can change
buffer admission, copying cost and accelerator layouts. `application_accepted`
remains false; validate command equality and delivery separately. The cold
compiler/numerical check is `test/calibrated_graph_exports.jl` in an environment
with FilterGraphAlgorithms, FilterGraphs and FilterGraphPipeWire.
The generated destination must be fresh. Standard branch bundles are copied
unchanged; a shared context, exact-zero Float32 physical command and selection
receipt are generated there. A generated `rtc.yaml` selects the context and
accepted identity, rebasing its physical-instrument reference to that directory;
the receipt binds this configuration's path and hash. The controller mode selects
it through its ordinary `application.configuration` override. The authored RTC
configuration and optical recipe remain byte-for-byte unchanged. Generated
bundles, configurations, contexts, FITS headers and recorded hashes are
never edited by hand.

A selected numerical result still has `application_accepted: false`. Rebuild the
application from that source with a named profile and explicit host declaration,
then use [feedback preparation](JULIA_DEPLOYMENT_USAGE.md#sealed-composition-and-feedback-preparation).
Native cohort, simultaneous-loop and failure acceptance follow separately.

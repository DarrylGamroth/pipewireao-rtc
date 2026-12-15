# Modal calibration and CPU graph checks, 2026-12-14

The original results below refer to the RTC sources through `4d650c42`.
The controller and tests moved to `adaptive-optics-simulations`. See
[graph bundle export](../CALIBRATION_METHOD_USAGE.md#export-a-calibrated-graph)
for the current RTC interface.
It does not change the external HEART contract.

## Scope

| Source | Starting revision | Working state |
| --- | --- | --- |
| PipeWireAORTC | `2d5a2c12dc7fe2ccc1e54e4f105e50b941c9bf12` | `main` with 13 unrelated edits to development configurations, workspace, sustained HIL notes, endpoint and private-core fixtures |
| AdaptiveOpticsCalibration | `34aa8d3f53c986b487c71bd73f78e815f5e99746` | Clean public package checkout on `main` |

Both changes were prepared on `codex/modal-control-20261214` in separate
`rtc` and `aoc` worktrees under the task directory
`01a275d3-b493-7c90-ba5a-933154319f9d`. Tests used the clean starting
trees plus this work. The companion numerical commit is
`e91eefd53bb0e003049816ba11e5d68e8b4a31f4`. No package was published.

The local Juliaup database selected Julia 1.13.5 stable. Both packages
exclude Julia 1.10.14 LTS. The CPU selector used FilterGraphAlgorithms
0.13.14, FilterGraphs 0.11.9 and FilterGraphPipeWire 0.5.23 with one
OpenBLAS thread. The tests used no accelerator.

## Evidence

- The RTC core suite passed 16,218 checks with `TMPDIR=/var/tmp` and
  `Pkg.test(; allow_reresolve=false)`. A sandboxed run timed out at private
  core startup. An earlier unsandboxed attempt ended on SIGTERM without an
  assertion failure. The completed run preserved the original deadlines.
  The configuration store test deliberately removes a loose Git object to
  verify retrieval failure, producing a Git diagnostic.
- AdaptiveOpticsCalibration passed 4,142 checks with `Pkg.test()` including Aqua, public
  documentation, CPU kernels and ambiguity checks. The first run identified
  two new allocating plan families missing from the interface inventory.
  Both are now explicit. The 52 focused checks include independent nuisance
  regression with correlated noise in Float32 and Float64, masked rows,
  unsuppressed calibration, deficient bases and an unobservable fit.
- With the original registered CPU packages the 316 graph checks and 19
  existing calibration projection checks passed. That environment explicitly
  skips the companion numerical round trip. Its private socket needs an
  environment that permits Unix socket binding.
- The new modal selector passed 330 checks at default optimization with
  `--compiled-modules=existing --threads=3,0`. The common-rate unit-response
  plant includes one sample of delay and simultaneous spurious LGS tilt,
  natural guide star correction and focus. After 80 updates the four-coordinate
  residual norm was below 2 × 10⁻⁶ in synthetic units. Separate checks used
  alternating LGS focus and constant SFS focus, independent poles, slew and
  all three stage allocation policies.
- The warmed exclusive graph measured zero Julia heap bytes per tested call
  with preallocated inputs and outputs at default optimization. At `-O0`
  it allocated 512 bytes and failed the zero-allocation assertion. The other
  329 checks passed there. There is no latency or deployment qualification.
- A zero-mean three-actuator demand [2, 2, −4] clipped to [2, 2, −2].
  The post-limit monitor reported the expected 2/3 mode amplitude within
  10⁻⁶. A failed frame left caller outputs unchanged. The reset test clears
  state before further use. Node commits need not be atomic across branches.
- The integrity checks reject changed FITS bytes and a stale monitor even
  with a regenerated file hash. The standalone YAML and Julia example ran
  from a fresh directory. GPU-disabled Chromium loaded the local HTML,
  selected all six matrices and returned the expected row and column values.
  WFS images and slopes in this example are supplied snapshots.
- A second synthetic report used 32 subapertures, 25 Gaussian derivative
  response columns, unequal fluxes and a common tilt pair. The 64 × 25
  interaction matrix had both signs and the fit retained 24 directions at
  a relative cutoff of 0.02. The reloaded graph published all five outputs.
  This is an array check with artificial geometry.
- The independent design review checked the reduced weighted solve and
  identified saturation leakage, the standard slope interface, paired maps
  and the dense image size boundary. The CPU implementation now monitors
  the final demand, uses the standard Shack–Hartmann reconstructor, validates
  derived cold bindings on reload and checks dense image extents before fitting.
  Independent raw parameter edits and slow residual reuse remain outside the
  verified contract.

## Cascaded biquads

The follow-up started from RTC `7d08bd14661e6f8241026132221a3180b37a098b`
on local `main` with the same 13 unrelated edits. It used the clean
`biquad-check/rtc` worktree on `codex/modal-biquads-20261214` and the same
companion revision and CPU package versions listed above. The `modal`
selector passed 376 checks on Julia 1.13.5 at default optimization with
`--compiled-modules=existing --threads=3,0`. CUDA was absent from the
loaded modules after the run.

The original graph builder rejected a two-section `biquads` mapping as
invalid modal filter fields. With the focus example in `tools/modal_control/README.md`
in the synthetic recipe, the same call prepared a 5 × 2 × 3 removal bank.
Reading the YAML through `bounded_yaml` produced section counts of 2 for
removal, 2 for the low-order input and 1 for the corrector split.

The instrument tests in `test/modal_control.jl` compare the first six impulse
samples against the expansion of the fourth-order transfer function and
check the complementary output, identity padding, state reset and FITS
reload. Invalid lists and poles that round to the unit circle in Float32
fail during graph construction. The warmed two-section graph allocated
zero Julia heap bytes in the tested call at default optimization.

## Standard graph export

The follow-up started at `bd6160f4bc8778ad074dad9f5f06db2511a04ab0` on
local `main` with the original 13 unrelated changes. It reused the dedicated
`codex/modal-biquads-20261214` worktree. The CPU tests used Julia 1.13.5,
the same graph packages and the same local numerical revision as above.

The instrument declaration at that revision
selects a bounded YAML policy and one result digest. Preparation checks the
source graph, prescription, command count, policy and graph rate. The test
used a 1 kHz controller, accepted an equivalent 2000/2 session rate and
rejected a 500 Hz session and a 50 Hz graph override. It loaded the exported
FITS bindings through the ordinary controller API and recovered the expected
first focus sample, 9/1024, along with the complementary DM contribution.

Independent review identified the loss of FITS digests between export and
loading, the absence of independent source and cadence checks, and the risk
of skipping consistency checks on legacy results with missing labels. A
same-shape monitor replacement now fails during FITS snapshot verification.
An individual parameter override, mismatched prescription, stale diagnostics
and a missing method all fail. Original single-section and generic graph
cases remain in the regression suites.

The original CPU modal selector passed
408 checks. The [registered graph-owner selector](../../test/graph/README.md)
passed 122. Neither loaded the simulator or accelerator packages. Calibration
projection and calibrated graph export passed 79 checks. The graph-owner
and calibration-bundle files passed 229 checks in a fresh process. An
earlier core process had loaded the old binding parser before the new tests
were added and rejected the new `sha256` field in two assertions. The full
rerun with the final sources passed all 676 test sets with `TMPDIR=/var/tmp`
and `Pkg.test(; allow_reresolve=false)`, including the 31 FITS graph contract
checks and 46 calibration bundle integrity checks.

## Graph ownership

The move started on `main` at PipeWireAORTC
`4d650c42cb53792eb039d083beb9d5351b330a66` with 13 unrelated worktree edits,
and adaptive-optics-simulations `3e36e2ff76e769e8b222b9cccb876d666fcd3437`
with 18 unrelated staged changes and two untracked Copper files. Separate
`graph-ownership/rtc` and `graph-ownership/instruments` worktrees used
`codex/graph-ownership-20261214` in their respective repositories. The
Julia versions and CPU dependencies above stayed the same.

The instrument's `tools/modal_control` defines the graph, validates derived
bindings and calls the calibration package. RTC checks generic hashes, typed
bindings and rates. Export requires an instrument validator to explicitly
accept the verified snapshots. The declaration key is now `calibration-bundle`.
The existing public low-pass coefficient helper remains available for
existing calibration clients. No instrument mode or frozen calibration changed.

- The full RTC core run passed all 676 test sets, including all 50
  calibration-bundle integrity checks, with Julia 1.13.5,
  `TMPDIR=/var/tmp` and `Pkg.test(; allow_reresolve=false)`. The missing
  Git object diagnostic came from the configuration store retrieval test.
- The Julia graph-owner, calibration projection and calibrated export tests
  passed 207 checks including the accelerator import check. The test used
  an isolated CPU science environment with the local RTC and calibration
  revisions. The documented example produced the expected complementary
  focus sample and both HTML reports. An ordinary REVOLT Copper managed
  profile exported offline with its example CPU host.
- The instrument repository's `test/modal_control.jl` and
  `test/application_tools.jl` passed 462 checks together, including an
  explicit check for accelerator imports. An absent validator, a false or
  missing acceptance result, a changed policy and an inconsistent monitor
  all failed admission. The fit tests require the projected reconstruction
  revision. `tools/format.jl --check` and 58 formatting tests passed.
- In an isolated copy of filtergraph-rs `v0.3.4` (`c29246f6`),
  `cargo test --offline --locked -p filtergraph-algorithms --no-default-features`
  passed 680 tests. The tag has two unused `num_traits::Float` imports in
  array statistics and corrector allocation. A temporary integration test
  deserialized and prepared all 17 node configurations across six labels
  from a Julia-generated graph with two-section residual sharing. This
  checked configuration compatibility only. Rust FGN link execution, live
  properties and numerical equivalence of the complete graph remain untested.

## Validation boundary

The input vectors are aligned on the same clock. These tests do not establish
a multirate SFS handoff, closed-loop optical stability, actuator response,
calibration drift, physical registration, timing or hardware performance.
A deployed profile needs independent held-out measurements and its own
cadence and saturation qualification. Existing profiles keep their previous
controllers and allocation policies.

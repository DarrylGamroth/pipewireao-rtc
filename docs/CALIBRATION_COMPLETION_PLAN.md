# Calibration completion plan

Selected historical excerpts. The [original record](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/CALIBRATION_COMPLETION_PLAN.md) preserves the full context and the original scope of each measurement.

## Question and scope

Starting RTC revision: `6f57ea48b2620fe13b9d09a08a02ee4aeca755ce`.
Worktree: `pipewireao-rtc-calibration-completion`, branch
`work/calibration-completion-20261003`. At plan creation, the canonical RTC
checkout was clean and the AOS checkout had unrelated changes to preserve. Each acquisition
seals its actual copied sources, detector settings, graph arrays and binaries;
repository revision alone is not sufficient provenance.

## Five steps and existing evidence

| Step | Existing evidence | Remaining work |
| --- | --- | --- |
| 1. Flat illumination and probe characterization | Classic noisy ADC and amplitude study; Copper 10× screen inadequate, 100× matching-reference screen has measurable repeated response without saturation | Retain these provisional detector limits in subsequent scientific claims |
| 2. Repeated interaction matrices | Classic full zonal/Hadamard and modal acquisitions; six Copper captures per FGN/JFG engine complete with matched matrices byte identical; all six native Copper captures pass acquisition, public shutdown and candidate reduction | Preserve paired-source and method-cost evidence |
| 3. Method comparison and held-out prediction | Classic selected 206-mode Hadamard inverse; Copper FGN/JFG independently selected 248-mode Hadamard inverses; locked and spatial forward validation passed; native grid, selection, locked and partial-span spatial utility independently reproduced; CUDA-derived inverse passes actual paired AMD directional transfer | Retain partial-span and probe-energy accounting |

Reuse the completed Classic evidence in `CALIBRATION_METHOD_SELECTION.md`;
do not rerun a full acquisition merely to replace its historical orchestration
language. Qualify the maintained Julia entrypoints with bounded checks.

## Frozen first Copper experiment

Compare the prior magnitude 5.752574989159953 pilot with a magnitude
3.252574989159953 lamp (10× incident flux). Acquire a matching dark/training/
independent-reference candidate first. Preserve exposure, gain, noise, background
estimation, geometry and settling policy. Use actuator 139, physical probes
±0.04 µm OPD, eight accepted exposures per signed batch, two opposing sign
orders, null brackets, a fresh detector seed, and one completed discarded
exposure after each adoption. Freeze exact recipe files before starting.

The current detector fixture has gain 1 and excess-noise factor 1. It is a
provisional noisy unity-gain EMCCD model, not a qualification of the DU860
settings discussed with the user. Report this distinction with the result.

No scientific acceptance is inferred merely from brighter illumination or
FGN/JFG byte equality. Record signal size, repeated derivative disagreement,
null-response variability, ADC saturation, normalization intensity and
first/later exposure behavior. The result determines the cheapest next
discriminating experiment; retain failed screens and source identities.

## Acceptance and decision rules

Before a full method cohort, freeze its recipes, actuator basis, units,
measurement order, null/settling policy, estimator, validation directions,
locked test directions and selection rule. Separate training, selection and
locked-test data. There is no supplied instrument accuracy threshold.
Finite-corpus utility requires finite predictions and improvement over the
zero-response/zero-command baseline in both signed repeats and declared nonzero
direction groups. Null directions are separately reported bias/noise diagnostics:
the exact zero-command predictor has zero loss for a true null. Report both raw
and baseline-projected forward errors and the removed sensitivity. The new seed
and measured reference also differ from the old pilot, so the brightness screen
is a discriminator rather than a causal flux-only estimate.
Do not claim population uncertainty from two repeats or
independent exposures when normalization introduces correlation.

Keep the 253 Copper wire coordinates. Source inspection of a recorded base
found three exactly unactuated controller coordinates; verify the selected
base bytes and actual rank before composition. Never assume selector maps are
transposes or that a physical prefix is the controller coordinate system.
For absolute four-pupil measurements, test the candidate inverse on actual
flat-lamp outputs: offline signed differences alone do not establish unbiased
deployed correction. Any baseline-rejection or centering policy must also be
implemented in each qualified deployed path and exposed in provenance.

Report acquisition, startup, estimation and shutdown time separately, along
with exposure count and command energy. A partial spatial sine basis is
qualified only over its measured span; compare full inverses only on supported
coordinates. Completion-driven model time and wall-clock frame rate are
different quantities. GPU availability/preparation, calibration, correction
and cadence are separate gates. No fallback qualifies an unavailable backend.

## Normal correction ADC policy alignment

This decision follows the failed first complete native Copper correction
window; it is not a retrospective pass. That window reaches the 14-bit ADC
rail in two pixels, at exposures 21 and 26. Independent retained-payload checks
find the same two rail locations in both reset batches of the prior FGN CUDA,
JFG CUDA and FGN AMD correction runs. Native phase handling and zero restoration
complete, but the native owner rejects the window using a stricter zero-rail
rule than the original normal-correction verifier.

For a fresh normal-correction run, use the original common acceptance rule:
every encoded ADC value must be within the declared detector range; exact ADC,
command association, direct truth and zero-command replay must pass; correction
must improve over zero in each declared finite window; and the independent
physical DM witness must exclude limiting. Count and retain every saturated
pixel and affected exposure, including initialization. Independently recompute
these diagnostics from retained detector payloads and reject inconsistent
reports. Do not omit saturated samples, refit the inverse, change illumination,
tune gains or select different evaluation windows.

The new native source and contract must seal this policy explicitly and pass a
fresh two-window/reset/restoration/shutdown/replay run. Preserve the failed
window and its false lifecycle gates. This qualifies correction with the
declared quantized detector model, not unsaturated operation or instrument
headroom. Held calibration/reference/probe captures retain their predeclared
zero-rail admission rule; no measured matrix or prior selection is changed.

## Classic normal subaperture-status policy

This decision follows the failed native Classic package4 first exchange and
applies only to a fresh normal-correction run. It is not a retrospective pass.
The retained first response has 182 eligible valid subapertures and two with
state 0 because their measured fluxes, 947.1875 and 989, are below the unchanged
1,000 threshold. All four permanently inactive regions have state −1 and zero
slopes. These are normal dynamic dropouts, not zero-lag initialization.

A fresh Classic normal fixture must bind an explicit per-subaperture policy:
validate every native state against the sealed flux thresholds and permanent
mask; reject inconsistent classifications or nonfinite payloads; retain raw
slopes, validity states and all detector samples; and report dropout exposure
and subaperture counts. Do not relabel affected frames as fully valid. Native
masking, FGN/JFG algorithms, inverse, illumination, detector, coefficients and
evaluation windows remain unchanged. Exact ADC/command/direct-truth replay,
positive correction utility in every declared window, no DM limiting, reset,
zero restoration and public cleanup remain mandatory gates.

Held calibration and reference acquisition still require valid eligible probe
responses. Copper's first zero-lag initialization rule is unchanged. Preserve
the original failed Classic package4, source snapshot, raw records and false
gates. Observed dropout counts establish neither instrument tolerance nor
physical-loop qualification. Independent finding CCR-034 records this
post-observation policy correction and its engineering basis.

## Progress

These entries preserve the sequence of decisions and failed attempts. The table
above and [current evidence](CALIBRATION_COMPLETION_VALIDATION.md) state the
completed and remaining gates.

## Copper cohort and selection policy

The frozen first full cohort uses zonal seeds 531/532 and Hadamard seeds
533/534, the independently measured 100× lamp background/reference, and one
discarded exposure after each adoption. Retain noisy 14-bit acquisition. The
complete Hadamard cycle has 512 patterns, 1,024 signed batches; zonal has 554.
With the selected amplitudes and equal N=16, Hadamard spends 32× the signed
command energy of zonal. Report this cost alongside acquisition/estimation
time and uncertainty diagnostics rather than attributing any difference to
method alone. A separately measured 64-direction spatial sine/cosine basis
will be scored only over its measured span.

Use the exact command map B and orthonormal actuated physical basis U from its
thin SVD. Fit the paired mean D̄ = (D₁ + D₂)/2, with projected response Q D̄ U,
using public AOC TSVD and publish
R = W K Q, B W = U, as described in the independent review. Fit projection
before inversion and preserve exactly zero wire rows. Compare empirical cutoff
multipliers 1, 2 and 4 applied to δ = ½‖Q(D₁ − D₂)U‖₂.
This is an empirical repeat/order scale, not a confidence
interval. Candidate construction must reject zero-rank or nonfinite inverses;
do not retune this grid after validation.

Fresh validation uses physical-basis columns 20, 60, 120, 200 and four mixed
directions from fixed RNG seed 1051; normalize physical peak to 0.04 µm OPD.
Use 64 accepted exposures per signed batch, detector seeds 551/552 and opposing
chronology. The locked test uses different columns 35, 85, 155, 230 and mixed
directions from seed 1052, detector seeds 553/554, with the same declared
amplitude/averaging. Freeze exact represented Float32 figures and direction
metadata before admission; input basis signs/arrays are recorded, not inferred
again from a later SVD.

The primary loss uses the packed inverse on absolute N=64 batch means:
Σ±‖B R y± − (±q)‖₂², where q is the represented Float32 physical probe.
An eligible candidate must improve this pooled physical command squared error over
the zero-command predictor in each nonzero direction group and both repeated
validation acquisitions. Signed-difference inverse loss is a separate diagnostic
and does not control eligibility or ranking. Disclose fresh flat-lamp bias, raw and projected forward error,
projection loss, optical rank and clipping. Choose the lowest worst-repeat
physical squared error; ties prefer the larger cutoff then lexical family.
Freeze the selected packed bytes before the selected-only locked test. A failed
locked or correction gate remains failed and does not trigger new tuning.
The existing controller gains, poles, anti-windup and physical limits remain
fixed for correction checks.

### Estimation and correction polarity

The exact basis and Float32 validation, locked-test and 64 spatial sine/cosine
figures are frozen in `~/.cache/rtc-calibration-completion-20261003/frozen-directions/`.
Spatial acquisition uses 0.04 µm peak, N=16 and detector seeds 535/536;
geometry comes from the copied plant's public `actuator_coordinates` in its
277-element physical order. The manifest seals the actual prepared plans,
recipes, map basis and preparation source. Averaged-input selection does not
establish per-exposure noise or closed-loop utility; correction is an
independent deployed gate.

- JFG normal Copper CUDA correction completed two 256-frame public stop/reset/restart batches, with exact within-engine reset payloads and live truth. Actual CUDA replay verifies every ADC pixel, the direct OPD witness and the zero-command baseline. Residual/atmosphere variance ratios are 0.71547328 (frames 17–128) and 0.64897240 (129–256), close to FGN's 0.71547319/0.64897217. Peak command is 0.15338977 µm OPD, with no components at the limit. Requested-minus-demanded clipping feedback is not recorded by this diagnostic; clipping correctness remains covered by the separate earlier algorithm tests. This is finite simulated correction, not wall-clock cadence or instrument qualification. Evidence: `jfg-correction-cuda-v2-evidence.lifecycle.json` and `jfg-correction-cuda-v2-batch1-analysis.json` under the sealed experiment cache.

- Fresh explicitly deferred native N2 calibration passed plan, public shutdown
  and independent reduction: seven exposures, four accepted responses, final
  stopped/unadmitted state and no error. Both later flat references passed
  34 exposures with 32 accepted responses and no rails; the native reference
  was frozen before training. Both native zonal runs now pass all three gates,
  each with 9,419 exposures, 8,864 accepted frames, 555 native DM records and a
  3,600×277 unaccepted candidate. Seeds are 531/532; ADC maxima 4,636/4,611,
  no rails. Each first initialization exposure is invalid and excluded from
  accepted responses. Acquisition takes 153.24/152.98 seconds, startup
  86.42/86.73, evidence revalidation/reduction 24.75/24.54 and driver total
  316.27/316.19. The selected existing compiled native binary is unchanged;
  explicitly deferred ingress does not resolve ordinary streaming CCR-017.
  Native Hadamard acquisition is ongoing at this checkpoint; neither a completed
  Hadamard pair nor native selection/correction is inferred. Native Classic
  scientific coverage remains separate from its functional bridge.
- Both AMD transfer acquisitions completed 1,041 exposures, zero ADC rails or
  invalid frames and all lifecycle gates. Initial cold report serialization
  failed on nested JSON3 Symbol keys. The separately reviewed v2 route calls the
  exact frozen scoring function with semantic metadata normalization; the same
  actual result now serializes and verifies. Sparse/mixed groups pass both
  repeats: SSE 0.02336354/0.02334527 versus zero 0.68178564. The CUDA-derived
  inverse then passes two normal dynamic 256-frame AMD reset batches and the
  retained batch-1 HIP replay: exact ADC/live OPD/zero baseline, ratios
  0.71547259/0.64897138 in windows 17:128/129:256, peak 0.15338704 µm OPD and
  no components at the limit. Matched transfer seeds are not independent noise
  corpora, and no full AMD inverse was refitted. Original sources, captures and
  serialization failure log remain retained.
- Classic FGN/JFG CUDA each pass two 256-frame reset batches, public shutdown
  and both actual CUDA replays. FGN window ratios are 0.04427237/0.03436843;
  JFG 0.04428807/0.03435182. Both have exact ADC/live OPD/zero baseline,
  maximum ADC 449 under the actual 12-bit rail, peak command about 0.378959 µm
  OPD and no components at the limit. The selected 206-mode CPU inverse,
  CPU-derived simulated offsets, maps, gain −0.3/pole 0.99/anti-windup 0.99
  remain unchanged. This is backend correction evidence, not new full GPU
  matrix fitting; Classic AMD cases remain pending.
- Final SDK integration initially failed because the isolated export test fixture omitted the new CalibrationCampaign dependency. A one-line include-order correction passes the same 71 export assertions; the full portable SDK rerun passes 820 assertions. Frozen acquisition packages are unaffected.

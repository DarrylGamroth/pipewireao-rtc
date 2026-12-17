# GPI2 mirror calibration and registration audit — 2026-10-26

Selected historical excerpts. The [original record](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/validation/gpi-closed-loop-20261024/mirror-calibration-20261026/README.md) preserves the full context and the original scope of each measurement.

## Findings and disposition

| ID | Evidence and conclusion | Disposition |
| --- | --- | --- |
| GPMC-03 | The tweeter calibration has five equal-voltage channels whose driver phase range is forced to zero, plus two other exceptional channels. | Preserve per-actuator limits in any future import; do not infer present physical health or replace all limits with one number. |
| GPMC-04 | Command crop position is recoverable, but current optical pupil registration and controlled/extrapolated masks are not established by the command maps or screenshot. | Preserve provisional registration pending an optical calibration/pupil prescription. |

## Calibration equations and arithmetic

| Device | File equation | Derived endpoint range |
| --- | --- | --- |
| Woofer, all 97 | μ = 0 − 0.01V, with V ∈ [−340, 340] | μ ∈ [−3.4, 3.4]; positive μ requires negative V |
| Tweeter, 2,297 channels | μ ≈ −1.07000005 + 0.00005350000356V², V ∈ [0, 200] | μ ≈ [−1.07, 1.07] |
| TT, both axes | θ = 182V, V ∈ [−10, 10] | θ ∈ [−1,820, 1,820] mas |

The tweeter startup overrides polynomial evaluation for equal voltage endpoints,
giving zero phase range to zero-based command indices 323, 385, 1030, 1577 and
1932. Index 879 has 75–95 V and about −0.08595…+0.09669 phase-µm; index 1656
has about −0.47…+1.67 phase-µm. These indices describe the checked-in command
calibration, not an independently verified current bad-actuator map.

Woofer initialization inverts the linear relationship, despite the file's
`PhaseToVoltsCoeff` name. Its third coefficient is loaded but unused. The
negative slope reverses the meanings of endpoints named `MinMicrons` and
`MaxMicrons`; sorting the physical interval is necessary when reporting it.
Tweeter startup builds an inverse LUT. Its endpoint index scaling uses N−1
while table phase steps use N (N=16,192); the CPU endpoint calculation here is
not a bit-exact emulation of that LUT or its C Float32 arithmetic.

## Effective limits, slew and feedback boundaries

Controller TT clipping is separately set to ±1.0 without a local unit annotation.
Driver endpoint values therefore are not equivalent to configured controller
limits. The conversion routines do not themselves supply phase-domain
anti-windup feedback. Tweeter writing returns before hardware transfer when its
conversion reports clipping, so its behavior must not be summarized as always
applying a saturated command.

The current simulator stage bound is ±1 µm for coefficient a of OPD=a·x, where
x is normalized by pupil radius R=7.77/2 m. Thus its equivalent sky deflection
is θ=a/R, or ±53.09 mas. **Only if** the driver's ±1,820 mas denotes sky angle,
the corresponding coefficient would be ±34.28 µm OPD. This conditional
comparison neither authorizes that bound nor demonstrates the cause of current
woofer/tweeter clipping. Mechanical stage angle requires an optical mapping.

## Pupil registration

The current instrument uses 10 actuator pitches across the woofer pupil diameter
and 43 across the tweeter diameter. A count of actuator centres across a pupil
is not identical to the number of pitches. The
[original-GPI paper's](https://soul.arcetri.inaf.it/proceedings/fulltext_16014.pdf) roughly
nine woofer actuators across the illuminated pupil and older 69-active path
warrant checking the woofer registration, but do not establish a new GPI2 pitch
from the 97-channel display alone. Neither manufacturer useful aperture nor
the number of command cells uniquely supplies the illuminated footprint.

## Verification and remaining evidence

`check-calibration.jl` passes **100/100 CPU arithmetic/data checks** with Julia
1.13.2: CSV shape/finiteness, matching device/template values, polynomial
endpoints, special channels, map label coverage/multiplicity, crop arithmetic,
slew conversion and the conditional stage conversion. `result.json` records
source hashes and unresolved conventions; `check.log` records the result.
Independent source/arithmetic review found no numerical error within this
scope. It emphasized that command addressing does not prove optical registration.

Reproduce without a core, simulator or GPU:

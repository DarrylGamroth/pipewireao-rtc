# Independent source and arithmetic assessment

Selected historical excerpts. The [original record](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/validation/gpi-closed-loop-20261024/mirror-calibration-20261026/REVIEW.md) preserves the full context and the original scope of each measurement.

The assessment confirmed the woofer linear inverse and negative slope, tweeter
polynomial endpoints and equal-voltage zero-range override, TT linear conversion,
and 1,948/81.919 × 0.01 = 0.23779587 phase-µm per driver call. It found no
incorrect arithmetic under the stated Float64 checked-in-data scope. This is
not bit-exact C-driver or inverse-LUT validation.

The addressed 48 × 48 crop centre (35.5, 32.5) is correct for zero-based offsets
(11, 8). It establishes command addressing, not optical pupil registration,
orientation or the currently illuminated actuator set. Map label coverage alone
would not establish multiplicity; the primary's two additional checks cover
positive-label count without claiming optical validation.

The conditional stage relation a = (D/2)θ is correct for normalized-pupil OPD
and sky angle. Applying it to a mechanical angle without an optical mapping
would be incorrect. The report preserves that angular distinction.

No narrowly inspected source declares the shipped calibration values fabricated,
but uniform coefficients do not prove measurement or deployment provenance.
The external controller clipping/flat files and actual installed device files
remain unavailable. Driver voltage endpoints do not establish effective
controller limits. The assessment supports leaving production limits and
calibration unchanged rather than guessing missing conventions.

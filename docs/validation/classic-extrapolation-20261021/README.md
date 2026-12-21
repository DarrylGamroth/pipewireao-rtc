# Classic extrapolation validation evidence

Selected historical excerpts. The [original record](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/validation/classic-extrapolation-20261021/README.md) preserves the full context and the original scope of each measurement.

This directory preserves compact reports and logs for the 2026-10-21 Classic
CPU extrapolation comparison. The JSON results are full per-frame outputs and
record 512-frame runs at pupil resolution 480, with 128 frames discarded as
warm-up. `mean_rms_nm_after128` is the reported mean over the retained frames.

| Case | Seed | r₀ (m) | Mean residual RMS (nm) | Clipped actuator samples | Max command (µm) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Baseline | 1 | 0.15 | 51.912 | 453 | 0.800 |
| Baseline | 2 | 0.15 | 50.376 | 461 | 0.800 |
| Baseline | 3 | 0.12 | 63.892 | 528 | 0.800 |
| Central completion | 1 | 0.15 | 50.518 | 0 | 0.515 |
| Central completion | 2 | 0.15 | 48.632 | 0 | 0.456 |
| Central completion | 3 | 0.12 | 62.668 | 0 | 0.685 |

Command values are unit-peak actuator surface-OPD coefficients in µm, converted
to plant metres with `1e-6`; completion maps are dimensionless. The configured
±0.8 µm limit is a software simulation bound. No measured conversion from
normalized ALPAO command to surface OPD, physical stroke, or voltage is
available. These results are finite seeded CPU simulations and do not establish
hardware performance or physical stroke.

The initial managed replay failed while collecting the phase-timing report:
the 512-frame timing warmup exceeded its 256-frame run, so no timing file was
written. The expected file was absent after 16 test assertions passed. Its log and
available session receipts are preserved under `managed/first-attempt/`. The
later managed CPU replay passed 2,859 of 2,859 checks and completed 256
observations on each stream, with corrected mean RMS 49.975 nm and uncorrected
mean RMS 281.046 nm. Its receipt reports exact controller and plant-detector
replay, completed cleanup, and a CPU backend;
the accompanying GPU audit lists no GPU mappings for the captured processes.
The observed state/stop receipts report a ready state and completed stop.
This is finite replay evidence, not cadence, latency, long-run stability,
hardware, or GPU qualification. Details are in `managed/final/`.

A further 516-assertion replay of those captured frames checks physical
pre-clipping residuals: zero nonzero samples across all 277 actuators and
all 256 frames. The central commands are nonzero, all nine carry the existing
extrapolated correction-role value 2, and the peak physical command is
0.458375 µm. See `managed/final/command-check.json` and
`managed/final/postcapture-check.log`.

`completion-final-tests.log`, `offline-final.log`,
`offline-check.json`, and `preflight-regression.log` preserve the supporting
software checks. No binary command/frame arrays or FITS artifacts are included
in this evidence bundle.

## Live CPU deployment — 2026-10-22

The application is integrated into its normal checkout on local `main` at
`b0637ac3e61e339dfc1fed8bbd3600c83a69bcff`. The previous CPU session accepted
Quit and completed exact cleanup. A fresh, separately sealed CPU application
uses the selected `1837924…` calibration, continuous operation and requested
10 Hz wall pacing; its numerical model period remains 2 ms. The canonical
application retains its CUDA default. The installed native RTC and released
Julia dependencies are unchanged.

The live unit is `pipewireao-session@b16ca74284a4.service`; the software-rendered
GUI is `pipewireao-classic-cpu-extrapolation-gui-20261022.service`. Native status
reports Running. `live/live-command-check.json` records 60 samples per product,
sequences 20211–20270, all nine central correction roles equal to 2
(extrapolated), nonzero central commands, zero physical clipping feedback and
zero offsets. Peak demanded/applied magnitude is 0.42954344 µm; the central
peak is 0.10403183 µm. All 60 sequence-matched demanded/applied pairs agree
exactly after the declared Float32 µm → m → µm conversion. Four GUI observation
nodes were discovered on this session. The GPU audit finds no GPU runtime
mappings or GPU device handles in the six selected owner/RTC/GUI processes.
This is a sampled live check, not a claim about every exchange or future state.

Two one-off diagnostic failures are preserved. The first cutover script used
the wrong handle field after successfully shutting down the old session;
the continuation verified complete cleanup before starting the new one. The
first live command comparison incorrectly required equality without unit
conversion. The independently checked saved arrays differ by at most
1.49 × 10⁻⁸ µm under that comparison; all values match the specified conversion
exactly. Neither correction changed production runtime or scientific settings.
The scripts and logs under `live/` retain these failures and the successful
continuation. The session and GUI are deliberately left running on the CPU.

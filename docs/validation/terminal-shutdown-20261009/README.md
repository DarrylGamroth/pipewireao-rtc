# Installed owner shutdown qualification — 2026-10-09

Selected historical excerpts. The [original record](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/validation/terminal-shutdown-20261009/README.md) preserves the full context and the original scope of each measurement.

## Scope and changes

Native owners retain successful terminal replies until the exact issuing
controller disappears or the original request deadline expires. Publication at
the server alone does not prove that an asynchronous reader consumed the reply.
The terminal admission gate rejects fresh requests atomically with publication;
exact replay preserves the original completion and deadline.

| Component | Qualified source |
| --- | --- |
| Shared Julia runtime | `ca27a5576ca58d3874ad0d08f373a6673a02a3b6` |
| REVOLT shared dependency pin | `18ff717` (tree verified against shared commit) |
| Installed WirePlumber | `650e9843a6093dd850f3498bf68f0baeec663d18` |

## Software evidence

Exact commands, logs and source hashes are preserved in the
[implementation evidence](IMPLEMENTATION_EVIDENCE.md) and
`/home/dgamroth/.cache/rtc-julia-package-20261008/shutdown-review-20261009.md`.
Installed logs and bounded receipts are under that cache's `installed-checks/`.

## Installed lifecycle evidence

Selected checks exercise admission, held/running gain requests, reconstructor
submission, reset/resume, accepted native Quit and exact owned cleanup. Running
gain replies prove active generation 2; held reconstructor requests establish
submission, not subsequent graph adoption. Model period is 2 ms with 10 Hz wall
pacing for CPU FGN/JFG and CUDA AOS. Classic exposure remains 1.896 ms. These are
functional controls checks, not 500 Hz measurements.

The first installed Classic FGN invocation is
`516ee43bb8e1475fbbcfb08e2c5fe5bb`, unit
`pipewireao-session@ec8c95002f4d.service`. Accepted native Quit proves the installed
Lua owner completion chain. Its successful source report and source/parameter
termination records precede private core stop; its journal has no revocation,
broken-pipe or finalizer faults. Cleanup and owned unit-file removal pass.

The final launch record's owner snapshots describe the pre-shutdown state.
Post-cleanup `systemctl show` returns unloaded/default status; it is not retained
proof of individual exit-zero codes. Do not infer those codes from the defaults.
The native completion chain, exact journal chronology and bounded cleanup are
the evidence for this scoped lifecycle result.

| Profile/engine | Exact invocation | Journal faults |
| --- | --- | --- |
| Classic FGN | `516ee43bb8e1475fbbcfb08e2c5fe5bb` | None flagged |
| Classic JFG | `65a3edc9624243e997e3a75e6dc6ca15` | None flagged |
| Copper FGN | `5d41bee4bb5f45768a989f8a6fa9845f` | None flagged |
| Copper JFG | `9fd5f477307f44138d260c48a3bafe70` | None flagged |

All four pass the controls, reset/resume, native Quit, bounded cleanup and
unit-file removal checks above. Their source completion reports have
`failed=false`. Native bootstrap-owner termination records precede core stop.
The journal checks cover controller revocation, Julia exceptions, process-failure
records, broken pipes, unexpected SIGTERM and finalizer errors.

## Scientific and resource boundaries

Classic's earlier invalid acquisition remains a failed gate. Bounded native
Capture distinguishes insufficient active-region flux from transport failure:
the unchanged flat lamp input has finite outputs but several active regions
below its sealed flux threshold. A separately declared brighter lamp capture
passes all 184 active regions without saturation. Thresholds, mask and seed are
unchanged. Instrument-owned evidence records the input change and acquisition
retry separately; it does not establish interaction-matrix accuracy.

Both brighter-lamp installed Classic acquisition pilots pass two quality-valid
response batches (two exposures per probe), restoration, release, a completed
source query, native Quit and owned cleanup. FGN invocation:
`f1cbb0e2a5db4290bdb23a1689a30309`; JFG invocation:
`e490b4655c034e27bef16794f1b65540`. Neither journal has flagged owner faults.
The [bounded summary](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/validation/terminal-shutdown-20261009/qualification-summary.json) records all seven checks and
their exact cached receipt/journal hashes; raw scientific payloads stay outside
the source repository.

Full matrix adoption, scientific precision, complete allocation boundaries,
row-block profile parity, accelerator alternatives and timing/rate acceptance
retain their own gates. No physical or hardware-loop qualification is claimed.
The earlier JFG buffer errors during emergency cleanup after a rejected
calibration remain recorded in the instrument evidence; the successful normal
Quit checks do not establish their separate root cause or emergency-path repair.

## Worktree cleanup

The [cleanup record](WORKTREE_CLEANUP.md) records eight clean worktrees removed,
approximately 164 MiB reclaimed and all branch refs retained. Three dirty trees
remain intact; their [disposition](RETAINED_WORKTREES.md) identifies superseded
code and the unique historical MVM placement profiles.
WirePlumber's qualified branch was fast-forwarded and pushed to its own fork's
`master` at `f248ff5770c42d6d04c4745952cb4ce980072f5d`. Its clean completed worktree
was then removed normally, reclaiming approximately another 130 MiB including
the build directory. Its branch ref and installed `/opt/pipewireao` runtime
remain intact.
The shared package then fast-forwarded and pushed to canonical `main` at
`c8d2102a2a448dbd6b8de2626115c007e59367c0`; its clean migration worktree was removed
normally, reclaiming approximately another 29 MiB. Final totals are nine RTC
and one WirePlumber worktrees removed, approximately 323 MiB, with three dirty
RTC trees preserved. The [cleanup record](WORKTREE_CLEANUP.md) records the exact
branch refs and outcomes. REVOLT is committed on local `main` at `3bde91c`; it
has no configured remote and was not published.

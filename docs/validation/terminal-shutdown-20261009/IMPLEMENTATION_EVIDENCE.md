# Ordinary session shutdown source review — 2026-10-09

Selected historical excerpts. The [original record](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/validation/terminal-shutdown-20261009/IMPLEMENTATION_EVIDENCE.md) preserves the full context and the original scope of each measurement.

## Revisions and evidence

- Shared worktree `pipewireao-rtc-julia-package`: `ae540e31700ccb026c999d23241f2a1b1275ae0d`, clean.
- WirePlumber worktree `wireplumber-core-endpoints`: `d532f8918d76ed843a7bf39d2b3beebc93292310`, clean.
- `REVOLTRTC.jl`: `2c91e04f73fe39c2d2ab8499fc08656e489418c5`, clean.
- `AdaptiveOpticsSimPipeWireHIL.jl`: `15fd37d97ca9ff6b62d97a149e90ca1ed4368662`, clean.
- Journal root: REVOLT `docs/validation/installed-classic-split-20261008/`.
- AOS/HIL resource close implementation is deterministic already; no adapter
  defect was established by these journals.

## Reconstructed paths

Ordinary native session Quit:

```text
Lua dispatch Quit
  → source run=held acknowledgment (outstanding adoption completed)
  → graph run=stopped acknowledgment
  → withdraw owned links and Core.sync absence fence
  → publish session Offline completion
  → Core.sync publication fence
  → disconnect WirePlumber (controller node disappears)
  → systemd ExecStopPost
  → revoke core, revoke source, stop remaining consumers
  → prove exact cgroups/jobs empty; remove owned unit files
```

## SHUT-001 — Ordinary Quit omits graceful owner termination

Severity P2; confidence high; confirmed source defect relative to graceful owner
exit, not a failure of the existing exact-process cleanup proof.

Evidence:

Interpretation: these are expected fail-closed diagnostics under the present
teardown sequence, not evidence of a runtime ingress/data failure preceding
Quit. Cleanup-complete is true, graceful exit is false. Do not weaken controller
identity guards or reclassify arbitrary revocation as success.

Remediation candidate: Lua retains exact declared cold owner clients, preserves
source hold → graph hold → link withdrawal, issues existing terminal owner
operations and validates their exact completion/lifecycle before disconnecting.
This requires SHUT-002 first. Link withdrawal alone may expose separate retained
buffer defects (SHUT-003); do not assume terminal requests repair those.
Emergency core/source-first systemd cleanup remains unchanged.

## SHUT-002 — Terminal publication fence does not prove peer consumption

Severity P1 for a proposed graceful-shutdown path; confidence high; confirmed
ordering hole in existing terminal owner APIs, not demonstrated lost completion
in these journals (ordinary Lua Quit currently never invokes these APIs).

Evidence:

Derived sequence allowed by source: owner publishes/syncs/removes its endpoint
between successive WirePlumber polls. The server accepted the publication, but
the peer need not have enumerated it. A delay/grace sleep cannot prove delivery.

Minimal cold design candidate: after science/child cleanup and terminal
publication, retain only the control endpoint until the exact issuing controller
is removed or the original finite operation deadline expires. WirePlumber keeps
its controller until it has consumed all terminal completions and published its
own Quit outcome. Controller removal is expected only in this acknowledged-local
terminal phase; every pre-terminal loss remains a fault. Capture the actual Quit
controller, token and original deadline, not just a node name. Do not acknowledge
science cleanup before it completed. Additional live mutations in terminal state
must remain rejected; duplicate terminal replay may retain existing semantics.

An explicit reader acknowledgment is an alternative, but requires versioned
protocol changes. Either design needs deterministic delayed-peer tests before
it can be called a completion-delivery fix. Terminal retention is cold control
work; it does not add scheduling to the frame path.

## SHUT-003 — Calibration failure cleanup uses emergency stop; first JFG
buffer failure precedes core stop

Severity P2 investigation; confidence high for chronology, moderate for mechanism.
No confirmed root cause in buffer ownership is established here.

Evidence:

- REVOLT `src/calibration_campaign.jl:626` selects emergency `stop!` on acquisition
  failure; its successful path uses native `shutdown!` at line 576.
- Classic JFG calibration journal line 72: systemd begins session stop.
- Line 73: Lua faults `Required registry incarnation removed`.
- Lines 74–105: retained ndarray buffers removed before processing completes;
  Format/Latency changes return Broken pipe. These occur ~108 ms after session
  stop, while the private core is still alive.
- Lines 106/109: WFS/command graph owners exit on `pw_ndarray_filter_run failed:
  Broken pipe (-32)`, ~5.3 seconds after the removal errors.
- Line 152: private core finally stops ~13.2 seconds after session stop.

Interpretation: this trace must not be presented as ordinary native Quit, or as
proof that core-first ExecStopPost caused the first retained-buffer failure.
Registry loss followed by fault-path link withdrawal is consistent with buffer
reconfiguration while a stopped graph still retains input; the exact resource
that disappears and retained-buffer state were not captured. An error during
forced teardown alone does not establish a normal streaming defect.

Cheapest discriminating checks: compare ordinary native Quit versus emergency
stop on the same admitted, held JFG graph after one real frame. Capture cold
timestamps for source/graph hold acknowledgments, owned link withdrawal and first
native buffer removal; record retained input count if an existing bounded native
diagnostic is available. If ordinary native Quit reproduces it before any core
removal, investigate graph stop/drain/unconfigure ownership in PipeWireAO; do not
mask `-32` in Julia or add copies. If only emergency stop reproduces, preserve it
as emergency diagnostics and assess whether known restored/released calibration
failure can safely request ordinary Lua Quit before fallback (separate change).

Evidence:

## Authorized SHUT-002 remediation

Implemented uncommitted in the existing shared/app worktrees:

### Cold evidence

Logs in the same cache directory as this review:

| Check | Result |
| --- | --- |
| `terminal-before-20261009.log` | Before runtime from shared `ae540e3` loaded as an overlay with current endpoint; same enum-only delayed reader sees endpoint closed before observation: 2 assertion failures and a late-query error |
| `terminal-after-20261009.log` | 40/40: delayed enum consumption, exact controller release, finite expiry, post-terminal proof mutation, fresh Status/Quit rejection and exact replay with original ticket/deadline retained |
| `bootstrap-after-20261009.log` | 49/49 existing actual-core bootstrap controls |
| `bootstrap-sealed-after-20261009.log` | 66/66 existing retained-controller/pre-terminal loss guards |
| `endpoint-faults-after-20261009.log` | 46/46 existing profile/envelope/proof/publication failure checks |
| `bootstrap-idle-after-20261009.log` | 12/12; isolated quiet/connected bootstrap windows and direct poll/cancel/check measured zero bytes |
| `shared-strict-terminal-20261009.log` | Full strict shared package tests: 1,562/1,562 assertions in 42 sets |
| `app-strict-terminal-20261009.log` | Full strict REVOLT package tests against the developed shared worktree: 1,362/1,362 assertions in 65 sets |

The delayed reader unsubscribes from Props, fences that request at its Core, and
delays its explicit enum query after the terminal publication. Thus subscription
delivery cannot substitute for the intended Lua enum observation. Replay checks
explicitly verify admission, no pending work, identical saved terminal ticket and
deadline, and no new rejection; a later enum retains the original terminal data.

Final production source hashes:

`git diff --check` passed for both worktrees. After primary authorization and
independent final review, source/tests were committed locally:

- Shared: `ca27a5576ca58d3874ad0d08f373a6673a02a3b6` (6 files).
- REVOLT: `6611e0063feab9eb5ec7e5fb1ec370c54d342b7b` (2 files).

Both worktrees were clean after these commits. No pushes by this worker. The
REVOLT immutable shared pin is deliberately unchanged pending primary's shared
push and pin update; testing used a temporary environment, not that old pin.
Independent final review found no remaining confirmed production gap in this
terminal retention scope. Primary owns Lua normal Quit orchestration and live
installed qualification. SHUT-003 remains an unresolved emergency-teardown
diagnostic; SHUT-004 graceful child/wrapper exit remains a separate live gate.

### Exact commands

Run from `/home/dgamroth/workspaces/codex/pipewire/pipewireao-rtc-julia-package`,
with redirected logs under `/home/dgamroth/.cache/rtc-julia-package-20261008`:

The temporary Manifest records the shared path above explicitly. Full REVOLT
tests print Git-not-a-repository diagnostics while examining portable source
copies; the complete suite exits zero and reports all tests passed. No source
or instrument files were changed to suppress that output.

Fail-before overlay command (the cached runtime file was extracted with
`git show ae540e31700ccb026c999d23241f2a1b1275ae0d:src/native_owner_bootstrap_runtime.jl`):

```bash
taskset -c 13,15 julia --startup-file=no --project=. --threads=2,0 --check-bounds=yes --depwarn=error -e 'using PipeWireAODeployment; Base.include(PipeWireAODeployment, "/home/dgamroth/.cache/rtc-julia-package-20261008/terminal-runtime-before-20261009.jl"); push!(ARGS,"release"); include("test/native_owner_terminal.jl")'
```

That run intentionally exits 1. It tests the old runtime removal behavior with
the same actual private-core delayed enum peer, not a complete old-package build.

## SHUT-E001 — Fresh installed Classic FGN native Quit evidence

Read-only bounded follow-up requested by primary. Exact stage:
`/tmp/rtc-split-classic-fgn-509d8f82`; session invocation
`516ee43bb8e1475fbbcfb08e2c5fe5bb`; unit
`pipewireao-session@ec8c95002f4d.service`.
Primary reports shared `ca27a55`, app `6611e00` with pin update `18ff717`, and
installed WirePlumber `650e9843`. No source/test changes or service mutations
were made by this follow-up.

### Observed

- `shutdown-attempt.json` retains the exact unit/invocation and `accepted=true`.
- `final-launch.json` and `check-receipt.json.shutdown` retain phase `stopped`,
  error null, service_result `success`, cleanup_complete and unit_files_removed.
- Final ledger `owners.*.state` remain `running`: they are retained admission
  snapshots, not terminal observations or live processes.
- Exact named-unit journal has no controller-revocation, Broken pipe, finalizer,
  session-fault or Main-process-failure diagnostic for this invocation.
- Source `SIMULATOR_REPORT_WRITTEN sequence=10 recorded_frames=10 failed=false`
  appears before core or FGN host stop.
- Source and parameter service final consumed-resource journal records appear
  before any recorded core stop; their journals contain no preceding systemd
  stop request. Core and FGN host subsequently have explicit stop records.

Bounded event excerpt:
`classic-fgn-516ee43b-shutdown-events-20261009.jsonl` in this cache directory
contains eight records obtained with read-only `journalctl --user` restricted
to this session and its four unique owner service names.

| Journal event | Realtime timestamp (µs) |
| --- | ---: |
| Source report, failed=false | 1791535493073238 |
| Source final consumed-resource record | 1791535493882032 |
| Parameter owner final consumed-resource record | 1791535494298600 |
| Core stop begins | 1791535504579134 |
| FGN host stop begins | 1791535504650938 |

### Derived

This does not directly retain each owner's terminal POD/token in the saved
receipt. Successful owner acknowledgments are derived through the verified
normal-Quit software contract rather than individually archived payloads.

### Explicit limit: exact process exit disposition was not retained

Post-cleanup `systemctl show` for source/parameters/FGN now reports
LoadState=not-found, blank InvocationID and default ExecMainCode/Status zero.
Those default fields **do not prove exit(0)**. The stale ledger state also cannot
prove an owner's terminal exit. Journal resource-consumption records and absence
of failures support normal cessation but do not encode an exact exit status.
Do not report exact exit-zero proof from this cohort.

Minimal optional evidence for a future harness, if exact graceful process exit
becomes an acceptance claim:

These are cold evidence fields, not a new coordinator, live protocol/schema or
hot-path logger. Primary adjudicated that current claims do not require adding
production instrumentation or expanding schema scope just to obtain exit-zero
wording. No code change is recommended for this evidence limitation.

Receipt hashes:

```text
e0b816aae2ae4a1f645f581120f439f8e67aaf47055bfb5b5b2451acbfad1f6a final-launch.json
52d10ece4dec0229a7d455760928969b97d507881a65c67e89eabfdef46aca5d check-receipt.json
28b77153e6a88374679c9312e1b45396be51e2bf869f8c1414afc3628166bfb4 shutdown-attempt.json
```

Disposition: successful installed native-shutdown/control integration evidence,
not numerical, allocation, cadence, physical-loop or exact-process-exit-zero
qualification. Other cohorts and emergency JFG teardown remain separate.

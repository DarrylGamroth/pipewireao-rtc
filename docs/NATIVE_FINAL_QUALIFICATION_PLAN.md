# Minimum remaining integrated native qualification

Selected historical excerpts. The [original record](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/NATIVE_FINAL_QUALIFICATION_PLAN.md) preserves the full context and the original scope of each measurement.

## Main integration update — 2026-10-06

The reviewed source is now on project main branches. See
[the integration record](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/MAIN_INTEGRATION_20261006.md) for exact SDK dependency,
fresh paired-runtime cold checks and outstanding installed gates. Classic's six
whole observation trajectories and the installed duplicate-session picker replay
passed; Copper's baseline passed. The historical review below records the earlier
inspection state, not a request to repeat already completed checks. No issue is
closed merely by this merge.

2026-10-06. Independent read-only adjudication; execution plan only, no closure.
Reviewed RTC `e36d395e4d2f6cb29c8b59573295f75aae518cb9`, GUI
`eaa659b4b50178f30cc2db10a55a7eb29f791631`, and the current cache records.
Artifact worktree: `rtc-bootstrap-allocation-review`, initially clean at
`cc0ecebc722efbc73d31d5263f1fc6d8d7fda545`. Only this document is added.
No build, SCI, tuning or production edit. Existing GUI executables were invoked
with `--list` only, pinned to CPU15. Other evidence is inspected, not rerun.

## Acceptance map

### Current execution scope — 2026-10-06

The user selected CUDA for the AOS simulator and CPU execution for the RTC
graphs, including JFG and FGN. Keep the Classic/Copper foreground and
user-service receiver matrix below; a CUDA simulator does not imply a CUDA RTC
graph. CPU0/1 remain excluded. Use the admitted scientific artifacts and keep
simulation cadence, functional equivalence, allocation and latency evidence
separate.

Only RTC issue 2 is closed. Committed native control implementations and
focused fixtures do not close the nine remaining acceptance gates. The current
bounded SDK repair addresses interrupted native-lock ownership. The initial
closure introduced prepared-parameter allocations; helper extraction restores
the unchanged zero-allocation checks. SDK `d514d6b` passes 2,032 assertions and
independent SIGINT, recursive-lock and GC checks. See
[the reviewed verification](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/THREAD_LOOP_INTERRUPT_REVIEW.md). The Classic FGN
installed shutdown reproducer now passes two exact cohorts, zero measured
allocations and normal service exit; it omits the temporary selection client
and does not qualify GUI attachment. Refresh the other packages from this
verified source before batching the remaining checks against one frozen revision.

The matching Classic JFG service baseline also passes normal shutdown, reset
and both exact 512-exchange cohorts. Independent selection still produces
4,045,040 measured bytes in its first post-prefix interval and zero in its
second, with zero collections. This remains an open allocation gate, separate
from the repaired SDK ownership defect. See the
[integrated review and preparation](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/INTEGRATED_NATIVE_GATES_REVIEW.md).

| Issue | Reusable evidence; minimum outstanding acceptance |
| --- | --- |
| [RTC 2](https://github.com/DarrylGamroth/pipewireao-rtc/issues/2) | Closed absolute-Julia installer/generated-service proof. Do not redo the old PATH failure. Verify final installed wrappers still select the same executable and service launch uses it. |
| [RTC 5](https://github.com/DarrylGamroth/pipewireao-rtc/issues/5) | Unchanged real Classic/Copper vendor process tests, 60 checks each, and earlier installed reset cycles are retained. Final installed calibration **and correction** consumers still need native child/generation/health and restoration checks. |
| [RTC 7](https://github.com/DarrylGamroth/pipewireao-rtc/issues/7) | Reuse 161 native action assertions, full-width wire/size/inactivity and restoration fixtures. Qualify actual deployed action sequence/capture artifact/restoration against frozen inputs. Rust Collect and Julia Capture are distinct callers. |
| [RTC 8](https://github.com/DarrylGamroth/pipewireao-rtc/issues/8) | Reuse exact public endpoint/two-controller/capacity/partial-result tests and reviewed GUI adapter. Final installed operator control/property/parameter adoption, source ordering, pending status and cleanup remain; discovery and observer claims stay separate. |
| [RTC 4](https://github.com/DarrylGamroth/pipewireao-rtc/issues/4) | Duplicate names, stopped sessions, stale/permissions/replacement and retained read-only selection already have private-core evidence. Exercise the actual picker/adapter against installed published sessions; verify exact identity and observation remote, no mutation on listing/selection, no lifecycle ownership by GUI. |
| [RTC 3](https://github.com/DarrylGamroth/pipewireao-rtc/issues/3) | Sparse Registry/full NodeInfo, rejection/replacement, bounded queue, optional loss and controlled-FFTW trajectories already have evidence. Final native deployments still need Classic FGN **and Copper JFG** GUI negotiation/placement, rendered view, stalled/terminated/reattached consumer and exact required trajectory/lifecycle comparison. |
| [PipeWireAO 1](https://github.com/DarrylGamroth/PipeWireAO/issues/1) | Released FIFO and later native queued/starved-output tests are not to be reinvented. Selected JFG source has exact short 352-callback proof; connected target/near-limit/overload/recovery remains separate. |
| [RTC 9](https://github.com/DarrylGamroth/pipewireao-rtc/issues/9) | Final source retirement/bootstrap/private fixtures exist. Complete installed foreground **and user-service** matrix, current consumers, numerical/acquisition/allocation evidence, timeout reconciliation, final source/release/inventory review. JFG31 is explicitly not a prerequisite. |
| [JFG 31](https://github.com/DarrylGamroth/JuliaFilterGraph.jl/issues/31) | Separate CPU/CUDA/HIP investigation; see JFG `docs/ISSUE_31_QUALIFICATION_REVIEW.md`, review commit `0a8d79a`. Do not fold it into native qualification or silently close it with CPU lifecycle results. |

## Available artifacts and non-ready harnesses

Use these abbreviations in the commands below, with actual absolute paths:

```sh
RTC=/home/dgamroth/workspaces/codex/pipewire/pipewireao-rtc-native-controls
GUI=/home/dgamroth/workspaces/codex/pipewire/pipewireao-gui-native-rtc
FINAL=/home/dgamroth/.cache/rtc-native-final-deployment-20261006
CONTROL=/home/dgamroth/.cache/rtc-live-controls-20261005
OBS=/home/dgamroth/.cache/rtc-observation-qualified-20261005
JULIA=/home/dgamroth/.julia/juliaup/julia-1.12.7+0.x64.linux.gnu/bin/julia
GUI_TEST=/home/dgamroth/workspaces/codex/pipewire/pipewireao-gui-native-rtc/target/debug/deps/pipewireao_gui-58b27f436766f125
```

Observed at inspection:

## Smallest integrated execution sequence

### 1. Freeze final inputs and finish the foreground matrix

Reuse the two successful Classic reset records; finish the already assigned
Copper runs. Freeze final supervisor/runner/SDK/adapter/GUI source and installed
artifact hashes. Preserve every failed prior run. Do not reseal packages during
execution or silently recast old source as the final version.

An executable maintained foreground command is:

```sh
taskset -c "$COHORT_CPUS" env OPENBLAS_NUM_THREADS=1 \
  "$JULIA" --startup-file=no --project="$RTC/deployment/julia" \
  "$RTC/deployment/qualify_sustained.jl" \
  "$PACKAGE" "$FRESH_RUNTIME" "$FRESH_EVIDENCE" reset
```

### 2. Use service cohorts to cover remaining midrun and installed controls

Install each sealed export to a new task-owned instance under
`~/.config/pipewireao-rtc/INSTANCE` through `deployment/deploy.jl install`
(`--package`, `--destination`, `--pipewire-prefix /opt/pipewireao`, selected
`--julia-executable`). Copy its generated `systemd/pipewireao-rtc@.service`
to a **fresh instance-specific** user-unit filename; never overwrite a shared
operator template. The generated unit's `%h/.../%i/deployment.conf` requires
that standard destination. Then `systemctl --user daemon-reload` and start
only that new unit. Record MainPID, `/proc/PID/exe`, Result/ExecMainStatus,
journal, actual CPU/thread placement, and unchanged manager environment.

Use `D.wait_state(...; process=owned_process)` for foreground; a service
coordinator must instead verify fresh native UUID/PID against **systemd
MainPID**, retain that exact client, and respect service disappearance. This
service coordinator is a remaining harness task; the foreground qualifier
cannot merely be pointed at an existing service. `check_rtc_session.py` already
contains the native MainPID/readiness pattern for its recorded fixture.

```sh
taskset -c 15 python3 -B "$GUI/scripts/check_rtc_session.py" \
  --test-executable "$GUI_TEST" --package "$RECORDED_INSTALLED_PACKAGE" \
  --pipewire-prefix /opt/pipewireao --scenario all
```

The recorded harness uses fresh transient units, checks unchanged required
topology and unrelated publications, and cleans only its own service. It does
not replace the six HIL service profiles or prove scientific equivalence.

### 3. Qualify real calibration/restoration consumers, not another codec sweep

Private protocol negatives already cover malformed/oversize/full-width values,
busy/stale/conflict/duplicate, competing controllers, removal, long-action
inactivity and expiry. Reuse them when source matches; add only the actual owner
effect/restoration or final-binary boundary missing from their scope. The
cached `native-calibration-rust-interop-final.log` passes 21 checks; later
`retirement-native-calibration-interop-20261006.log` failed **setup** because its
selected project lacked AdaptiveOpticsSim. It is not passing final evidence.
If the final Rust binary needs requalification, this existing focused invocation
uses the available HIL environment without rerunning the legacy socket suite:

Verify its printed SDK_SOURCE and final binary hash. This is synthetic native
interop, not an installed acquisition or scientific result.

### 4. Combine discovery/picker with two observation cohorts

Keep two **fresh harness-owned** installed sessions published with duplicate
display labels; distinguish by UUID, include a stopped session, and demonstrate
read-only listing and explicit selection. Existing private negative fixtures
cover inaccessible/stale/replaced records; the installed UI must render those
statuses and never choose the internal runner as supervisor. Exercise the
actual picker/rendered view, not just an adapter test or screenshot alone.

Exact tests can run against an already admitted fresh owner using the same
per-user XDG registry as its publisher, on an agreed cold core:

```sh
taskset -c 15 env LD_LIBRARY_PATH=/opt/pipewireao/lib/x86_64-linux-gnu \
  PIPEWIREAO_GUI_NATIVE_SESSION_UUID="$EXACT_UUID" \
  "$GUI_TEST" rtc_adapter::live_tests::native_supervisor_stall_disconnect_and_reselect \
  --ignored --exact --nocapture --test-threads=1
```

Read-only selection uses
`rtc_adapter::live_tests::native_supervisor_session_selection_and_read_only_status`.
Explicit HIL stop/start uses
`rtc_adapter::live_tests::native_hil_session_pause_and_resume` plus
`PIPEWIREAO_GUI_NATIVE_HIL_LIFECYCLE=fresh-non-actuating`; it requires a still
advancing simulator, not a completed finite owner. The control-stall test does
not create an ndarray stream and cannot establish stalled-observer isolation.

For Classic FGN and Copper JFG, compare identical controlled input/preparation
with observation disabled, enabled unattended, and an observer that attaches,
stalls, dies and is explicitly reattached. Include stopped reset, optional-link
retirement/replacement, required object identities, bounded capture ownership
and actual loop/driver CPU placement throughout. Reuse prior controlled FFTW
wisdom and strict full-trajectory comparators; preserve default-cold mismatch
records. No production FFT policy or numerical tolerance change is authorized.

Existing sample-worker exact test:
`pipewire_worker::tests::receives_a_frame_from_the_ndarray_queue_output`, with
`PIPEWIREAO_REMOTE` from the verified owner's observation remote,
`PIPEWIREAO_NDARRAY_QUEUE_NODE=simulator-detector-queue-output` and a fresh
`PIPEWIREAO_GUI_OBSERVATION_EVIDENCE` directory. This gives native sample/format
evidence, not the complete rendered/stall matrix. GUI generic pixels lack
Acquisition identity; RTC-DEV-006 explicitly permits the independent current
metadata reader for that evidence. Ready retained reader invocation:

```sh
taskset -c "$OBSERVER_CPU" "$OBS/metadata_observer-v2" \
  "$VERIFIED_REMOTE" "$FRESH_RECEIPTS_JSONL" "$DIMENSION" "$DURATION_SECONDS"
```

Dimension is 352 or 64. Its `.go`/`.stall` files are **test-reader scheduling**,
not RTC lifecycle authority. Use the matching retained cohort source for their
order. Validate metadata/domain/generation/sequence/PTS and each payload against
retained science; an optional latest observer need not receive every frame.
Never run the old JSON cohort wrapper against the final native deployment.

### 5. Final discrimination, cleanup and evidence reconciliation

Preserve `native-runner-client-sealed.log`'s pre-binding link timeout. Existing
unchanged serial replay passed; contention remains a hypothesis. Use one final
fresh installed startup as the discriminating replay with recorded readiness,
link identity, actual affinity/load and unchanged synchronization deadline.
If it fails, preserve detailed native link/sync state before cleanup and stop
causal speculation. Success supports bounded current startup, not an invented
historical scheduling root cause or arbitrary-contention guarantee.

For every cohort require native report-ready before reading artifacts, exact
PID/incarnation/global ID/full serial, clean process-group/runtime/unit/locator
retirement, and unrelated object/publication preservation. Reuse private
pre-publication failure, stale-locator/report and native cleanup-failure proofs
where source unchanged; installed failures need attributable bounded results.
Reconcile final merged source, installed bytes, build/install/GUI native/WASM
receipts, retirement inventory and independent findings; no Yggdrasil push.

## Non-negotiable evidence boundaries

Quiet fixed-connection inclusive zero allocation has separate evidence. Public
SDK registry callbacks and cold native actions allocate; late GUI/controller
creation cannot be called process-zero on the strength of the quiet test.
Keep the unchanged required scientific allocation interval and GC enabled,
preserve failures, and record cold ingress intervals explicitly. If acceptance
requires arbitrary discovery inside that same inclusive zero-allocation
interval, that is an unresolved implementation gate, not something this plan
can exclude by relabeling the measurement. No longer warmup or quieter source
may silently replace the declared oracle.

Functional private fixtures, finite numerical replay, installed service
lifecycle, rendered GUI, allocation, latency/cadence and hardware validation
remain distinct. There is no single existing turnkey command that closes all
the remaining clauses: current service-attached qualification, native observation
cohort orchestration, fresh installed calibration/correction consumers and the
recorded GUI fixture still require the bounded preparation noted above.

# Actual headless RTC fault qualification

## Classic finite replay

Build the Classic simulator application from its instrument checkout. Run
`classic_finite_replay.jl` in the built application's Julia environment.
The test uses its declared plant, controller graph, and calibration bindings.
Set `CLASSIC_EXCHANGE_SUPPORT` to the instrument checkout's
`test/exchange_fixture.jl` and `CLASSIC_NATIVE_PREFIX` to the native prefix
that supplies the queue module. The test starts and stops its own private core.

```sh
julia --startup-file=no --threads=2,1 --project="$application" \
  test/integration/classic_finite_replay.jl "$application" "$fresh_output" 6
```

## Classic CPU Ready-to-Quit regression

`classic_shutdown.jl CPU_APPLICATION FRESH_STAGE NATIVE_PREFIX` starts a fresh
non-actuating CPU session, sends native Quit, and verifies the native
Quit acknowledgement and exact process/cgroup cleanup. Use the registered Classic project and pinned depot,
the prefix's client config/module/SPA/library paths, and empty CUDA/ROCm device
visibility. Automatic package GC and precompilation should be disabled.
The test retains native identities, installed hashes and manager/owner journals;
success is written only after the outer testset passes. It does not retry an
unknown operation. Cleanup elapsed time includes systemd owner termination and
is distinct from the unchanged five-second native effect bound.

See the [shutdown qualification](../../docs/validation/classic-shutdown-20261021/README.md)
for the native memory regression, deployment and fault recovery evidence.

For a newly installed managed simulation, run
`managed_session_lifecycle.jl APPLICATION FRESH_STAGE NATIVE_PREFIX CONTROLLER_NODE CASE`.
The `ready-quit` case checks the native Offline reply, `systemd-stop` stops a
held RTC, and `rtc-kill` checks emergency retirement after killing
the RTC MainPID. The launch records identify the process that performed cleanup.

## Sealed simulation data flow

Run the probe alongside the lifecycle driver of a newly installed, non-actuating
systemd cohort. Use the installed sealed project, the matching PipeWireAO
native client environment, the absolute socket recorded in the private
`launch.json` and a fresh empty handshake directory.

```sh
julia --startup-file=no --threads=2,1 --project="$application" \
  test/integration/sealed_application_flow.jl \
  "$profile" "$application" "$private_socket" "$handshake_directory"
```

Select `gpi2`, `cal2`, `spiders` or `spiders-single`. The probe creates
`ready` after its links negotiate. The lifecycle driver creates `running`
after the Start acknowledgement, waits for `observed`, issues Stop and creates
`stopped` after acknowledgement. The probe writes `complete` after measuring
two seconds of unchanged observer sequences and releasing its clients. The
driver retains ownership of Status and Quit. Set `RTC_FLOW_TIMEOUT` in seconds
to cover probe negotiation, acquisition and the Stop handshake. The default
is 300 seconds and the calibrated CAL2 CPU run uses 1400 seconds.

The probe attaches to the declared capacity-one copy/drop-oldest queues.
GPI2 requires advancing UInt16 detector delivery and finite woofer, tweeter
and tip/tilt commands. Two acquisition identities must appear in the detector
and all three command streams after the first Running observation. CAL2 adds
one temporary source on its unconnected external pupil input, stages 30
deterministic 2 ms pupil packets and waits for each LLOWFS exposure before
staging its successor. It checks both SCC optical and electrical classifications
against the declared chopper windows and verifies finite SCC and LLOWFS offsets.
SPIDERS checks fitted DM demand in both profiles and advancing simulator-applied
DM sequences with a reference timestamp in the dual profile.

The JSON receipts retain observed sequences, the inferred gaps between received
labels and the two-second Stop observation window. Their validation scope is
functional sample delivery and identity consistency at the lossy queue boundary.

### Standalone CAL2 live priming

Select a calibrated standalone CAL2 CPU application with the two controller
graphs and the external-pupil optical simulator. Start the source service and
core on a fresh private socket using the
[independent-source procedure](../../docs/HIL_CONFIGURATION.md#attach-an-rtc-to-an-already-publishing-source).
Bind the test RTC unit to those services and leave the RTC unit stopped. Keep
the external pupil port free for the probe. Use the current RTC package in the
controller and client environments, with a matching native prefix.

In one terminal, let the probe drive the optical simulator's normal pupil input
with six 2 ms packets and observe both live camera outputs. Use the simulator's
Julia environment and an unused absolute stage path.

```sh
julia --startup-file=no --threads=2,1 --project="$simulator_project" \
  test/integration/cal2_priming_pupil.jl "$application" "$private_socket" "$stage"
```

After `$stage/source-ready.json` appears, start the test RTC and run the native
command probe in a second terminal. The pupil probe resumes after the native
Start acknowledgement and holds the next exposure at each checkpoint.

```sh
systemctl --user start "$rtc_unit"
julia --startup-file=no --threads=2,1 --project="$rtc_project" \
  test/integration/cal2_live_priming.jl "$rtc_unit" "$stage/control"
```

The command probe checks both corrections are open and unprimed at Ready. It
asks to close SCC after LLOWFS primes and again after one SCC exposure. It
requires a refusal and an unchanged generation at both checkpoints. After it
observes a live alternating SCC pair, it requires SCC closure to adopt a new
generation while LLOWFS stays open. It submits Stop and Quit and records the
native completions. The pupil probe retains the camera identities and checks
that the same LLOWFS generation advances after Quit. Stop the test-owned
simulator and core after both probes exit. These checks exercise the setup's
live control and camera behavior on a CPU optical simulator.

### Capture-buffer release on Quit

The shared `portable_direct_session.jl` regression starts an independent CPU
producer and a private core. It publishes one frame to the declared queue
without attaching a playback consumer. It verifies an outstanding capture
loan before native Quit and checks that the same queue returns the loan and
retires the capture pool while the core and producer stay up.

The same checker accepts native `pwao-dump -N` snapshots from any deployment
with the same queue setup. Remove its playback observers before taking the
first snapshot. Send native Quit, then take the second snapshot with the
source and core still up. Supply the exact queue module names.

```sh
julia --startup-file=no --project=. test/integration/quit_queue_counters.jl \
  "$before_quit_json" "$after_quit_json" "$queue_name"
```

The verifier checks the same capture generation and queue module on each side
of Quit, one pending loan returned per named queue, and capture pools retired
without protocol errors. The JSON result reports counter changes across Quit.

## Managed Classic CPU closed-loop replay

This replay used the former RTC simulator launcher. The
[detector validation record](../../docs/validation/classic-detector-20261022/README.md)
identifies its pinned source and collected test harness. Current simulation
execution and its integration selectors are in AdaptiveOpticsSimPipeWireHIL.

## Current Julia session-policy checks

The cold policy selectors exercise the Hsm machine, typed effects, object
binding/link lifecycle, ingress and transport without a WirePlumber host or Lua
runtime. The machine selector is included in `test/runtests.jl`; the effects,
objects, ingress and transport selectors are included there as well.

```sh
julia --startup-file=no --project=. test/test_media_session.jl
julia --startup-file=no --project=. test/media_session_effects.jl
julia --startup-file=no --project=. test/media_session_objects.jl
julia --startup-file=no --project=. test/media_session_ingress.jl
julia --startup-file=no --project=. test/media_session_transport.jl
```

Optional `media_session_private_core.jl`,
`media_session_acquisition_private_core.jl`, `media_session_host.jl` and
`media_session_process.jl`
checks need the current source
environment with the PipeWireAO public `iterate!` API and a matching native SDK
prefix. They own only a private core and test processes. Session control needs
one owning Julia thread and no journal worker pool. Use `--threads=1,0` and set
`PIPEWIREAO_PREFIX` to the matching PipeWireAO SDK:

```sh
PIPEWIREAO_PREFIX=/absolute/path/to/pipewireao-sdk \
  julia --startup-file=no --threads=1,0 --project=/absolute/source-environment test/media_session_private_core.jl
PIPEWIREAO_PREFIX=/absolute/path/to/pipewireao-sdk \
  julia --startup-file=no --threads=1,0 --project=/absolute/source-environment test/media_session_acquisition_private_core.jl
PIPEWIREAO_PREFIX=/absolute/path/to/pipewireao-sdk \
  julia --startup-file=no --threads=1,0 --project=/absolute/source-environment test/media_session_host.jl
PIPEWIREAO_PREFIX=/absolute/path/to/pipewireao-sdk \
  julia --startup-file=no --threads=1,0 --project=/absolute/source-environment test/media_session_process.jl
```

These are functional private-core checks; they do not qualify service
deployment, physical hardware, deadlines or real-time behavior. The previous
standard-Link/WirePlumber coexistence selector was implementation-specific and
has been retired. Its source remains in [Git history](https://github.com/DarrylGamroth/pipewireao-rtc/blob/4f7eaff/test/integration/session_items.jl);
its results apply only to the earlier implementation.

## Installed-session fault cases

These selectors are being migrated to the direct Julia session host. Earlier
receipts concern the WirePlumber implementation and do not qualify its
replacement. Each selected application/source cohort needs a fresh lifecycle
and fault result; cold helper checks alone do not establish readiness.

`session_faults.jl` is opt-in. It creates new private sessions through
`PipeWireAORTC.SessionRuntime`; it never attaches to an existing
session. Use only a sealed, non-actuating simulation or recorded-data package.
Physical DM safe-state actions and operator approval are outside this test.

Prerequisites:

- Linux user systemd with a working user bus and delegated cgroups.
- The matching PipeWireAO client/SDK source cohort, scientific packages, data,
  and configured CPU/resource rights. No Lua or libwireplumber RTC dependency
  is required by the selected host.
- A sealed package accepted by the current deployment validator, containing a
  headless RTC application, node-owner declarations, and a source using
  `pipewireao.rtc.calibration-lifecycle/1` with `instrument=classic` or `copper`,
  or an AOS source using `pipewireao.source-control/1` with an exact control node.
- A fresh stage root. The test retains its receipt and installed assets there.

From the RTC checkout, instantiate its existing project, then select one case:

```sh
julia --startup-file=no --project=. -e 'using Pkg; Pkg.instantiate()'
julia --startup-file=no --project=. test/integration/session_faults.jl \
  /absolute/path/to/sealed-package /absolute/path/to/fresh-sink-stage \
  --case sink-removal --sink simulator-command

julia --startup-file=no --project=. test/integration/session_faults.jl \
  /absolute/path/to/sealed-package /absolute/path/to/fresh-link-stage \
  --case link-removal

julia --startup-file=no --project=. test/integration/session_faults.jl \
  /absolute/path/to/sealed-package /absolute/path/to/fresh-controller-stage \
  --case controller-exit --controller-role julia-command
```

Names above are examples; select an exact declared sink or external graph-owner
role from the supplied package. `--prefix PATH` selects the installed native
prefix (default `/opt/pipewireao`). `--help` prints the complete CLI. Run cases
serially, each with its own fresh stage root. Existing HIL and other sessions
are not test targets.

Each case captures registry identities and session links, then injects one removal
or signals only the verified controller unit's main process. It qualifies two
policy outcomes separately. A confirmed source Hold permits the session to stay
Fault with withdrawn links and surviving owners. An unknown Hold requires the
native policy to disconnect its endpoint and systemd to finish emergency
cleanup. The test does not require a stopped source acknowledgement when the
outstanding command was lost, and it does not create another cancellation path.

For the held outcome, calibration sources use the existing public paused-state
query. AOS sources use read-only `pwao-dump` inspection of the existing run-control
ACK and source snapshot. The AOS check binds the retained node ID/serial, mailbox
instance, authenticated client PID and live source process incarnation. It
requires a new stopped run ACK after the fault and a valid saved report matching
the acknowledged report cursor. That report can precede the held acquisition
cursor. The snapshot is the last owner acknowledgement, not continuous cursor
telemetry. Three subsequent observations span 0.6 seconds and check that surviving
owner incarnations stay unchanged, the session stays Fault, and no links reappear.
This is a bounded observation of automatic recovery, not an unlimited no-retry
guarantee.

For policy shutdown, the exact manager invocation's journal must publish the
source-Hold-uncertain emergency-cleanup reason. The test observes cleanup without
sending another stop to a closed or deactivating manager. Both outcomes require
the retained cleanup receipt and disappearance of every captured owner/manager
process with empty cgroups and a quiescent manager unit. These checks settle
together within a finite 320 second observation budget: `cleanup_complete` alone
does not prove that `ExecStopPost` has exited. Changed intermediate checks and
failed observations remain recorded. A service failure may remain in the receipt
after successful emergency cleanup; the test retains that failure.

The exact manager and source invocation journals are saved. The first policy
Fault in a link-removal case must name the injected link ID/serial; a later
source-port removal does not qualify the injection. Any logged source-command
timeout must follow that first Fault. This compares journal events, without
claiming when a missing command began waiting. The receipt also records the
actual selected prefix's policy hashes. The test explicitly starts a second
fresh cohort, checks new session/owner identities and Ready→Running, then cleans
that cohort up too. Only an exact active manager may receive an explicit stop.

`qualification.json`, `faulted/observed-cleanup.json`, and
`readmitted/observed-cleanup.json` retain the observations. The qualification
receipt records the sealed descriptor and selected Lua policy hashes, plus the
test/tooling source identities. Session Ready/Start/Running checks use the
verified native session controls. The calibration-specific `W.ready` projection
is retained only for binding the calibration source query; AOS admission does
not use that projection. Each startup deadline includes the deployment's
`startup-timeout-ms` plus 130 seconds for bounded installer/manager setup, so
a declared 900 second cold preparation budget receives a 1,030 second outer
budget. Startup and observation deadlines are finite;
a failed gate does not trigger mutation retries. A cleanup failure remains a
failure with retained diagnostics; the test does not broadly kill services.

Polling does not establish source-first causal ordering or real-time bounds.

## Cold source-contract checks

Run the source profile, startup-budget, ACK identity and report-cursor tests
without starting a service or loading a scientific plant:

```sh
julia --startup-file=no --project=. test/integration/test_session_fault_helpers.jl
```

These tests preserve Classic/Copper calibration declarations and admit AOS
source-control declarations. They reject stale hold ACKs, changed node/mailbox
or authenticated owner identities, invalid scalar fields and invalid report
cursors. They distinguish held and policy-shutdown proof, reject secondary or
wrong-incarnation link faults, and exercise delayed receipt/process/cgroup cleanup
observations with a controlled clock. They preserve failed observations when a
later read settles. They do not establish live fault recovery. Run each selected
AOS case against a fresh sealed application separately; for Classic's FilterGraphs application,
`--controller-role julia` selects its declared graph owner.

## Retired production-policy selector

`session_policy_faults.jl` exercised the old production Lua policy and was
retired with that implementation. Its source remains in [Git history](https://github.com/DarrylGamroth/pipewireao-rtc/blob/4f7eaff/test/integration/session_policy_faults.jl).
Historical event-ordering evidence does not qualify current Julia policy. The
new machine/effect and native private-core selectors above cover the current
source surface; installed failure/re-admission integration remains a separate
migration gate.

## Telemetry policy and observation faults

Run `julia --startup-file=no --project=. test/integration/managed_links.jl --telemetry`
with `TMPDIR=/var/tmp` and the matching SDK. This selector uses its own
unrestricted private cores so the test can remove declared Links and the
queue capture Node. It compares command delivery and source acknowledgements
through Stop, Reset, Start, fault compensation and Quit.
See the [results and limits](../../docs/validation/telemetry-20261229.md).

## Managed Links

Run `managed_links.jl` from the RTC checkout with the core Julia workspace.
Each case owns its daemon and sockets. The optional native GUI reader is the
test executable printed by the following command in the GUI checkout.

```sh
cargo test --locked -p pipewireao-gui-native --lib --no-run
```

Export its absolute path as `RTC_TEST_GUI_READER` for end-to-end GUI checks.
The RTC-owned managed case requires SDK 5.0.2 or newer in series 5.
Use the registered JLL without overrides. For an external `PIPEWIREAO_PREFIX`,
use a complete matching installation, including the access module. The launcher
checks the compiled and linked daemon versions and the module location.
An older version with a locally patched module is unsupported.

Run the live parameter transfer without coverage instrumentation, as in CI.
The [instrumented trials](../../docs/validation/rtc-review-20261229.md#integrated-checks-and-limits)
exceeded the five-second effect deadline. The separate telemetry selector
still runs with coverage in CI.

```sh
TMPDIR=/var/tmp julia --startup-file=no --project=. test/integration/managed_links.jl
```

For independent access use the matching SDK and build the site module from RTC.
Run Julia as the MainPID of a unique private test user service. The service
must satisfy the same manager-unit check as a deployed instance.

```sh
meson setup "$build" runtime -Dmanagement=false -Dsite_access=enabled
meson compile -C "$build"
unit="pipewireao-session@links-$$.service"
systemd-run --user --wait --collect --pipe --unit="$unit" --working-directory="$PWD" \
  --setenv="RTC_TEST_MANAGER_UNIT=$unit" --setenv="RTC_TEST_ACCESS_DIR=$build" \
  --setenv="PIPEWIREAO_PREFIX=$sdk" --setenv="RTC_TEST_GUI_READER=$RTC_TEST_GUI_READER" \
  "$(command -v julia)" --startup-file=no --project=. test/integration/managed_links.jl
```

Omit the reader environment argument to run only the Julia checks. If an
installed template prevents transient creation, use a unique temporary
instance file in the user runtime unit directory with the same working
directory, environment and Julia ExecStart. Verify its exact FragmentPath
before starting it and remove only the test instance after it exits.
See the [results and fixture boundaries](../../docs/validation/managed-links-20261229.md).

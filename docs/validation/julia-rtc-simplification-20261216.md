# Julia session and preparation checks · 16 December 2026

The registered check used commit `d9d875da`, tree `5bdc6d8031082dc6784ead469033190b1566793a`.
The Julia package keeps one launcher, one execution-group policy and the existing
application format. Only the export module changes its compiler settings. The session
and graph execution settings are unchanged.

## Revisions and scope

The baseline is `22c2c62f8388b2cbf1e0dcc564f7ec918ac44227`. The
`codex/simplify-julia-rtc` worktree started clean in `julia-rtc`. The original
`main` checkout had 13 changes in configuration, documentation, editor settings
and tests. The paused Rust worktree had eight. Neither contributed changes to
this comparison. Physical Julia source under `src` and `ext` fell from 59,177 to
59,063 lines. Tests and historical records are excluded from those counts.

- Source roles no longer select private processing or launch order. Reject an
  unsupported protocol before converting a managed source to an independent
  stream. The retired archive reader has no alias. The instrument repository's
  `test/calibration.jl` at `63de441` still called it six times. See the
  [0.10 compatibility checks](#release-compatibility-for-010).
- `DeploymentConfiguration.execution_groups` resolves membership, processing
  nodes, grants and passive boundaries. Each session resolves the declared plan
  before discovery and checks live node identities on admission. Omission selects
  runner ownership. Explicit null is invalid.
- Unit and runtime path validation live in `SystemdOwners`. MediaSession loads
  before the installer, catalog and operator clients. The public package still
  loads these tools in a normal import.

## CPU measurements

Julia 1.13.5 on Linux, one default thread, no interactive threads, one OpenBLAS
thread and CPU 8 for each timed process. PipeWireAO 0.9.10 used PipeWireAO_jll 4.0.13+0
artifact `72e6d95346480df9ead04edf6c4108837aecaeaf`. Existing site activity
continued. No accelerator or physical device was used.

The export trial used the small acquisition fixture from
[the installation selector](../../test/runtime_install.jl), through creation
of the authored directory and CPU profile. In each new Julia process, time
`Base.invokelatest(InstrumentExport.prepare, source, destination; profile, prefix)`
with `@timed` after loading the package. Use three fresh destinations, changing
only the instrument ID to `other-camera` for the third. This offline fixture
omits the deployment Manifest. The registered installation check separately
exercises the resolved application. The numbers below are seconds, median /
maximum over three processes per version in candidate, baseline, baseline,
candidate, candidate, baseline order.

| Measurement | Baseline | Candidate |
| --- | ---: | ---: |
| First export | 13.647 / 13.963 | 9.798 / 10.018 |
| Compilation during first export | 13.084 / 13.373 | 9.318 / 9.534 |
| Identical export | 0.330 / 0.335 | 0.323 / 0.324 |
| Changed instrument ID | 0.324 / 0.326 | 0.325 / 0.325 |

All six runs completed. First-call allocations fell from 1.996 to 1.191 GB.
The 18 files matched by SHA-256 on each unchanged repeat. Only
`instrument.yaml` and `instrument.json` changed on the third build. The
inventory in `deployment.conf` records paths. Repeat calls reported zero
compilation time. This fixture does not predict the cost of preparing an optical
model, starting an instrument or processing frames.

A second trial supplied the complete registered Manifest to `prepare` and
checked its SHA-256 in every output. The two Manifests differed only in the
RTC tree hash. The baseline, candidate, candidate, baseline order produced
first exports of 14.065, 10.104, 9.934 and 14.075 s respectively. Median time
fell from 14.070 to 10.019 s (29%). Identical repeats took 0.348–0.355 s and
the changed input took 0.346–0.350 s. All 19 files matched on identical builds.
The same two files changed with the new instrument ID.

Five interleaved fresh processes per variant measured `@time using PipeWireAORTC`
with `--startup-file=no --compiled-modules=strict --pkgimages=existing`.
All imports succeeded. The prototype omitted the tooling includes after
MediaSession in a disposable copy.

| Import | Median (s) | Maximum (s) | Catalog, export and SQLite loaded |
| --- | ---: | ---: | --- |
| Baseline | 1.176 | 2.411 | Yes |
| Candidate | 1.242 | 2.290 | Yes |
| Prototype | 1.181 | 2.239 | No |

The prototype retained FITSIO, Pkg and YAML. It passed the 31 first-dispatch
assertions. The timing ranges overlapped, so the prototype was discarded.

A separate prototype requested precompilation of the exact `prepare` keyword
signature for this profile. The first import including package-image creation
took 135.94 s and a fresh export then took 9.73 s. The corresponding candidate
observations were 134.93 and 9.80 s. These single image builds are exploratory.
There is no demonstrated first-use saving from adding the signature to the
package. The retained compiler setting is local to `InstrumentExport`.

## Installation and restart

[Registered installation and relocation](../../test/runtime_install_registry.jl)
passed 350 assertions. These included all five sealed launcher forms, a modified
launcher rejection, exact dependency trees and a relocated application. The
first installed operator CLI invocation took 3.21 s. This exercises the sealed
launcher templates with the selected release. No existing site installation
was replaced or retested.

For the five launcher compatibility cases the elapsed seconds from creation of
`rtc-package-cache` to creation of `systemd/pipewireao-session@.service` were
66.30, 67.68, 68.62, 68.12 and 67.84, measured by filesystem birth times. Each
installation contained about 245 MB of logical cache files. This interval
includes [staging, strict verification and activation](../../src/deployment/session_install.jl).
The private depot had a checkout image and lacked the reusable registered image
at that point. It would be misleading to attribute this entire interval to
compilation or to count it on every start.

[Installed direct attachment](../../test/integration/portable_direct_session.jl)
passed 204 assertions. Three successful launch and admission phases took
4.136, 4.254 and 4.099 s. The intentionally missing provider thread interrupted
one admission after 5.776 s. The test checked cleanup, link withdrawal, restart,
Stop and Reset, native Quit, forced process exit, provider replacement and site
runtime promotion and rollback. The registered detector install reused the
depot's compiled package image. The private and shared paths were hard
links to the same file. Its cache-to-unit interval was 4.32 s. This direct deployment
has different launch settings from the five compatibility cases.

### Matched detector starts

A temporary driver used the portable detector fixture with one controller
process and two private registered trees from the exact commits above. Their
application Manifests differed only in the RTC package tree. Each trial created
a fresh private core, waited for the same detector port contract, installed the
same declared topology and ran the RTC on CPU 8. The driver alternated candidate
and baseline, starting with the candidate. It checked Ready, Running, Reset,
Stop, a pending detector buffer, native Quit and release of that buffer.
The independent core and detector retained their original process identities.

The systemd interval uses `InactiveExitTimestampMonotonic` to
`ActiveEnterTimestampMonotonic`. Process intervals start at
`ExecMainStartTimestampMonotonic`. The external Status endpoint is the return of
`SessionRuntime.session_status` after `start!`, including its owner checks.
The controller's first call includes cold client work. A preliminary timing
probe incorrectly required inactive exit to precede process start. The fields
differed by 0.44 ms in the opposite order. The reported trials validate each
timestamp independently against activation, excluding the probe.

All six starts succeeded, with 228 assertions and zero misses of the
10 s systemd Ready target. Values are median / maximum in seconds over three
starts per version.

| Interval | Baseline | Candidate |
| --- | ---: | ---: |
| systemd to Ready | 4.111 / 4.141 | 4.187 / 4.257 |
| Process to Ready | 4.111 / 4.141 | 4.187 / 4.257 |
| Process to external Status | 4.829 / 4.879 | 4.929 / 5.757 |
| Cache directory to service unit | 4.352 / 4.440 | 4.340 / 4.464 |

The Ready ranges overlap. There is no measured startup improvement. All six
installs reused the corresponding package image from a preloaded depot, verified
by inode. For repeated fixed installs, [load the registered project once](../../README.md#deploy-an-instrument-from-its-definitions)
with the same Julia build and CPU target. This reuses Julia's normal package cache
and preserves the installer's verification of the private copy.

### Independent detector delivery

A separate CPU 8 run instrumented `check_detection!` in the
[native host test](../../test/media_session_host.jl). From the first call until
the exact signed two-element sample was verified took 247.8 ms, including
first-use work. After Stop, the independent source and sink exchanged 100
more consecutive samples synchronously. All values matched and no wait reached
the fixture's five-second timeout. Median elapsed time per call was 18.91 µs,
maximum 94.06 µs and population standard deviation 18.24 µs. This measures
transport and the test client. It has no periodic frame budget. Closed-loop
frame misses, jitter under instrument load and physical performance remain
unqualified.

## Verification

- A baseline probe accepted explicit null ownership and allowed an unsupported
  protocol with valid bootstrap to be converted to an external stream. The
  same two cases now fail validation before discovery or launch.
- With the resolved workspace, run `julia --startup-file=no --project=test test/runtests.jl`.
  The initial run stopped at a direct-install fixture that only named a source
  role. The resumed tests found a second such fixture in the site service tests.
  The revised tests use explicit protocols, retaining the missing declaration
  as a negative test. All earlier suites passed, including Aqua and the warmed
  allocation checks. Rerunning from `test_persistent_graph_deployment.jl` through
  the end passed. The additional ownership, latest-hold and unsupported protocol
  checks passed separately. The expected missing-blob diagnostic is produced
  by the configuration store's deliberate removal of a loose Git object.
- [Package-image dispatch](../../test/media_session_pkgimage.jl) passed 31 checks.
  [Offline preparation](../../test/runtime_install.jl) passed 16 checks, including
  deterministic rebuild and publication of the changed calibration identity.
- [Managed FGN preparation](../../test/integration/portable_managed_prepare.jl)
  passed 28 checks with the CI example plugin. This covers managed startup
  through preparation and owned cleanup before graph admission.
  [Native host](../../test/media_session_host.jl) passed 171 checks including
  detector values, Stop, controller replacement and terminal faults.
  [Core identity](../../test/integration/independent_core_identity.jl) passed
  13 checks on private sockets, including refusal of a substituted core.

For registration use the [registry selector](../../test/runtime_install_registry.jl)
with `--direct-session`. An initial run set `JULIA_PKG_SERVER` to an empty string.
That selected a stale unpacked General registry here. Its YAML entries stopped
at 0.4.17, while the locked tree requires 0.4.18. Unsetting that override selected
the up-to-date local compressed registry. The isolated CLI directory is outside
`PATH` by design, so the selector calls the installed app by absolute path.

## Distribution check

A one-time case-insensitive name and content scan included binary bytes,
compressed contents and generated output. The search expression stayed outside
the repository. The registered package had 2,855 files,
including 218 archives. The final source tree also passed the scan.
The detector export, direct deployment and installation from export had 19, 181
and 179 files respectively. All scans were clean. An incidental match in a
historical SVG was confined to the encoded WOFF2 font. The decoded font and
the remaining SVG content were clean. The guide links to its original render.

## Historical records

The two retired identifiers remain reserved in
[the architecture](../architecture.md#retired-deployment-decision) and
[the operating contract](../operations.md#rtc-dev-028--retired).
The old supervisor fixture set has no current reader. Original historical
comparisons, associated raw measurements, scripts, diagrams and protocol
fixtures remain in Git. Use the complete tree at
[`6a82af29`](https://github.com/DarrylGamroth/pipewireao-rtc/tree/6a82af292ffc9a772be0e37bd5f21831f17ad346)
for replay, including the original checksums. All 223 retired files were compared
byte for byte with that revision, an ancestor of `origin/main`. Mixed excerpts
retain links to their original context. Historical counts and conclusions
apply only to the revisions that produced them.

## Follow-up cleanup

The clean `julia-rtc` worktree on `codex/simplify-julia-rtc` started this pass
at `baa7f03d`. The original checkout retained its 13 edits. Five overlap the
retired paths, including the sustained HIL guide and four test fixtures.
Review those local changes before integration.

The unused ScienceExport parameter and port builders and private schema and
control helpers had no callers in the package or instrument checkout. Removing
them reduced `src/` and `ext/` to 58,920 Julia lines. Import the session modules
from the package directly. The [session CLI](../../session_cli.jl) remains executable.

The old runner and control proof binaries, file-capture writer and instrument
launcher no longer ship here. Their harnesses, provider fixtures and migration
guides retired together. Use `git show baa7f03d:path/to/file` for the exact
pre-cleanup copy. The [published tree](https://github.com/DarrylGamroth/pipewireao-rtc/tree/6a82af292ffc9a772be0e37bd5f21831f17ad346)
contains the original versions of all 43 paths. Nine documents had subsequent
edits. The other 34 files matched byte for byte.

CPU checks used Julia 1.13.5, PipeWireAO 0.9.10 and PipeWireAO_jll 4.0.13+0.
The focused package, SPA, schema, instrument export, NDArray, control, codec,
state machine and allocation tests passed 6,390 checks. Aqua passed 11,
the package image passed 31 and `test/runtime_install.jl --prepare-only`
passed 16. The [host](../../test/media_session_host.jl),
[private core](../../test/media_session_private_core.jl) and
[process](../../test/media_session_process.jl) tests passed 171, 99 and
22 checks respectively. Host disconnect diagnostics came from the injected
operation and source Hold failures. This pass did not rerun the complete suite,
registered relocation, systemd, hardware or timing qualification.

## Current deployment contract

Work began at `2e780e2b` on `codex/simplify-julia-rtc` in the clean
`julia-rtc` worktree. The primary checkout had 13 existing edits. This pass
left those files, separate Rust work and installed applications untouched.
Revision `063d3325` reduces `src/` and `ext/` from 58,920 to 58,186 Julia lines.

Re-export applications from instrument definitions. Fixed installations
generate one launcher. Site-managed services keep the project selected at
activation through cleanup. The current contract requires an activation
digest, readiness notification and cooperative shutdown. Native Quit and
post-exit recovery have distinct roles. Use FITS selections for startup
arrays. Live operations 14 and 17 retain their wire formats under
[RTC-DEV-022](../operations.md#rtc-dev-022--bounded-local-control).

The exporter and startup reader share the simulation declaration validator.
Wrapper versions 3 through 6 cover the supported graph and pupil modes.
Recovery clients read controller facts through the named accessors.
The exported file inventory records paths with null values. Git verification,
FITS provenance, registered dependency pins and activation checks remain.

CPU verification used Julia 1.13.5, PipeWireAO 0.9.10 and PipeWireAO_jll
4.0.13+0. The package requires Julia 1.13 or later, excluding the LTS line.
The private-core tests used the matching native JLL prefix and `TMPDIR=/var/tmp`.

| Check | Result |
| --- | --- |
| Focused `--project=test` run of 34 files covering export, calibration, simulator declarations, graph and session owners, admission, controls, site runtime, allocation and Aqua | 7,811 passed |
| `test/systemd_bus.jl` and `test/systemd_stop.jl` with temporary user units | 60 and 5 passed |
| `test/integration/portable_managed_prepare.jl` on the CPU FGN example | 28 passed |
| `test/parameter_owner_private_core.jl` and `test/parameter_ndarray_private_core.jl` | 17 and 9 passed |
| `test/integration/test_session_fault_helpers.jl` at `496626df` | 126 passed |
| `test/runtime_install_registry.jl --direct-session` on `063d3325` | 316 installation and relocation checks plus 204 direct-session checks passed |

The missing readiness and shutdown fragment tests reproduced the previous
fallback in a process that still had the old installer loaded. Both pass in
a fresh process. The fault harness previously rejected a valid path inventory.
It now compares installed launcher and environment hashes with the export,
and rejects a changed Project or Manifest. The Pkg Apps warning about PATH
applied to the isolated temporary depot. The test invokes its CLI by path.

The installed-session tests exercised native Quit, cooperative systemd
stop, forced-exit cleanup, provider identity, site promotion and rollback,
and rejection of a missing provider thread. All 44 edited Julia files parsed.

These are focused software checks. The full suite, independent instrument
deployments, GPU, hardware and latency qualification were outside this run.

## Shared Julia interfaces

This pass started at `d610fdce` on `codex/simplify-julia-rtc` in the clean
`julia-rtc` worktree. The 13 existing changes on `main` and the separate
Rust worktree were left alone. The Julia source at `c000ca08` contains 57,614
lines across 139 tracked files in `src/` and `ext/`, down from 58,186.
Count physical lines in the same paths at both revisions. Tests and docs
are excluded.

| Change | Commit | Net lines removed |
| --- | --- | ---: |
| Dispatch graph and pupil feedback preparation on the receiver | `c000ca08` | 375 |
| Share native decoding and client verification across profiles | `8cd65ef2` | 83 |
| Validate the session profile, service identity and shutdown hooks | `2de82797` | 18 |
| Dispatch selection, proof and close effects on controller scope | `6082d645` | 72 |
| Remove the unused `Placement.pin_supervisor` and its child-process test | `5ee8b3a5` | 24 |

A separate check found 174 lines in repeated blocks before the change and
84 afterward. In sorted file order, strip leading and trailing whitespace,
omit empty lines and lines beginning with `#`, and compare consecutive
ten-line windows within each file against all preceding windows. Count
each position in a repeated window once. This measures literal repetition
only. It cannot establish that similar operations have the same contract.

- Both receivers verify each selected branch once. The graph keeps its
  frontend and reference checks. The pupil source verifies physical
  equivalence and records the verified calibration index digest. The CPU
  run exposed a missing 512 MiB asset bound from the previous cleanup and
  a stale receipt path in the refactor. The same run passed after restoring
  the bound and checking the receipt digest against the file.
- Native profile methods retain separate admission rules. Bootstrap can
  observe Preparing. Acquisition accepts Prepared or Connected. Calibration
  actions require Connected. Failure closes the client under the original
  verification contract.
- Both text and structured systemd commands must match the same argument
  vector. Systemd CPU isolation and native loop placement remain in use.
- Recovery validates the selection before sending a release. Subsequent
  closes require fresh per-controller readiness and preserve independent
  adoption generations. A wrong single-controller selection leaves the
  operation in Holding without issuing a release.

CPU checks used Julia 1.13.5, PipeWireAO 0.9.10, PipeWireAO_jll 4.0.13+0
and `TMPDIR=/var/tmp`. The package excludes Julia 1.10.14 LTS. The focused
runs overlap and their counts should be read separately.

| Check | Passed |
| --- | ---: |
| Preparation, asset and export tests | 696 |
| Graph and pupil feedback in `test/science` | 86 |
| Native profiles, codecs, clients, dispatch and Aqua | 1,138 |
| Session, site, systemd and application composition | 1,159 |
| Recovery, readbacks and loop placement | 696 |
| Private PipeWire bootstrap, acquisition, calibration and parameter paths | 211 |
| `test/systemd_bus.jl` and `test/systemd_stop.jl` | 65 |
| `test/integration/portable_managed_prepare.jl` with the CI example plugin | 23 |
| Registered installation and relocation | 316 |
| Installed direct attachment, native Quit and cleanup | 204 |

The complete `test/runtests.jl` run under `--project=test` passed 16,251
checks and reported one error in a stale Git export assertion. It expected a checksum
when Git was unavailable. The
[inventory contract](../JULIA_DEPLOYMENT_USAGE.md#package-and-resources)
requires null entries in either environment. The test-only change at
`6ec6b3df` checks acceptance of null and rejection of a 64-digit checksum.
All 18 checks in `test/test_git_export.jl` then passed. Only that file was
rerun. The separate Git catalog test removes an object on purpose and
its 29 checks passed, including the expected retrieval failure.

All 32 edited Julia files parsed. The registered selector ran
`test/runtime_install_registry.jl --direct-session` against the committed
package. Its isolated Pkg Apps directory was outside PATH. The installation
test calls the CLI by its absolute path. Pkg reported 70.8 seconds for
PipeWireAORTC precompilation with 81 dependencies already compiled.

The three successful software-detector starts spent 4.589, 4.463 and
4.467 seconds in `systemctl --user start` through service readiness.
This excludes unit staging, daemon reload and subsequent ledger checks.
The missing-thread case correctly interrupted admission. The core tests
overlapped this run. These observations do not establish a speedup.

No accelerator, physical-device or timing qualification was performed.

## Calibration and lifecycle contracts

This pass started at `4774d52fefb7051709a62516833cfd965f6e8ee9` in the clean
`julia-rtc` worktree on `codex/simplify-julia-rtc`. The 13 changes on `main`
and the paused Rust worktree stayed separate.

- `28393340` moves bundle I/O into `CalibrationBundles`. Indexed consumers
  verify the digest of the bytes they parse. Graph export, materialization
  and feedback share branch acceptance. Physical branches also need
  numerical acceptance and matching sensor configuration. `FeedbackPlan{R}`
  and `FeedbackApplication{R}` carry the receiver type through preparation.
  The two receivers share command identity, order and FITS checks. Graph
  reference checks and pupil equivalence remain specific to each receiver.
- `424ffc51` gives `SystemdOwners` one job parser. A malformed job list fails
  the query. Cleanup selects only start jobs for the specified invocation
  and unit. Each caller retains its own deadline.
- `25ec9ac2` defines `request_states` on native profiles. Lifecycle requests
  admit Prepared or Connected. Actions require Connected. A fresh Status
  still has to confirm acquisition readiness after discovery.
- `17c6bdbe` checks that the requested and active controller generations
  match the generation adopted by the operation. Coupled recovery keeps
  one release and requires fresh evidence for each later subset.

### Recovery regression

The scripted transport in `test/test_correction_recovery_client.jl` advanced
both controller generations together while the loop stayed open, either
during the hold or during release. The original single-controller path
sent Close and reported Closed. Seven assertions failed. With the fix,
both cases end Unverified without a Close write. A change seen during
the hold prevents release. A change seen during release leaves exactly
one release write.

At `17c6bdbe` the client checked observed snapshots. The native Close
request carried no expected generation, leaving an interval after the
last readback. An independent source review checked this limit and the
partial-close behavior against the graph owner. The [native recovery
close](#native-recovery-close) follow-up addresses that interval.

### CPU verification

Julia 1.13.5, PipeWireAO 0.9.10 and PipeWireAO_jll 4.0.13+0 ran with
`TMPDIR=/var/tmp`. The package excludes Julia 1.10.14 LTS. Focused checks
overlap the core suite.

| Check | Passed |
| --- | ---: |
| Calibration materialization, graph configuration, recipe, composition and Aqua | 399 |
| CPU graph and pupil feedback and calibration projection in `test/science` with `--threads=4,1` | 116 |
| Lifecycle, systemd owners, session clients, native profiles and dispatch | 1,995 |
| Scripted recovery, controller subsets and observations | 658 |
| Private-core acquisition lifecycle and calibration action endpoint | 111 |
| Live user bus and cooperative stop | 65 |
| Portable managed FGN preparation and cleanup | 23 |
| Complete `test/runtests.jl` under `--project=test` | 16,280 |
| Registered installation and relocation | 316 |
| Installed direct attachment, native Quit and cleanup | 204 |

The full run includes the Git export assertion corrected at `6ec6b3df`.
The missing-object message comes from the deliberately damaged catalog in
`test/test_configuration_store.jl`.

`test/runtime_install_registry.jl --direct-session` fetched `17c6bdbe`
(tree `69848fafe18be68dc7c1d1e973ab734b052ca24e`) from a temporary registry.
Pkg reported 76.2 seconds to precompile PipeWireAORTC with 81 dependencies
already compiled. The first installed CLI invocation took 3.496 seconds
to reject an unknown command. The test used an absolute path because the
temporary Pkg Apps directory was outside `PATH`.

With the software detector, the three successful `systemctl --user start`
calls through readiness took 4.260, 5.512 and 4.290 seconds. Unit staging
and daemon reload precede that interval. The missing provider thread test
interrupted admission as expected. The core suite overlapped installation,
so these observations support no performance comparison.

An exploratory `--compile=min` run exited on signal 11 inside Julia before
the recovery result. The failing and passing regression checks above both
used the normal compiler settings. No accelerator, physical-device or timing
qualification was performed.

## Native recovery close

This follow-up started clean at `21d79447443ccc2410320c434cd4c31791234f37`
on `codex/simplify-julia-rtc` in `julia-rtc`. The other worktrees were untouched.

The regression in `test/media_session_controls.jl` captures a recovery client's
Close, encodes and decodes the native request and supplies an owner snapshot
with a newer, coherently adopted Open. Both assertions failed on the baseline.
MediaSession accepted the stale Close and sent Props. With the precondition,
the same test observes rejection and no write. The matching case sends only
the requested Boolean. The session machine retains the precondition across
dispatch and a refused close cannot trigger an unconditional retry.

The [native request](../HEADLESS_RTC_DESIGN.md#protective-recovery-for-simulated-cpu-graphs--2026-10-27)
checks all controller generations during serialized admission. Independent
review confirmed the scope of serialization and identified mixed first and
ordinary closes as a case to preserve. Tests cover that case, partial closes,
stale unselected controllers, missing expectations and malformed requests.

On Julia 1.13.5 with the same CPU dependencies as above, the focused
`--project=test` control, recovery, MediaSession, allocation and Aqua run
passed 6,736 checks. After adding the client refusal case, the overlapping
runner codec, recovery client, coupled controller and MediaSession controls
run passed 777 checks. Under `--project=. --threads=1,0` the private-core
`media_session_private_core.jl` and `control_endpoint.jl` runs passed all 153
checks. The race reproduction uses a scripted writer. Private cores verify
transport separately. Direct writes outside MediaSession, hardware and
real-time timing were outside this validation.

## Managed graph permissions

The 17 December follow-up started clean at
`4120ad62247f31636f3fef27bacc6ba7779c6946` on `codex/simplify-julia-rtc`
in `julia-rtc`. The 13 pre-existing changes in the main checkout were left
alone. CPU checks used Julia 1.13.5, PipeWireAO.jl 0.9.10 and the PipeWireAO
4.0.13 JLL. Julia 1.10.14 is below the package compatibility bound.

On a private core the regular socket initially exposed zero globals. The
session claimed the separate manager connection and removed its path.
The same process connected again as an ordinary graph host. PipeWire
returned `EACCES` for that connection's Node `set_param` and the graph
callback observed no change. The same Props from the manager connection
reached the callback. An admitted native controller received Status and
still had only read permission on the graph. The test also checks refusal
without a manager connection.

- `test/media_session_private_core.jl` passed 108 checks under
  `--project=. --threads=1,0 -O0`.
- The focused `--project=test` run passed 6,538 checks across MediaSession,
  controls, ingress, effects, transport, objects, allocations, session
  configuration, correction recovery clients and coupled controllers,
  runner codec and Aqua. The expected-generation checks remain in force.
- A separate launch, registered application and session configuration run
  passed 471 checks, including the private core deadline cases.
- The final `test/integration/portable_managed_prepare.jl` systemd run
  passed 29 checks with the CI example plugin from PipeWireAO `44409856`.
  It verified the live FGN coefficient Port, disappearance of the manager
  socket, optional analysis failure handling and owned service cleanup.

The disposable registry installed `e8bfcadd` from tree `9fcc06e7`.
`test/runtime_install_registry.jl --direct-session` passed 316 installation
and relocation checks and 204 graph-free direct attachment and native Quit
checks. Pkg warned that the disposable operator depot was outside `PATH`.
The fixture invoked the installed launcher by path.

Independent review identified two authority boundaries. The manager
descriptor now retains close-on-exec across handoff. At that revision the site
attachment protocol could not reserve an independent core's manager socket.
Installation and activation refused session-controlled graphs there. The
[permission contract](../HEADLESS_RTC_DESIGN.md#managed-graph-permissions)
also describes what remains visible to observers. No CUDA, hardware or
real-time latency qualification was performed.

## Independent core permissions

The next 17 December pass began clean at
`590a524a8eda89b83f04ef029a697325f065744d` on `codex/simplify-julia-rtc`
in `julia-rtc`. The separate main checkout had 13 unrelated changes.
The same Julia 1.13.5 and PipeWireAO versions above apply. CPU only.

Commit `a363bec9` added the [site module](../../runtime/README.md#independent-core-permissions)
and the live attachment checks. Independent review identified competing
access grants and stale privilege on policy unload. The module refuses a
preloaded stock access module or existing clients and destroys the active
manager connection on unload. A private core configured with the stock
module first refused startup with `EEXIST`. Hot replacement was not tested.

- The Meson build with `-Dmanagement=false -Dsite_access=enabled` passed.
  `test/integration/independent_graph_access.jl` passed 19 checks with a
  systemd user manager. A separate publisher exported a Filter before the
  first activation and retained the same Node across two manager processes.
  Its callback received both manager writes. Its own registry writes got
  `EACCES` after each disconnect. A stock core, wrong unit, wrong PID and
  simultaneous second connection by the same MainPID failed admission.
- `test/integration/independent_core_identity.jl` and
  `test/media_session_private_core.jl` passed 121 checks in total, including
  native controller grants, private attachment, cancellation and cleanup.
  The 15 focused test files covering MediaSession, session configuration,
  runtime, registered application, persistent deployment, runner codec,
  recovery and Aqua passed 6,932 checks. The CPU `graph_owner` selector
  passed 121 checks in its separate graph environment.

### Mixed CPU graphs and reset

A disposable `test/graph` fixture used two execution groups. In each, a
software publisher fed a native `scale-f32` chain, then a Julia
`leaky-integrator-f32` graph and a software sink. Both native chains ran
in one host with the CI `ndarray-example` plugin from `44409856`. Each
Julia graph ran in its own process with three default threads. All six Links
used two-element F32_LE vectors and schema `test/mixed/1`. The RTC owned
this private core. This exercised control and negotiation, without a claim
about frame throughput, numerical output or simultaneous data execution.

- Both sink Links initially failed negotiation. The native trace showed
  COLUMN_MAJOR outputs and ROW_MAJOR inputs. Passing the existing
  `--boundary-layout row-major` to each Julia owner fixed both Links.
- Both native chains initially had only `pipewireao.run-control = true`.
  Start and Stop worked. Reset expired in ResetGraphs. Adding
  `pipewireao.reset-control = true` enabled the complete sequence.
- Before `7c6a159d` four new assertions failed. Missing native Run or Reset
  status allowed a write followed by an unknown outcome. After the change
  both cases rejected before sending a request. MediaSession controls and
  both correction recovery suites passed 617 checks. A separate private-core
  run passed 17 parameter owner publication and Quit checks and 18 correlated
  four-stream calibration capture checks.
- The final mixed lifecycle run passed 18 checks including Warmup, Admit,
  Start, Stop, Reset, Start, Stop and Quit. The Julia owners exited cleanly.
  Early test runs forcibly terminated helper processes and produced PipeWire
  teardown warnings. The final run used native Quit and cooperative provider
  shutdown and emitted no such warnings.
- Terminating the common native host while Running caused a required-object
  fault. Status reported Fault. The initial probe expected ordinary Quit,
  but the absent owner could no longer acknowledge Hold. The retirement
  state machine explicitly disconnects in that case. The repeat passed
  15 checks including an unknown client outcome, recorded Quit failure,
  disconnected core and retained Fault. Both Julia owners reported revoked
  bootstrap controllers. No successful Quit was inferred from disconnect.

### Installation and startup observations

`test/runtime_install_registry.jl --direct-session` registered `a363bec9`.
All 316 installation and relocation checks and 204 installed direct-session
checks passed, including native Quit, forced session loss and rejection of
missing provider placement. That installed detector had no managed graph.
Pkg warned about the disposable app directory outside `PATH`. The test
invoked its launcher directly. The subsequent two-line control guard in
`7c6a159d` was exercised from source by the controls and graph checks above.

These are development observations on a shared CPU host with other Julia
jobs active. They cover different boundaries and cannot be added together.

| Measurement | Observed time |
| --- | --- |
| Pkg precompile of the registered RTC with 81 dependencies cached | 109.4 s |
| First invocation of the installed operator CLI | 3.79 s |
| Installed software detector, start services and admit session | 4.77, 4.55, 4.54 s |
| Cached `using PipeWireAORTC` at `7c6a159d` in three fresh processes | 1.326, 1.308, 1.309 s |
| Cached mixed fixture, first script statement to Ready | 24.71 s |
| Same run, private core available and manager claimed to Ready | 20.35 s |

Cached runs used `--startup-file=no --compiled-modules=strict --pkgimages=existing`.
The import used the root project and a single default thread. The mixed run
used `test/graph` and repeated all 18 lifecycle checks. From the manager
claim, the harness finished launching children and writing configuration at
2.26 s. MediaSession construction finished at 3.17 s. The owner connection
phase ran from 4.51 to 19.09 s, Link connection started at 19.15 s and the
session awaited admission at 19.64 s. The two Julia owners reported 3.37
and 3.41 s preparing their graphs, almost entirely compilation. They ran
concurrently. This does not account for the whole owner wait. Instrument
each owner's bootstrap milestones before attributing the remaining time.

No instrument application, HIL simulator, GPU, hardware or real-time
performance was qualified. The independent access test used a retained
Filter and real systemd services. Full mixed operation on an independently
supervised instrument core remains unverified.

## Graph owner startup

The 17 December investigation started at
`d11eff2a44bd963b204ff8d32d8f33e43518c706` in the clean `julia-rtc`
worktree on `codex/simplify-julia-rtc`. The main checkout at `22c2c62f`
kept its 13 unrelated changes. The test used Julia 1.13.5, FilterGraphs
0.11.9, FilterGraphAlgorithms 0.13.14, FilterGraphPipeWire 0.5.23,
PipeWireAO.jl 0.9.10 and PipeWireAO JLL 4.0.13. Julia 1.10.14 is excluded
by the RTC project.

### What the timer includes

`ConnectOwners` runs one task per bootstrap owner. Each task waits for
Prepared and evidence that its controller is admitted, then submits Connect
and verifies the correlated Connected reply. The phase ends when all tasks
complete. Link creation follows later.
Both owners were preparing concurrently. Adding their individual wall
times would count much of the same interval twice.

The previous [mixed CPU probe](#mixed-cpu-graphs-and-reset) invoked
`GraphOwner.main` directly. Repeating that path with
[graph startup timing](../SYSTEMD_SESSION_STARTUP.md#timing-a-julia-controller-startup)
enabled reproduced 14.66 s in ConnectOwners. Per owner, graph preparation
averaged 3.44 s, entering the prepared graph 1.81 s and constructing the
disconnected node 5.01 s. Julia reported compilation during nearly all
of those intervals. A separate run observing the native bootstrap states
spent 15.42 of 16.41 s reaching the last Prepared observation. The last
pending Connect to the final Connected observation took 0.99 s.

### Comparing the same graph workload

The same two branches ran with the [existing installer workload](../../src/deployment/graph_startup.jl).
The probe called `stage!`, `precompile!` and `configure_owner!` with
one generated workload per Julia owner. It used a minimal export and the
graph test project, without an installed instrument or systemd launch.
The cache reduced graph preparation to about 50 ms and disconnected node
construction to about 15 ms per owner before any source changes.

A separate `--trace-compile-timing` run identified `run_prepared`,
the owner entry point and dispatch of the concrete Connect event. The
graph extension now precompiles the live entry signatures using the
default bootstrap runtime type. The bootstrap workload covers Connect
alongside Quit. No live owner or core is needed to compile those methods.
The real controller identity, generation, negotiated formats and
acknowledgements are still required for admission and control.

For each revision the probe launched three fresh sessions sequentially.
The parent used `--threads=1,0` and the Julia owners `--threads=3,0`.
All used `--startup-file=no --compiled-modules=strict --pkgimages=existing`
and `--project=test/graph`. Timing began after the core was available and
the manager connection was claimed. The owner interval runs from
ConnectOwners to CaptureParameters. Ready requires the native Admit reply.
The session task sampled owner observations between duty cycles. These
measurements include scheduling and sampling delay.

| Graph package image loaded | Owner interval (s) | Ready (s) |
| --- | --- | --- |
| Baseline, runs 1–3 | 3.130, 3.106, 2.955 | 8.709, 8.723, 8.541 |
| Updated, runs 1–3 | 1.729, 1.409, 1.650 | 6.965, 6.815, 6.514 |
| Median before → after | 3.106 → 1.650 | 8.709 → 6.815 |

All six runs passed the 18 mixed lifecycle checks. The median owner
interval fell 47% and median Ready time fell 22%. The median interval
from the last pending Connect observation to both owners Connected fell
from 0.88 to 0.55 s. Entering the prepared graph took 63–75 µs per
owner in the updated runs. The baseline averaged about 0.82 s. The final
diagnostic trace no longer showed compilation of the three targeted
signatures. The change leaves no additional process or persistent task.

With the updated code, a single bare launch still spent 12.57 s in the
owner phase and reached Ready at 17.01 s. Preparing the graph and
constructing the disconnected node still took 3.43 and 4.99 s per owner.
The larger gain requires the existing graph-specific cache. Both the
updated bare launch and the separate trace run passed 18 checks each.
`test/owner_bootstrap.jl` passed 92 checks on a private core, including
a comparison of the inferred runtime type against the live owner. The
CPU `graph_owner` selector passed all 121 checks.

One forced `Base.compilecache` rebuild of the graph extension took
3.21 s before and 4.80 s after. Its shared object grew from 0.64 MB
to 4.34 MB. Each generated graph workload's shared object shrank from
16.0 MB to 13.9 MB. Workload compilation and qualification took about
14–16 s per owner in these test exports. These individual observations
do not establish total installation cost. Timings are diagnostic on a
shared development host. They do not establish instrument startup,
real-time latency or hardware performance.

Keep [MediaSession](../architecture.md) responsible for application
admission and exact Links. The dominant bare-launch costs occurred in
the Julia owners before Link creation. The measurements do not compare
session managers. Replacing the session manager would still require
the owner lifecycle and graph preparation.

## Instrument graph caches

On 2026-12-17 the CPU investigation started from `5845622b` in the clean
`julia-rtc` worktree on `codex/simplify-julia-rtc`. The separate RTC
checkout had 13 unrelated changes. The instrument checkout on `main` at
`63de4419` already had 50 changed paths. Tests read its working profiles
and wrote only disposable exports. No running systemd RTC or graph service
was available for observation. Existing installed files and services were
left in place.

The installed Classic CPU application with RTC 0.7.42 on Julia 1.13.5
had a native graph image. With the service load path and a fresh first
depot, Julia rejected that image because the matching compiled
`AdaptiveOpticsCalibration` dependency was gone. The module loaded from
source. Three historical CAL2 installations on Julia 1.13.3 lacked their
RTC 0.7.30 source package. Six other CPU candidates referenced an absent
Julia 1.13.4 executable. An image in any of those directories is insufficient
evidence of a cache hit.

A fresh Classic export with registered RTC 0.9.1 loaded its native image
with the build depot present. Withdrawing that depot lost the compiled
graph extension and reproduced the fallback. The [installer change](../../src/deployment/graph_startup.jl)
at `450840e7` reuses the RTC installer’s hard-link or copy step after
qualification. The [regression test](../../test/test_graph_owner.jl) failed
before that change and passed afterwards. It also checks source fallback
without repeating offline qualification. This changes no package bounds.

### CPU test method

Use Julia 1.13.5, CPU host declarations and `tools/build.jl` from the
instrument checkout. The resolved environment included FilterGraphAlgorithms
0.13.14, AdaptiveOpticsCalibration 0.18.1, AdaptiveOpticsSim 0.4.5 and
PipeWireAO_jll 4.0.13+0. These versions describe the run. No CUDA or AMDGPU
package was selected. The RTC project excludes Julia 1.10.14 LTS.

For each exported owner run `GraphStartup.precompile!` with the application
project and the final arguments. Use `GraphStartup.configure_owner!` and
replace the graph main call with a probe after the generated preload. Run
that command with the declared thread count, `--compiled-modules=existing`,
`JULIA_LOAD_PATH=@:@stdlib`, a new writable depot and access to package
sources and artifacts without the shared compiled caches. Check the loaded
module root, the selected cache path and the role-specific
`ExportedGraphWarmup.so` mapping in `/proc/self/maps`. See the
[operator check](../SYSTEMD_SESSION_STARTUP.md#timing-a-julia-controller-startup)
for the equivalent journal diagnostic. These checks stop before live
bootstrap, Link negotiation or actuation. They measure no startup deadline.

Classic passed this probe using the local RTC installer with the registered
application and again after a complete `SessionInstall.install` using the
committed RTC tree `b667aea5`. The generated systemd unit matched the
activation SHA-256. The managed Copper export and both CAL2 roles
(`cal2-llowfs`, `cal2-scc`) passed the per-owner probe with the local
installer and registered RTC 0.9.1 application. CAL2 needed the matching
camera input set described below.

The original GPI2 and fitted dual SPIDERS SCC workloads exposed a separate
qualification error in FilterGraphPipeWire 0.5.23. A dense projection using
wider accumulation was outside recovery's accepted plan types. The specific
linear projection is stateless. It preserves the upstream reference flags,
including pending constraint feedback. FilterGraphPipeWire commit
`6ce808e` on `codex/wide-projection-recovery` in the `graph-recovery`
worktree adds that dispatch to the clean release tag `4317b00`. The public
checkout on `main` at `3da163c` had four pre-existing changes. All four
flag combinations failed on the release. All 54 checks in
`test/recovery_feedback.jl` passed with the fix.

Two current instrument selections failed before graph cache generation.
CAL2 rejected the LLOWFS camera schema. An isolated export with the
`cal2/generated/camera-cred2-f32` input directory from instrument commit
`59afb01` matched the selected calibration. Nominal SPIDERS rejected
changes outside the calibrated graph's output exports. Its mirror command
declarations changed. Use the [instrument migration record](https://github.com/DarrylGamroth/adaptive-optics-simulations/blob/63de4419a92e09246ae6fc34b3be38e4d4f11139/MIGRATION.md)
when reconciling those inputs. Neither check was disabled. No calibration,
scientific graph or installed application was overwritten.

### Verified native images

The GPI2 and fitted dual SPIDERS reruns used the committed RTC and
FilterGraphPipeWire trees (`b667aea5` and `78742e29` respectively).
Every listed owner mapped its own native workload. Sizes are the observed
shared objects in bytes, excluding dependencies.

| CPU profile | Role | Image bytes | Check |
| --- | --- | ---: | --- |
| REVOLT Classic simulator | `julia` | 37,303,856 | Full temporary installation |
| REVOLT Classic simulator | `julia` | 39,378,112 | Registered application, local installer |
| REVOLT Copper managed | `julia` | 35,104,840 | Registered application, local installer |
| CAL2 simulator | `cal2-llowfs` | 27,022,016 | Matched camera inputs |
| CAL2 simulator | `cal2-scc` | 33,777,800 | Matched camera inputs |
| GPI2 simulator | `julia` | 69,316,528 | Rebuilt with recovery fix |
| SPIDERS fitted dual controller | `scc-differential` | 16,133,352 | Rebuilt with recovery fix |
| SPIDERS fitted dual controller | `spiders-scc` | 71,930,048 | Rebuilt with recovery fix |

The six focused RTC files passed 644 checks covering the graph owner,
registered application, site runtime owners, persistent graph deployment,
application composition and runtime export.

### Missing dependency image

In the disposable Classic export, withholding the installed
`AdaptiveOpticsCalibration` compiled directory as well as the shared
compiled caches reproduced a Julia build ID rejection. The generated
launcher reported `source fallback` and loaded the workload with no
native workload image mapped. An explicit offline `qualify()` then
completed CPU graph preparation using the ordinary package sources.
This combined process took about 300 s on a busy development host.
It includes offline work that normal launch skips. The observation
establishes functional fallback only.

The registered installation and relocation selector
`julia --startup-file=no --project=. test/runtime_install_registry.jl`
passed 316 checks. Pkg warned that the temporary operator depot's bin
directory was outside PATH. The test invokes the installed launcher
directly and passed without a PATH change.

## Integration with main (18 December 2026)

The isolated `rtc-main-integration` worktree first combined `32f95faa` with
`codex/simplify-julia-rtc` at `ad6e6c04`. Main advanced during verification.
The final merge `f3920cb1` on `codex/rtc-main-sync-20261218` uses `a800bbd3`
as its first parent. It keeps the partition checks and graph topology
publication, including feedback delay and startup parameters. The removed
supervisor affinity helper no longer has a test. The export test loads
its shared optical fixture once. The 13 pre-existing local edits in the
main checkout were excluded.

Julia 1.13.5 used three default threads, one OpenBLAS thread, PipeWireAO
0.9.10 and PipeWireAO_jll 4.0.13+0. Cached registries supplied dependencies.
Run the [core and installation selectors](../../AGENTS.md#validation) with
a short temporary directory. Use a host that permits private Unix sockets.
The sandbox timed out starting a private core and denied a fixture bind
with `EPERM`. Host reruns used the original deadlines.

- The first integration passed the [CPU graph-owner selector](../../test/graph/README.md)
  (121 checks). The independent core identity and MediaSession private-core
  tests passed 121 checks. The systemd CPU isolation fixture passed seven.
  The [native access module](../../runtime/README.md#independent-core-permissions)
  passed 19 checks in `test/integration/independent_graph_access.jl`,
  including rejection of direct writes across two manager launches.
- The final merge changed only graph metadata, its documentation, the
  session configuration tests and the shared optical test fixture relative
  to that first integration. The core suite passed 681 test sets with
  16,319 assertions, including Aqua, isolated placement and generation-guarded
  recovery Close. Two concurrent tests have variable assertion counts.
  The missing Git object diagnostic came from the deliberate retrieval
  failure in `test/test_configuration_store.jl`. Separate configuration
  and export runs passed 229 and 283 checks with no fixture redefinitions.
- `test/runtime_install_registry.jl --direct-session` used a private registry
  with tree `68bcb8f9ff567673a9467238ac630d99ed260de5` for the merge.
  Installation and relocation passed 316 checks. The operator CLI was
  invoked by absolute path outside the normal search path.
  The software detector on a private core passed 204 direct-session
  checks, including native Quit, discovery withdrawal on abrupt exit
  and rejection of a missing provider thread.

These checks cover CPU software and temporary user services. They do
not qualify physical devices, accelerator execution or target-host timing.

## Release compatibility for 0.10

The `rtc-release-20261218` worktree on `codex/release-rtc-0.10.0` started
at `03570c32`. The 13 changes in the original checkout stayed outside the
release. The software checks used Julia 1.13.5 on CPU.

- At registry revision `bc8e991`, AdaptiveOpticsSimPipeWireHIL 0.6.1 accepts
  only RTC 0.9. A local 0.6.2 candidate based on `de0fd4c` widens that
  range to 0.9 and 0.10. With this candidate, the science environment
  resolved registered AdaptiveOpticsCalibration 0.18.2, AdaptiveOpticsSim
  0.4.6, Proper 0.4.7 and FilterGraphPipeWire 0.5.23.
- The wide feedback projection test in `test/recovery_feedback.jl` rejected
  all four origins on registered FilterGraphPipeWire 0.5.23. All four
  passed on candidate `577f61b` with FilterGraphAlgorithms 0.13.14. Use
  the fixed graph package for recovery through wide CPU projections.
- The instrument migration in `instrument-rtc-20261218` on
  `codex/rtc-010-compatibility` starts at `83c846f`. It moves the archived
  extrapolator fixture into the instrument tests and permits both RTC
  versions in the five instrument projects and optical test environment.
  No instrument reader is required in the RTC.

The first candidate `2c14f005` passed 16,403 core checks in 681 test sets.
The private registered installation passed 313 installation and relocation
checks and 204 direct-session checks. The HIL extension candidate `17d4c44`
passed 154 managed tests. The instrument branch at `48f8a6e` passed 304
calibration bundle checks, including 15 archive and allocation checks.
The older standalone calibration script still expects retired configuration
paths. Use `test/calibration_bundles.jl` for the historical comparisons.

Registry update `a49ee36` arrived before tagging. The RTC now also accepts
FilterGraphAlgorithms 0.14.0, FilterGraphs 0.12.0 and FilterGraphPipeWire
0.6.0. Both graph sets passed all 121 [graph owner checks](../../test/graph/README.md).
The priming fixture uses the sensor's flux vector to check camera ownership
through a dense projection with both sets. The core runtime is unchanged.

- At instrument revision `83c846f`, Classic, Copper and GPI2 use dense
  projections with wavefront sensor layouts. All three graphs prepared
  with the new releases. The preceding packages rejected the port shapes
  on all three and accepted the earlier graphs from `a14fec3`.
- AdaptiveOpticsSim 0.4.6 still requires the preceding graph packages in
  a shared environment. The RTC science tests retain those versions.
  Package resolution alone does not establish graph compatibility.
- FilterGraphPipeWire 0.6.0 still rejected all four wide projection origins.
  Applying the recovery dispatch from `6ce808e` to JuliaFilterGraph
  `9f0a617` passed the four checks and prepared all three graphs on CPU.
  This was a local source check. It does not qualify recovery on 0.6.0.

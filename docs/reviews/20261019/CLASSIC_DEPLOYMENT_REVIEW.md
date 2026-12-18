# Classic registered deployment review — 2026-10-19

## Scope and baseline

Independent review of the in-progress Classic CPU JFG / CUDA AOS migration,
against [REGISTERED_RTC_MIGRATION.md](https://github.com/DarrylGamroth/pipewireao-rtc/blob/fdc2c559c7755b89ac58b9dfe823761cb406fc96/docs/REGISTERED_RTC_MIGRATION.md),
[CLASSIC_REGISTERED_DEPLOYMENT.md](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/CLASSIC_REGISTERED_DEPLOYMENT.md),
RTC-ARCH-024/025 and RTC-DEV-003/004/006/009/013/021/022/030. This review examines
source behavior and focused software checks. It does not establish physical
authority, optical accuracy, cadence, latency, or hardware qualification.

| Repository | Worktree | Baseline and reviewed state |
| --- | --- | --- |
| PipeWireAORTC | `PipeWireAORTC-classic-20261019` | `fdc2c559c7755b89ac58b9dfe823761cb406fc96` plus ongoing changes, branch `codex/classic-registered-20261019` |
| JuliaFilterGraph | `JFG-classic-20261019` | `71585ee` plus four modified FilterGraphIsland files, branch `codex/classic-deployment-20261019` |
| AdaptiveOpticsSimPipeWireHIL | `AdaptiveOpticsSimPipeWireHIL-classic-20261019` | Clean `48407618405ce8e906f245b59fd49d5a9ba5c00e`, compared with main `3c3de5b` |

The RTC and JFG changes existed before this reviewer began. They were preserved.
Only this review document was written by the reviewer. No services, registries,
package environments, or production files were changed by the reviewer. Source
files continued to advance during the review; finding dispositions below name
the observed remediation separately from the initial finding.

## Findings

### CL-R01 — Registered environment validation accepts an incomplete, unsealed environment

- **Severity:** P2, deployment contract defect.
- **Confidence:** high; directly established from the initial implementation.
- **Authority:** AAR-01 in the registered migration contract requires immutable
  registered dependency closure and a relocatable application. The new helper
  describes its result as a validated immutable application environment.
- **Affected code:** `application_environment` in
  `src/configuration/deployment_configuration.jl`, initially lines 172–194;
  installer and registered launch paths trust this result.
- **Observed evidence:** the initial helper accepted a Project containing the
  required PipeWireAORTC dependency and a Manifest containing only
  `manifest_format = "2.0"`. Its loop iterated
  `values(get(manifest, "deps", Dict()))`, so absent dependencies produced no
  rejection. It also did not require either environment file to be included in
  the deployment artifact hash mapping. Existing artifact validation checked
  only entries supplied in that mapping.
- **Derived consequence:** validation could certify a missing dependency closure
  or allow an environment change without invalidating the sealed deployment.
  This does not prove that a malformed application would reach live admission;
  loading could instead fail later. It does invalidate the claimed cold
  immutable-environment check and moves errors beyond the intended boundary.
- **Remediation:** require sealed Project and Manifest hashes, a nonempty
  dependency mapping, exact direct dependency UUID resolution, immutable tree
  identities for non-bundled packages, and a present transitive dependency
  closure. Preserve legitimate Julia standard-library identities. Reject
  path/repository overrides.
- **Required validation:** positive registered environment; absent dependencies;
  absent/wrong direct dependency identity; missing tree identity; missing
  transitive dependency; missing/mismatched seal; source overrides; containment.
  Final application acceptance additionally requires fresh registry-only
  instantiate and relocation; a syntactically valid hash is not proof of a
  registered or fetchable tree.
- **Disposition:** accepted by the primary agent and remediated during this
  review. Source inspection confirms the new hash checks, dependency-presence
  checks and UUID/tree checks. The focused post-change check passed with 19
  assertions. CL-R01 is closed for the confirmed empty-closure and missing-seal
  defects; final application provenance/instantiate remains a separate gate.
  No executable pre-change reproduction was retained; the pre-change evidence
  is source analysis, not a claimed fail-before test run.

### CL-R02 — AOS default loaders resolve optional packages from the wrong module

- **Severity:** P1, blocks the selected registered Classic deployment.
- **Confidence:** high; observed in the live startup journal and reproduced in
  a fresh process without services, with the identical invocation passing
  after the change.
- **Authority:** AAR-03/04 require a package-owned configuration/FITS AOS owner;
  optional integrations must preserve cold clients and load through the
  instrument's registered environment. AAR-01 requires an actually runnable
  registered application.
- **Affected code:** `src/owners/aos_owner.jl:157`, the three default
  `Base.require` calls for AdaptiveOpticsSim, AdaptiveOpticsSimPipeWireHIL and
  CUDA. The defect is present in committed `8ed4358`, published as RTC 0.1.2.
- **Observed evidence:**
  `/home/dgamroth/.local/state/classic-registered-20261019/session-integration-002-simulator.log`
  records the simulator exiting with status 1 at 13:58:14 after
  `Cannot load ... AdaptiveOpticsSim into module PipeWireAORTC.AOSOwner ...
  because package PipeWireAORTC does not have AdaptiveOpticsSim in its dependencies`.
  The owner resolved each optional package relative to its own package module,
  where these packages are weak dependencies. Declaring them directly in the
  application environment did not authorize that package-relative load.
- **Derived consequence:** startup cannot complete the selected AOS owner or
  reach session admission. CPU loading fails at the same first import; the CUDA
  default also used the same incorrect resolution context.
- **Coverage gap:** the initial declaration/load-order test injected fake
  `load_science` and `load_cuda` callbacks. The scientific preparation tests
  imported AOS/HIL before calling preparation. Neither exercised the actual
  `_main` default loaders. The first independent review missed this path;
  its earlier source-only conclusion did not establish entrypoint execution.
- **Remediation:** resolve the three optional imports through `Main`, using the
  application's direct dependencies, matching the existing GraphOwner loader.
  Keep the bootstrap call before imports and keep optional packages as weak
  dependencies of PipeWireAORTC. Publish a new immutable RTC version; do not
  rewrite the already published 0.1.2 tree.
- **Required validation:** a fresh process that imports only PipeWireAORTC,
  calls `_main` with its real default loaders, checks the AOS extension becomes
  available, verifies CPU does not load CUDA, and verifies the CUDA selection
  loads CUDA after bootstrap. Repeat actual isolated registered startup with
  the new release before claiming deployment readiness.
- **Disposition:** source fix independently verified. A fresh-process invocation
  with the actual application `simulation.conf` and only bootstrap transport
  and the final scientific loop substituted exited 1 before the patch and
  exited 0 after it, printing `DEFAULT_LOADER_REACHED_RUN`. The same command,
  environment and configuration were used for both runs. The new maintained
  regression passed independently in fresh CPU and CUDA processes (22 and 21
  assertions). These runs do not start a service or compute on the GPU. Final
  immutable release and live admission were still open deployment gates at that
  loader-only snapshot; final deployment evidence below closes the selected path.

## Reviewed obligations and evidence limits

### CL-R03 — Integration adoption oracle can accept the previous parameter generation

- **Severity/confidence:** P2, high; confirmed test-oracle defect.
- **Evidence:** the initial `adopted` helper in
  `test/integration/registered_classic.jl` accepted any positive requested
  generation equal to active generation. Installed native `session.lua`
  `parameter_update` deliberately acknowledges transport submission with absent
  generation and `active_adoption_observed=false`. The previous already adopted
  generation therefore satisfies the helper before the new payload is applied.
  This affects both the engineering-offset probe and restoration claims.
- **Remediation/disposition:** the primary agent now queries and saves the
  requested generation immediately before each parameter submission and requires
  the later requested generation to exceed that baseline, with active equal to
  requested. The reviewer inspected this change and the retained integration005
  receipts: probe baseline requested/active 0/0 advanced to 1/1; restoration
  baseline 1/1 advanced to 2/2. CL-R03 is closed for the stale-generation oracle.
  These receipts prove native active adoption; no independent numerical output
  comparison is implied.
- **Required validation:** save both baseline and new active-generation receipts
  separately for probe and restoration. Keep the same-gain property check;
  native property mutation already uses its stronger value/adoption predicate.

### CL-R04 — AOS omits the saved-report cursor required by native reset

- **Severity/confidence:** P1, high; confirmed source/policy incompatibility.
- **Authority:** [LIVE_CONTROL_NATIVE.md](https://github.com/DarrylGamroth/pipewireao-rtc/blob/fdc2c559c7755b89ac58b9dfe823761cb406fc96/docs/LIVE_CONTROL_NATIVE.md) defines
  report-generation/report-sequence as the last successfully saved report,
  including a saved empty report after reset. The native bootstrap design also
  fences successful ordinary-source Quit behind cleanup and report publication.
- **Affected source:** `ext/PipeWireAORTCAOSExt.jl:118` (`consume_control!`),
  reset and finite-completion branches, and owner finalization. RTC 0.1.3 has no
  report publication or `SourceControl.report_ready!` call in this extension.
- **Observed source evidence:** `NativeSourceControl.Mailbox` initializes its
  report cursor to generation 1/sequence 0. Successful stopped reset increments
  the HIL generation, but AOS publishes the new live cursor with the unchanged
  mailbox report cursor. Native `ao-owner.lua:500` requires live/report cursor
  equality for reset or completed snapshots and otherwise rejects with
  `Source completed before report publication`. A first successful scientific
  reset therefore produces live generation 2/report generation 1. Finite
  completion has the analogous sequence mismatch.
- **Live fail-before evidence:** integration005 with immutable RTC 0.1.3 reached
  Ready, Running, scalar and parameter adoption, and Stop. Its retained
  `session-integration-005/reset.json` records native `ok=false`, state `Fault`,
  and `ao-owner.lua:501: Source completed before report publication`. The
  reviewer read this receipt and the driver log independently. Session UUID:
  `d13e068e-d2c5-4f55-865f-9812bd318a02`; unit:
  `pipewireao-session@b30117deade5.service`; invocation:
  `82ce6f2a27e445189f21413612f2684b`. The retained stage is under
  `/home/dgamroth/.local/state/classic-registered-20261019/`.
  This confirms the earlier source-derived finding; integration003 had failed
  before reaching this operation.
- **Remediation:** preserve the existing report contract: save an appropriate
  report before advancing the advertised report cursor on preparation/reset,
  finite completion and finalization. Merely advancing the cursor would falsely
  advertise a saved report. Any intentionally different source contract needs
  explicit versioned agreement with its native consumer.
- **Required validation:** successful reset has a saved report matching its new
  generation/sequence zero; finite completion has a report at the final adopted
  cursor; write failure must not acknowledge report readiness or successful
  terminal cleanup. Exercise the actual native reset after the source fix.
- **Disposition:** source remediation independently reviewed and its focused
  checks rerun successfully: 72 cold-owner assertions and 34 optional-extension
  assertions. The new operational report is written by same-directory temporary
  file plus `Base.rename` before advancing report readiness or acknowledging
  reset. Its initial cursor is saved before the source Props are exposed;
  finite completion saves the final adopted cursor. Finalization closes optical
  and HIL resources before writing the final paused record, and retains cleanup
  or write errors so bootstrap cannot claim successful Stopped. The retained
  owner cursor is updated immediately after plant reset, before optional optical
  rewarming; an unresolvable generation is recorded as unknown with an error.
  Failed-save tests preserve the previous report cursor and pending Reset,
  produce no acknowledgement, and preserve a conflicting destination directory.
  An actual `run_owner` preparation failure is checked before Prepared, with
  primary and final-write errors retained. The source defect is remediated;
  RTC 0.1.4 is registered with tree
  `d17681c169bc8c7a05027e598af1eb79f9029e98`. Integration007 supplies the
  independently inspected native reset pass-after: `reset.json` has `ok=true`,
  completed outcome and state Ready; `graph-reset.json` has source/report cursor
  2/0, held and not completed, and `reset-report.json` has the same cursor and
  source instance `7962115913828068274`. `running-after-reset.json` confirms
  subsequent Running. CL-R04 is closed for the demonstrated native reset defect.
  This does not claim live finite-completion or the later observer/shutdown gate.
  Session UUID `b153dc95-3e52-4b80-812b-f24b28812594`, unit
  `pipewireao-session@235b1fdb2a91.service`, invocation
  `7c4fd6df2b5249b0a485a1c25f5353cf`; receipts are in the retained
  `session-integration-007` stage.

### Integration driver follow-up

The maintained `test/integration/registered_classic.jl` now reads native source
snapshots and separately checks the saved report's generation, sequence, and
source instance at held preparation and successful reset. Its snapshot decoding
matches the retained integration005 Props representation. Native receipts and
snapshots remain the authority for lifecycle success; the saved file is checked
as supporting evidence. Restart and final Stop additionally require progress in
the new acquisition generation.

Integration005 also demonstrated that native Quit can reject an already Fault
session. The primary agent's exact-session emergency cleanup is retained in
`session-integration-005/emergency-cleanup.json`; it reports cleanup complete
while retaining the original failed phase and service exit condition. The
driver now makes one native shutdown attempt and, on failure, performs bounded
`W.stop!` on its exact attached handle. A failure to write diagnostic evidence
cannot skip that cleanup attempt; shutdown, diagnostic and cleanup errors are
retained. This is fault cleanup, not automatic readmission or a native retry.

### CL-R05 — Test observer requests an incompatible fixed buffer count

- **Severity/confidence:** P2 test-harness defect, high confidence. This is not
  a defect in the registered RTC 0.1.4 production owner.
- **Affected code:** `_classic_buffer_parameters` in
  `test/integration/classic_observation.jl`, as published at `572c553`.
- **Observed evidence:** integration006 failed in observer attachment before
  reaching Reset. The helper requested exactly two buffers. The capacity-one
  native queue requires its retained capacity plus two buffers, hence three;
  the source is `module-queue.c`'s `max_buffers + 2u` parameter. The reviewer
  inspected the retained C regression and independently reran it against all
  eight serialized helper buffer parameters. Intersection with the modeled
  queue parameter fails with `-EINVAL` (-22) for the old fixed request and
  succeeds with result 0 and negotiated count 3 for the corrected request.
  Reproduction source and output are retained at
  `/home/dgamroth/.local/state/classic-registered-20261019/classic-observer-buffer-negotiation.c`
  and `classic-observer-buffer-negotiation.log`. This is a focused SDK POD
  intersection check; sample delivery still requires the live application.
- **Remediation/disposition:** the helper now uses range default 3/minimum
  2/maximum 64, declared stride and memory types, matching the canonical GUI
  `sample_observation/parameters.rs`. Explicit Acquisition metadata version 2
  matches the SDK's prior default. Source review found no weakened default
  oracle: the driver still selects all eight streams, requires at least two
  advancing sequences each and a shared detector/slopes/flux/validity acquisition
  identity, and retains format/schema/rate/payload/finite/Boolean checks. The
  optional stream subset is used only for diagnostics. Moving observation after
  Reset/resume preserves reset and final Stop requirements. Integration006's
  final ledger records phase `stopped`, service success and cleanup complete;
  integration008 subsequently passed all eight sample-delivery checks and clean
  retirement, as recorded below. CL-R05 is closed for this bounded helper defect.
- **Reviewed helper fingerprints:** `classic_observation.jl` SHA-256
  `e08b5583752d1d18f059857936b826f9014a98581ddc12599064decfef85e9b1`;
  `registered_classic.jl` SHA-256
  `e786e976980c09158bd3c40d3bac67a12aca7d853977af0e0d2a40f46effe649`.

### CL-R06 — Observer helper lifecycle crash, bounded remediation verified

- **Severity:** P1 integration-harness failure, not an established production
  owner defect.
- **Confidence:** high for the observed client crash and bounded pass-after;
  native root cause remains unproven.
- **Affected code:** `test/integration/classic_observation.jl`, trigger ordering
  and resource retirement before the correction described below.

After the successful native Reset/resume recorded above, Julia observer client
PID 3788205 received SIGSEGV in native `do_trigger_driver`, dispatched through
`flush_queues` on a native loop. The retained log is
`/home/dgamroth/.local/state/classic-registered-20261019/session-integration-007.log`;
the library belongs to artifact `3c63168ffd94740be1e2ea34c1eaf12a9468622a`.
This is an observed client crash, not evidence that the scientific owner or
private core crashed. The overall integration driver did not reach its final
Stop/Quit checks.

A possible final-trigger lifetime race remains a hypothesis: the helper submits
new triggers before testing sample completion, so a successful iteration can
immediately enter teardown with new asynchronous native work outstanding.
`pw_stream_trigger_process` queues `do_trigger_driver` on its data loop;
`pw_stream_destroy` explicitly removes invokes from its main loop. The reviewed
node teardown uses `pw_loop_locked`, whose implementation takes a mutex and
calls its function directly, without draining queued invokes. These source
observations identify a discriminating investigation; they do not establish
that this mechanism caused the retained crash. Detector-only and three full
eight-stream debugger probes initially exited normally, but those results were
confounded by an attached GUI. An unchanged helper with the GUI absent then
reproduced the original `do_trigger_driver` SIGSEGV (PID 3862232), retained in
`classic-observer-nogui-before-1.log`; its next two probes passed. A separate GUI
difference is that its tick requires both Streaming and an active link before
triggering; the Julia helper originally checked only `is_driving`.

The corrected helper checks completion before further triggers and requires both
Streaming and an active link. It implements the canonical GUI retirement
protocol: remove its links, await Core Done, disconnect its streams, await Core
Done again, stop/join its owned callback loop, then release rooted streams,
callbacks and remaining resources. Failed retirement fences remain errors after
cleanup is attempted. Independent source review accepts this normal retirement
sequence; abnormal core-loss cleanup is not qualified by the present tests.

**Disposition:** bounded observer qualification is closed. Three GUI-absent
plain-process probes and three GUI-absent GDB repetitions with
`MALLOC_PERTURB_=165` passed for all eight streams and exited normally; the
reviewer inspected the retained `classic-observer-nogui-after-{1,2,3}.log` and
`classic-observer-gdb-perturb-after.log`. Full integration008 then passed 42/42
assertions with the corrected helper. These are observed pass-after results for
the combined harness correction. They do not isolate which change prevented
the crash, prove the native lifetime mechanism, or establish blanket SDK safety.
No production SDK or RTC runtime change was made for CL-R05/06. Final helper
SHA-256: `5f5aab34333b08988789b49119a22996dbdc5259cb1c02795f5aad15ac045932`.

### Final bounded live acceptance — integration008

The reviewer independently inspected `session-integration-008.log`,
`qualification.json`, `observation.json` and `final-launch.json` under
`/home/dgamroth/.local/state/classic-registered-20261019/`.
All 42 lifecycle assertions pass: held Ready, source release, scalar submission,
new parameter generation adoption and restoration, Stop, Reset, resumed Running,
all-eight observation delivery, final Stop and shutdown. Each observation product
has at least two advancing samples; the SHWFS group shares acquisition generation
2/sequence 71. Payloads are finite and validity is canonical Boolean. This proves
sample delivery and identity consistency, not scientific accuracy or timing.
The final ledger records phase `stopped`, service result `success`, no error and
cleanup complete. Session UUID `05e97733-4ee1-452a-b02c-c3b64997f37e`, unit
`pipewireao-session@03fff0b17275.service`, invocation
`4548ebf30beb40a4900807740b69a97a`.

The separate `gui-check2-graph.json` shows seven running GUI ndarray streams;
`gui-close-check.log` records that the RTC remains Running after GUI closure.
These receipts support GUI observation without GUI lifecycle ownership. The
primary agent separately reports clean shutdown of the retained integration007
session; this review's complete shutdown acceptance relies on integration008's
inspected ledger.

At final review, `git diff 572c553 -- src ext` is empty: production runtime is
identical to registered RTC 0.1.4 tree
`d17681c169bc8c7a05027e598af1eb79f9029e98`. At this snapshot, pending 0.1.5 carried
corrected tests and documentation. The subsequent release check is recorded below.
Broader startup-cancellation, calibration-restoration, abnormal core-loss,
scientific-parity and timing/physical qualification obligations are not promoted
by this bounded acceptance.

### Final immutable release and retained GUI verification

The reviewer independently checked source commit
`d06010c8a5a3f223a62278714b2cfa647533b558`, registered 0.1.5 tree
`e63114f59bbb20bf1ad0bfa7aad404f883a2de2e`, all 30 sealed application hashes,
absence of path/repository overrides and 31 identical relocated regular files.
All 41 runtime `src/` and `ext/` files match immutable `XnB8N`; the runtime diff
against 0.1.4 remains empty. Actual final logs independently total 1,993/1,993
assertions across 60 testsets, CPU 22/22 and CUDA 21/21. The isolated installation
and sealed relocated validation pass.

Final retained receipts under `gui-session-002` identify session
`fcbaf60c-eb5e-4bfa-a815-3ad623ac0b49`, native unit
`pipewireao-session@78b9be40f481.service` and invocation
`c515aae008e147f2977d0d4acf76f3f8`. The reset report is held at generation 2,
sequence 0, source instance `3871343422673226003`, simulator PID `3993476`.
All eight retained products advance 70→71 with finite/canonical payloads; the
SHWFS group has a common generation 2 identity. GUI graph inspection shows seven
Running ndarray streams; native status is Running/ok and GUI PID `4015903` is
active. The GPU process receipt maps simulator PID `3993476` to the selected
RTX 3080 UUID. Smoke and GUI verification logs both record success.

No operational blocker was found for the selected registered Classic deployment.
This is functional software integration and retained application evidence;
timing, physical qualification and the broader deferred matrices remain excluded.

### Native deadline compatibility check

Live integration attempt 003, unit
`pipewireao-session@a781426e04a7.service`, invocation
`d0b853b330ac4cbf87cc357b0986f321`, faulted before admission at 14:06:36 with
`ao-owner.lua:359: Invalid preparation deadline`. The installed old policy
accepted at most 300 s; the application selected 900 s. Maintained clean
WirePlumber `d20cd2037fda7b5932b0feb58b0af5aef5226a48` already accepts a bounded
3600 s and has a deadline-boundary regression. The primary agent selected that
maintained file in the separate native prefix; `/opt` was preserved.

The reviewer independently executed the exact first block of
`tests/wplua/scripts/ao-owner.lua` with Lua 5.4 through its shared library.
The stubbed identity check always returns false and no timer/native request can
be issued. The old installed file fails the maintained test at 900 s; the clean
file passes. Additional 1 ms/300 s/900 s/3600 s cases reach identity validation;
3601 s, float and string deadlines reject, with pending work cleared. This is a
focused Lua policy check, not a full native WirePlumber test suite.

Reproduction and results are retained in
`/home/dgamroth/.local/state/classic-registered-20261019/review/deadline_check.jl`
and `deadline-check.log`. The selected overlay and maintained source SHA-256 both
equal `5fbedea5a2b6aa44bb911e864e8f66871bdcfe96303c29391d1ba404300333ec`.

## Obligation coverage

The following table preserves allocation at the initial source-review snapshot.
Final release and selected live dispositions are recorded above; unexercised
broader obligations remain separate.

| Obligation | Source analysis | Remaining deployment evidence |
| --- | --- | --- |
| Optional science and early Preparing | GraphOwner and AOSOwner publish bootstrap Preparing before loading optional science; imports use package entrypoints/extensions | Exercise cold startup and cancellation with exact registered releases |
| FITS ownership, types and axes | Declarations bound retained arrays to 512 MiB; artifact preparation bounds snapshot/image extents, requires explicit multidimensional axes, rejects nonfinite and inexact integral/Boolean conversion; the Int32 addition preserves two's-complement packed bytes | Final artifact hashes and exact Classic science comparison belong in the delivery record |
| JFG parameter ordering | `prepare_service_graph` checks all startup bindings, adopts copied values before capture, and closes CPU workers on failure; graph owner closes node before execution | Live parameter submission and observed active adoption |
| Source admission | AOS activates connected streams while its science state remains held; it does not exchange frames until native source control releases it | Exact native session READY proof and pre-release source silence |
| Frame/command ordering | HIL's mandatory exchange remains unchanged from main: publish frame, validate matching command, adopt command, then return; AOS consumes source controls between completed exchanges | Live start/stop/reset and calibration restoration |
| Reset and observation | AOS drains and joins optical work before resetting HIL; HIL clears optional image snapshots under their independent native loop lock; observation has bounded owned snapshots and can drop samples | Attach/stall/detach/reattach comparison on the actual selected application |
| Cleanup | JFG closes the scientific node and CPU execution; AOS stops optical work and closes HIL endpoints; HIL attempts all optional/mandatory resource cleanup and reports failures | Exact owner process/resource absence, including startup cancellation and failed preparation |
| Sole lifecycle authority | New entrypoints implement scientific owner preparation/control only. Existing native WirePlumber and systemd paths retain admission and process ownership | Isolated real service integration with selected native 1.7.1 overlay |
| HIL acquisition preservation | Diff against `3c3de5b` adds optional image ownership; acquisition-source file is unchanged, and mandatory command-adoption body is unchanged | Existing HIL evidence is reusable only with its documented native SDK and package closure |
| Registered installation | Installer selects the application's project and package-owned CLI/template implementation; parameter owner uses the registered entrypoint; config paths resolve relative to the copied application | Final registry-only manifest, clean-depot instantiate, relocate, install, launch and GUI attach |

The initial source review found no additional confirmed defect in the examined
owner, initial-parameter, or HIL merge paths. Subsequent real startup exposed
CL-R02 above; the default-loader regression now covers that missed path. No
claim is made that pending live-service gates passed. GPU preparation and the
final application were being completed by other agents during the first pass.

## Focused independent software checks

Julia executable:
`/home/dgamroth/.julia/juliaup/julia-1.13.2+0.x64.linux.gnu/bin/julia`.
Read-only existing test environment:
`/home/dgamroth/.local/state/classic-registered-20261019/development`.
Invocations used `--startup-file=no --threads=2,0`, with the RTC worktree as the
working directory. This development environment contains path references to the
three reviewed worktrees; it is deliberately not final immutable-deployment
evidence.

| Check | Result | Evidence scope |
| --- | --- | --- |
| `include("test/test_graph_owner_integration.jl")` | Passed: 15 testset assertions plus top-level cold-loading/extension checks | Complete-frame and row-block JFG preparation, square FITS axis order, copied ownership, resulting row outputs |
| `include("test/aos_preparation.jl")` | Passed: 14 assertions | CPU AOS FITS preparation, exact command-induced output, deterministic reset, declaration rejection and cancellation; no service or GPU |
| `include("test/test_aos_owner.jl")`, after CL-R04 | Passed: 72 assertions | Atomic operational report, cursor/identity fields, conflict preservation, cold declarations, FITS ownership and cancellation |
| `include("test/aos_preparation.jl")`, after CL-R04 | Passed: 34 assertions | Saved report precedes report readiness/reset ACK; actual owner rejects initial report failure before Prepared; CPU preparation and deterministic reset |
| `include("test/test_registered_application.jl")` | Passed: 19 assertions | CL-R01 empty-closure/missing-seal rejection, direct identity/tree/source checks, containment and generated launcher selection |
| `test/test_aos_owner_loading.jl cpu` in a fresh process | Passed: 22 assertions | CL-R02 actual default imports, bootstrap-before-import order, AOS extension activation and CUDA remaining unloaded |
| `test/test_aos_owner_loading.jl cuda` in a fresh process | Passed: 21 assertions | CL-R02 actual default AOS/HIL/CUDA imports and AOS extension activation; no GPU computation |
| RTC and HIL `git diff --check` | Passed at the review snapshot | Whitespace only |
| HIL `git diff --quiet 3c3de5b -- src/acquisition_source.jl` | Passed | Acquisition source identical to main |

The HIL integration record reports 1,678 assertions including private-core
transport checks. This reviewer inspected its source changes and evidence
description but did not independently rerun that full suite. The record also
retains the native 1.7.0 incompatibility; the selected native 1.7.1 artifact is
required for its v3 acquisition tests.

## Initial follow-ups and final disposition

1. Immutable package trees, environment/FITS hashes, native prefix identity and
   relocation/instantiate evidence are attached in the delivery record. Final
   0.1.5 closure and sealed copies were independently checked.
2. Selected held startup, release, property/parameter adoption and restoration,
   Stop/Reset, eight-stream delivery and exact shutdown pass integration008.
   Final 0.1.5 retained reset/data/GUI checks also pass. Cold cancellation checks
   retain their software scope; broader live cancellation, calibration
   restoration and loss/readmission matrices remain deferred. Failed attempts
   are preserved and are not promoted to passes.
3. The 900000 ms startup allowance is inherited unchanged. Native deadline
   compatibility and bounded-policy rejection checks are recorded above; no
   startup budget was increased to mask failures.
4. Affected source and actual release/retained receipts were independently
   reviewed after remediation. Physical and real-time qualification remain
   outside this increment.
5. CL-R02 shipped in immutable 0.1.3 and is retained in 0.1.5. Actual registered
   admission and final Running evidence close the selected deployment gate;
   loader-only checks are not used as a substitute for that evidence.

## Reviewed source fingerprints

These SHA-256 values identify the mutable files at the source-review snapshot;
later updates require an explicit affected-file check.

| RTC file | SHA-256 |
| --- | --- |
| `src/owners/graph_owner.jl` | `55095bbcf0dd6b9c5e4c462b77a035e4365c51d13e093ee1af1ae057d833f863` |
| `src/owners/aos_owner.jl` | `8c5df3f3c88c6ce58a322eba78d4c9f7fe6b7542bd96a150bea4977b497a360b` |
| `ext/PipeWireAORTCGraphExt.jl` | `3c42c1941d0c0c95f61a52ea034c68bfb049721857879db19af7898efb92a3e5` |
| `ext/PipeWireAORTCAOSExt.jl` | `9ae1dfd23120a6c2911987c7a4da2e0e4bd4efe8a08473f2886edf10f1d76fa3` |
| `ext/aos/optical_observation.jl` | `51b9e93473062fe31bb8c43ada45a196c5ea52f3070bb96a9a1066a91c0f4d12` |
| `src/configuration/deployment_configuration.jl` | `a22d437c0d70873218d6aecf8dcb8c57096b6b71a2ad702717894631976eefee` |
| `src/deployment/wireplumber_install.jl` | `2b07e5330eeaae3e6038a88115cefb50fa29a260b95d26fc86683eb05382205b` |
| `src/artifacts.jl` | `7777012fb9410d5e0664d8ce11f22e561922010eb8bb40169fe53e57c248b0b6` |

CL-R02 follow-up fingerprints, after the three-call loader remediation:

| RTC file | SHA-256 |
| --- | --- |
| `src/owners/aos_owner.jl` | `46b03815133cc1413a2fc8cb767fa2f7907c2710ebda33fd8b8f1984e9707a74` |
| `test/test_aos_owner_loading.jl` | `94980f15b4bfb0cd1fae2c9ec5ed611bd7216bfa4a98533406bb59024b0e2454` |

CL-R04 follow-up fingerprints, after the report remediation and independent
focused tests (the later registered live pass-after is recorded above):

| RTC file | SHA-256 |
| --- | --- |
| `src/owners/aos_owner.jl` | `8c8e013022f44980d6aa5581e18a311febc328f14e0e0de7082d20dcc09f86c3` |
| `ext/PipeWireAORTCAOSExt.jl` | `94d1a811870aecc4624f4d57531cf8abb46d72544095a35cdc81858d7d056706` |
| `test/test_aos_owner.jl` | `38224f7ff0a6c1029a82d9ed95f55fae59b698529dc2e98cd706ded81fa8e609` |
| `test/aos_preparation.jl` | `5375482f09a660f187866f232adf098e21cd4ea2ce16819be9c4f21dff97b2bd` |
| `test/integration/registered_classic.jl` | `c15512ae6f1b5caccaf6c485c9e8b7f8d4f3ce2f1ba9c5724245ecd55868645b` |

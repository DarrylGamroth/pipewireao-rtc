# PipeWireAO development roadmap

Updated 2026-12-30. The active scope is the non-actuating development RTC.
MediaSession owns lifecycle, exact admission and declared PipeWire Links.
systemd supervises processes. Graph and source owners keep their native
execution and publication responsibilities. Independent WirePlumber can
provide site policy. GUI and CLI tools are clients of the native controls.
[Architecture](architecture.md) ·
[Operating requirements](operations.md#requirements) · [Task index](README.md)

## Current work

PipeWireAORTC 0.10.12 requires PipeWireAO.jl 0.10.1 or later in 0.10 and
[SDK 5.0.2 or later in SDK 5](validation/rtc-review-20261229.md).
The [RTC review](https://github.com/DarrylGamroth/pipewireao-rtc/issues/125)
covered managed Links, telemetry, control identity, launch record recovery
and test reliability. CI runs both live Link selectors and checks combined
line coverage above 90%.

The remaining deployment work is [integrated qualification](https://github.com/DarrylGamroth/pipewireao-rtc/issues/9)
and the [Classic observation queue failure](https://github.com/DarrylGamroth/pipewireao-rtc/issues/13).
Passing the software fixtures alone does not qualify those deployments.

RTC maintains [session protocol cases](../test/data/native-session-v1/README.md)
for the Julia and Rust clients. The shared cases distinguish operations a
client may submit from completions it must be able to observe.
Both clients [reject multiply linked discovery records](SESSION_DISCOVERY.md#discovery-verification-on-29-december-2026)
and require fresh Status before control.

MediaSession drains its ordered object queue with
[PipeWireAO.jl 0.10.1](validation/media-session-events-20261229.md#shared-owner-side-merge).
It checks each binding serial and raw Link identity before merging.
The same release supplies the [selected Link helper](validation/selected-links-20261228.md)
for all five callers.

[Stop and Quit deadline handling](validation/stop-quit-20261229.md) keeps
a displaced Stop's expiry with its own ticket. An outstanding submitted
Hold leads to emergency disconnect to avoid replay.

[Telemetry export and failure handling](validation/telemetry-20261229.md)
now distinguish required detector and command capture from optional viewers.
Raw and templated queues publish the same policy the module uses.

Finite analysis capture on SDK 5 now [limits metadata dropping to owned
discard outputs](validation/analysis-capture-metadata-20261228.md).
Explicit consumers retain source metadata, and registered products keep
their acquisition provenance.

The [optional SRTC worker](CONTROL_ENVELOPE.md#slow-calibration-worker)
uses the parameter owner for startup, serialized computation, mapped output
and shutdown. Array requests return the submitted sequence.
[Scalar recipes](CONTROL_ENVELOPE.md#scalar-srtc-properties) return proposals
to MediaSession, which writes the existing graph property and confirms
the active generation in Running. Follow
[the private-core evidence](validation/srtc-worker-20261226.md) before
qualifying a packaged provider and installed session.

### Julia session and preparation

The shared [mirror reader](architecture.md) accepts ordered row spans
for large source grids. The sealed instrument continues to use explicit
command positions. Deployment still requires compatible device readers.

The [CPU integration checks](validation/julia-rtc-simplification-20261216.md#integration-with-main-18-december-2026)
cover the merged session, graph metadata, recovery, permissions and
registered installation. The installed test used a software detector.

Regenerate exports before installation. Startup requires the current
activation record, readiness notification and cooperative shutdown. The
exporter validates simulation overrides through the startup reader.
Use [FITS selections](JULIA_DEPLOYMENT_USAGE.md#fits-parameter-preloads)
for startup parameters. See [verification](validation/julia-rtc-simplification-20261216.md#current-deployment-contract).

The Julia graph extension precompiles live owner entry alongside the
existing install-time graph workload. See [owner startup measurements](validation/julia-rtc-simplification-20261216.md#graph-owner-startup)
for the difference between launching the bare entry point and loading the
installed graph image. The installer also retains each workload's dependency
images. [CPU deployment checks](validation/julia-rtc-simplification-20261216.md#instrument-graph-caches)
cover cache selection and source fallback.

Deployment validation and MediaSession now share execution-group policy.
The installer rejects unsupported primary protocols before independent binding.
[CPU checks](validation/julia-rtc-simplification-20261216.md) support limiting
compilation in the exporter and keeping one Julia package. The package modules
and `session_cli.jl` replace the import-only scripts. The
[cleanup checks](validation/julia-rtc-simplification-20261216.md#follow-up-cleanup)
cover the active control and preparation paths. The
[shared interfaces](validation/julia-rtc-simplification-20261216.md#shared-julia-interfaces)
enforce the same session contract at install and start.

[Calibration and lifecycle checks](validation/julia-rtc-simplification-20261216.md#calibration-and-lifecycle-contracts)
cover indexed bundles, graph and pupil feedback, systemd jobs and native
profile readiness. MediaSession checks the [expected recovery generations](validation/julia-rtc-simplification-20261216.md#native-recovery-close)
at close admission. Controllers that close in stages share one release.
Update client and session together for guarded closes.

[Managed graph permissions](HEADLESS_RTC_DESIGN.md#managed-graph-permissions)
reserve native graph writes for MediaSession. Independent cores can now
[pin one systemd session unit](../runtime/README.md#independent-core-permissions).
See the [restart and refusal checks](validation/julia-rtc-simplification-20261216.md#independent-core-permissions).
The 0.10 release removes the archived extrapolator reader. The six
historical comparisons belong in the instrument test suite. Follow the
[upgrade steps](../README.md#upgrading-from-09-to-010) before redeployment.

### Optical preparation

The optics extensions precompile instrument configuration. Prepared ZEMAX
documents now expand into independent mutable copies in memory. The external
JSON contracts remain unchanged. See the [configuration measurements](validation/optical-configuration-20261215.md).

### CPU isolation

Host profiles can now [require an isolated CPU partition](CPU_ISOLATION.md)
for selected processes. The system manager reserves cores for a dedicated
RTC account. The RTC checks the live reservation during admission. Use
[SMT siblings by default](CPU_ISOLATION.md#choose-the-worker-placement)
for dedicated CUDA deployments. The `cuda-worker-cpu` setting places a
dedicated Rust or Julia polling worker through its owner at startup.
Target deployment qualification remains open.

### Session clients and simulator owners

The session now publishes [filter graph topology](architecture.md#filter-graph-topology)
for clients that expand Julia and FGN nodes in the PipeWire graph.

PipeWireAORTC requires a numeric [acquisition ID](ACQUISITION_LIFECYCLE_CONTROL.md).
Managed simulations require AdaptiveOpticsSimPipeWireHIL 0.6.7 or later
in the 0.6 series. See [simulation configuration](HIL_CONFIGURATION.md)
for the model versions required by each mirror response.
Clients select a session by ID, verify its identity and request conditional
Start. Simulator owners resolve revocations under the loop lock.
The [API migration record](validation/session-api-20261213.md) lists caller changes
and the scope of the 0.8 checks.

### Calibrated graph export

[Graph export](CALIBRATION_METHOD_USAGE.md#export-a-calibrated-graph) checks
the pinned bundle, graph formats, FITS bytes and session rate. The instrument
builder must validate the exact graph and parameter snapshots before export.
The coupled modal graph, recipe, calibration and diagnostics now live in
`adaptive-optics-simulations/tools/modal_control`. The
[CPU evidence](validation/modal-control-20261214.md) covers synchronous
synthetic inputs. Instrument commissioning and multirate qualification remain open.

### Running simulator calibration

The session gate reserves scientific writes for one admitted controller.
Observation, Stop and Quit remain available. A disconnect before release
faults the session even after Stop has held the source. An eligible simulator can
switch detector sources on completed exchanges while the same RTC graph
stays open. See [protocol and checks](validation/live-calibration-20261213.md).

### RTC lifecycle and protocols

An asynchronous graph can still be draining its last result after Stop.
MediaSession retries a matching Reset refusal only if the owner advertises
`pipewireao.reset-control.retry-on-drain=true` and reports `-EAGAIN` before
any reset callback. The same acknowledged stop must remain visible. Each
retry uses a new token within the original deadline. Other errors, including
`-EBUSY` and unadvertised `-EAGAIN`, remain terminal.
See the [control tests](../test/media_session_controls.jl).

The single-owner lifecycle merged at `9e23f865`. The parent has five confirmed
modes (Offline, Configuring, Ready, Running and Fault). Both startup paths
enter Ready through one admission transition. An outstanding effect identifies
pending command work. The retirement machine handles shutdown and fault recovery.

One Agent task dispatches the session state machines. It processes native
observations and checks the deadline before approving a worker's write.
Stop can supersede a pending group operation, and the lifecycle tells systemd
whether it accepted Quit. The owner drains cancellations, replies and
ingress actions directly after dispatch.
The [two-state ingress prototype](validation/session-owner-20261207/README.md#two-state-command-ingress) tracks
admission as Open or Closing and keeps pending work in its existing request slot.
The lifecycle hierarchy places `Ready` and `Running` under
`Admitted` and represents preparation and admission as children of
`Configuring`. [Lifecycle comparison](validation/session-owner-20261207/README.md#lifecycle-hierarchy)
Retirement reports the public mode change to the lifecycle handler.
A fresh-process test loads the session dispatch paths from the native package
image with Hsm 0.3.4. [Dispatch verification](validation/session-owner-20261207/README.md#retirement-outcomes-and-package-image-dispatch)

[Rebase and verification](validation/session-owner-20261207/rebase.md) ·
[Lifecycle diagrams](validation/lifecycle-protocols-20261206/five-mode-parent.md) ·
[Earlier design comparisons](EVIDENCE_INDEX.md)

### Shared RTC review

[Managed Link verification](validation/managed-links-20261229.md) covers
native GUI queue readers, one-frame parameter transfers and overlapping
cleanup on both private core configurations. Deployment on an RTC-owned core
needs the native socket-access fix. Managed readers need the matching GUI
change. The direct scientific analysis and scalar publication clients still
require a core with factory permission.

The [dependency refresh](validation/dependency-refresh-20261214.md) updates
the CPU graph and science test projects. CUDA and AMDGPU passed seeded
detector replay with independent and shared propagation on each device.
Instrument deployments retain their selected versions.

Modes can export an existing scientific graph output through an independent
telemetry queue for optional analysis. The cold exporter validates the graph
port and its queue before sealing the application.
See [graph configuration](architecture.md#shared-instrument-definition).
The [private GPI2 comparison](validation/observation-spectra-20261213/README.md)
found no missing commands in 2,048 measured frames per mode. The CPU plant
ran at about 3.2 frames per second. Both clients now report stale spectra
after three seconds without a new sample. A private queue test covered
producer exit and restart. Sustained-rate testing remains open.

Copper uses the shared finite simulator and the SPIDERS preview package has
been removed. Acquisition lifecycle v1 requires a
[numeric source identity](ACQUISITION_LIFECYCLE_CONTROL.md) for every owner.
Managed instrument runs use installed services. New
instrument capabilities belong in the shared runtimes and their declared
contracts. [Instrument boundary review](reviews/20261204-instrument-boundary/REVIEW.md)

Correction supervision admits physical mirror feedback in micrometres of OPD,
metres of OPD, or native actuator units. The declared schema must match the
prepared graph exactly, and the tolerance uses that schema's units.

Julia and Rust ran the deployed SPIDERS camera branches through one shared controller. Both preserved every published valid event in the five-run replay. Each backend met the 10 ms slot interval in its lower-load run and exceeded it under heavier load. Installed use requires the paired transport and Rust fixes.
[Deployed SPIDERS CPU timing](validation/deployed-spiders-arrivals-20261203/README.md)

The fitted full-mask CAL2 SCC graph ran under Julia and the candidate native
host with the Rust bundle. Both owners negotiated the deployed 100 Hz data
format, adopted the fitted calibrations and recovered from rejected samples.
Installed deployments need the updated host and bundle for this behavior.
[CPU graph verification](validation/shared-cpu-graph-20261202/README.md) ·
[Mirror-command parity on public main](validation/cal2-mirror-command-replay-20261203/README.md) ·
[Live replacement with the released owners](validation/cal2-live-owner-switch-20261204/README.md)

The shared repairs cover camera-specific priming, frozen calibration bytes,
Stop during a group mutation, controller capacity, the science dependency
lock, retained composition attachment and idle status encoding. Instrument
deployment now has a one-command path. Verify installed, open-loop priming,
explicit first correction, clean Quit and reattach before promoting the next
instrument pins. Target-host cadence qualification has a separate gate.
[Repair disposition and evidence](reviews/20261202-project/REVIEW.md#repair-disposition)

MediaSession now admits a guarded Close using the read-only primed property
of the selected controller. The installed CAL2 profile uses separate SCC and
LLOWFS graphs. A retained multi-camera Julia composition remains a separate
qualification item.
[Controller priming evidence](validation/controller-primed-20261202/README.md)

### Installed session and retained graph lifecycle

Two GPI2 starts on the merged lifecycle reached systemd Ready in 9.82 s and
8.35 s from process start. External native Status reported Ready in 11.03 s
and 9.40 s. Both runs completed Start, Stop and native Quit.
[Installed lifecycle and cleanup receipts](validation/gpi2-installed-lifecycle-20261209/README.md)

The shared RTC now accepts an optional host CPU placement for the NDArray
publisher. A separate default-optimization and admission-precompilation
experiment measured 13.34–15.39 s to Ready with separate physical cores.
All eight starts exceeded 10 s. The simulator and graph were ready before
the RTC starts. [Default Julia startup timings and JIT attribution](validation/gpi2-default-admission-20261208/README.md)

The December 8 GPI2 comparison on RTC main moved the NDArray publisher to a
different physical core. Median Start to Ready fell from 21.41 s to 12.04 s
on the shared test host. All six split starts exceeded 10 s. CPU profiles
found Julia compilation before and after the dispatch preparation log.
[Affinity trials and CPU attribution](validation/gpi2-publisher-affinity-20261208/README.md)

The Julia operator app exports instrument definitions in a selected
registered environment and installs the resulting service. The site
can supply the Project when the instrument omits one. Installed admission
verifies the selected configuration and live identities before Ready. The
site can select a shared release for future RTC service starts. Running
sessions retain their captured release through shutdown. The fixed-environment
installer stages its package cache and generates one launcher. Direct stop retains
the exact systemd invocation through exit reconciliation. Installed managed and direct Classic CPU fixtures
each admitted all 20 Links, primed while open and accepted native Quit.
[Deployment commands](../README.md#deploy-an-instrument-from-its-definitions) ·
[Installed-session evidence](reviews/20261125-installed-session/REVIEW.md#implementation-and-verification)

RTC units pass systemd stop requests to MediaSession on its
control task. Normal retirement runs in the RTC process after the native
shutdown fence, with an invocation-specific receipt available to the emergency
post-exit hook. [Installed cleanup](SYSTEMD_SESSION_STARTUP.md#cleanup)

Direct installation now seals the node ownership and Link negotiation order.
Generated retained graph services can start alongside the independent source
and report systemd readiness after publishing native Prepared. MediaSession's
package image covers the installed direct-attachment constructor and Link setup.
[Prestarting graph services](SYSTEMD_SESSION_STARTUP.md#keep-controller-graph-services-running-across-an-rtc-restart)

The December 5 GPI2 and Copper trials distinguish simulator publication,
retained graph preparation, and RTC attachment. The retained graph services
reuse their qualified method caches and prime on live frames with correction
open. MediaSession records the rejected observation and queue occupancy if the
control-event queue overflows.
[Retained graph startup and Classic overflow](validation/retained-graph-startup-20261205/README.md)

On the 2026-11-26 private-core CAL2 CUDA run, both controller services were
Prepared and the source was publishing before each start. The first RTC
attach took 6.871 s. Nineteen RTC restarts had a 6.226 s median and a 9.017 s
maximum, with zero 10 s misses. Native Status confirmed held Ready and both
integrators open, and every Quit completed while both cameras kept publishing.
The installed package used Julia's default sysimage.

RTC Quit releases its graph attachments and leaves independent owners running.
The shared CPU integration fixture now verifies one outstanding native loan
is returned, its capture pool retires and the provider and core stay live.
[Shared Quit evidence](validation/shared-quit-20261126/README.md#cpu-quit-regression)

For an explicit graph service stop, `f2217e8` moved PipeWire disposal onto
the graph's owning thread. In the disposable Classic CPU replay, the idle
retained graph exited with status 0 in 0.327 s after its explicit stop.
The source and core kept their identities and the camera advanced in the
same generation. The `6986033` follow-up fences connecting controllers
during shutdown. An installed graph stopped in 0.279 s before its first
Connect, and the connected-stop private-core test passed all 11 checks.
These observations apply to their respective source revisions and fixtures.
[Graph shutdown evidence](reviews/20261125-installed-session/REVIEW.md#retained-graph-service-shutdown) ·
[Service procedure](SYSTEMD_SESSION_STARTUP.md#keep-controller-graph-services-running-across-an-rtc-restart)

On RTC 0.7.33, standalone CAL2 reached held Ready in 8.435 s and
reattached in 6.931 s with its independent CPU simulator publishing. Both
integrators primed on live camera data with correction open. RTC-only
SIGKILL exposed a stale discovery locator. The direct service now retires
that locator in `ExecStopPost` after an abnormal exit. Installed Classic
passed CPU observer stall, reconnect, DM edit and calibration checks.
GPI2 sustained a 1 Hz wall-clock CPU simulation on rtc-devel with its
2 kHz model configuration. The CPU observations retain their own scopes.
[CPU qualification and remaining historical cases](validation/cpu-qualification-20261126/README.md)

### Delivery order

Freeze the exact package and native cohort before extending installed claims.
Reconcile retained evidence and run the smallest missing check for each
affected clause. Reuse scientific results only within their source, input and
configuration scope.

```mermaid
flowchart LR
    Cohort["Freeze package and native cohort"]
    Lifecycle["Verify installed lifecycle"]
    Consumers["Verify installed control and calibration consumers"]
    Profiles["Reconcile profile and launch-mode coverage"]
    Release["Release and update selected deployments"]
    Timing["Qualify affected CPU progressive paths"]

    Cohort --> Lifecycle
    Lifecycle --> Consumers
    Lifecycle --> Profiles
    Consumers --> Profiles
    Profiles --> Release
    Profiles --> Timing
```

1. **Verify installed lifecycle on the intended release cohort.** Check
   a clean registry-only export and install, the bound interpreter and
   cache, native Ready, a fresh attachment after graceful and abrupt RTC
   exit, and explicit retained-graph stop. Confirm withdrawal of RTC-owned
   Links and scoped companion exit while the independent provider and core
   keep running. The historical PipeWireAO 4.0.10 tests covered the capture-loan
   withdrawal fix and the discard SPA factory. An installed CPU CAL2 session verified LLOWFS and
   SCC publication through native Quit and reattachment with the integrators
   open. [Bundled queue and CAL2 lifecycle evidence](validation/cal2-bundled-queue-20261125/README.md) ·
   [RTC-DEV-021](operations.md#rtc-dev-021--admission-and-coherent-lifecycle) ·
   [CAL2 capture buffer evidence](validation/cal2-ready-and-buffer-lifetime-20261124/README.md)
2. **Verify affected native consumers.** Cover short Collect/Capture,
   restoration and release, live parameter and artifact adoption, and
   selected GUI observation and operator controls on the installed boundary.
   Keep calibration candidates distinct from accepted products. Keep science
   comparisons on frozen inputs, including known failed gates such as
   ordinary native Copper streaming CCR-017.
   [Native local controls](operations.md#rtc-dev-030--native-local-live-controls) ·
   [Calibration completion](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/CALIBRATION_COMPLETION_PLAN.md) ·
   [Native parameter evidence](validation/rtc-ndarray-integration-20261123/README.md)
3. **Reconcile application and release coverage.** Retain separate coverage
   for Classic/Copper × FGN/JFG in foreground and user-service
   operation. Record each omitted profile or untested acceptance clause.
   For the installed complete-frame CPU path, use each instrument's own
   priming evidence. GPI2 recovery and fitted dual SPIDERS have scoped
   restart results. The fitted dual SPIDERS test used a FilterGraphPipeWire
   companion backport. Qualify the matching registered dependency before
   changing its pinned deployment. Review package trees, native artifacts
   and source inventory before adopting a new instrument release.
   [Qualification map](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/NATIVE_FINAL_QUALIFICATION_PLAN.md#acceptance-map) ·
   [Instrument-specific evidence](validation/direct-session-launch-20261124/instruments.md)
4. **Continue CPU progressive qualification after functional installed
   checks.** Separate setup and first-use cost, foreign callback allocation,
   frame delivery, host cadence and end-to-end latency. For GPI2, keep
   source rejections and deadline misses in the offered-load evidence.
   The existing 500 µs traced replay characterizes the shared development
   workstation. Target-host timing remains a separate gate.
   [GPI2 traced replay](validation/gpi2-traced-replay-20261122/README.md) ·
   [Deployment resources and placement](operations.md#rtc-dev-019--verified-process-and-thread-placement)

## Deferred capabilities

- Physical camera service, physical DM authority and operational lifecycle
  require named devices, an agreed authority contract and separate
  qualification. Target-host qualification additionally requires a named
  topology, load, deadline and host.
- Durable recording and reconstruction, remote operation and WebAssembly
  require a selected operational use case. Native local control remains
  the active scope.
- CUDA/HIP RTC executors, accelerator acquisition and row-block retained
  graph services retain their own qualification gates. The CUDA simulator
  and complete-frame CPU RTC evidence covers only those recorded roles.

The [inactive full-RTC design](archive/full-rtc/README.md) records earlier
designs for deferred capabilities. Promote a selected capability against
current interfaces and its own acceptance criteria.

## Historical records

The [evidence index](EVIDENCE_INDEX.md) links the dated reviews, methods and
receipts. The full previous roadmap, including the original dependency
sequence, requirement delivery map and dated increments, is available with
`git show e69c39a:docs/roadmap.md`.
The [published revision `5a1e471`](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/roadmap.md)
contains the earlier dated sections. The original RTC-ARCH and RTC-DEV
identities and acceptance clauses remain in their governing documents.

# PipeWireAO development RTC architecture

MediaSession admits the declared peers, creates the session Links and owns
Ready, Running, Stop and Quit. PipeWire drives the frame clock and buffer
handoff. FGN and FilterGraphs execute the scientific algorithms. A detector
or simulator can run independently across RTC restarts. The operating contract
defines the lifecycle transitions and execution-group commands.
[Current ownership decision](#accepted-workstation-integration-boundary) ·
[Operating contract](operations.md) · [Current qualification](roadmap.md#current-work)

## Decision

The first executable `pipewireao-rtc` product is a small headless runner for one
non-actuating FGN/PipeWireAO graph. It loads one standard PipeWire
configuration, realizes a source → graph → sink topology, applies initial
properties and ndarray parameters, exposes a small lifecycle, and leaves the
result visible to ordinary PipeWire clients.

This is decision **RTC-ARCH-011**: use the small, non-actuating development
runner as the only active product baseline. This decision supersedes
RTC-ARCH-010 as the active delivery posture without reusing or changing that
identifier. The former full-RTC decisions and requirements are retained in the
[inactive design archive](archive/full-rtc/README.md). They are not selected by
this baseline.

The purpose is to prove the useful middle ground originally sought for
PipeWireAO: a scientific processing graph that is easier to construct than a
large observatory RTC, but more typed and composable than hand-written shared
memory processes.

The next active direction treats that runner as a small RTC workstation, or
RTCW.

This is decision **RTC-ARCH-013**: extend the development session to contain
multiple existing `fgn-native` filter-graph instances and explicit ordinary
PipeWire links between them. Graph authoring remains in the maintained
PipeWireAO `filter.graph` configuration. The runner MUST NOT parse filter-graph
internals, invent a second session graph language, or schedule frame processing
itself.

The original Statig lifecycle owned every required endpoint,
filter-graph instance, and link. Configuration is successful only when the
whole declared session is ready; session start, stop, retry, and unload apply
to the session as a unit. PipeWire remains responsible for scheduling and can
execute independent graph components concurrently.

This is decision **RTC-ARCH-014**: add selective run control for declared
execution groups without creating independent graph ownership lifecycles.
The session lifecycle remains the sole owner of configuration, realization,
required-object failure, retry, and cleanup. While the session is `RUNNING`,
the same serialized dispatcher may stop and restart a configured execution
group through typed effects. Stopping a group preserves its realized objects,
links, and algorithm state; reset, bypass, replacement, and unload are
different operations and are not implied.

An execution group names session boundary nodes, not operations inside a
PipeWireAO `filter.graph`. Separately controllable groups cannot be connected
directly in this increment. A shared upstream node remains session-managed,
and each link from it into a group must use declared standard PipeWire passive
link behavior so that a stopped branch cannot make the shared node or another
branch stop progressing. This adds control-plane granularity only: PipeWire
and FGN continue to own scheduling, buffers, and frame processing.

This is decision **RTC-ARCH-015**: compose externally implemented processing
and HIL applications through ordinary PipeWire nodes. The RTC configuration
identifies those nodes and their public ports; it does not identify or
interpret the package, language, process, or internal graph that implements
them. A launcher outside the RTC starts each external application on the
selected private core before the RTC realizes its links.

The first reference application is a transport-neutral AdaptiveOpticsSim plant
through a separate `AdaptiveOpticsSimPipeWireHIL.jl` package. The application
owns one complete WFS-frame source node and one non-actuating
correction-command sink node. AdaptiveOpticsSim MUST NOT depend on or contain
PipeWireAO code. The RTC runner owns the FGN graphs and the declared links
to those external nodes; it does not load Julia, execute the simulation, or
take ownership of the application nodes.

The adapter keeps the feedback coupling inside its application boundary so the
PipeWire topology remains acyclic. For sequence `n`, it publishes one complete
simulated WFS frame, accepts exactly one complete command with the same
sequence, and applies that command to simulated frame `n + 1`. This is a
non-actuating HIL reference system and does not introduce physical correction
authority.

This is decision **RTC-ARCH-016**: make the RTC processing-node implementation
substitutable at the ordinary PipeWire boundary. A declared processing role MAY
be realized by a runner-owned `fgn-native` filter graph or by an externally
owned `FilterGraphs` graph published through `FilterGraphPipeWire`. The
session contract names identical scientific ports, shapes, schemas, properties,
parameters, and links; it does not select behavior by implementation language
or package identity.

Object ownership and run-control authority are separate. An external
application creates and destroys its processing node. The RTC MAY request
owner-mediated run control only when the configuration explicitly grants that
authority; unload removes RTC-owned links but leaves the external node alive.
This uses the existing serialized lifecycle and execution-group effects. It
does not add a Julia process manager, a second graph parser, or a second
lifecycle.

This is decision **RTC-ARCH-018**: use an owner-mediated, versioned PipeWireAO
run-control contract for processing nodes. The RTC sends a tokened requested
state through the node's public `SPA_PARAM_Props` surface. The graph host calls
the owner-local `pw_filter_set_active()` operation and publishes the same token,
the result, and observed actual state. The RTC never calls a daemon-private
activation function and does not treat delivery of a request as completion.
Runner-owned and externally owned graph hosts implement the same contract.

This is decision **RTC-ARCH-017**: integrate the REVOLT Classic simulated plant
through the same external HIL boundary. The Classic instrument declaration
supplies the transport-neutral preparation inputs.
[AdaptiveOpticsSimPipeWireHIL](https://github.com/DarrylGamroth/AdaptiveOpticsSimPipeWireHIL)
maps its prepared 352-by-352 Shack–Hartmann frame and 277-element HSDM277
command boundary to ordinary PipeWire nodes. The RTC may place either the maintained
`fgn-native` controller or an equivalent `FilterGraphs` processing node
between those endpoints without knowing how the plant or controller is
implemented.

## Accepted workstation integration boundary

On 2026-10-21 the user selected **RTC-ARCH-026**: the headless RTC application
owns session lifecycle, admission and declared application connections.
This supersedes RTC-ARCH-025's assignment to the WirePlumber daemon, without
restoring the retired Rust Statig or Julia DeploymentRunner coordinators.
The [headless design](HEADLESS_RTC_DESIGN.md) defines the implementation and gates.

On 2026-11-04 the user selected a further implementation change: replace both
the Lua session policy and libwireplumber dependency with the Julia
`MediaSession` module using PipeWireAO.jl's public APIs directly. RTC-ARCH-026's
single application authority remains unchanged. An independently configured
WirePlumber process may provide declared site/device policy, but is not an RTC
dependency and must not own RTC admission, lifecycle or declared application
links. For the implemented scope and instrument qualification, see the
[current roadmap](roadmap.md#current-work) and
[migration record](SESSION_POLICY_MIGRATION.md). Previous WirePlumber results
remain evidence for their original provider and scope.

WirePlumber’s standard linking policy coalesces graph changes into a rescan
and selects a target for each linkable session item. An explicit target,
a configured default or device priority can determine that choice. Within a
standard link between two session items, the implementation requests the
matched port Links from PipeWire’s `link-factory` and asynchronously tracks
their activation. It reports success when all have activated and clears the
group on activation failure. [Linking hooks](https://pipewire.pages.freedesktop.org/wireplumber/scripting/existing_scripts/linking.html)
· [Target selection](https://pipewire.pages.freedesktop.org/wireplumber/policies/linking.html)
· [Standard Link creation](https://github.com/PipeWire/wireplumber/blob/0.5.19/modules/module-si-standard-link.c#L339-L350)
· [Activation completion](https://github.com/PipeWire/wireplumber/blob/0.5.19/modules/module-si-standard-link.c#L187-L208)

MediaSession uses the same native Link factory. Its unit of admission is
the instrument’s declared topology. The session verifies each endpoint’s
process, incarnation and port, requests independent Links, then advances
dependent Links as their prerequisites negotiate. It validates NDArray
formats and confirms the graph controllers have acknowledged Hold. On installed
startup it queries the managed sources, verifies the public endpoint and
publishes discovery. The lifecycle HSM accepts the final receipt only while
Configuring, before the original startup deadline. Required loss revokes
admission and cleanup fences
the exact session-owned Links. An independent WirePlumber instance can manage
site devices outside these routes. [Exact topology and cleanup](operations.md#rtc-dev-003--exact-topology-realization-and-cleanup)

The task serving MediaSession drives the lifecycle, ingress and retirement
state machines with an Agent.jl duty cycle. Cooperative effect tasks wait for
native observations and pass scientific write requests to that owner. The
owner handles pending native observations, checks the current request and
deadline, records submission, and calls the native setter. An acknowledged
Quit target is recorded before a later loss can retire the operation.
Retirement reports a lifecycle change when Quit queues its publication or
starts fault recovery. The lifecycle handler then takes its own transition
to Offline or Fault in the same run-to-completion step.
After dispatch, the same task drains cancellations, replies and ingress
actions in that order. Replies queued by a delivery callback wait for the
next drain.
[Owner dispatch and verification](validation/session-owner-20261207/README.md)

The session ingress gate starts `Open`. While a request is pending, Quit
may supersede it, and Stop may supersede a group command while Running.
Admitting Quit for dispatch moves the gate to `Closing` for the rest of the
session. Correlated replies can still finish in either order. A duplicate
request republishes the retained records.

The lifecycle confirms five public modes. Within `Configuring`, `Preparing`
advances one effect per acknowledgement. Acknowledging the final graph Hold
enters `AwaitingAdmission`. Installed verification uses the original startup
deadline. Launcher startup waits there for an Admit from the identity that
inspected Warmup. Both phases publish `Configuring`, and the launcher's Warmup
reply reports whether preparation has finished.

`Ready` and `Running` share the `Admitted` parent for Stop, source end and
property and parameter commands. An available session queries live Status
and Groups. While a command is pending, or outside `Admitted`, the root
handler replies from the last observation. A submission receipt records
whether an interrupted operation may already have changed the instrument.

| Component | Selected responsibility |
| --- | --- |
| Headless RTC application | Own lifecycle, exact admission, explicit application links, source-first stop, reset/update sequencing, deadlines, required-loss handling, cleanup and fresh readmission. The Julia `MediaSession` owner uses PipeWireAO.jl's public interfaces. |
| Independent WirePlumber, when declared | Provide separately configured site/device policy; do not own RTC application lifecycle, admission or declared application links. |
| systemd | Start, stop, reap and supervise processes and apply configured service resource policy. |
| PipeWireAO | Negotiate and transport NDArray buffers, schedule published nodes, expose native controls and host FGN. |
| PipeWireAO.jl | Bind the native PipeWireAO and PipeWire interfaces for Julia callers. Manage Julia/native lifetimes and copy borrowed records when exposing owned values. |
| FGN/JFG | Prepare and execute scientific graphs, manage workspaces/workers, and apply owner-local controls and adoption. |
| AOS and its HIL adapter | Own instrument physics, model time and frame/command causality, and publish declared sources and sinks. |
| AOC and Julia calibration clients | Own calibration algorithms/estimates and coordinate acquisition through deployed endpoints. |
| Julia deployment tools and GUI/CLI | Export/install/preflight or request and observe bounded native operations as clients; do not duplicate live lifecycle ownership. |

The headless executable uses PipeWireAO.jl's public discovery, proxy, Link and
main-loop interfaces from its Julia `MediaSession` owner. The RTC does not load
Lua policy or libwireplumber. Scientific owners retain internal graphs and
workers. Startup alone does not authorize source release.

Add new transport behavior in native PipeWireAO before exposing it through the
Julia binding. Keep instrument policy in the systemd-managed RTC client. CAL2,
SPIDERS and GPI2 supply that client with different Link and execution-group
declarations. Loading their policy into a daemon module would couple its
lifecycle to the PipeWire core. Detector frames travel directly between
scientific nodes in either arrangement.
[Controller admission and instrument profiles](validation/session-orchestration-20261121/README.md)

## Earlier active scope (superseded)

The former implementation began with the Rust Statig runner described below.
The paragraphs and milestones through this historical scope record the
original implementation baseline; they are not current provider allocations.
Current ownership follows
[RTC-ARCH-026](HEADLESS_RTC_DESIGN.md); the existing implementation and
its receipts remain evidence for their recorded scope, not qualification of
that replacement. The following baseline and increments describe the former
implementation, not current ownership:

- one simulated or recorded complete-frame source;
- one `fgn-native` execution composite;
- one simulated, discard, or otherwise non-actuating sink;
- one small Rust runner with a Statig hierarchical lifecycle and diagnostics;
- initial scalar properties and ndarray parameters;
- ordinary read-only PipeWire inspection; and
- numerical and state-equivalence tests against the maintained direct or fused
  Algorithm reference.

After that fixture, the active RTCW composition increment adds only:

- a serial chain of two declared `fgn-native` filter-graph instances;
- one declared source forked to two filter-graph instances, each with its own
  non-actuating sink;
- two independent declared source → graph → sink paths in one session;
- declared execution groups for whole-chain, independent-path, and fork-branch
  start and stop control;
- exact PipeWire links from the same standard configuration; and
- optional scientific inspection through standard PipeWire introspection and
  suitable bounded non-gating observation surfaces.

The next reference-system increment adds one externally owned AdaptiveOpticsSim
WFS source, one externally owned simulated command sink, and one or more
processing graphs between them. The first fixture uses a runner-owned FGN
graph; the following substitution fixture uses an externally owned
`FilterGraphs` node with the same public contract. The integration
package, not AdaptiveOpticsSim, owns PipeWire stream and acquisition-metadata
mapping.
These minimal-fixture endpoint counts do not limit an AOS application's sources
or sinks.

The first maintained fixture is the minimal complete-frame source → graph →
discard path. The AdaptiveOpticsSim HIL reference follows the RTCW composition
fixtures. REVOLT Classic, with its 277-actuator command vector and explicit
SHWFS subaperture origins, follows that reference-system increment.

The following are not part of the active baseline:

- physical cameras or deformable mirrors;
- permission to enter a correction-authorized state;
- operational instrument authority, safe-state arbitration, or multi-process
  fencing;
- scientific stream recording, full instrument-state audit, or run reconstruction;
- row-block, region-block, fixed-worker, or multi-batch scheduling;
- runner-hosted Julia graph execution;
- remote control, a web gateway, or WebRTC preview;
- host-wide scheduling changes, NUMA policy, or strict-island qualification; and
- operational, safety, deadline, tail-latency, or target-host qualification
  claims.

These exclusions are deliberate. A later project may select one capability
from the archive, revise it against current interfaces, and add it without
changing scientist-authored algorithms.

## Headless artifact catalog

Selected by the user on 2026-10-20. Headless configuration tooling owns a
Git repository of immutable artifact bytes and manifests, plus a local SQLite
catalog. GUI, CLI and Julia calibration scripts are clients. Artifact
registration does not apply a value or select a startup default. Scientific
compatibility remains a declared owner contract.

Durable streaming-message archiving is deferred to a separate standalone
service. It is not part of the RTC session lifecycle, artifact catalog, or
management API.

Git blobs identify original FITS bytes and manifests; retained Git refs preserve
registered commits and their objects. SQLite holds searchable catalog metadata.
Git publication precedes SQLite references; the two stores are not one atomic
transaction. Git maintenance, FITS decoding and database I/O remain outside
scientific frame processing.

On 2026-11-06, the user retired the RTC configuration-operation journal and its
write-before-effect requirement. This retirement does not remove the separate
management service's durable receipts for its own accepted operations.

The headless RTC remains the sole session admission/lifecycle authority. Native
requests retain finite deadlines, correlation, and explicit unknown outcome
semantics. The RTC does not persist a session operation history or require a
durable write before an effect. An uncertain or interrupted effect is not
automatically retried or treated as rolled back. Requested, submitted and active
remain distinct.

The headless management interface supports artifact registration, catalog reads
and exact retrieval. It does not introduce another live-control protocol, execute
calibration acquisition or expose a browser gateway. The native
GUI connects to the [RTC-owned local endpoint](MANAGEMENT_ENDPOINT.md) off its UI
thread. That per-user companion shares a bounded worker across clients and is
installed/activated independently of GUI and live-session lifetimes. Legacy
stdio handlers remain available to direct owner tools. Shared GUI panels remain
WASM-buildable; browser profile admission stays with the existing bridge.

Optional analysis graphs may compute finite/sliding statistics or exponentially
weighted moments using ordinary scientific Algorithm declarations. A configured
finite capture copies its completed products once to private bounded storage,
then registers candidates through this same store outside frame processing.
It does not apply a reference or establish a device/calibration authority. Source
identity changes invalidate acquisition; observation sequence gaps remain explicit.
The GUI reuses the existing catalog and parameter transaction interface.

## System boundary

### Session policy and independent device policy

The headless RTC's Julia `MediaSession` module is the sole application lifecycle
owner. It uses PipeWireAO.jl's public APIs to discover declared endpoints, own
application Links, serialize transitions and detect cohort failure. Production
configuration, export and installation do not stage Lua or libwireplumber
assets. A separate WirePlumber process may provide site/device policy when a
profile declares it; it must not become a second RTC session authority.
systemd owns process lifetime; AOS/JFG/FGN execute scientific work. Julia tools
define application configuration, calibration bindings and one-shot deployment
and control commands. The GUI observes these owners and submits operator
requests.

The installed service uses the systemd user manager for process supervision.
Direct attachment uses that manager's public D-Bus API to identify the running
services. A foreground MediaSession can use a private PipeWire core without
a service manager or user bus. PipeWire carries RTC commands, status and
detector frames in both cases. Only the installed service performs admission
against systemd service identities.

Standalone HIL owns simulation startup configuration and execution. With an
independent input, systemd supervises the core and HIL separately from the RTC.
MediaSession verifies the live provider and owns the Links to its controllers.
Restarting the RTC leaves the simulator clock and provider-owned Links running.
The [HIL configuration guide](HIL_CONFIGURATION.md#attach-an-rtc-to-an-already-publishing-source)
describes the site bindings. The RTC management endpoint handles the artifact catalog. The earlier cold replacement
service and its GUI request domain are retired.

```mermaid
flowchart LR
    Config["RTC application configuration"]
    Tools["pipewireao-rtc<br/>one-shot deployment and clients"]
    Systemd["systemd<br/>process lifetime"]
    Session["Headless RTC<br/>application lifecycle"]
    Source["Instrument plant<br/>shared AOS HIL adapter"]
    Graph["FGN or JFG<br/>scientific graph owner"]
    Sink["Declared non-actuating sink"]
    GUI["GUI / CLI / Julia clients"]

    Config --> Tools
    Tools -->|install / launch| Systemd
    Systemd -->|process lifetime| Session
    Systemd -->|process lifetime| Source
    Systemd -->|process lifetime| Graph
    Session -.->|admission / links / run control| Source
    Session -.->|admission / links / run control| Graph
    Session -.->|admission / links| Sink
    Source -->|PipeWire ndarray frames| Graph
    Graph -->|PipeWire ndarray commands| Sink
    Graph -->|simulated commands| Source
    GUI -->|native session controls| Session
    GUI -->|cold configuration replacement| Tools
```

| Component | Active responsibility |
| --- | --- |
| `pipewireao-rtc` | Own live admission, application links, lifecycle/update ordering and cleanup. The package also supplies configuration, one-shot deployment/control tools and scientific-owner entry points. |
| Upstream WirePlumber (optional; separately configured site/device policy) | Manage devices, access and shared routing according to the installed site configuration. No AO-specific policy is currently defined or qualified. |
| systemd | Own process lifetime and configured resource policy. |
| PipeWireAO | Own ndarray transport, format negotiation, scheduling, FGN hosting, property and parameter publication, and standard PipeWire introspection. |
| Scientific Algorithm packages | Own ordinary typed implementations and declarations of ports, shapes, schemas, scalar properties, ndarray parameters, and construction values. |
| Source | Produce complete frames for simulation or deterministic replay. |
| Sink | Consume graph output without addressing or controlling physical hardware. |
| Observer | Inspect standard PipeWire objects and, where a suitable boundary exists, scientific samples. It is optional and never owns runner lifecycle or graph progress. |
| AdaptiveOpticsSim | Own the simulated atmosphere, optics, WFS, deformable mirror, science diagnostics, model time, and frame-to-command causality without a PipeWire dependency. |
| `AdaptiveOpticsSimPipeWireHIL.jl` | Own configured and prepared simulation execution over public PipeWireAO interfaces: lockstep HIL exchange, external-pupil and clocked optical runners. Portable products contain resolved AOS graphs, typed bindings and compiled models; AOS retains numerics and RTC retains admission/native controls. |
| `FilterGraphs` and `FilterGraphPipeWire` | Optionally own and publish one prepared RTC processing graph as an ordinary external PipeWire node. |
| Instrument directory | Own scientific prescriptions, ordered device geometry, pupil registration, AOS YAML graphs and calibration artifacts; shared RTC code prepares them through AOS and the HIL adapter. Classic is the first migrated instrument. |

The headless RTC is the live application control plane for this session. It does not process
frame data or replace PipeWire scheduling. PipeWireAO and scientific executors
remain the data plane. The Julia deployment clients are finite operator tools.

## Configuration boundary

The active configuration is standard PipeWire relaxed SPA-JSON, compatible
with existing PipeWireAO tools and the current graph generator. The initial
implementation does not introduce TOML, YAML, a deployment database, a
runner-private topology schema, or a multi-file operational bundle.

The minimum configuration identifies one complete-frame session rate, one
source, one canonical FGN graph, one sink, initial properties, ndarray
parameters, and optional observation ports. A repeated data port may declare
an exact rational rate; omission inherits the session rate, and both ends of an
ordinary link must have rationally equivalent effective rates. Sparse parameter
ports do not carry a repeated-frame rate. The only admitted rate-transition
object is the ordinary `api.ndarray.latest-hold` SPA node. It converts one
explicit slow input rate to one explicit fast output rate while PipeWire remains
the scheduler; the runner does not add a timer, FIFO, or scheduling layer. The
RTCW extension uses the same standard configuration to identify additional
source, graph, sink, link, and execution-group objects. An
execution group contains only declared session node names and does not copy or
interpret a `filter.graph` body. Each `filter.graph` body is passed to the
maintained PipeWireAO module; it is not decoded or regenerated by an
RTC-specific filter-graph parser. Paths and launch-time selections are
resolved before streaming. Construction and topology changes are handled by
stopping and reloading the development session.

For a configured sparse ndarray parameter, the runner realizes one ordinary
PipeWire output stream with the local development-only
`pipewireao.runtime-parameter` factory identity. The configuration declares
its exact output contract, graph input, link, and initial payload reference.
The runner owns only that source and link; it does not inspect the delegated
`filter.graph` body to discover an internal parameter route. PipeWireAO and
the graph host remain responsible for worker handoff and frame-boundary
adoption.

Scalar updates use the graph's standard `SPA_PARAM_Props` surface. A request
submitted while stopped remains distinct from requested or active generation
evidence; the runner reports submission and observes the host generations
after processing resumes. Ndarray parameter publication follows the same
rule through the declared Parameter Port. Processing-state reset is a
separate owner-mediated request accepted only while stopped.

An external node is selected by declared external ownership and exact node
name, port name, direction, element type, shape, and schema. Discovery may
locate that already-running declared object; it MUST NOT substitute another
node or create an undeclared critical link. The runner owns links that it
creates to the node but does not own or destroy the node. It does not require
implementation-identifying properties.

An external processing declaration additionally states whether session run
control is granted. When granted, the runner uses the versioned owner-mediated
PipeWireAO run-control parameter and waits for its token-matched completion.
When not granted, the external application retains run control and the node
cannot belong to an RTC-controlled execution group. Ownership never transfers
in either case.

This same boundary applies when `FilterGraphs` and its
`FilterGraphPipeWire` adapter publish a prepared Julia graph as one PipeWire
node. The RTCW sees public ports, formats, schemas, and links—not Julia
algorithms or the graph host. The owner-mediated public run-control contract
provides durable lifecycle and selective control without transferring object
ownership to the RTC. External endpoint discovery alone does not grant that
control authority.

The development safety boundary is the complete launched composition on an
isolated private core. Factory allowlists still govern objects created by the
runner. An external declaration does not prove that an arbitrary node is
non-actuating and does not admit physical endpoints on the user's normal
PipeWire core.

Each graph remains one canonical PipeWireAO model. A script, maintained
generator, or future GUI may construct the standard configuration, but none
introduces another graph executor or private transport.

The deprecated product name is not part of the RTC domain model. Runner-local
configuration uses `pipewireao.fgn-native`, and implementation types use FGN
terminology. Scientific schema identifiers now use the shared typed catalog
described below. Frozen validation records and externally owned HEART contracts
retain their original identifiers; legacy Rust artifact paths remain historical
package boundaries.

## Scientist boundary

A scientist supplies an ordinary typed Algorithm and declaration:

- scientific port names, element types, shapes, and schemas;
- scalar runtime properties;
- large ndarray parameters such as reconstructors, masks, references, and
  subaperture origins; and
- construction values that genuinely affect the portable algorithm.

The adapter and host supply PipeWire ports, SPA callbacks, raw-pointer checks,
error translation, property publication, parameter adoption, buffer handling,
and worker machinery. Adding an algorithm must not require a central plugin
registry edit or a hand-written SPA plugin. The same scientific implementation
must remain directly testable with ordinary arrays and usable by another graph
executor such as AdaptiveOpticsSim.

## Implementation language and placement

RTC-ARCH-026 assigns session policy to the headless RTC. The user selected
replacement of both Lua and libwireplumber on 2026-11-04:
the `MediaSession` Julia module owns the serialized policy in the same RTC
process, using public PipeWireAO.jl APIs. This updates the library selection
under RTC-ARCH-026 without changing its single-authority allocation.
Julia also supplies deployment tools and
scientific owners. systemd supervises the processes. These implementation
languages are not part of the scientist-facing ABI; scientific Algorithms
remain in their owning implementation language.

Historical decision **RTC-ARCH-012** selected the former runner lifecycle with
Statig's blocking state-machine API and a single serialized dispatcher from
the first increment. The public lifecycle remains the domain model in
RTC-DEV-004; Statig types stay private. State handlers produce typed effects,
potentially blocking configuration and PipeWire work executes outside the
handlers, and results return as typed completion events. This establishes the
same lifecycle mechanism that later operational work can extend without
selecting any archived physical-device, correction-authority, supervision, or
recovery behavior. RTC-ARCH-025 supersedes this implementation allocation;
the identifier and original rationale remain reserved.

The selected deployment uses separate PipeWire, headless RTC and scientific
owner processes. A declared device profile may use upstream WirePlumber as an
independent process for separately configured site/device policy; it is not an
RTC library dependency or application-session authority. The deployment does
not require one process per graph operation.

### Julia design conventions

The user selected the following package-wide conventions on 2026-11-04.
They guide implementation and review; recording them does not establish that
every existing module has completed migration.

- Define an interface by its operations, argument and result contracts,
  invariants, failure behavior and ownership. Document required methods beside
  the owning abstract type. Abstract type names start with `Abstract`.
- Use concrete, parametric representations and multiple dispatch for different
  domain kinds. Use a trait when a capability or property is independent of the
  type hierarchy, such as observation scope or whether an effect has a deadline.
  Document each trait's valid results and consuming methods. A trait must express
  a real distinction; it must not conceal `isa` or field-presence selection.
- Reuse the owning package's public interface and the RTC's existing codecs.
  Share validation when its contract is identical. Keep genuinely different
  protocol semantics explicit rather than introducing forwarding wrappers,
  parallel codecs or a general framework for a single implementation.
- Use Hsm.jl for Julia control state machines. Public functions dispatch typed
  events; leaf and ancestor handlers decide state-dependent behavior. Handlers
  produce typed effects, which the owner executes outside run-to-completion
  dispatch. Loops deliver observations, ticks and effect results. Shared
  ancestor handlers implement shared behavior without phase tests in the loop.
- One task owns each machine and its mutable application state. Use Agent.jl
  for a long-lived active object's duty cycle and bounded typed messages across
  threads. Queue synchronization protects transport, not shared application
  state. Existing single-task clients do not require an additional agent.
- Use signed `Int64` nanoseconds returned by Clocks.jl for elapsed control time
  and absolute monotonic deadlines. Inject `AbstractNanoClock` implementations;
  update the owner's cached clock once at the beginning of a duty cycle. Preserve
  producer receipt timestamps. Read fresh time at transport deadline validation;
  convert units only at an interface that explicitly requires another unit.
  Epoch timestamps and wire counters retain their own representations.
- Use ordinary declarations and explicit methods for a fixed set of states and
  protocol operations. Reserve `@eval` for a justified metaprogramming need;
  repetitive handwriting alone does not establish one. Derive protocol constants
  from the owning codecs and give policy limits names and documented units.
- Follow upstream PipeWire/media-session concepts with Julia casing and mutation
  suffixes. Names describe responsibilities and protocol versions rather than
  implementation history. Keep instrument-specific adapters in their owning
  packages. Preserve exact protocol vocabulary and immutable historical evidence.
- Format maintained Julia with JuliaFormatter 2.14.8 BlueStyle, four-space
  indentation and a 92-character margin. `.JuliaFormatter.toml` is authoritative.
  Keep the formatter in an isolated tooling environment, not the package
  dependencies. Disable optional syntax rewrites and implicit `Any` field
  annotations. BlueStyle consistently spaces operators and expands chained
  ternaries into ordinary `if`/`elseif` branches. Use explicit `return nothing`
  for an empty early return. Preserve branch conditions, results, calls and
  literal values; formatting does not authorize scientific changes. The
  reproducible formatting command is:

  ```sh
  julia --project=/path/to/isolated-juliaformatter -e 'using JuliaFormatter; format("."; throw_on_error=true)'
  ```

  Generated files are changed through their authoritative generator, never by
  a formatting pass. Historical evidence is excluded by the formatter
  configuration.

Apply these conventions to an affected interface and its callers together.
Record temporary exceptions and verification boundaries in the current migration
plan or evidence record; do not silently introduce a second design convention.

## Laboratory deployment profile

This is decision **RTC-ARCH-019**: add an opt-in laboratory deployment profile
for repeatable latency experiments. A companion launcher in this repository
places and starts the selected PipeWireAO daemon, RTC runner, pixel source,
processing owner, and command observer. It does not execute Graph operations
or create a second frame scheduler. The ordinary development profile remains
valid without this launcher.

The launcher applies process envelopes before frame ingress. PipeWireAO owns
its data-loop affinity, RT priority, idle policy, and memory locking through
its existing configuration properties. An external Julia Graph owner pins its
own Julia threads through its existing ThreadPinning integration. FGN owns
the placement of any executor workers it creates. The launcher verifies the
resulting thread map and scheduling policy; it does not infer worker roles from
thread names or silently treat a process affinity mask as per-thread pinning.

The profile must record the effective policy and the complete pixel-to-command
delivery result. Failure to apply a required policy prevents a latency run
from starting. A completed replay with missing or repeated commands is a
failed run, even if its completed-command latency is low. This is a research
comparison profile, not physical correction authority, a hard real-time
guarantee, or an unattended service. It does not change C-state, CPU latency
request, huge-page, or host RT-runtime settings by default.

## Selected deployment package

This is decision **RTC-ARCH-020**: promote a non-actuating deployment package
that starts different existing RTC graphs through the same foreground command
and systemd user unit. This deliberately extends the former service and Julia
process-management exclusions. It does not select the archived physical RTC
architecture. AdaptiveOpticsSim and AdaptiveOpticsSimPipeWireHIL deployment
graphs follow completion of this increment.

Under RTC-ARCH-026, the headless RTC retains the sole live application policy.
One-shot Julia tools prepare configuration and systemd-owned processes,
verify resources, and request native admission. systemd supervises the private
core, headless RTC and scientific owners. Scientific packages export standard PipeWire graph
configurations and typed calibration artifacts. A deployment description may
declare process arguments, environment, readiness and placement; it must not
describe or reinterpret scientific operations. Runtime execution must not
depend on benchmark scripts, temporary evidence directories or git worktrees.

On 2026-11-06 the user selected PipeWireAORTC as a registered application
dependency rather than a copied SDK tree. New applications resolve the RTC
implementation through their exported Project and Manifest. Pkg manages the
registered dependency closure. The deployment catalog checksums runtime inputs
outside that environment.
Path/source overrides and application development workspaces are rejected.
The package checkout retains its development test workspace; consuming the
package as a dependency does not include that workspace in the application's
dependency closure. Package resources come from the selected installed package.

Instrument repositories own physical identity, simulation definitions, RTC
configuration, graphs and profiles. Shared export code compiles those declarations
into a fresh application. Only the small generated RTC shell launcher is
staged under `rtc/bin`; authored RTC files are preserved. Installation and startup
use the registered application environment without a copied-source fallback.
Existing sealed SDKs retain their matching old tools rather than being converted.

A site may select a shared runtime for its installed services. The site
records the resolved Julia Project and Manifest as an immutable release.
systemd gives each new RTC process the physical release directory. Admission
checks the instrument's declared dependency ranges, native library and actual
process arguments. A profile that requires calibrated graph qualification
must have a result for the selected runtime and installation before Ready.
Qualification runs before promotion. Session-owned Julia controllers inherit the captured
directory. An independently supervised generated graph must attest to the
same runtime before admission. A site selection made during an observation
takes effect on a subsequent service start.

Startup loads the stopped session, verifies the required owners, effective
thread placement and requested resource rights, and admits the held graph.
Start releases processing with correction open. An independently publishing
source retains its own acquisition clock. Required-dependency loss faults the
session and revokes ingress. On restart, MediaSession verifies fresh native
endpoints and Links. Session-scoped owners restart with it. Graph services
installed for [independent operation](OWNER_BOOTSTRAP_DESIGN.md#graph-service-lifetime-across-rtc-sessions)
retain their loaded code and calibration and discard the previous session's
mutable state. Each new session requires live priming and explicit closure
for its declared correction loops.

The private native PipeWire control endpoint and console share one typed command executor.
Reader/preparation/writer work stays outside the sole owner. Requests, clients,
queues, parameter bytes and reply sizes have finite bounds. Replies distinguish
submission, requested generation and observed active generation. The headless RTC
coordinates asynchronous effects with finite deadlines; its session policy must
not block on process, filesystem or scientific work. Health and stop must not
claim a bound shorter than the effects they depend on. A client timeout or
disconnect has an unknown mutation outcome until generations are observed.

Systemd manages deployment processes, not scientific workers. User units cannot
grant missing user-manager groups or raise inherited hard limits. Preflight
reports actual access, limits and affinity; the graph libraries configure their
own workers. Maintained host layouts exclude CPUs 0 and 1. No launcher changes
host power states, IRQ policy, RT runtime allowance or unrelated services.

## Selected AOS/HIL deployment

This is decision **RTC-ARCH-021**: extend the installed non-actuating deployment
with an externally owned AdaptiveOpticsSim plant through
AdaptiveOpticsSimPipeWireHIL. The maintained complete-frame Classic and Copper
science topology remains unchanged, including extrapolation, limits and clipping
feedback. Detector backgrounds, Classic sensing references and Copper's PDM
flat follow the simulated plant as specified by RTC-DEV-027. A simulator backend
is selected independently of the RTC graph owner.
CPU, CUDA and AMDGPU select explicit AOS execution targets. An unavailable
selected device fails preparation. HIL is the simulation process. RTC's
cold authoring and calibration tools may resolve the same scientific assets.

In the selected workstation session integration, AOS HIL is an optional
instrument provider that becomes a required session participant when selected.
An instance may provide multiple sensor/diagnostic sources and command sinks on
the selected PipeWireAO core. The session declares endpoint roles, exact owner
identities, per-endpoint contracts and required/optional status. The RTC
admits the required endpoint set and coordinates native acquisition and
lifecycle controls; simulator or required endpoint loss revokes admission.
The compatibility pilot includes the existing HIL path with
both CPU FGN and CPU JFG, not only a recorded source and discard sink. This is
a migration obligation, not a claim that headless RTC HIL qualification is complete.

AOS retains shared plant state, model-time advancement and declared sensor/command
coherence. Optional observation endpoints do not gate required simulation progress.
The current adapter's one-source/one-sink complete-frame exchange remains the
selected fixture; general multiple-endpoint adapter behavior and timing require
separate implementation/qualification.

For this fixture, the simulator alone owns model time, seeded optical/detector
state and one frame/command exchange. AOS stages completed GPU products to host
before the transport callback and copies an accepted command back to its exact execution
target. PipeWire callbacks do not execute optics or GPU synchronization. The
transport adapter declares UInt16 ADC encoding and a fixed conversion from the
RTC's micrometre OPD command to the plant's metre OPD command. HSDM277 order is
preserved. These transfers and encoding changes are explicit, not zero-copy.

An optional source-owner declaration selects a prepared application with a
bounded, acknowledged pause/resume/reset interface. The RTC releases
that source only after stopped-session admission and acknowledged RTC start.
The source completes its outstanding command before acknowledging pause; stop
and reset then reach the graph owner. The native session endpoint admits
client requests to the single RTC session policy; scientific commands use
the existing owner endpoints. It adds no data scheduler or second scientific parser.
Unconfirmed source control fails the owned deployment; mutations are not retried.

Simulation pacing and model time are distinct. The installed plant graph uses the
selected model period and its declared exposure. Missed pacing periods are
reported, never hidden by bursts or skipped model/command sequences. A finite
qualification batch retains its bounded output and remains held until reset or
shutdown. Simulated offsets are separate from recorded-input calibration: an
independent detector owner acquires dark ADC frames, Classic's RTC estimator
measures the simulated optical flat, and Copper's zero-command model defines
its PDM flat. No recorded camera pedestal or mirror offset is inserted into the
plant to accommodate a recorded calibration. The remaining measured
reconstructors and projections make this a hybrid calibration. The provisional
instrument influence models and hybrid calibration do not imply scientific
closed-loop convergence; that needs a separately validated interaction
calibration and plant oracle.

## HEART simulation bridge

This is decision **RTC-ARCH-022**: compose an unchanged external HEART RTC
with the installed AOS plant through the maintained SPA Standard WFS sink and
Standard DM source. An explicit `external-rtc` session owns only the PipeWire
links between external simulation and bridge endpoints. It has no FGN/JFG
processing graph or scientific substitute for HEART. The private core owns the
SPA bridge nodes; a supervised application owns HEART's native process and
control client. Simulation algorithms and GPU execution remain outside native
callbacks. The initial profile is non-actuating and finite, completion-paced.

HEART retains its ordinary progressive stdWfs receiver. The SPA sink packetizes
complete simulated ADC frames; optional packet pacing models transport readout,
not progressive optical detector generation. Received DM arrays require an
explicit actuator-order and OPD/displacement convention. Wire micrometres are
converted once by the SPA source; the simulation boundary receives metres.
HEART calibration offsets come from the simulated plant under RTC-DEV-027.
Measured matrices remain hybrid calibration. Configuration preparation and
external lifecycle integration do not authorize changes to HEART source.

## Instrument calibration through deployed endpoints

This is decision **RTC-ARCH-023**: AOS calibration uses the operational
instrument procedure. The calibration coordinator requests a DM figure through
the deployed RTC command path, acquires detector frames through the configured
source/transport, and collects the deployed WFS estimator's measurements.
AOS supplies the simulated detector and DM endpoints; its internal optical
fields, known influence functions and direct command-buffer writes are not
inputs to the operational calibration calculation. Physical endpoints may
later replace the simulated endpoints without changing probe generation,
response association or matrix estimation. This decision authorizes the
non-actuating simulation workflow, not physical device operation.

The proposed acquisition path is:

```mermaid
flowchart LR
    Coordinator["Calibration coordinator"]
    Command["RTC DM command output"]
    Plant["AOS DM and detector"]
    Transport["Operational detector transport"]
    Wfs["Deployed WFS processing"]
    Responses["Associated response batches"]
    Aoc["AdaptiveOpticsCalibration"]
    Coordinator -->|probe request| Command
    Command -->|normal DM transport| Plant
    Plant --> Transport
    Transport --> Wfs
    Wfs --> Responses
    Responses --> Aoc
    Aoc -->|interaction matrix and reconstructor| Coordinator
```

The coordinator owns preparation, settling/averaging rules, frame association
and artifact provenance outside frame callbacks. AdaptiveOpticsCalibration
owns probe-basis construction and response-to-matrix mathematics. Existing
scientific algorithms and graph owners own command emission and WFS processing;
the RTC runner remains the lifecycle/control plane. AOS retains its normal
configured detector noise and ADC behavior. Ideal noiseless physics remains
an explicitly separate diagnostic oracle.

Each RTC is calibrated with the same declared procedure and instrument
conditions. A shared numerical artifact is adopted only after measurement
contracts and responses agree at declared tolerances; calibration does not
force unequal estimators to produce identical arrays. CPU/CUDA/AMDGPU choice
changes the simulated endpoint implementation, not the calibration algorithm.
Acquisition can run slower than the instrument rate while retaining the
selected exposure, model-time and settling semantics. Such a run does not
qualify wall cadence or physical mirror dynamics. The current lockstep HIL
adapter requires a frame before its matching correction command; it does not
yet provide held-acquisition probe adoption. The next increment must establish
that endpoint behavior and exposure association before claiming operational
calibration support. RTC-DEV-029 selects this calibration-specific acquisition
contract; ordinary lockstep sessions and the RTC-DEV-027 offset fixture remain
unchanged.

The first selected operational session performs initial calibration before the
ordinary correction graph starts. It contains the exact deployed pixel/WFS
frontend and the deployed constraint-chain projection for each explicitly named
physical command port, accepting prepared absolute figures. A scalar instrument
uses one command projection. A named command set is adopted coherently only
after every port and its conditioner feedback confirm the same token; the
selected native action-vector port is a cold binding, while the other ports
retain their declared references. The correction graph and its command producer
are excluded from this session. This establishes integration hold by topology
without changing controller coefficients or adding a scientific algorithm.

The complete-frame topology also declares a raw acquisition observer link
between the external simulated detector source and an external collector. This
extends RTC-DEV-028's former restriction of direct source-to-sink links to
`external-rtc`: complete-frame links between two application-owned external
endpoints are admitted alongside the required processing graphs. All existing
port compatibility, rate, group, passive-link and producer checks still apply.
Factory-owned direct links and row-block admission retain their restrictions.
The collector receives actual transported ADC values without adding an echo
algorithm to the scientific graph or changing PipeWire scheduling.
Absolute figures already include the reference; no additional system-flat stage
is applied. Preserving a running controller's state during calibration remains
a separate gate.

Source and mechanism preparation belongs to an instrument adapter outside frame
callbacks, using existing instrument-control services or explicit operator
confirmation. REVOLT preparation is manual. SPIDERS device services and GPI's
mechanism-control software retain physical device ownership and interlocks.
The common procedure requires fresh stage-correlated condition evidence before
collecting exposures; acknowledgment is not readback or settling evidence.
Manual evidence retains its operator-attested scope. Physical adapters and the
manual interaction remain unimplemented; see the
[preparation contract and delivery order](JULIA_CALIBRATION_ACQUISITION.md#source-and-mechanism-preparation).

The selected automatic Classic simulation campaign uses fresh initial-calibration sessions
for dark acquisition, lamp training, frozen-parameter qualification and zonal
interaction acquisition. Dark and lamp are simulator startup selections; normal detector
noise, conversion and ADC behavior remain enabled. Backgrounds and references
are calculated from actual transported samples using public scientific-package
operations. Training uses an explicit zero WFS reference and the declared ROI
candidate universe. Eligibility is derived from a declared validity, flux and
ADC policy, without targeting a particular count of selected ROIs. Qualification
uses separately declared detector samples and cannot change the frozen mask.

Each stage restores the declared DM reference, releases ownership and stops
through the public launcher before reduction or the next stage. New standard
graph startup artifacts establish each parameter snapshot. A submitted live
parameter update is not used as evidence of adoption. Stage results remain
candidates; successful acquisition does not establish matrix precision,
reconstructor acceptance, closed-loop correction or instrument cadence.

Dark and training reference campaigns consume bounded correlated exposures
through live Collect. The calibration owner passes the declared sample arrays
to the online reducer before admitting another exposure. The campaign owns the
published numerical products. Historical finite capture files remain evidence;
the live calibration owner no longer publishes them.

The shared instrument tools run offline optical calibration from built
applications and instrument YAML. AdaptiveOpticsCalibration supplies numerical
operations. RTC supplies graph preparation, typed artifact admission and the
live acquisition interface.

The owner observes both the actual demanded figure with constraint feedback and
the simulator's correlated adoption before generating exposures. Probe tokens
advance independently of exposure identities. Publication of a detector buffer
does not establish WFS completion: the owner must consume all required WFS
outputs, including validity where provided, before acknowledging that exposure
and admitting another. HEART uses the SPA stdWfs/stdDM UDP bridge; FGN/JFG use
native PipeWire ndarray ports. The RTC lifecycle owner executes neither WFS
processing nor detector simulation.

## Native live control transport

This is decision **RTC-ARCH-024**: replace local live JSON requests and replies
with standard PipeWire Node parameters and events on the existing private core.
This applies to supervisor/operator control, the Rust lifecycle runner,
calibration and correction owners, the calibration action endpoint, and the
supervised HEART wrapper. The completed simulator source path retains its
prepared native SPA run/reset/query contract. Persisted configuration, recipes,
immutable captures and reports retain their current formats.

PipeWire and PipeWireAO own SPA POD serialization and the Node, parameter,
registry and loop primitives. The RTC defines the acquisition lifecycle
profile carried over them. It includes the calibration cursor, hold and
restore state, and the operations supported by the calibration owner.
The generic control envelope is a separate layer from those profile fields.

Existing owners and their serialized dispatchers remain authoritative. Cold
owners may publish an inactive Filter with no ports or process callback; it
owns no scientific graph, frame queue or scheduling policy. A callback stages
bounded owned data. The existing owner performs the operation outside that
callback and publishes its typed completion afterward. Scientists continue to
write ordinary transport-neutral algorithms and properties.

The migration is dependency ordered under RTC-DEV-030. The
[design](CONTROL_MIGRATION_DESIGN.md),
[control inventory](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/LIVE_CONTROL_INVENTORY.md),
[mechanism proof](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/NATIVE_CONTROL_FILTER_PROOF.md) and
[independent review](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/NATIVE_CONTROL_MIGRATION_REVIEW.md) distinguish selected
behavior from implementation evidence. Native serialization does not itself
establish application, finite owner execution, restoration or real-time
qualification. Existing JSON interfaces remain explicitly unmigrated until
their corresponding native gates pass; they are not a native fallback.

## Shared instrument definition

Device descriptions define intrinsic actuator geometry and physical command
order. Scientific instrument packages combine the explicitly supplied description
with instrument pupil registration, units and model response independently of
RTC deployment configuration. The RTC
application selects that definition and its calibration, and publishes the
resolved operational description for clients. Simulators consume their normal
scientific APIs; the integration adapter checks compatibility before execution.
GUI operator-view files select sources/components and presentation, rather than
carrying copies of instrument or calibration arrays.

A physical DM can declare `units: opd_m` for metres of wavefront optical
path difference or `units: native` for device command values. Published
instrument metadata and calibration products use the labels `m OPD` and
`native command`. A `pdm-command-f32` template can use
`config = { mirror = woofer }`. Export resolves that mirror's actuator count,
stroke limits and demanded output schema. Optional `slew_limit` and
`initial_current` values use the same command units.

The first implementation uses existing read-only properties on the freshly
verified native public session endpoint. `pipewireao.rtc.session.instrument`
contains one bounded JSON document (maximum 1 MiB), and the companion
`pipewireao.rtc.session.instrument.sha256` identifies its exact bytes. These are
ordinary NodeInfo properties, not mutable Props controls or a new command API.
The sealed deployment's optional `instrument` field names the contained asset.
It is immutable for the session incarnation; changing/removing it invalidates
client scientific bindings and drafts until a fresh selection and resolution.

Schema version 2 declares `id`, `calibration_identity`, `scientific_identity`,
`deformable_mirrors` and `wavefront_sensors`. Component keys identify owner-defined
instrument components, not GUI panel IDs. DM declarations carry source-grid
`layout` in explicit `command_positions` order, `units`, `command_scale_m`,
amplitude `limiter` bounds and `shape_control` declarations. Optional
`pupil_coordinates` use the scientific model's normalized pupil radius convention;
they are distinct from source-grid Zernike/Fourier coordinates. A nonidentity
mirror-to-pupil registration also publishes `pupil_registration` alongside these
coordinates. It contains `actuator_pitch_pupil_radius`, `rotation_deg`, `flip_y`
and `offset_actuators: [dx, dy]`. The native mirror coordinates V have x to the
right and y upward, centered on the physical source grid and retained in command
order. With pitch p, pupil coordinates P are

```text
P = R(rotation_deg) × diag(1, flip_y ? -1 : 1) × (V - p × offset_actuators)
V = diag(1, flip_y ? -1 : 1) × R(rotation_deg)ᵀ × P + p × offset_actuators
```

Rotation is counterclockwise in degrees. Offsets locate the optical pupil center
in native actuator pitches; reflection precedes rotation. Clients that display
native mirror axes use the inverse and place the circular optical pupil at
p × offset_actuators. This changes coordinates, never command order. Registration
is omitted from publication for the identity transform; older metadata retains
its existing interpretation.

An optional DM `pupil` supplies `inner_radius` and `outer_radius` in the same
normalized Cartesian frame, with 0 ≤ inner < outer. It requires command-indexed
`pupil_coordinates`; coordinates may lie outside the annulus. This optical
aperture is distinct from the physical mirror boundary. Without it, clients
must not infer an optical aperture from the actuator-grid extent.
Physical mirror authoring may supply the same exact `pupil` fields explicitly.
An explicit per-mirror pupil takes precedence over the existing telescope-derived
pupil (`outer_radius: 1`, `inner_radius: central_obstruction_ratio`). The telescope
fallback remains when explicit mirror metadata is absent; publication omits
`pupil` only when both are unavailable. Explicit values enter the physical and
scientific definition and its identity unchanged. Plant verification compares
the published pupil with the selected scientific source, including the telescope
fallback for older scientific definitions.

An optional DM `clear_aperture: {radius: ...}` describes the circular mirror
clear aperture centered at the native physical mirror origin V = 0. Its radius
uses the same normalized-pupil unit; registration does not rescale it. It requires
`pupil_coordinates` and a positive renderable radius. The clear aperture is the
mirror's optically usable circular aperture; it is distinct from the instrument's
illuminated optical `pupil`, the actuator footprint and the full mechanical
face-sheet edge. No ordering between the clear-aperture radius, optical-pupil
radii or actuator centres is assumed. Missing clear-aperture metadata remains
absent; neither the grid nor the optical pupil establishes it. The physical and
scientific definitions and schema 2 publication carry the resolved aperture,
and plant verification compares it independently of the scientific fingerprint.
These are additive optional fields in the existing schema versions.

Radii and registered coordinates must remain renderable in Float32: their
magnitudes are strictly below one quarter of the maximum finite Float32 value,
nonzero values survive conversion, and the inner and outer radii remain distinct
after conversion. Booleans are rejected. These bounds leave viewport arithmetic
headroom without converting owned metadata. This optional metadata changes no
commands, units, actuator coordinates, optical calculations or control protocol.
WFS `layout` declares detector/subaperture extents and zero-based `[row,column]` origins.
Published source-grid geometry does not imply measured optical registration.

A simulation calibration recipe may select `thin_plate_annulus` completion for
a zonal mirror. Actuator centres in the registered annulus are independent
coordinates. Obscured central coordinates and an outer guard of
`guard_width_pitches` actuator spacings are completed by the existing FGA
thin-plate algorithm; farther coordinates receive no correction. System flats
and offsets remain separate. This policy does not define device health or
claim measured registration. Calibration stores the completion C and its cold
least-squares reverse F = C⁺ in the existing active/full VDM parameter ports;
guard clipping therefore contributes to reverse constraint feedback. Correction
roles come from the owner's actual projection matrices. The fitted tip/tilt
coupled mirror basis currently excludes this zonal completion policy.

A mirror's `shape_control` contains `bases`, an ordered array of at most
16 instrument-defined bases, and an optional command-ordered Boolean
`controlled_actuators` mask. Omission in an existing publication means unrestricted
editing. New RTC publications always emit an explicit mask; absent an authored
calibration selector, all commands are editable. Clients normalize analytic
shapes on the selected samples and preserve the observed baseline exactly on
excluded commands. The mask describes shape-edit authority, not device health,
the optical pupil or a live correction-role observation.
An all-false mask is admitted only when no shape bases are declared.
Each basis has exactly `id`, `name`, `units`,
`coefficient_limit`, `normalization`, and `definition`. Basis IDs
are unique per mirror. Names use at most 128 UTF-8 bytes. Coefficients use the mirror's command units;
basis samples are dimensionless. Each basis owns its positive coefficient limit.

The tagged `definition.kind` is `zernike`, `fourier`, or `sampled`:

- Zernike definitions carry command-ordered Float64 `positions` and up to
  64 named `{n,m}` modes with radial order 0–12. Positive `m` uses cosine;
  negative `m` uses sine. `sampled_peak` divides Float32 polynomial samples by
  their maximum absolute sample.
- Fourier definitions carry command-ordered Float32 `positions`, up to
  256 unique integer `frequencies` `[kx,ky]`, and `axis_units`. The source-axis
  spatial sinusoid uses `2π(kx x + ky y)`; `sampled_rms` gives the sine and cosine
  quadratures separate unit sampled RMS before coefficient-weighted addition.
- Sampled definitions carry up to 64 named command-sized Float32 `values`
  vectors and the source file's lowercase, 64-digit `artifact_sha256`.
  `supplied` preserves supplied values without normalization. Nonfinite,
  overflowing and identically zero modes are rejected.

Builtin descriptors preserve scientific conventions without adding numerical
basis evaluation to the RTC. Consumers validate sampled degeneracy when they
prepare builtin modes. The 1 MiB publication limit accommodates multi-mirror
instruments with explicit builtin basis coordinates, preserving their precision.
The publication size and structural
limits still apply; bounds reject oversized definitions without truncation.
The schema 1 publication's fixed Zernike/Fourier fields are removed.

RTC-owned `rtc/mirror-controls.yaml` declares `shape_control.bases` using
shared package-owned definitions selected with `template: zernike` or
`template: fourier`. The application retains `id`, `name`, command `units` and
`coefficient_limit`, and may override `definition.modes` or
`definition.max_frequency`. Package `data/bases/` owns normalization and basis definitions; resolved
definitions retain the same six publication fields.
Inline sampled/custom definitions remain supported. The physical instrument
contains no control bases. Zernike source definitions declare `kind` and
`modes`; Fourier source definitions declare `kind` and `max_frequency`. The RTC
derives both coordinate arrays from the selected mirror source grid. Fourier
frequencies remain strictly below the source-axis Nyquist frequency, excluding
the zero sine quadrature at Nyquist. A singleton axis has coordinate zero and no
nonzero frequencies. Sampled
source definitions declare `kind`, `artifact`, `command_order`, and `names`.
`artifact` uses the existing FITS `{path,hdu,axes,type,shape}` contract with
explicit logical axes: rows are commands and columns are modes. Mandatory
`command_order: "mirror"` asserts that artifact rows already follow the mirror's
physical command order. The RTC performs no order inference or remapping.
Custom basis content hashes contribute to the RTC publication identity.
Simulation graph/artifact hashes contribute separately to the simulation
prescription identity. Both are checked before execution; changing a control
basis does not change the simulated plant prescription.

An authored `shape_control.controlled_actuators` selector names `graph`,
`bindings`, `active_to_full` and `pdm_to_vdm`: the graph and existing startup
FITS-binding declaration, followed by its two external parameter names. Cold
preparation resolves that graph against physical geometry, RTC dimensions and
calibration context, then reads the selected artifacts through the graph's typed
Parameter Ports. It does not infer expected dimensions from FITS headers or
duplicate projection matrices in GUI metadata.

The shared `vdm-shape-offset-f32` Algorithm accepts a physical-command-sized
`shape-offset` parameter with the unit-neutral requested-PDM schema. Its calibrated
active-to-full completion C establishes the first unit row for each independent
coordinate. Those rows form the direct selector S, where S C = I. With the
calibrated physical-to-VDM map B, cold parameter adoption computes the active
shape offset S B u. The published editable mask is the nonzero-column support
of S B. Dense physical projections therefore retain their actual coordinate
mapping; a radial rule or live role code is never substituted.

Frame processing adds the cached active offset before the existing C and
VDM-to-PDM projection. Extrapolated channels follow the completed shape, and
rows outside the correction domain receive zero shape change. Physical command
limits remain downstream. The `current-offset` readback reports the adopted
physical shape request, with the requested frame's metadata; it does not report
the completed or limited applied command. A separate full physical engineering
offset may remain after completion. GUI offset readback and editing must select
the same parameter, with explicit matching units. Shape selection S is distinct
from a least-squares clipping-feedback reverse F: guard clipping continues to
contribute through F without attenuating the requested direct shape amplitudes.

Classic separates physical, simulation, RTC and mirror-control authoring:

| Owner | Source | Responsibility |
| --- | --- | --- |
| Physical instrument | `instrument.yaml` | Telescope, mirror reference, pupil registration, WFS geometry and acquisition requirements |
| Simulation | `simulation/definition.yaml` and optical graph YAML | Atmosphere, source photometry, detector response, sampling, numerical profiles and graph bindings |
| RTC | `rtc/configuration.yaml` | Physical instrument reference, controller dimensions, calibration identity and publication destination |
| RTC mirror controls | `rtc/mirror-controls.yaml` | Mirror command limits, analytic basis descriptors and custom sampled basis artifacts |
| RTC deployment | `rtc/application.yaml`, `rtc/modes.yaml` | Owners, native configuration and simulation/hardware connections |
| GUI | `gui/operator-views.yaml` | Panel/source presentation and selected published basis IDs |

Physical instrument and RTC authoring use bounded, single-document YAML, with
string mapping keys and duplicate-key rejection. Native PipeWire configuration
remains SPA-JSON, and published instrument/device metadata remains JSON.
Shared mirror descriptions are authored in YAML and validated before JSON
serialization at the device publication boundary. Valid native JSON inputs remain
supported for package/device transport, with their exact bytes preserved.

Shared package `data/simulation/components/` contains reference-only templates
for existing AOS node types and mirror profiles. A simulation names optical
components, selects physical mirror/sensor/source references and declares
instrument-specific schemas and detector response. Its production/calibration
YAML files use the ordinary AOS node, input, output and link schema. Preparation
expands component references, mirror parameters, zero inputs and HIL endpoints;
AOS remains the only optical graph compiler/executor. Canonical geometry and
acquisition values cannot be replaced by component config overrides. Calibration
may override explicitly supplied detector-response values. Mirror graph overrides
are rejected; mirror component/profile declarations own their settings.

Cold settings bindings support `identity`, `reciprocal` and `gaussian_width`
transforms. `reciprocal` requires both the setting and its inverse to remain
finite and positive as Float32; it can convert declared electrons per ADU to
ADU per electron for an existing detector-layout node. Only `gaussian_width`
accepts a `coupling` field. These transforms resolve before graph preparation.
The CPU `detector_frame_layout_f32` adapter optionally completes camera pixel
values with `rounding: nearest_even` after scale, bias and clipping, retaining
Float32 storage and requiring integral clipping bounds. Its default `none`
preserves fractional values. This is pixel-format conversion; physical detector
saturation remains with AOS. Packing completed integer values into HIL UInt16
transport preserves those samples.

Application/mode selection, simulator process settings, analysis settings,
calibration recipes and FITS bindings are authored in YAML. An application's
`runtime-configurations` explicitly maps YAML `source` to native runtime `path`
and `format` (`json` or `spa-json`). Export validates those entries before writing
fresh generated files in its copied application. Source and existing runtime
files cannot be overwritten. Native graphs, queues, session templates and device
adapter files retain SPA-JSON. Published metadata retains JSON. Strict JSON
outputs have no comment header; the deployment manifest records their identity.

Selected measured DM influence settings require `path`, `sha256`, `hdu`, `axes`,
`type` and `shape`, together with `command_indices`, `sample_origin`,
`sample_pitch`, `opd_scale_m` and `reference_command_m`. The lowercase SHA-256
identifies the original FITS bytes, verified against the same bounded snapshot
that the shared artifact reader decodes. `axes` maps native FITS dimensions to
logical column, row and command dimensions; `shape` declares that logical rank-3
shape, with one plane per physical command. `type` selects Float32 or Float64
sample decoding before bilinear interpolation. Float32 permits rounding at that
boundary; Float64 retains the existing floating-point interpolation precision.
Sampling remains on the intrinsic mirror source grid, and `command_indices`
maps planes to physical command order. Resampled responses multiply by
`opd_scale_m / reference_command_m` and retain Float32 output. No reflection
factor, normalization or aperture mask is inferred. Preparation records both
the authored contract and the shared artifact conversion provenance.

Named portable profile YAML declares mode, device owners, calibration and
endpoint bindings. A separate host YAML declares `scheduling.processes`,
environment, analysis CPUs and simulator execution overrides. Scheduling process
entries use the existing native placement fields. `cpus` and `leader-cpu` are
required; `rt-priority`, `locked-bytes` and `threads` default to `0`, `0` and `[]`.
Optional `scheduling.defaults` supplies common values for those three fields,
with explicit process fields taking precedence. The existing placement validator
checks each effective contract before template expansion.

An optional process field `isolated-cpus` declares the entire Linux cgroup v2
CPU partition containing this process. The partition must contain the CPU
envelope and complete online sibling sets. The system manager owns the
[reservation](CPU_ISOLATION.md) and the existing RTC-DEV-019 placement
snapshot verifies it before Ready. Omitting the field preserves the ordinary
affinity and scheduling checks.

Each process declares native `data-loops` by their existing PipeWire loop names
and optional framework `workers` by role. All assigned CPUs must belong to that
process's CPU envelope. The builder writes each process's affinity and priority
into its own native context. Application owners explicitly select `kind: jfg`
to derive Julia thread counts and graph worker arguments. Ordered `workers.julia`
starts with the process leader CPU. External providers configure their own
workers and use the process placement declared for their role.
Application role names and executable strings do not select adapters. The shared
core's `rtc-data-loop` carries control-path data; `telemetry-loop` serves monitoring
queue outputs. Native loop names are local to their process, not shared threads.
`leader-cpu` pins the process main thread within its allowed `cpus`; worker
assignments place other threads within that same envelope.

Native `placement` is derived for runtime verification. Host authors do not
provide a binding map or CPU/priority argument aliases. Ordinary endpoint
arguments can remain in top-level `bindings`. Simulator `pacing_rate_hz` is the
requested exchange cadence, separate from its physical model sample rate; zero
means unpaced execution. Model period, exposure and per-exchange stepping are
unchanged by this scheduling derivation. Optional accelerator dependencies are
standard source `Project.toml` weak dependencies; export promotes the selected
simulator backend into the generated application's direct dependencies. Each
backend resolves and freezes its own environment rather than requiring CUDA and
AMDGPU compiler stacks to coexist. CPU builds promote neither dependency.

`locked-bytes` remains a minimum observed locked-memory requirement in bytes,
not an allocation or an mlock request. `threads` remains a list of observed
thread requirements (CPU affinity, scheduler policy, priority, exact count and
optional exact name), not a thread-creation instruction. An empty list imposes
no particular thread matches; process-wide affinity/scheduling checks still apply.
Conflicting values and host attempts to change portable device/mode/calibration
choices are rejected. No runtime scheduler, admission or native contract changes.
These deployment profiles are separate from numerical mirror profile selections.

Ndarray payload identifiers such as `frame_schema`, `command_schema` and
`expected_schema` are opaque semantic contract names carried in
`SPA_FORMAT_NDARRAY_schema`. Producers/consumers compare them exactly alongside
representation fields (element type, shape, layout and rate). Their namespaces
and version suffixes are application conventions: no schema document is fetched,
no unit conversion is selected, and no namespace/version parser interprets them.
They are separate from authoring `schema_version` fields and the settings
validation descriptions below.

The shared `JuliaFilterGraph/schemas/catalog.toml` is the authoring authority for
scientific payload contracts. Each entry declares a quantity name, Julia element
type, version and scientific definition. The generator derives identifiers such
as `pipewireao/dm-command-opd-um-f32/1`, SPA element types and consumer declarations
for FilterGraphAlgorithms, the RTC, GUI and HIL adapter. The numeric suffix
specifies precision; byte order, layout, shape and rate remain explicit SPA
fields. An f64 variant has its own identifier. Known identifier/type mismatches
are rejected; custom externally owned schemas remain supported. Identifiers do
not select a conversion or a numerical implementation.

RTC instrument authoring references `/schemas/<catalog-key>/id`, `wire_type`,
`element_type` or `frame_encoding` through the existing `$ref` mechanism. Its
`data/schemas.yaml` is generated from the shared catalog, not independently
authored. Graph-derived shapes and element types still come from the prepared
scientific declarations. Native runtime files contain concrete values only.
This source migration does not rewrite installed sessions or stored artifacts;
all participants must use the same declarations when a new deployment is built.

Package `data/simulation/` supplies shared startup-settings schemas. A simulation
selects `settings_schema: {template: atmosphere, title: ..., description: ...}`;
scientific values remain in `defaults`. Optional `properties` declare application
extensions, and inline schemas remain available for other model components.
Shared profile enum values derive from the simulation's declared profiles.
Schemas resolve before validation, GUI description and prescription hashing.

The RTC's optional `controller` declaration has authoritative `command_count`
and ordered `hidden_modes` labels. These derive `controller_command_count` and
`hidden_mode_count`. An empty list resolves to zero; the selected algorithm's
own dimension constraints still apply (the current closed-loop correction
constructor requires at least one hidden coordinate). Other dimensions may be
integer counts or existing JSON Pointer references to controller/instrument data.
Classic's closed-loop state length references its command count in the graph;
state length is not assumed for arbitrary controller algorithms. Parameter FITS
files must match declared graph contracts and never establish expected sizes.
Cold loaders retain separate raw authoring and resolved views. Calibration writes
raw declarations, preserving basis templates and dimension references, and rejects
inconsistent hidden projections/allocation dimensions before writing files.
`actuator_pitch_m` in a mirror description is intrinsic mechanical centre-to-centre
spacing in metres. It does not rescale
optical geometry. Instrument `pupil_registration.actuator_pitch_pupil_radius`
is dimensionless spacing divided by the registered pupil radius; Classic retains
0.125. Physical `pupil_registration` additionally accepts optional `rotation_deg`
(default 0), `flip_y` (default false) and `offset_actuators` (default [0, 0]),
with the transform defined in the instrument publication contract above. Pitch
is finite and positive; rotation and offsets are finite real numbers and the
reflection flag is Boolean. Equivalent whole turns are removed from the angle.
For nonidentity registration, pitch, scaled offsets and transformed grid
coordinates must remain renderable in Float32. The generic measured-influence
FITS resampler and `grid_gaussian` grid-index binding support only identity
registration. Their source-grid paths do not apply rotation, reflection or
offset; they reject those registrations before FITS access or grid-index
preparation. `coordinate_gaussian` consumes the registered pupil coordinates.
Already registered influence arrays and coordinates may remain explicit
scientific graph inputs; this metadata extension does not transform their
samples or select a different profile. Explicit identity defaults
resolve to the original pitch-only value, preserving existing coordinates,
metadata and physical/publication identities. Intrinsic mirror geometry and
command order remain independent of this registration. The optional intrinsic
`clear_aperture_diameter_m` is a finite positive
circular clear-aperture diameter in metres and requires `actuator_pitch_m`.
The cold metadata resolver computes the dimensionless registered radius as
`(clear_aperture_diameter_m / actuator_pitch_m) × actuator_pitch_pupil_radius / 2`.
The resolved radius must satisfy the publication's Float32 renderability bounds;
this conversion does not change actuator coordinates or any scientific model.
A nominal model specification is an explicit source value, not unit-specific
metrology. For the legacy ALPAO DM277-15, the 24.5 mm clear aperture and 1.5 mm
actuator pitch give a radius of approximately 1.0208333 with Classic's registration.
These values do not establish the full face-sheet diameter or apply to other
DM277 variants. The terms follow [Conan et al. (2014), §4.2](https://doi.org/10.1117/12.2054471)
and the nominal dimensions in [ALPAO's revision F datasheet, p. 2](https://img1.17img.cn/17img/files/201705/attachment/a184f2ef-1d5c-40cf-a206-22369bf9bbe4.pdf).
The existing AOS node configuration key `actuator_pitch` is an adopted simulator
API boundary and receives this normalized value. Source model strings
and SDK connection IDs do not establish unit metrology or production sequence.

`load` reads only physical data. `load_simulation_source` reads an authored
source definition and its physical instrument before generated models exist.
Prepared optical sources replace `graphs` with exactly
`preparation: {kind: zemax, recipe: zemax.yaml}`. The authored ZEMAX conversion
recipe is relative to the source definition file and must resolve to an existing authored file inside
the instrument, outside `generated/`. The preparation kind must match the physical
`optical_prescription.format`; physical `optical_paths` provide the mask-routing
inventory. RTC validation reads metadata, settings and bindings without loading
AOS, Proper or GPU packages or interpreting the Zemax recipe. These sources permit components only when used by declared post-exposure
`observations`. Responses, sensors and sources remain empty; imaging and HIL
execution are unsupported. Without observations, components, profile
nodes/parameters and settings bindings remain empty. Settings schemas, defaults,
profile schemas and binding contracts use the existing cold validators.

Graph-bearing authored definitions can instead select imported Zemax components
alongside their ordinary atmosphere, mirrors and sensors. Shared AOS preparation
retains their symbolic mode graphs under `generated/` and publishes an
`optical_model` reference to the canonical authored `simulation/definition.yaml`.
Per-graph component overrides can declare runtime `phase_screens` by active
surface ID, named input, source size, axis permutation, physical diameter and OPD
schema. A `pupil_grid` override gives the entrance amplitude and OPD the same
explicit physical grid. AOS derives native sampling/centers and emits typed
`add_opd` steps; RTC does not propagate optics or reinterpret command units.
Runtime sampled screens support scalar CPU and captured CUDA Proper execution.
Monochromatic planar-reference complex fields can feed an analytic PWFS through
a declared ideal pupil relay. The cold compiler derives its grid from the connected
optical train and sensor, checks wavelength equality, and applies source radiometry
once in the PWFS field adapter. This optional path does not establish as-built optics. A graph
selection can add a relay diagnostic while retaining a separate analytic sensor;
that selection alone does not establish a higher-fidelity control measurement.
The generated HIL loader validates all source and execution hashes and parsed
content before returning a declaration. Cold settings replan components from the
verified extraction. Calibration prescription identity remains the authored
identity; generated execution integrity is checked separately. Export validates
the source receipt and regenerates in the owned destination when shared mirror
references are localized. It never edits provenance hashes to bless stale output.

Physical `optical_filters` maps filter identifiers to `wavelength_m` and
`transmission` arrays. Each curve has 2:4096 paired samples with strictly
increasing positive finite wavelengths and finite intensity transmission in
[0,1]. AOS linearly interpolates within measured support and uses zero
transmission outside it. Optional `optical_paths.<path>.filters` lists distinct
installed filter identifiers. It introduces no inferred filter inventory.

Shared `proper_optical_train` settings resolve optional `defaults.spectra` into
one settings object per physical optical path. Each object contains positive
`wavelength_um`, `fractional_bandwidth` in [0,2), integer `samples` in 1:64 and
`filter`. Zero bandwidth requires one sample; a finite band requires at least
two samples. A path with installed filters must select one of them. Only a path
without installed filters admits the explicit experimental unfiltered selection
`none`. Spectra cover every physical path exactly and replace the legacy root
`wavelength_um`; definitions without spectra retain that legacy setting.
The generic GUI renders these resolved properties through its existing settings
form. Source preparation admits cold spectral edits; baked execution definitions
admit them only with a validated authored model reference and graph
re-preparation. Physical geometry, calibrated sampling and mask geometry remain
read-only. Single-wavelength measured masks must match each selected path's
wavelength and reject finite bands; phase extrapolation or wavelength scaling is
not inferred. Physical descriptors and cold context retain filter curves and
selections, and prescription identity hashes the selected spectra and curves.

Optional `observations` map physical `optical_paths` IDs to exactly `graph`,
`detector` and `normalized_to_photon_rate`. In authored sources, `graph` is an
instrument-root-relative authored AOS YAML filename outside `generated/`.
`detector` names an `ingaas` or `hgcdte_linear_avalanche_array` component whose
sensor matches the physical path. The positive finite scale declares conversion
from relative optical intensity to cell-integrated photons/s. A response graph
exposes `photon_rate` and the selected detector's `frame`; its ordinary AOS nodes
and links may include `pixel_mtf` before acquisition. The MTF component declares
`bindings: {transfer: <binding>}`, reusing the existing typed, shaped and optionally
hashed FITS artifact contract. Authored sources with observations require explicit
SHA-256 hashes on all FITS bindings and validate their decoded shape and hash.
Optional detector settings stay absent unless
authored, so scientific noise defaults remain with AOS.
Detector component `rows` and `columns` explicitly define its ROI-local output
shape. When physical camera dimensions are declared, the ROI must fit those
dimensions and retain their pixel pitch. An optional acquisition `roi_origin`
additionally constrains the ROI within the full sensor. An omitted origin remains
unknown; it does not imply a crop at `[0,0]`. Published detector properties report
whether that origin is known and retain the local output shape.

`load_simulation_source` returns the expanded authored response graphs in
`observation_graphs`, without inventing optical graphs or reading generated
files. This cold validation checks metadata, component and binding contracts;
unsupported explicit AOS node types reject during the existing typed compilation.
Preparation references the same authored response files in execution
`graphs` under `<optical_path>_response`; execution `observations.<path>.graph`
is that graph key. `prepare_external_pupil(path; settings)` resolves physical
optical graphs and optional response graphs through `prepare_system`, checks
detector identity, shape and exposure against the physical sensor, and passes
metric sampling, frame schema and scale to AOS. AOS owns exposure accumulation,
once-per-completed-exposure response execution and discontinuity/generation
resets. Response grids must match actual optical sampling and shape; no pixel
mapping or interpolation is inferred. Physical Lyot-mask selection excludes
only explicitly declared, validated response graph keys.

Scientific preparation emits an ordinary generated execution definition at
`generated/simulation.yaml`, with no `preparation` field. It references
`../instrument.yaml`; its graph assets remain instrument-root-relative, such as
`generated/scc.yaml`. `load_simulation` rejects an authored preparation source with
an instruction to prepare it and execute the generated definition. Existing
graph-bearing definitions retain their execution contract, and mixed `graphs`
and `preparation` declarations reject.

`load_simulation` reads executable simulation YAML plus its physical instrument;
`load_rtc` reads the RTC configuration, physical instrument and control YAML. Each descriptor's `instrument` path is relative to its own
file; all remaining graph, calibration, control and output paths are relative to
the physical instrument directory. Shared cold preparation invokes existing AOS
factories/compiler; AOS has no RTC configuration reader. The version 3 PipeWire
simulator wrapper selects the YAML definition with `plant.definition` and the RTC
configuration explicitly with `rtc_configuration`. The older version 2 route
remains for instruments that select a package and `plant.settings.mirror_description`.

The RTC can generate its schema 2 publication with no simulation files present.
The wrapper's `instrument` and `calibration_identity` values derive from the RTC
configuration. Its generated `prescription_identity` separately binds the
selected simulation definition, structural settings, physical input, graphs and
scientific artifacts. Native publication and wrapper formats remain JSON/SPA-JSON;
the source configuration split adds no per-instrument implementation.

Instrument source may reference a mirror description under a sibling `mirrors/`
directory using `../mirrors/…`. This exception is limited to mirror descriptions;
other assets retain their application-relative boundary. Export copies the exact
shared description bytes into the application's `mirrors/` directory, rewrites
the declaration to the local path, and includes the file in the deployment seal.
The generated application has no source-repository dependency. Device geometry
and command order remain separate from instrument pupil registration.

The physical declaration may supply a common `telescope` prescription and WFS
`optical_prescription`. Classic's latter prescription states lenslet geometry
explicitly, independently of its selected active-subaperture mask. Its current
Shack-Hartmann simulator requires square detector/subaperture sampling and exact
lenslet coverage; unsupported combinations reject declaration preparation.
Mirror command counts and grid dimensions come from the shared mirror description.
The cold declaration context also provides exact `description_json` file bytes
for the mirror's existing NodeInfo property and a WFS `video_frame_size` string
in native width-by-height order. These serialize existing device interfaces;
they do not infer camera configuration or physical command conversion.
An optional sensor `acquisition` object declares ROI origin in `[row,column]`
order and exposure in seconds. The simulation definition owns its linear
post-readout gain and source photometry. The
existing detector shape is the ROI extent. Cold references derive exposure
nanoseconds for the simulator and microseconds when explicitly selected by a
hardware control binding. Hardware gain units remain device-specific; neither
dB nor an analogue/ADU conversion is inferred from the simulation multiplier.
The simulator models an ROI-local array, not a crop of a larger synthetic sensor;
physical ROI offsets require matching registration/calibration.

The eGrabber adapter's optional initial-control list applies ordinary named SPA
Props one feature at a time before format and buffer negotiation. The entire
bounded scalar list is parsed before camera creation. Writes are ordered and
non-atomic; a failed write prevents node creation from succeeding without
promising restoration of prior physical device settings. Runtime single-feature
Props requests remain one feature per call. Device-specific writability, ranges and layout
validation stay with the existing GenICam control path.
AOS source graphs and profile configurations use the same plain JSON Pointer
syntax with `/instrument` for physical geometry, `/simulation` for numerical
configuration and `/settings` for selected simulation settings. Cold preparation resolves these references before calling existing AOS
factories; AOS does not parse RTC files. Initial zero bindings and simulator
boundary dimensions use the same context. Selected settings still take precedence
over node defaults. Generated simulator configuration carries a source notice.

A node's optional `bindings` object maps construction roles to declared array
binding names, for example `bindings: {transfer: detector_mtf}` on a `pixel_mtf`
node. These roles are separate from `config` and cannot duplicate its fields.
The source metadata reader includes these explicit arrays in the selected
prescription identity without requiring AOS or guessing which config strings
name arrays. The scientific compiler checks the declarations against each
factory's `graph_node_bindings` contract. Cold simulator port inspection reads
only required construction arrays through the existing bounded FITS preparation;
runtime preparation loads their union with frame inputs, parameters and delayed
initial values. Construction-only arrays stay on the host until the scientific
owner prepares its calibration snapshot. Unselected calibration files need not
exist; selected files retain canonical path, shape, axes and value validation.

Instrument source keeps its controller graph, parameter bindings, session and
queue fragments under `rtc/`, optional analysis under `analysis/`, GUI views
under `gui/`, and calibration recipe/inputs/artifacts/records under `calibration/`.
`InstrumentExport.prepare` copies this source into fresh output, applies an
explicit host deployment profile, renders shared core/client templates, generates
the publication and records runtime input checksums in the deployment catalog.
A matching registered Manifest is required for installation. Output without
a Manifest supports offline preparation. The exporter owns no processes,
links or live controls.

Authoring `rtc/application.conf` may additionally declare `graph-configurations`,
an array of `{path}` entries, optionally with a `source` filename inside the
application. When supplied, the exporter reads `source` and writes the resolved
graph to `path`; otherwise it resolves `path` in place. This lets an application
mode select a generated controller graph while keeping native owner paths and
the shared authored graph unchanged. Sources remain unchanged, destinations
must be unique, and a distinct source cannot also be a graph destination.
All graph declarations are checked before any are written.
These declarations are consumed during export.

A selected mode may add `observation-outputs` to a graph declaration. Each
entry names a new boundary output and its existing internal `node:port`
endpoint. The exporter adds the typed port to the session graph and requires
one link to a `telemetry` queue template with capacity one, copy/drop-oldest
policy and independent playback. The session uses its declared rate and the row-major boundary
layout for that port. Optional analysis owners link to the playback side.

A node's `config` may use an object
containing only `$ref` with a plain JSON Pointer, for example
`{ "$ref": "/instrument/wavefront_sensors/shwfs/layout/detector_shape" }`.
References select typed values, not interpolated text or evaluated expressions;
JSON Pointer array indices are zero-based.

The reference context contains the resolved `instrument` geometry plus the
RTC configuration's `dimensions` at `/rtc/dimensions`: named, positive integer
counts and lengths. Controller, active/full VDM and hidden-state dimensions are
explicitly declared there. Mirror entries additionally expose `actuator_count`,
computed from physical command positions, and sensor entries expose
`subaperture_count`, computed from validated ordered origins. These derived
context fields and dimensions do not extend publication schema 2. Equality
with a physical actuator count does not establish shared coordinates.

`parameters.conf` maps `port` to FITS `path`, with optional `hdu` and `axes`.
It contains no shape or element type. Prepared typed parameter ports supply
both. All port names, supported types, positive/bounded shapes, axis ranks and
the aggregate retained-memory budget are checked before any FITS file is read.
Each artifact is then loaded using the port's expected type and shape, after
its declared axis permutation. Missing files, incompatible sizes, invalid
conversions and nonfinite values fail preparation before an executable graph
is returned. An artifact cannot redefine an instrument dimension. Cold
calibration reads reuse this same graph/loader path rather than inferring shapes
from file contents, and close prepared graph execution owners after the read.

Export resolves references after mode/calibration selection and instrument
publication, before sealing the fresh output. Selecting another calibration
changes the file bindings; it does not change expected graph dimensions.
Changing those dimensions requires changing the RTC configuration and
rebuilding, with compatible calibration artifacts. The existing calibration
resize helper updates declared controller dimensions and publication identity
alongside its graph and artifact updates, while leaving binding metadata intact.
Missing references, invalid indices and duplicate graph paths reject export.
No node-name inference or new Algorithm/transport parser is introduced. Emitted
graphs contain concrete ordinary SPA-JSON and a generated-file comment header.
Edit instrument source and rebuild; generated output is not authority.

Composed session and core configuration can use the same explicit references.
After graph materialization, session export provides
`/graphs/<node.name>/{inputs,parameters,outputs}/<port>/{shape,element-type,element-count}`.
These contracts come from the prepared scientific graph's public boundary
formats, with no FITS binding or control-loop execution. The graph's dimensions
have already been resolved from the instrument. Wire type names use the existing
PipeWire ndarray enum, including distinct `BOOL8` and `U8` representations.
The scientific providers remain optional and are loaded only when the session
requests their contracts.

Exporter-only `configuration-files` entries select application-relative `path`
and `format` (`yaml` or `spa-json`). They resolve against the same context after
mode composition and graph preparation. Classic uses this for GUI parameter
shapes and calibration estimator dimensions; GUI schemas, units and layout stay
explicit. `element-count` is the checked product of a prepared port's shape.
WFS `pixel_to_image` is `[1/columns,1/rows]`, explicitly selected for native
pixel-unit slopes rather than inferred for other scientific slope units.
All documents resolve before any are written, and generated files carry notices.
Calibration validates its estimator dimensions against prepared ports and uses
the prepared optical prescription for obstruction. Resizing refreshes parameter
metadata through graph/parameter identities and declared session links, preserving
scientific schemas and physical command order.

For physical endpoints, the instrument remains the expected scientific contract:
detector sampling, physical actuator order, units and pupil registration. Device
adapters own capability discovery and expose ordinary PipeWire formats, controls
and device descriptions. The hardware mode selects explicit endpoints and owners;
admission validates them against the declared controller contracts. Camera ROI,
pixel format and exposure must be supported by the selected source; actuator
limits and command-unit conversion must be supported by the selected sink.
Equal array sizes alone do not establish device compatibility. Physical-device
admission and calibration qualification remain separate from these offline checks.

Optional simulator optical contracts are under
`/simulator/{focal-image,residual-wavefront,wavefront-rms}`. The observation owner
derives them from cold, typed node definitions using the selected instrument
settings and the same sampling rules as its prepared products. Simulator metadata
export does not prepare atmosphere screens, telescope state, images or GPU resources.
Actual observation preparation checks its product dimensions against the
descriptor before publishing them.

Session source explicitly maps each endpoint to its required structural
contract. Schemas, parameter flags, layout, rates, endpoint identity and routing
remain explicit: sharing a shape/type does not make commanded and applied data
the same quantity. Queue modules continue ordinary ndarray negotiation and
retain their existing buffering, copying, overflow and loop policies. No queue
or instrument-specific contract inference is introduced. All references are
resolved after mode composition and selected settings, before ordinary native
session validation and sealing; generated files carry their source header.

The authoring declaration and generated `instrument.json` publication have
distinct paths. Both preparation and publication use the same resolved settings
and physical command order. Identity includes structural settings, graph content,
mirror/WFS descriptions and selected calibration payloads. Atmosphere-only
startup changes keep the structural identity stable and use the existing cold
replacement path. The GUI continues to read the RTC publication.

The ALPAO adapter and simulated command sink/applied-command source publish the
same bounded description through the custom `device.mirror.description` property
using existing NodeInfo interfaces. This is static metadata, not a new control
protocol or a promise of interchangeable command units: physical ASDK commands
remain normalized, while the selected simulator boundary uses explicitly declared
OPD units and scale. The existing one-mirror boundary validates the description
against the selected instrument before admission. The description carries no
pupil registration, influence functions, conversion factor or stroke claim.
Its optional clear-aperture diameter remains intrinsic physical metadata; only
the RTC resolves its radius into instrument registration. Device readers must
support the optional field before an enriched description is selected for them;
older strict schema 1 readers can reject it.

`scientific_identity` is the SHA-256 of the deterministic scientific definition
serialized by the integration adapter. The AOS adapter checks it against the
selected declaration or package, calibration, channel dimensions and command
scale before execution. Its initial instrument-aware boundary supports one DM
and one WFS; further instruments need explicit channel contracts. The RTC still
owns control/update validation; publication does not create physical authority,
new parameter atomicity or a second artifact/journal store. Missing/incompatible
definitions make client views unavailable rather than supplying guessed geometry.

## Filter graph topology

At configuration time the [session publisher](../src/configuration/graph_metadata.jl)
selects declared graphs by exact node name and owner role. Julia graph owners
supply their package-contained graph file. FGN hosts supply the module arguments
in the rendered client configuration. The session endpoint publishes a single
UTF-8 JSON value under `pipewireao.rtc.session.graphs` and its lowercase hex
SHA-256 under `pipewireao.rtc.session.graphs.sha256`. The digest covers the
exact published bytes. The document has a `graphs` array ordered by node name.
Sessions with retained graph feedback publish `schema_version` 2. Other
sessions continue to publish version 1. Each graph contains the following fields.

| Field | Value |
| --- | --- |
| `name`, `backend` | Exact PipeWire node name and `Julia` or `FGN` |
| `nodes` | Ordered records with `name` and `label` |
| `links` | Directed `output` and `input` endpoints |
| `inputs`, `outputs` | External port `name` and internal `endpoint` |
| `feedback` | Optional in version 2. One retained connection with internal `output`, `input` and `delay_frames` equal to 1. |

For Julia owners the publisher resolves the two boundary names given to
`--feedback INPUT OUTPUT` against the selected graph. It removes these two
private entries from the public boundary lists. The input receives the
previous successful frame’s output. An ambiguous or missing binding makes
the optional publication unavailable. The binding creates no PipeWire Link.

The optional `pipewireao.rtc.session.graphs.parameters` property carries
startup values separately. It contains JSON with `schema_version` 1,
`topology_sha256` equal to the topology digest and a `graphs` map keyed by
exact graph name and then stage name. Each stage has two maps. The
`properties` map contains finite numeric and Boolean values from named
`props`. The `configuration` map contains selected dimensions, counts,
thresholds, scaling and limits. Only image and subaperture sizes and
command limits may carry pairs. Strings, paths, calibration payloads,
owner arguments and unlisted configuration fields are excluded.

The sibling `pipewireao.rtc.session.graphs.parameters.sha256` covers the
exact parameter JSON bytes. The publisher omits the parameter document
if both documents together would exceed 64 KiB. This leaves the topology
and its digest unchanged. Runtime changes are observed through the existing
property interfaces. Clients can inspect the graph without deployment access.

A missing, malformed or oversized publication leaves the ordinary
PipeWire graph available. The 64 KiB bound applies before transmission.
Keep JSON uncompressed while graphs fit. A future compressed representation
would need a versioned encoding and bounds on both transmitted and decoded
sizes. Publication adds no control operation or per-frame work.

## Authoritative lower contracts

This repository does not duplicate the data-plane contracts:

- [ndarray filter graph](https://github.com/DarrylGamroth/PipeWireAO/blob/master/doc/dox/internals/filter-graph-ndarray.md)
  owns the plugin ABI, graph validation, execution, properties, parameters,
  and FGN worker behavior;
- the Rust FGN implementation's scalar-property contract owns portable
  property semantics; and
- Algorithm declarations own scientific ports, schemas, shapes, and
  reference behavior.

The deployment increment selects existing full-frame and row-block transport
and execution interfaces. Their ownership remains entirely with PipeWireAO and
the scientific graph owners.

## Claim boundary

Completing this baseline proves only that an identified development
configuration can construct, run, inspect, and stop its non-actuating graphs,
selectively pause and resume declared execution groups, and match accepted
outputs to the maintained reference within declared tolerances. It does not
prove physical-device interoperability, closed-loop safety, durable
reconstruction, hard real-time behavior, or production readiness.

The latest/hold configuration and lifecycle plumbing is an implemented
development capability. A focused private-core fixture demonstrates a
configured Dummy Driver, source Position cadence, no-buffer slow cycles, held
Acquisition provenance, sustained native/Julia command processing, stop/restart, and
ownership-safe cleanup. It is not a qualified multirate RTC path until live
driver association and hold Position cadence, READY reset, selective-group
recovery, cross-process pool replacement, steady-state allocation, and
latency-distribution evidence are complete.

### Instrument application modes

Instrument preparation may select a mode declared in `rtc/modes.conf`. Mode
fragments compose ordinary application, session and core objects: mappings merge,
arrays append, and scalar mode values replace common values. The shared
controller graph and instrument declaration remain unchanged. No live mode
switch or alternate session authority is introduced.

Device owners use the existing native bootstrap/source-control contracts and
explicit process placement. A mode can require explicit devices and calibration;
Classic hardware mode does so. Missing identities, native contracts, ownership
coverage or calibration inputs fail offline preparation. Structural validation is
shared with deployment, while installation additionally requires the registered
dependency closure. Configured hardware support does not establish adapter or
physical-loop qualification. Application mode selection adds no device plugin.

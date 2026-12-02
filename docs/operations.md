# PipeWireAO development operating contract

Status: active normative development contract; implementation underway

Applicable profile: `development`

Review date: 2026-09-04

## Authority

This document defines the behavior of the first `pipewireao-rtc` runner. The
[architecture](architecture.md) owns its boundary and exclusions. The
[roadmap](roadmap.md) owns implementation order and acceptance evidence.
PipeWireAO remains authoritative for the data plane, while each scientific
Algorithm package remains authoritative for its implementation and declaration.

Uppercase requirement terms use the meanings defined by BCP 14 (RFC 2119 and
RFC 8174). Lowercase forms are ordinary prose.

## Terms

A **development configuration** is one resolved standard PipeWire relaxed
SPA-JSON configuration containing the admitted endpoints, FGN graph instances,
explicit links, initial values, and declared observation ports needed for one
session. The minimum increment contains one source, one graph, and one sink.

An **RTC session** is the set of required objects admitted by the sole
headless RTC application authority under RTC-ARCH-026. It contains
application-owned session policy and explicitly declared external HIL
endpoints; graph owners retain their own nodes and internal execution. In
requirements below, “the runner” denotes this headless RTC authority
unless a passage explicitly describes historical implementation or a client.

An **execution group** is a uniquely named, non-empty set of declared session
nodes that starts and stops as one processing unit while the session remains
realized. The headless RTC coordinates group lifecycle; FGN/JFG apply owner-local
execution controls. A group does not own configuration or links.

A **required object** is the configured source, execution composite, sink, or
link whose availability is necessary for the graph to reach `READY` or remain
`RUNNING`.

An **external HIL endpoint** is a required PipeWire node owned by an admitted
simulation application rather than by the runner. Its source or sink role,
node name, ports, formats, shapes, and schemas are declared
exactly in the development configuration.

An **external processing node** is a required execution composite created and
destroyed by another application. Its object ownership remains external even
when the development configuration explicitly grants the RTC session authority
to submit tokened run-control requests. The owning application applies an
accepted request through its owner-local PipeWire activation operation.

An **observer** is an ordinary PipeWire client or configured observation
branch that reads published state or samples without owning lifecycle or
pacing the required graph.

## Requirements

### RTC-DEV-001 — Non-actuating development envelope

The runner MUST accept only the `development` profile. It MUST reject a
configuration that requests a physical device endpoint, an actuating sink,
physical correction authority, the `CORRECTING` state, or an operational,
safety, deadline, or real-time qualification claim. A command-shaped ndarray
MAY be produced and inspected only through a simulated, discard, or otherwise
non-actuating sink. Endpoint admission MUST use an explicit allowlist of known
development source and sink factories; a configuration label alone MUST NOT
classify an arbitrary plugin as non-actuating.

Verification intent (informative): accept simulated and recorded sources plus
discard and simulated sinks; reject fixtures containing physical camera or DM
identities, correction requests, unlisted factories, or promoted claims before
creating links.

### RTC-DEV-002 — Minimal configuration and validation

The runner MUST resolve exactly one complete-frame source, one `fgn-native`
execution composite, and one non-actuating sink from the development
configuration. It MUST validate declared ports, directions, element types,
shapes, schemas, scalar properties, ndarray parameters, and links before
entering `RUNNING`. A rejection MUST identify the scientific object and the
incompatible or missing field.

The configuration MUST declare one positive complete-frame session rate.
Every repeated data port MUST negotiate that rate. A declared sparse ndarray
parameter port does not carry a repeated frame cadence and MUST be validated as
a parameter rather than rejected for omitting the session rate.

The runner MUST consume standard PipeWire relaxed SPA-JSON or a directly
equivalent in-memory model emitted by the maintained PipeWireAO generator. It
MUST NOT require TOML, YAML, a run catalog, an artifact database, or an
operational deployment manifest.

Verification intent (informative): mutate each required name, direction,
type, shape, schema, property, parameter, and link in the smallest fixture and
check that validation fails before streaming with an actionable diagnostic.

### RTC-DEV-003 — Exact topology realization and cleanup

The headless RTC MUST realize only the declared source → execution composite →
sink topology, without substituting discovered devices or creating undeclared
critical links. It MUST expose the resulting objects through standard PipeWire
introspection. On unload or failed admission, it MUST withdraw the exact Links
and other session resources it owns and MUST NOT stop or mutate an unrelated
shared PipeWire object.

The headless RTC MUST bind declared endpoints and its own manager incarnation by
exact identity, validate negotiated formats before admission, and monitor the
required cohort while admitted. Cleanup MUST have an acknowledged withdrawal
or an equivalent exact resource-lifetime fence. Withdrawal MUST cancel and
account for pending Link creation completions, proxy deactivation/destruction
and the manager's Core sync before confirming absence of every correlated Link.
Only then may cleanup succeed or a new realization generation begin. A
zero-links snapshot alone is insufficient while creation or withdrawal may be
pending. A replacement manager MUST NOT adopt an old generation. Unknown
cleanup MUST remain a fault.
During admission, MediaSession can submit independent Link requests to the
native factory in one pass. Each incoming Link waits for the
downstream node’s outgoing Links to negotiate. Links sharing an output or
input port also keep their established order. The native Link info, format,
registry incarnation and held checks apply to every Link in the cohort.

RTC-ARCH-026 selects the headless application as this provider. Earlier
WirePlumber and retired-runner evidence remains provider-specific; moving the
policy does not transfer qualification automatically.

Verification intent (informative): run beside unrelated nodes, fail creation
after each owned object, and verify exact topology, visible introspection,
complete owned-object cleanup, and preservation of unrelated objects.

### RTC-DEV-004 — Basic lifecycle

The session authority MUST serialize the following stable states and
transitions. Under RTC-ARCH-026, MediaSession is the authority inside the
headless RTC application and uses PipeWireAO.jl’s native bindings. The former Julia DeploymentRunner and Rust
runtime coordinators remain retired.

```mermaid
stateDiagram-v2
    [*] --> OFFLINE
    state MANAGED {
        CONFIGURING --> READY: graph valid
        CONFIGURING --> FAULT: load failed
        READY --> RUNNING: start
        RUNNING --> READY: stop or normal source end
        READY --> CONFIGURING: reload
        RUNNING --> FAULT: required object failed
        READY --> FAULT: required object failed
        FAULT --> CONFIGURING: retry
        CONFIGURING --> OFFLINE: unload completed
        RUNNING --> OFFLINE: unload completed
    }
    OFFLINE --> CONFIGURING: load
    READY --> OFFLINE: unload
    FAULT --> OFFLINE: unload
```

| State | Observable meaning |
| --- | --- |
| `OFFLINE` | No authority-owned session resources remain and no realization or cleanup is pending; external owner nodes may remain. |
| `CONFIGURING` | The configuration is being resolved, objects are being created, and initial values are being applied. |
| `READY` | The exact required topology exists and can start, but it is not processing frames. |
| `RUNNING` | Session execution is admitted. All execution groups start in the running condition, after which individual groups may be stopped and restarted under RTC-DEV-011. |
| `FAULT` | A requested transition or required object failed; the diagnostic is retained and no physical action is possible. |

Startup and stopping MAY be reported as transition progress but are not
additional stable states. An unload request MUST be accepted from every
`MANAGED` leaf; after cancellation, pending-link withdrawal, stop and cleanup
fences complete, it MUST reach `OFFLINE`, or `FAULT` if cleanup fails. `OFFLINE`
requires absence of authority-owned session resources and pending realization or
cleanup; external owner nodes may remain. A zero-links observation alone MUST
NOT establish cleanup completion or permit a new generation. `CORRECTING` MUST
NOT exist in this profile.

On a failed Quit, RTC MUST retain the first failed shutdown effect and its
known owner incarnation, operation ticket, deadline and submission state,
including a failure that follows an already-settled Fault. The original
trigger and any subsequent cleanup failure MUST remain distinguishable.
After a submitted mutation has an unknown outcome, recovery MUST NOT replay
it. A source that has already been fenced during owner shutdown MUST NOT
receive another scientific Hold.

Verification intent (informative): exercise every transition, retry after
each injected creation and streaming failure, repeat load/start/stop/unload,
and verify that invalid commands leave the state and owned objects coherent.

### RTC-DEV-009 — Serialized lifecycle execution

RTC-ARCH-026 retains the retirement of Statig and the former Rust dispatcher.
The headless RTC MUST be the sole serialized lifecycle and admission authority.
Its RTC-owned policy state transitions MUST preserve RTC-DEV-004
states, legal transitions, unload behavior, typed operation identity and
completion fencing. The authority MAY have at most one internal session or
group effect in flight. Its token MUST be unique within the manager incarnation
and never reused; completion correlation MUST include token, effect kind,
originating transition and session incarnation. Stop, unload, reset, required
loss or superseding operation MUST cancel or fence pending work; late results
MUST be discarded and MUST NOT mutate a later state. Potentially blocking
PipeWire work MUST use asynchronous PipeWire operations through the bounded
native typed endpoint and C transport shim. Policy and native handlers MUST NOT
perform blocking PipeWire roundtrips, filesystem/configuration work or science
work. External owner operations MUST have bounded deadlines. The shim and
clients MUST NOT own lifecycle state. Existing Statig evidence is historical
and does not qualify the current headless implementation.

Verification intent (informative): verify one authoritative session state writer,
serialized order, bounded effects, exact completion correlation, stale
completion rejection and coherent retry/unload across a fresh incarnation.

### RTC-DEV-010 — RTCW multi-composite sessions

The runner MUST accept a development configuration that declares one or more
`fgn-native` filter-graph instances, admitted complete-frame sources,
non-actuating sinks, and exact ordinary PipeWire links between those objects.
RTC-DEV-002 remains the required minimum fixture; for a multi-composite
configuration this requirement supersedes only RTC-DEV-002's exact-one graph
and endpoint cardinality. Every endpoint remains subject to RTC-DEV-001, and
every declared object and link remains subject to RTC-DEV-002 and RTC-DEV-003
validation and cleanup.

Graph authoring MUST remain in the maintained PipeWireAO `filter.graph`
configuration. The runner MUST delegate parsing and realization of each
`filter.graph` body to the maintained PipeWireAO module and MUST NOT implement
a second filter-graph parser or runner-private graph language. It MUST realize
only the declared inter-composite PipeWire links.

One session-level RTC-DEV-004 lifecycle MUST initially own all required
objects. The session MUST reach `READY` only after every required graph
instance and link is realized. Start, stop, retry, required-object failure, and
unload MUST apply coherently to the session as a unit. Selective run control
under RTC-DEV-011 and RTC-DEV-012 does not transfer that ownership or create an
independent per-graph lifecycle.

The runner MUST leave frame scheduling and any concurrent execution of
independent graphs to PipeWire and FGN. It MUST NOT add a runner task scheduler,
worker pool, or graph-operation threads. Concurrency observed in a development
fixture is functional evidence only and MUST NOT be reported as a deadline or
real-time claim.

Verification intent (informative): run a FITS source → graph A → graph B →
discard chain, one FITS source forked to graph A and graph B with a separate
discard sink for each branch, and two independent source → graph → discard
paths; inspect the exact objects and links; inject failure after every creation
point; stop and restart the complete session; unload it without removing an
unrelated object; and verify that no runner-local filter-graph parser or
scheduler is present.

### RTC-DEV-018 — Explicit latest/hold rate transition

A repeated data port MAY declare a positive exact rational rate. An omitted
rate MUST inherit the session rate, and both ends of every ordinary link MUST
have rationally equivalent effective rates. A sparse parameter port MUST NOT
declare a repeated-data rate.

The runner MAY realize `api.ndarray.latest-hold` as the only admitted multirate
factory. It MUST preflight the configured maintained ndarray build artifact and
request the fixed `ndarray/libspa-ndarray` library name; the PipeWire core's
trusted `context.spa-libs` mapping remains authoritative for the library that is
loaded. It MUST use exact construction properties for element type, shape,
row-major layout, schema, input rate, output rate, and a hold bound from 1
through `2^31 - 1` cycles. The node MUST have exactly one data input and one
data output with matching element type, shape, and schema, and its output rate
MUST be greater than its input rate. The runner MUST reject arbitrary SPA
factories, plugin paths, aliases, parameter ports, and inferred rate-transition
values.

The latest/hold object MUST remain ordinary PipeWire topology. The runner MUST
own it with the session, control it only with standard SPA `Start` and `Pause`,
and exclude it from numerical graph-owner run control, reset control, and
scientific property discovery. A reset MUST be accepted only in `READY`, pause
the hold before numerical graph reset, and MUST NOT restart the execution group.
The runner MUST NOT add a scheduler, timer, FIFO, worker, or private hold
protocol. PipeWire selects the driver; live qualification MUST report the
selected driver and prove that the node's `SPA_IO_Position` cadence admission
matches the configured output rate.

Verification intent (informative): validate the positive and negative
configuration matrix, realize and inspect the exact factory and port rates,
run a 100 Hz identity-bearing no-buffer follower behind a selected 1000 Hz
driver, compare retained Acquisition identity and final command provenance for
native FGN and FilterGraphs, exercise stop, READY reset, explicit restart,
pool replacement, and cleanup, and measure steady-state allocation and latency.

### RTC-DEV-011 — Selective execution groups

The development configuration MUST declare one or more uniquely named,
non-empty execution groups using session node names. Every processing graph
instance and every sink MUST belong to exactly one execution group. Every
execution group MUST contain at least one processing graph. A source MAY
belong to at most one group; a source intentionally shared by groups MUST
remain session-managed outside every group. The runner MUST reject an unknown
member, duplicate membership, an empty group, a group without a graph, an
unassigned graph or sink, or a direct link between two different groups with a
field-specific diagnostic.

Every link from a session-managed upstream node into an execution group MUST
declare standard PipeWire passive-link behavior. The live adapter MUST verify
that the public link surface retains that property. It MUST reject the session
instead of claiming selective control when the property is absent or ignored.
A link that does not cross that boundary MUST declare non-passive behavior in
this development profile. The runner MUST otherwise realize the exact declared
links and MUST NOT add a private gate, queue, scheduler, or frame-processing
callback.

Session start MUST start every session-managed node and every execution group.
While the session remains `RUNNING`, the runner MUST accept a stop or start
request for one named group. A successful group stop MUST leave its nodes and
links realized and inspectable, stop new buffers from reaching its declared
sinks, preserve algorithm state, and leave every other running group able to
progress. A successful group start MUST resume that preserved group and
produce a later buffer at each of its declared sinks. Session stop, unload,
reload, retry, and required-object failure remain session-wide. Reset, bypass,
and group-local fault recovery are not selected by this requirement.

Verification intent (informative): configure the serial chain as one group and
reject a split A → B chain; stop and restart either independent path while the
other sink counter advances; stop and restart either fork branch while the
shared source and other branch continue; observe group state, preserved
objects, unchanged links, resumed sink delivery, and session-wide cleanup.

### RTC-DEV-012 — Serialized execution-group control

Execution-group requests MUST enter the sole serialized RTC application session
lifecycle. At most one internal session/group effect MAY be in flight. Each
effect MUST carry a token unique and never reused within the headless RTC
incarnation, kind, originating transition, group identity and session
incarnation. The headless RTC MUST validate stable state and issue bounded typed
effects to the relevant owner. FGN/JFG MUST apply owner-local execution controls
and return matching completion identity. The lifecycle MUST reject invalid
state/group requests without changing state and reject stale, duplicate or
mismatched completions. Failed group start/stop MUST retain a diagnostic and
fault the required session. Session stop, unload, reset or required object loss
MUST cancel/fence pending group operations; late completions MUST be discarded
and MUST NOT change a later state.

Verification intent (informative): verify that the headless RTC is the only
session-state writer; exercise group success/failure, duplicate and unknown
requests, each token/kind/transition/group mismatch, concurrent stop/unload/
reset/loss, cancellation, late-completion discard and fresh-incarnation use.

### RTC-DEV-013 — External PipeWire endpoint composition

The headless RTC MUST admit an already-running external source or sink without
depending on its implementation package, language, process, or private
properties. It MUST require declared external ownership and validate the exact
node and port names, direction, `F32_LE` element type, complete shape, and
scientific schema before creating a link. A node name or descriptive label
alone MUST NOT establish a compatible port contract.

A deployment MAY start external applications as separate systemd user services.
systemd owns process supervision; this MUST NOT transfer ownership of published
nodes to the headless RTC or change the external endpoint compatibility contract.

The external WFS source and simulated correction-command sink MUST already be
inspectable on the selected private PipeWire core before admission. The headless RTC
MUST NOT create, destroy, or claim ownership of either node. It MUST own only
declared session Links and its own lifecycle marker/resources. Unload, failed
configuration and retry MUST leave adapter nodes intact. Loss or incompatible
mutation of a required endpoint while `READY` or `RUNNING` MUST move the session
to `FAULT` through the headless RTC lifecycle.

This admission is valid only as part of a maintained development composition
whose launcher supplies known non-actuating applications on an isolated
private core. It MUST NOT be presented as generic physical-device admission.
Owner-local factory allowlists continue to apply to every node an owner creates.

Verification intent (informative): reject invalid ownership, an owner factory
on an external declaration, missing or duplicate nodes, and every port-format
mismatch; then realize and unload a private-core session while both external
nodes survive and an unrelated object remains untouched. Inspect the headless RTC's
profile to confirm that no AdaptiveOpticsSim or adapter-specific identifier
controls admission.

### RTC-DEV-014 — Complete-frame simulated closed-loop causality

The maintained `AdaptiveOpticsSimPipeWireHIL.jl` application MUST publish
exactly one complete WFS frame for sequence `n` and accept exactly one finite
complete correction command carrying sequence `n`. AdaptiveOpticsSim MUST
apply the accepted command to simulated frame `n + 1`; zero, stale, duplicate,
future, missing, wrong-shape, wrong-schema, and non-finite commands MUST be
rejected without advancing the plant. The development fixture MAY allow only
one frame and command in flight.

AdaptiveOpticsSim MUST remain transport-neutral. All PipeWire streams, buffers,
metadata, waiting, and lifecycle mapping MUST reside in the separate integration
package. Simulation and scientific processing MUST run outside PipeWire process
callbacks; those callbacks MAY only validate and copy one prepared complete
buffer, update bounded exchange state, and return or queue the buffer.

Verification intent (informative): compare the same deterministic
AdaptiveOpticsSim frame and command sequence through direct lockstep exchange
and the PipeWire adapter, inject every sequence and format fault, and verify
that command `n` first affects frame `n + 1`.

### RTC-DEV-015 — AdaptiveOpticsSim closed-loop reference fixture

The repository MUST maintain one private-core, non-actuating SCAO reference
fixture with an AdaptiveOpticsSim WFS source, at least one runner-owned
`fgn-native` graph, and an AdaptiveOpticsSim correction-command sink.
The fixture MUST reach `READY`, start, exchange multiple complete frames and
commands, stop to `READY`, restart without reconstructing the graph, unload to
`OFFLINE`, remove every runner-owned graph and link, and preserve the two
external adapter nodes plus an unrelated object.

The fixture MUST compare the transported commands and externally meaningful
plant diagnostics with a maintained direct or fused reference at declared
tolerances. It MUST run with no GUI. Any GUI or command-line inspection is
optional and does not satisfy the numerical oracle. Functional passage makes
no deadline, real-time, physical-device, or safety claim.

Verification intent (informative): run flat and deterministic atmospheric
inputs, record the first differing sequence and scientific field, demonstrate
stop/restart state continuity, and show a declared closed-loop diagnostic
improves over the matching open-loop reference without claiming qualification.

### RTC-DEV-016 — Implementation-independent processing node

The development configuration MUST allow one scientific processing role to be
realized either by a runner-owned `fgn-native` graph or by an externally owned
PipeWire node. The external declaration MUST identify the exact node, ports,
directions, element types, shapes, schemas, ownership, and run-control grant.
Admission MUST NOT depend on a Julia package name, process identity, or another
implementation-specific property. The initial maintained external processing
application SHALL be a prepared `FilterGraphs` graph published through
`FilterGraphPipeWire`.

When session run control is granted, the runner MUST submit a Version 1
PipeWireAO run-control request through the processing node's public
`SPA_PARAM_Props` parameter. The request MUST contain a positive
runner-allocated token that is not reused during the runner process lifetime
and exactly one requested state, `stopped` or `running`. The node owner MUST
validate the complete request outside its frame-processing callback, MUST call
its owner-local `pw_filter_set_active()` operation, and MUST publish a status
on the same public parameter containing the protocol version, completed token,
result, and observed actual state. The runner MUST enter or remain in the
requested lifecycle or execution-group state only after every targeted graph
reports a successful token-matched completion and the matching actual state.

The owner MUST reject a malformed, unsupported-version, zero-token, stale, or
conflicting request without changing activation state. Because
`SPA_PARAM_Props` represents current state, an owner MAY republish an identical
status for its most recently completed token when another Props value changes.
The runner MUST treat such an identical snapshot as idempotent and MUST NOT
dispatch a second lifecycle completion. It MUST reject a future-token,
conflicting same-token, wrong-node, wrong-state, or otherwise mismatched status,
and MUST ignore an older current-state snapshot. The serialized lifecycle
dispatcher continues to reject stale or duplicate typed completion events.

The runner MUST treat owner rejection, activation failure, completion timeout,
required-node loss, replacement, or incompatible mutation as a required-object
failure that reaches `FAULT` through the existing serialized dispatcher. At
most one session or execution-group effect remains in flight. Stop and restart
MUST preserve every graph object, link, and algorithm state; reset is a separate
operation. Unload MUST remove only RTC-owned objects and links and MUST leave
external processing nodes and unrelated objects intact. Without an explicit
run-control grant, the runner MUST NOT send a run-control request and MUST NOT
place the node in an RTC-controlled execution group.

Verification intent (informative): launch an external
`FilterGraphPipeWire.PipeWireNode` before RTC load, substitute it for the
matching `fgn-native` role under identical scientific contracts, and compare
accepted outputs and state across start, stop, restart, failure, retry, and
unload. Exercise malformed requests and every request/status mismatch. Prove
that runner-owned FGN and external Julia graph hosts expose the same Version 1
contract and that one declared execution group can be controlled without
reconstructing or destroying its graph nodes.

### RTC-DEV-017 — REVOLT Classic simulated-plant fixture

The maintained REVOLT Classic fixture MUST declare its optical prescription,
mirror geometry, pupil registration and calibration inputs in its instrument
directory. Shared cold preparation MUST compile its AOS YAML graphs through
AdaptiveOpticsSim's existing factories and compiler. The shared
`AdaptiveOpticsSimPipeWireHIL.jl` adapter MUST expose the prepared 352-by-352
Shack–Hartmann frame and 277-element HSDM277 command boundary as external
PipeWire nodes using exact versioned schemas and the RTC-DEV-014 sequence
contract. The instrument directory MUST NOT require a per-instrument Julia
implementation. AdaptiveOpticsSim MUST remain transport-neutral, and the native
RTC runner MUST NOT load Julia or interpret simulation internals.

The fixture MUST admit and link the external plant to the maintained REVOLT
Classic RTC component. It MUST cover a runner-owned `fgn-native` realization
and an equivalent external `FilterGraphs` realization without changing
the plant adapter or scientific port contracts. Each realization MUST complete
the session lifecycle, preserve external and unrelated nodes on unload, and
compare every transported command plus declared plant diagnostics against the
maintained direct or fused reference at declared tolerances.

Verification intent (informative): use deterministic seeded atmosphere and
calibration inputs, report the first differing sequence and scientific field,
prove command `n` first affects simulated frame `n + 1`, and compare both RTC
component implementations without making physical-device, deadline, safety, or
qualification claims.

### RTC-DEV-005 — Standard property and parameter paths

The runner MUST use the existing FGN and PipeWireAO interfaces for updates. It
MUST send scalar runtime values through the declared property surface and
large arrays through declared ndarray parameter ports. It MUST distinguish a
submitted or requested value from an observed active value. If the standard
host surface cannot establish active adoption, the runner MUST report the
active state as unknown rather than infer it. It MUST NOT invent a second RTC
property protocol.

A change to port count, shape, schema, algorithm identity, or topology MUST be
handled by stopping and reloading the graph. Construction values MUST be
resolved before instance creation.

Verification intent (informative): apply scalar, multi-property, parameter,
and rejected updates; inspect the host's requested and active observations;
then prove that a structural change requires reload and that repeated updates
match direct Algorithm behavior.

### RTC-DEV-006 — Optional observation

The runner MUST NOT require a GUI, recorder, telemetry exporter, or command-
line observer to reach `READY` or remain `RUNNING`. An observer MUST use a
declared standard PipeWire observation surface. Attaching, detaching, stalling,
or terminating a non-gating observer MUST NOT change accepted scientific
outputs or lifecycle progress. A sample observer used to establish this claim
MUST attach behind an existing bounded non-gating PipeWireAO observation
boundary; a direct link whose backpressure can pace the required graph does not
satisfy this requirement.

Verification intent (informative): run the same input sequence with no
observer and with an observer that attaches, stalls, disconnects, and
reattaches; compare graph results and lifecycle transitions.

Selected HIL detector-view allocation (informative, selected increment):
an opt-in deployment branch uses the existing PipeWireAO capacity-one
`copy`/`drop-oldest` queue for complete raw detector ndarrays. The HIL owner
prepares three source buffers before required-link admission. The deployment
owns a passive source-to-queue link, independent of GUI attachment, and places
queue playback on a separate observation data loop. Neither queue endpoint nor
the optional link is a required runner object. Observation failure cannot be
treated as a source pause/reset or session-stop request. The ordinary GUI
rank-two viewer consumes only the queue output, without scientific overlays.
This allocation adds no AO sample-projection or control wire contract.

This deployment surface needs separate evidence from the existing recorded
fixture: compare accepted detector/command payloads and identities with the
branch disabled, enabled without a consumer, and with a stalled, terminated,
and reattached consumer; remove/recreate only the optional input link; repeat
after stopped reset; check bounded ownership, actual loop/driver placement,
and exact cleanup. Retained pre-reset detector pixels remain last-sample data,
not an observation of the new generation. Generic GUI pixels currently lack
Acquisition identity; use an independent metadata-aware observer for that
acceptance check. No latency, scientific convergence, or hardware claim follows
from a successful view. Complete controlled-preparation CPU evidence and
remaining default cold repeatability/GUI limits are recorded in
[LIVE_OBSERVATION_VALIDATION.md](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/LIVE_OBSERVATION_VALIDATION.md).

### RTC-DEV-007 — Numerical and state equivalence

For every maintained development fixture, the test harness MUST feed the same
inputs, initial state, properties, and ndarray parameters to the FGN graph and
the maintained direct or fused Algorithm reference. It MUST compare every
accepted output and externally meaningful state using declared tolerances.
Source end, reset, property update, and parameter update MUST be included.

Verification intent (informative): retain deterministic inputs and expected
results for the small three-object fixture and REVOLT Classic, report the
first differing frame and scientific field, and fail the development gate on
an unexplained difference.

### RTC-DEV-008 — Scientist-level algorithm authoring

A scientist adding a supported Algorithm MUST provide only its ordinary typed
implementation, local declaration, array-level tests, and the
scientific ports, shapes, schemas, scalar properties, ndarray parameters, and
construction values that the algorithm genuinely needs. The integration MUST
NOT require hand-written SPA callbacks, raw-pointer handling, errno or unwind
translation, worker code, process management, or an edit to a central adapter
registry.

The same implementation MUST remain directly callable with ordinary arrays
and usable by a non-PipeWire graph executor without transport-specific source
changes.

Verification intent (informative): add one representative stateless,
stateful, multi-input, and ndarray-parameter algorithm from its own package;
unit-test each with arrays; discover and compose it into FGN without editing a
central plugin list; and inspect scientific diagnostics for invalid use.

## Minimum configuration model

The minimum configuration contains only these semantic fields:

| Field | Meaning |
| --- | --- |
| profile | The literal `development` |
| rate | Positive complete-frame session rate inherited by repeated data ports that omit a port rate |
| port rate | Optional positive rational cadence; both ends of an ordinary link must be equivalent |
| source | Simulated or recorded complete-frame source plus its node arguments |
| graph | Canonical `fgn-native` graph configuration or the admitted `api.ndarray.latest-hold` transition |
| sink | Simulated, discard, or other non-actuating sink |
| execution groups | Named sets of session nodes with selective start and stop control |
| properties | Initial scalar values keyed by declared scientific names |
| parameters | Paths or prepared references for declared ndarray parameter ports |
| observations | Optional graph outputs made visible for ordinary PipeWire clients |

This table defines the model, not new syntax. The implementation should reuse
the existing generated PipeWire configuration and keep the initial invocation
to one command. It should add a schema only when the existing configuration
cannot represent a required field.

The RTCW extension pluralizes the existing source, graph, sink, and link
objects in the same standard configuration. It does not add a second graph
model. A future GUI may edit or generate that configuration, but the GUI is
not part of lifecycle admission and is not required for `READY` or `RUNNING`.

## Update classes

| Value | Active path | When it changes |
| --- | --- | --- |
| Frame data | Typed ndarray data port | Every complete frame |
| Large scientific state | Ndarray parameter port | Prepared and adopted through the FGN host contract |
| Scalar runtime value | Declared property and PipeWire `Props` projection | Through the FGN property contract |
| Construction value | Node configuration | Before instance creation |
| Shape, schema, or topology | Configuration reload | While stopped |

Large reconstructors, calibration planes, masks, references, and subaperture
origins are parameters, not scalar properties. Their file loading and
validation occur outside repeated processing.

## Error surface

Errors are reported with scientific names and enough context to correct the
configuration. At minimum, diagnostics distinguish:

- missing node, port, property, or parameter;
- wrong port direction;
- element-type, shape, or schema mismatch;
- unsupported execution or progressive mode;
- link or format-negotiation failure;
- property or parameter rejection; and
- source, graph, or sink failure while running.

Raw SPA status codes may be included for debugging, but they are not the only
message presented to a scientist.

## Development gate

The active operating contract is complete when RTC-DEV-001 through
RTC-DEV-017 are implemented and their verification intent is covered for the
small fixtures, the AdaptiveOpticsSim reference fixture, and REVOLT Classic.
Passing this gate permits only the claim stated in the architecture: a usable,
non-actuating development RTCW.

## Optional laboratory deployment profile

### RTC-DEV-019 — Verified process and thread placement

For a declared laboratory latency run, the companion launcher MUST record the
exact source revisions, binaries, graph configuration, input data, offered
frame schedule, readout schedule, and requested process and thread placement.
It MUST apply each required process CPU mask and scheduling policy before
frame ingress. The PipeWireAO configuration MUST state the intended data-loop
affinity, RT priority, idle policy, and `mem.mlock-all` value explicitly. An
external Graph owner MUST state and apply its own thread placement through its
maintained runtime interface. The launcher MUST inspect the effective CPU
affinity and scheduler class and priority of every process thread after
warmup and before ingress, and record them again after the run. If a required
setting cannot be applied or verified, the launcher MUST stop before ingress
and report the failed setting and thread or process.

The run record MUST include exact input and output counts, ordered command
identities, numerical comparison status, missing or repeated identities,
first-WFS-packet and terminal-WFS-packet to command latency distributions, startup and
warmup intervals, and the observed page backing and locked-memory amount of
each processing process. A run with incomplete delivery MUST NOT contribute
latency percentiles to a qualified comparison. The launcher MUST NOT add an
algorithm worker pool, copy ndarray payloads for scheduling, change host power
or RT-runtime policy, or claim an operational deadline guarantee.

Verification intent (informative): use one recorded Copper FITS cube and one
pixel source for HEART, FGN, and JFG; reject an unavailable CPU, failed RT or
memory-lock request, and an unplaced new thread before ingress; inspect the
effective per-thread policy; then compare at least three independently
qualified complete-frame and progressive replays at the same offered load.

## Selected deployment package contract

### RTC-DEV-020 — Installed scientific profiles

The package MUST provide Classic and Copper configurations for FGN and JFG in
full-frame and row-block modes. Each profile MUST name its exact scientific
input/output contracts, calibration artifacts and owner dependencies. Export
MUST use the maintained scientific generators; the runner MUST NOT implement
scientific operations. The matched Classic controller is the 221-coordinate
controller with 277-command extrapolation and clipping feedback, not the older
277-by-376 HIL integrator fixture. Installed runtime paths MUST NOT require a
benchmark cache, a temporary replay directory or an experimental worktree.
Installation MUST NOT implicitly enable or start a service. An unresolved
dependency MUST be reported rather than described as a deployable profile.

Verification intent: export and load all eight combinations; retain exact
graph/calibration hashes and scientific-owner provenance. Reuse the accepted
direct numerical checks as focused regression evidence, not a new benchmark.

Live parameter publishers are declared by validated passive links to typed graph
parameter inputs. Initial file submissions in the session's `parameters` map
are optional. A profile that omits them MUST prepare the scientific owner's
initial calibrated values before ingress. Maintained exported profiles preload
those values and retain live-update routes without duplicate startup submission.
Exact-delivery replay MUST keep calibration fixed; adoption checks MUST account
for the owner's documented abandonment of an in-flight progressive publication
unit and verify recovery and fresh active generations separately.

### RTC-DEV-021 — Admission and coherent lifecycle

The headless RTC MUST prepare and admit the exact session before enabling
RTC-controlled execution. It MUST verify exact topology, owner readiness and
the declared effective per-thread affinity, scheduler and memory/QoS
prerequisites. Site services own their placement. The RTC MUST observe the
declared placement before admission. Readiness MUST bind current manager and
owner incarnations. A source declared under the managed acquisition contract
MUST remain held until release and MUST stop when admission is revoked.
A missing managed hold contract MUST fail admission.

An explicitly declared independent stream MAY already be publishing. The RTC
MUST verify its exact live provider, data Ports and negotiated Links before
Ready. The provider owns model time and publication. RTC Start, Stop, Reset,
Quit and failure cleanup MUST preserve that provider and its private core.
A replacement RTC MUST verify the retained service identities and realize a
fresh set of RTC-owned Links. RTC-controlled processing MUST remain held
until explicitly started.

When a profile selects install-time graph qualification, installation MUST
exercise the configured graph and its required outputs using the installed
calibration. RTC activation MUST use fresh controller state. For a loop
declaring a live priming output, closure MUST require explicit operator
intent and a usable measurement from that owner while open. A rejected
early close MUST leave the correction open. Reset MUST clear priming.
Ready requires admission of the declared graph and Links. Each guarded
`NODE:closed` control MUST publish `NODE:closed.primed` as a read-only
SPA Bool on its own graph. The owner MUST report false when its measurement
is unusable or its observation mechanism fails. MediaSession MUST require a
true value before changing that control from open to closed. The Julia graph
owner's `--prime-on-output` declaration supplies this guard to the installed
session. A native FGN graph declares `primed-controls: ["NODE:closed"]`
in its session graph entry and selects the residual input with `prime_on_input`
in the FGN controller configuration. Upgrade guarded Julia owners with the RTC.
An older owner that exposes only the version-1 prefixed spelling cannot
authorize Close. Input may already be publishing when the RTC joins the stream.

Failure or loss of any required endpoint, Link, manager or owner MUST revoke
admission and fault the session. Restart MUST use a fresh session incarnation,
revalidate the dependent set and MUST NOT replay operator mutations. Graceful
shutdown MUST revoke RTC-controlled processing before unloading consumers.
User-manager operations and cleanup MUST have finite deadlines. Name-based
stop MUST NOT be treated as an atomic incarnation fence. Unknown revocation
or cleanup MUST remain a fault.

An RTC activation that launches a managed cohort MUST use fresh owner unit
names with `Restart=no`, bind owners to verified MainPIDs and process
incarnations, and terminate only its owned processes. Before starting that
cohort the RTC MUST verify the installed emergency cleanup hook. It MUST
reconcile uncertain launches and pending starts before proceeding. If the RTC
dies abruptly, that hook MUST revoke owned ingress or withdraw the session's
connections to independent ingress when tearing down consumers.

A direct attachment MUST bind the independently supervised service and
native endpoint identities afresh at each activation. If the RTC process
dies, closing its PipeWire connection MUST withdraw its Links. Retained graph
services MUST retire the affected attachments on loss of the exact native
claimant. Systemd MUST retire any RTC-scoped companion services on RTC exit.

Service activation MUST NOT authorize ingress. Foreground and user-service
modes MUST use the same session contract. User units MUST NOT elevate the whole
control or Julia deployment tooling to FIFO or assume unavailable rights.

The Julia DeploymentRunner and Rust Statig runner are retired target components
under RTC-ARCH-025/026. Their existing results remain historical evidence and
do not qualify the current library-based headless implementation.

Verification intent: delayed owner, wrong contract, bad placement/rights,
stale manager/owner incarnation, partial launch failure, dependency loss and
repeated fresh admission. Verify managed source silence before release. For an
independent stream, observe advancing sequence and model timestamps during RTC
absence and verify fresh admission on replacement. For direct attachment,
exercise both graceful and abrupt RTC exits. Check withdrawal of the old
Links and retirement of the old graph attachments and RTC-scoped services.
Confirm that the independent providers keep their service identities and that
the replacement uses fresh native endpoint identities.

### RTC-DEV-022 — Bounded local control

The public native PipeWire endpoint MUST dispatch typed requests to the sole
the headless RTC lifecycle owner. A narrow C transport shim MAY expose PipeWire
operations to the session policy but MUST NOT duplicate lifecycle policy or serve as another
command endpoint. FGN/JFG scientific changes MUST use their owner-local public
controls. The headless RTC MUST order those updates against reset, stop and reload,
while the owner applies the scientific value and reports adoption. Parameter
decoding and file preparation MUST remain outside PipeWire
callbacks. RTC-ARCH-024 selects native transport; JSON socket helpers remain
fixture support and MUST NOT be selectable by installed clients. The endpoint
MUST admit at most one prepared request at a time, limit a request to 16 KiB
and 128 fields, a parameter payload to 512 MiB, and a reply to 64 KiB.
Dimensions/type/byte length MUST be checked before reading a payload. Client
read/write deadlines MUST be finite. Malformed commands MUST reject without
terminating a healthy session. The private core MUST restrict control access
to the owning user.

Sessions supporting native array updates advertise
`pipewireao.rtc-control.parameter-ndarray=true`. Operation 17 accepts a graph,
a declared parameter inlet, a fixed native NDArray Format POD and the payload.
A SPA Float array carries a payload that fits the control envelope. For bulk
transfer, the payload identifies an output node and port by global ID and
object serial on the same private PipeWire core. Admission MUST bind the
producer to the requesting controller’s client, verify the format against the
declared parameter, and consume at most one complete frame before publication.
The session advertises its captured parameter-source node ID and serial in
`pipewireao.rtc-control.parameter-source.id` and
`pipewireao.rtc-control.parameter-source.serial`. The sender verifies the
receiving stream belongs to that node’s client before releasing its bytes.
Each native hop receives the remaining relative budget and correlates its own
terminal reply. A caller that expires after submission retains an unknown
outcome and must never replay the update.
The path-based operation 14 remains available for its existing clients.

Client operations MUST cover session/group start and stop, reset, scalar
transactions, declared ndarray parameter replacement, property/parameter
generation queries, status and shutdown. Session operations MUST go to
the headless RTC; scientific property/parameter changes MUST go to the exact FGN/JFG
owner endpoint. Responses MUST include request identity, the relevant
lifecycle/owner state and success/rejection. Submission MUST be distinguished
from observed active adoption. A client disconnect MUST NOT cause an automatic
retry or imply rollback.
Status freshness and effect deadlines MUST be documented and finite. The
existing session-effect dispatcher bound is five seconds; replacement effects
MUST preserve that bound unless a separately approved contract changes it.
Unsupported observations MUST remain unknown. Hot-path logging MUST NOT be
introduced for health.

Verification intent: oversized input/file, dimension overflow, flood/slow
client/disconnect, operator rejection, stopped submission, running adoption,
unknown timeout outcome and required-object monitoring between commands.

Native property and parameter requests MUST retain finite deadlines and
correlation through submission and owner response. The response MUST distinguish
submission from observed active adoption. If an effect's outcome cannot be
established, it MUST remain unknown; clients MUST NOT infer adoption or rollback,
or automatically retry it. The RTC does not require durable operation history or
a durable write before dispatch. These controls do not provide complete scientific
stream recording.

Verification intent: native clients preserve request identity and deadline
semantics; expiry and controller loss do not produce a later implicit dispatch;
unknown outcomes are not replayed or reported as rolled back. Artifact catalog
registration and retrieval remain available independently of session operation
history.

### RTC-DEV-023 — Deployment controls and documentation

One documented command MUST start either selected REVOLT system from recorded
FITS input against an explicitly selected PipeWireAO prefix, normally
`/opt/pipewireao`. The package MUST provide install, preflight, foreground
launch, user-unit start/stop and local control instructions. Configuration MUST
permit other existing RTC graphs without changing scientist algorithms.
Maintained host profiles MUST exclude CPUs 0 and 1. Preflight MUST distinguish
account group membership from effective process/user-manager credentials and
report missing dependencies, RT rights and locking/QoS access before ingress.
No command may change host-wide power, IRQ, RT-runtime or unrelated-service
policy implicitly. Validation records MUST distinguish installation, functional
deployment and timing/physical-system qualification.

Verification intent: a relocated installed package works without source-tree
paths; user-unit syntax and effective environment match foreground; bounded
status and controls function; missing prerequisites fail with useful diagnostics.

### RTC-DEV-024 — Installed complete-frame AOS/HIL composition

The deployment MUST provide Classic and Copper complete-frame profiles with
either FGN or JFG using the maintained calibrated science chains from
RTC-DEV-020. It MUST substitute the external simulated WFS and command pair
without changing reconstructor, projections, controller coefficients, limits or
feedback. Detector and static reference offsets MUST follow RTC-DEV-027 instead
of retaining recorded instrument offsets. Export MUST retain hashes and source
provenance for science, model, adapter and resolved Julia environment. Installed
execution MUST be independent
of source worktrees and evidence caches. The WFS contract MUST declare row-major
UInt16 ADC codes and the command contract MUST declare ordered HSDM277 Float32
micrometre OPD demands, converted explicitly to metre OPD for the model.

Verification intent: inspect unchanged matrix/controller hashes and declared
simulation-derived offset hashes, export/relocate/load all
four CPU compositions, check every frame/command identity and finite command,
and validate encoding, order and unit conversion against a direct oracle.

### RTC-DEV-025 — Acknowledged simulator admission and controls

This section applies to a source whose acquisition lifecycle the RTC controls. The
provider owns the process-side bootstrap and SourceControl implementation.
RTC owns admission, links and ordering across the declared endpoints.

The source owner MUST warm and reset before reporting prepared, connect held,
and publish no frame before explicit release following effective placement and
the headless RTC admission acknowledgement. One frame and same-sequence command MAY
be in flight. Pause MUST acknowledge only after outstanding adoption.
The headless RTC MUST stop ingress before session/group stop and shutdown, start the
graph before resuming the source, and reset the held model only with the stopped
session. A reset MUST change acquisition generation and clear sequence/timing
state. Source-local pause/reset/query remains an owner contract; session
ordering belongs solely to the headless RTC.

When an admitted session loses a required dependency, RTC MAY explicitly
revoke a managed lockstep source that advertises the versioned revocation
capability on its captured incarnation. The owner MUST stop new exposures
and return a correlated stopped receipt for the acquired and last coherently
adopted sequences. It MAY abandon an outstanding command response. The last
applied correction MUST survive abandonment, and a late reply for that
exposure MUST NOT become active. Ordinary Pause retains its outstanding
adoption requirement. A V1-only owner retains graceful Pause and the
existing bounded unknown-outcome path. Finite completion MUST require actual
adoption of the final correction. An abandoned final response MUST NOT
publish successful finite completion or admit a replacement exposure past
the declared limit. [Native revocation contract](SIMULATOR_CONTROL.md#explicit-fault-revocation-for-managed-lockstep)

Complete-frame simulator live controls MUST use native SPA `Props` parameters
on the exact owned source-node incarnation. They MUST retain native Version 1
run/reset contracts and use versioned source-query and source-snapshot schemas.
For Run, Pause and Reset, RTC MUST use the correlated owner-applied source
status as the completion. Query is an independent request for fresh status.
These controls MUST use bounded prepared storage, positive request tokens, matching
owner-applied completions and one finite overall request deadline. Initial
native-client discovery and static compilation MUST use a separate bounded
preparation phase while the source is held, before the first real request. This
phase MUST NOT emit fabricated requests or frames, and MUST NOT be re-entered
after source failure or during cleanup. Every actual request MUST retain its
finite dispatch/submission/completion deadline. Cached parameter enumeration
MUST NOT substitute for a fresh status-query completion.
Calibration-owner restoration/report controls retain their separate native
owner contract; simulator file controls MUST NOT be used as a fallback. Native
requests and reports MUST retain current-incarnation ownership and finite sizes
and waits.
Malformed/stale controls MUST preserve state. Timeout/disconnect outcomes
MUST remain unknown without automatic retry. Required-owner death or unconfirmed
source control MUST fault the session and revoke ingress before consumer
cleanup. systemd-supervised and development service paths MUST use this same
behavior.

Native pause MUST return the adopted owner cursor without requiring a saved
partial checkpoint. Preparation, stopped reset, finite completion and orderly
termination MUST retain truthful saved reports. A completed snapshot consumed
as report readiness MUST identify the same generation and sequence as the
successfully published artifact set. Final serialization remains outside the
already declared retained-prefix-to-final-adoption allocation interval; actual
midrun controls and paused waiting MUST remain inside that interval.

Verification intent: silence before admission, delayed/malformed acknowledgements,
stop/restart state preservation, stopped reset, invalid-request survival,
dependency failure, finite completion and ownership-safe cleanup.

### RTC-DEV-026 — Explicit simulator backend and cadence

The simulator MUST select CPU, CUDA or AMDGPU explicitly during preparation.
A selected unavailable backend MUST fail before source admission; it MUST NOT
silently fall back. AOS MUST complete and stage device work outside transport
callbacks. Backend packages MUST remain optional to CPU deployment.

The profile MUST declare simulation pacing, model period and exposure, require a
positive period and exposure no longer than that period, and report achieved
cadence and missed pacing periods. It MUST preserve one model step per accepted
command exchange and MUST NOT produce catch-up bursts or silently skip model
sequences. Preparation/warm/reset costs MUST precede admission. Hardware results
MUST identify the tested backend/device; CPU checks alone do not qualify GPUs.

The bounded sustained qualification mode MAY preserve continuous plant and
controller state for up to 65,536 exchanges while retaining at most 256 complete
frames. It MUST validate every exchange beyond that retained prefix and report
actual total delivery separately from retained payload counts. Its report MUST
distinguish model period from simulation pacing, exclude the declared warmup from
timing distributions, and disclose histogram resolution and overflow. An
unpaced completed-exchange rate MUST NOT be presented as a scheduled frame rate
or maximum isolated RTC throughput. Simulator-process allocation measurements
MUST NOT be described as graph-callback allocations.

Verification intent: CPU functional exchange, explicit unsupported-device rejection,
selected GPU execution where available, model/command causality, pacing and
missed-period boundary tests. These are functional simulation checks, not a
hard real-time rate or maximum-throughput qualification.

### RTC-DEV-027 — Simulation-derived calibration offsets

An installed AOS/HIL export MUST acquire its detector background from an
independent zero-photon detector owner using the installed plant's exposure,
gain, dark current, read noise and ADC settings. It MUST average the same
nearest-ties-to-even UInt16 ADC codes used by transport and MUST NOT consume or
reset the production detector RNG. Recorded camera backgrounds or static
instrument offsets MUST NOT be inserted into the simulation to reproduce
recorded calibration artifacts.

Classic reference slopes MUST be the existing RTC estimator's response to the
installed simulated zero-OPD, zero-command optical flat, with noiseless detector
acquisition, the simulated background, and the declared coordinates,
subaperture order, pixel thresholds, flux thresholds and active mask. Invalid
flat measurements MUST be reported; masks and thresholds MUST NOT be adjusted
implicitly. Copper's additive PDM system flat MUST follow its simulated static
figure; the selected zero-figure model therefore requires zero commands.

Both FGN and JFG MUST adopt the generated background and offsets. Export MUST
record artifact hashes, model identity, ADC units/layout, sample count and RNG
ownership. Recorded-input profiles MUST remain unaffected. Retained measured
reconstructors or projections MUST be identified as hybrid calibration and
MUST NOT establish a scientific convergence claim from finite command exchange.

Verification intent: demonstrate the original low-flux rejection, simulated
dark ADC acquisition and reference generation, matching offsets for both graph
owners, successful installed exchange and unchanged plant/matrix/controller
configuration. Keep invalid reference measurements and unresolved scientific
acceptance visible.

## RTC-DEV-028 — External HEART simulation deployment

The selected non-actuating HEART HIL deployment MUST use the maintained SPA
Standard WFS sink and Standard DM source on a private PipeWire core, an
unchanged supervised HEART executable, and the installed AOS plant. A session
with `execution = external-rtc` MUST have no processing graphs, execution
groups, property/parameter submissions or observations. Its endpoints MUST be
application-controlled external nodes with exact port contracts. This mode MAY
contain direct source-to-sink links without processing graphs. RTC-DEV-029 also
admits explicitly declared complete-frame acquisition observer links between
external endpoints; existing processing graph requirements otherwise remain.

Export MUST validate and record native executable, plugin, plant, calibration
and configuration identities. Simulated dark/reference/static offsets MUST be
supplied to HEART through its existing configuration interface. Measured
reconstructors, controller laws and projections MUST be identified separately
from simulation-generated offsets. The ndarray/UDP bridge MUST preserve frame
correlation and explicit actuator ordering. Unit conversion and the mirror
OPD/displacement convention MUST be verified before a live qualification claim.

Admission MUST keep the simulator paused until HEART, bridge endpoints and
required threads are ready. Pause MUST finish the outstanding exchange before
stopping publication. A stopped reset MUST reset both simulator and HEART
controller/sequence state before a new frame is published. Child exit, command
rejection and bounded exchange/control timeout MUST fault the deployment.
Shutdown MUST reap owned children and preserve unrelated processes and objects.
The deployment MUST exclude CPUs 0/1 and record actual HEART worker placement.

Verification intent: focused parser and lifecycle rejection tests; installed
finite exchanges through both UDP legs for Classic and Copper; matched IDs,
finite bounded commands, simulated calibration provenance, pause/reset/restart,
unexpected child death and cleanup. CPU qualification MUST precede any added
GPU or paced-readout claim. Finite exchanges MUST NOT establish convergence,
maximum frame rate, physical actuation or algorithmic equivalence.

## RTC-DEV-029 — Operational interaction calibration

Calibration orchestration selected for production deployment MUST use Julia
and reuse the existing Julia acquisition and AdaptiveOpticsCalibration APIs.
Its installed operational path MUST NOT require Python, including indirect
export or supervision dependencies. Python development scripts were removed
from this repository on 2026-10-08. Their recorded results retain their original
scope and source provenance; see [the Julia migration](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/JULIA_CALIBRATION_MIGRATION.md).

This requirement applies to explicitly selected operational-calibration
sessions. Existing installed finite exchange profiles retain RTC-DEV-025,
RTC-DEV-026 and RTC-DEV-027 unchanged. For the new calibration session only,
this requirement replaces RTC-DEV-027's independent/noiseless offset acquisition
with operational detector/WFS acquisition. Existing offset exports remain
historical fixture capability and MUST NOT be relabeled as operational
interaction calibration.

A complete-frame session MAY link an application-owned external source directly
to an application-owned external sink to collect raw detector evidence alongside
its processing graphs. Such a link MUST be explicitly declared and MUST retain
the ordinary type, shape, schema, rate, direction, execution-group, passive-link
and single-producer checks. Complete-frame processing graphs remain required.
This extension MUST NOT admit direct links involving factory-owned endpoints
or change row-block admission. It does not introduce a pass-through scientific
algorithm or an RTC data scheduler.

Calibration acquisition extends the RTC-DEV-025/026 lockstep contract: one
adopted probe MAY remain held across several settling and measurement exposures,
without requiring a new correction command for every frame. Frames MUST retain
unique acquisition identities and advance the simulated model by one declared
step per generated exposure. Probe adoption, settling and response association
MUST remain explicit. This exception MUST NOT change ordinary closed-loop
frame/command causality or authorize skipped frame identities or catch-up bursts.

The selected AOS calibration workflow MUST issue each probe through the
configured RTC DM command output and its normal transport. The simulator MUST
adopt the received command before generating exposures accepted for that probe.
Production acquisition MUST NOT obtain responses from hidden optical arrays or
apply probes by directly mutating an AOS command buffer. The same acquisition
procedure and numerical estimator MUST be usable with future physical
endpoints; actual device operation remains outside this increment.

A calibration run MUST declare command units, actuator order, reference figure,
probe basis/amplitudes, WFS representation and measurement order, detector
settings, exposure, settling rule and averaging count. It MUST acquire
backgrounds/references through the declared detector/WFS processing path. Normal
configured detector noise and ADC encoding MUST remain active unless a separate
ideal diagnostic run is explicitly selected. Command clipping or failed probe
adoption MUST be detected; changed probe amplitudes MUST NOT be hidden.

Each response MUST be associated with an adopted probe and exposures following
the declared settling rule. Stale, incomplete, duplicate or unrelated frames
MUST NOT enter the accepted response batch. Calibration MUST select explicit
ownership of DM commands and hold ordinary closed-loop integration during
probing. Completion or abort MUST request restoration of the declared reference
figure and report whether restoration was acknowledged. Partial measurements
MUST NOT replace the active calibration.

The acquisition contract MUST declare finite deadlines for probe adoption,
settling, response collection and reference restoration, and the disposition
of a timeout or interrupted run. If command adoption is unknown or reference
restoration is unconfirmed, the session MUST retain calibration command
ownership and the integration hold, or enter a fault state that prevents
ordinary loop resumption. Normal operation MUST NOT resume with an unknown DM
figure.

Calibration progress MUST be driven by correlated completion events: exclusive
command ownership/integration hold established, probe adopted, settling rule
satisfied, response batch completed, reference restored, and ownership released.
An acknowledgement of submission MUST NOT stand in for adoption or settling.
Accepted exposure starts MUST follow the settling boundary; queued earlier
exposures MUST be rejected. Each completion MUST identify the current run and
request. Wrong, duplicate or late completions MUST NOT advance acquisition.

Settling MUST use the endpoint's declared completion/readback, model-time rule
or discarded-exposure count. AOS's instantaneous DM MAY complete immediately
after adoption; a physical write completion MUST NOT imply mechanical settling.
A synchronous caller MAY await these same events outside processing callbacks;
the event-serving context MUST remain able to run. Arbitrary sleeps MUST NOT
establish successful completion. Restoration MUST fence outstanding probe and
acquisition work before confirming the reference figure, so a late operation
cannot invalidate restoration.

AdaptiveOpticsCalibration MUST form the interaction matrix and selected
reconstructor from accepted measured responses. Export MUST record probe and
response identities, units/order, settings, numerical policy, model/endpoint
identity and artifact hashes. Shared artifacts for HEART, FGN and JFG MUST
require compatible measurement/command conventions and declared response
agreement. Invalid measurements and unobservable directions MUST remain visible.

Verification intent: Classic first, then Copper; confirm probes traverse the
ordinary DM transport, measure with each deployed WFS frontend, compare
independent interaction calibrations and reconstructed outputs, and demonstrate
closed-loop correction with simulation-derived artifacts. Exercise rejected
probe/frame association and interrupted calibration without replacing active
artifacts. Backend/rate checks remain distinct from calibration correctness;
HEART interfaces require observed support without source modifications.

### Calibration completion channel

The selected `CalibrationEndpoint` uses the exact private-core acquisition
owner with one bounded pending native request, outside processing callbacks.
It does not establish command ownership itself. The endpoint server MUST serialize effects,
fence prior work before restoration, and retain the hold or fault the deployment
on an unknown outcome or disconnect. Installed acquisition profiles select the
native action server. The former public JSON socket adapter has been retired.

Requests use typed native PODs bounded to 16 KiB; both clients and the server
share the 128 KiB calibration completion bound under RTC-DEV-030. The
field/action semantics below remain applicable. Requests carry the common
controller/endpoint/token/operation envelope, positive integer `run` and `serial`,
a positive remaining relative budget and the typed action payload. Host
monotonic `Instant` deadlines remain authoritative at the coordinator; the
relative budget does not synchronize process clocks or extend that deadline.
Submission stages one request without executing acquisition effects or waiting
for queue space; the receiving caller observes native completion with the
same deadline. There is no reconnect or operation retry after an unknown outcome.

| Action kind | Additional fields | Completion result kind / fields |
| --- | --- | --- |
| `hold` | none | `held`: `cursor` |
| `adopt` | `probe`, absolute `figure` | `adopted`: `cursor`, actual `figure`, `clipped` |
| `settle` | `probe`, `after`, `rule` | `settled`: `cursor` |
| `collect` | `probe`, `after`, `measurements`, `frames` | `responses`: averaged `values`, contributing `exposures`, `valid` |
| `restore` | absolute `figure`, `rule` | `restored`: actual `figure`, `clipped` |
| `release` | none | `released`: no additional fields |

Replies carry `version`, `run`, `serial`, and `result`. Failure results have
`kind = failed` and `reason` equal to `cancelled`, `endpoint`, `invalid_evidence`,
or `probe_clipped`. Unknown fields/kinds and malformed records fail validation.
Settling rules have kind `immediate`, `discard_exposures` with `frames`, or
`model_time` with `duration_ns`. Cursors carry `domain`, `generation`, `sequence`
and `model_ns`; exposure records replace `model_ns` with `start_model_ns` and
`duration_ns`. These are integer model-time/identity fields, not Header PTS or
host receipt timestamps. The server must record an explicit mapping from its
full acquisition domain to the coordinator's domain ID. Transport limits are
additional to the coordinator's retained-data budget; oversized records reject
without unbounded allocation or silent truncation.

A calibration owner MAY cold-select consumer-only collection with no response
measurements and a mandatory synchronous online consumer. Such a Collect request
MUST declare zero measurements; its Responses MUST carry an empty Float32 vector,
the complete exact exposure records and consumer validity. The consumer MUST
receive the full declared sample arrays before the next exposure. Positive-count
owners MUST reject zero-count requests before exposure effects. Mirror figures
MUST remain nonempty, and ordinary interaction plans MUST retain positive
measurement counts. Consumer failures MUST drain the bounded action with false
validity while preserving explicit Restore and Release; transport failures retain
the existing unknown-outcome fence. The shared 128 KiB reply bound applies even
when the measurement vector is empty. This additive value-domain extension keeps
the version-1 field layout and existing positive request/reply bytes unchanged;
earlier implementations reject zero counts and empty Responses. Rejection MUST
NOT authorize retry, fallback or placeholder measurements.

Operation ID 5 and completion tag 5 are reserved for the retired file-capture
action. A request for operation 5 MUST be rejected before any exposure effect.
The remaining operation and result IDs retain their existing values.

Copper uses the previous successful frame's mean for normalization. After
startup and each probe adoption, its `settle` action MUST complete at least one
discarded exposure before `collect` can accept measurements. An immediate
measurement-settling rule MUST reject before endpoint effects or phase/cursor
changes. A positive model-time rule MUST advance through completed exposures.
This normalization rule does not establish physical mirror settling or change
reference-restoration semantics. Classic immediate settling remains unchanged.

## RTC-DEV-030 — Native local live controls

Under RTC-ARCH-024, local live control requests, completions and authoritative
status MUST use standard SPA `Props` with typed scalar, Struct and Array PODs
on public PipeWire owner nodes. JSON embedded in a POD MUST NOT be treated as
native serialization. Saved configuration and scientific artifacts MAY retain
JSON; their existence MUST NOT substitute for a fresh live completion.

The standalone simulator reads its own startup configuration. A provider
participating in a managed RTC session MUST use the declared native bootstrap
and live-control contracts.

Each live authority MUST have one owner. The headless RTC application MUST own
session lifecycle and admission; FGN/JFG and AOS MUST retain their owner-local scientific
and source controls. Callbacks MUST stage bounded owned values and MUST NOT
execute scientific or blocking lifecycle effects. Cold no-port inactive Filter
endpoints MAY allocate; the measured scientific source MUST retain its prepared
control storage and inclusive allocation boundary. No new scientific scheduler
or graph-authoring contract is introduced.

The headless RTC's session endpoint MUST use bounded native typed Props
requests and completions. A narrow PipeWireAO C transport shim MAY expose the required
PipeWire operations to the session policy, but MUST NOT own session state or implement
connection/admission policy. The endpoint MUST bind exact manager, runtime,
endpoint and Link incarnations; stale manager replacement MUST NOT adopt an old
session. Before success or a new generation, withdrawal MUST cancel/account for
pending Link-creation completions, deactivate and destroy Link proxies, complete
the manager Core sync, and confirm absence of every correlated Link. A zero-Links
snapshot alone MUST NOT establish withdrawal while asynchronous creation or
cleanup is outstanding. Selective `ObjectManager` features MUST observe required
identities and Links without subscribing to unrelated scientific Node Props.
The previous
RTC-published Prepared/Realize/Withdraw intent Filter is superseded as the
session-authority design; existing implementation evidence is historical and
does not qualify the replacement. This private-core contract does not establish
an untrusted publisher or physical-device admission contract.

The following common-envelope and retained-completion rules apply to native
cold-owner endpoints. The scientific source MUST retain its native run/reset/
source schemas under RTC-DEV-025; it does not acquire the session lifecycle
authority or a new caller envelope.

New cold-owner requests and matching completions MUST identify the exact endpoint incarnation,
controller registry global ID, object.serial and controller instance, request
token and operation. Duplicate equivalence MUST additionally include the
canonical payload. A completion from a different controller MUST NOT satisfy a
request even when its token and operation match. A fresh status query MUST have
a newly processed matching token. Uncorrelated malformed-input diagnostics MUST
NOT fabricate a request identity or replace the retained terminal completion.

New cold owners MUST retain at most one pending request, one terminal completion and one
independent rejection. Caller collisions, malformed/stale/busy requests MUST
preserve accepted state. All controls MUST have finite client and owner budgets;
nested PipeWire synchronization MUST receive the remaining deadline rather than
restart it. Timeout, disappearance or changed incarnation MUST retain unknown
outcome without reconnect, automatic retry or JSON fallback.

Calibration MUST preserve Hold, Adopt, Settle, Collect, Capture, Restore and
Release semantics and exact full-width acquisition identities. Controller
lifetime MUST be bound to the calibration run. Disappearance or next-request
inactivity expiry MUST retain hold or fault; a live but silent controller MUST
NOT extend authority indefinitely. The next-request inactivity deadline MUST
start at the preceding request's acceptance, preserving the current reader
boundary, rather than after its action completes. Restoration MUST fence prior
work before Release, and submission MUST NOT establish adoption or settling.

Requests MUST be bounded to 16 KiB. Ordinary lifecycle replies MUST be bounded
to 64 KiB; calibration replies MUST use one shared 128 KiB bound across both
clients and server. Native codecs MUST validate exact fields/types/arity,
checked encoded size, array element counts and finite scientific values before
side effects. Semantic frame-count limits MUST NOT replace encoded-capacity
preflight. Calibration unsigned identities MUST preserve all 64 bits; an SPA
Long bit pattern MUST be decoded and compared as UInt64 where specified.

Implementation MUST follow the reviewed migration phases. Existing live JSON
paths listed in the inventory remain migration debt and MUST NOT be reported
as native capability. Verification MUST cover cross-language exact fields,
unsigned boundary values, callback staging versus application, fresh queries,
malformed/busy/duplicate/stale and competing callers, removal and deadline
expiry, restoration/disconnect/inactivity, startup and bounded cleanup. Installed
Classic/Copper functional, scientific and allocation gates remain distinct from
CPU transport tests or host real-time qualification.

## RTC-DEV-031 — Cold simulator configuration replacement

Status: retired with the RTC simulator launcher. The clauses below record the
former managed replacement contract. The artifact catalog remains available
through the local management endpoint.

The local [management endpoint](MANAGEMENT_ENDPOINT.md) is an RTC-owned client
access boundary for the tooling below. It does not replace native live controls
or add a session authority. Its companion, shared worker and durable receipt
lifetime are independent of GUI connections. Per-user catalog queries and
management receipt lookup remain usable without a running session; simulator
effects retain the exact managed incarnation fences and scientific preparation
requirements below.

For a registered managed development application, the headless RTC tooling MUST
describe startup settings using the selected plant package's declared defaults
and schema in the application's pinned environment. The GUI MUST render those
declarations generically in Simulator Settings without instrument-specific
handlers. Read-only structural fields MUST NOT be changed through this
atmosphere-editing operation. Physical and cross-field validation MUST remain
with the scientific plant.

Before any old-session effect, the deployment client MUST verify all original
sealed application assets, prepare a fresh candidate changing only declared
simulator settings, reseal its changed configuration asset and successfully
prepare/warm the actual selected backend. Candidate rejection MUST leave the old
session untouched. The replacement MUST fence the exact old session UUID,
manager invocation, owner PID/start time, endpoint incarnation and configuration
SHA-256 immediately before shutdown. Concurrent callers MUST serialize on that
managed incarnation.

Accepted work MUST have a durable bounded operation record and a finite
systemd-owned one-shot lifetime independent of the GUI/helper connection.
Before a possible Quit effect the client MUST retain a durable attempt fence.
Unknown results MUST remain unknown and MUST NOT authorize an automatic retry,
rollback or replacement start. Only accepted native Quit to Offline plus
confirmed cleanup permits fresh installation/startup through the existing
the headless RTC admission path. Confirmed startup cleanup and uncertain cleanup
MUST remain distinguishable.

The replacement MUST preserve the previous saved application and identify the
exact newly admitted session locator in its completion receipt. The GUI MUST
use ordinary fresh native verification when explicitly attaching that locator;
it MUST NOT select another discovered RTC after an unrelated connection loss.
The GUI MUST disclose that cold replacement resets controller/simulator state
and reloads saved startup configuration, rather than promising preservation of
unsaved runtime edits. Management receipts MUST NOT substitute for live status.

Requests MUST be bounded to 64 KiB and replies to 1 MiB. The local deployment
tool MUST admit at most 256 retained job records and 256 entries in one settings
array, and MUST reject capacity exhaustion rather than discard recovery data.
The selected one-shot runtime bound is 2,400 seconds, including cold preparation,
native shutdown, startup and cleanup. Progress polling MUST be read-only and
bounded to at most once per second per observing panel. This increment claims
local Linux management only; browser/remote execution is not selected.

Verification intent (informative): check schema/defaults from two unrelated
plant declarations, read-only and stale-draft rejection, malformed/bounded
requests, scientific rejection before shutdown, competing clients, persisted
Quit uncertainty without retry, GUI exit during an accepted job, and exact
replacement locator attachment. Demonstrate changed atmosphere values in an
actual managed simulator on the selected CUDA host. Keep software/lifecycle,
numerical and wall-time qualification distinct.

## RTC-DEV-032 — Protective correction recovery

For explicitly configured simulated complete-frame CPU graph owners, protective
recovery MUST remain distinct from ordinary correction hold/resume. The headless
RTC MUST admit recovery against the exact current session and scientific-owner
incarnation, with at most one pending operation and finite adoption budgets.
An invalid, unsupported, busy or stale request MUST be refused before effects.
The owner MUST stage bounded owned control values and apply scientific recovery
at its existing serialized processing boundary, without adding a scheduler.

Verification intent (informative): exercise admission while running/stopped,
competing requests, malformed scope, unsupported execution, replaced owners,
missing/stale evidence, timeout and unknown outcomes. Existing ordinary nonzero
hold/resume results must remain unchanged. Physical-device authority and GPU
controller recovery are outside this selected profile.

## RTC-DEV-033 — Correction-history reconciliation

Protective recovery MUST open the selected controller and invalidate its obsolete
committed/candidate correction, participating temporal-filter histories and
delayed constraint-feedback history as one serialized owner operation. It MUST
preserve calibration, gains, configured reference/offset parameters, acquisition,
conditioner committed current and its limits, slew, quantization/RNG continuity
and declared update cadence. Whole-session Reset MUST NOT substitute for this
operation. A declared unsupported participant MUST be refused before effects.

Verification intent (informative): seed saturated nonzero correction, temporal
history and delayed clipping feedback; recover toward a nonzero command
reference; assert every conditioned step respects the unchanged slew/rate
contract, then close on zero residual and prove no obsolete correction returns.
Check warmed adoption/processing allocation independently of numerical results.

## RTC-DEV-034 — Recovery reference evidence and closure

Recovery application MUST NOT establish that a command reference has been
reached or that a physical device has settled. The scientific owner MUST retain
closure inhibition until fresh, successful, matching-generation command/reference
and controller-coherence evidence is available. Rejected/partial frames and
cached pre-recovery observations MUST NOT establish that evidence. Scientific
updates that could invalidate a recovery reference MUST be refused while its
inhibition is retained. Releasing inhibition MUST leave correction open.
Reclosing MUST require explicit intent and fresh readiness; recovery completion,
history restoration and supervisor rearm MUST NOT close correction automatically.

Verification intent (informative): refuse early, stale, foreign, repeated and
failed-frame release; verify conditioned reference arrival and explicit release
while open, followed by a separately confirmed close. Do not infer mechanical
settling from command readback.

## RTC-DEV-035 — Recovery sequencing and failure

The recovery coordinator MUST serialize opening, scoped recovery, reference
verification and explicit reclosure, using owner/token/generation-bound
observations. Hierarchical states MAY share admission and fault handling.
Entry/exit behaviors MUST NOT issue or replay scientific commands. Timeout,
cancellation, disappearance, contradictory observations or uncertain effects
MUST latch a non-success outcome and prevent automatic continuation. History
MUST NOT restore an in-flight operation, numerical state or a faulted Closed
state. A replacement owner MUST require fresh qualification.

Verification intent (informative): deterministic-clock tests cover each pending
phase, cancellation, stale observations, duplicate callbacks, replacement and
one-shot effects, including no close before successful post-release validation.

## RTC-DEV-036 — Optional clipping supervision

Clipping supervision MUST be optional, bounded and non-gating. It MUST use
explicit fraction thresholds, persistence, hysteresis and freshness limits;
missing, malformed, stale or wrong-owner feedback MUST NOT count as zero
clipping or establish recovery. The default policy MUST be monitor-only.
Configured protective actions MUST enter the same admitted recovery/hold path
as operator intent, never write actuators directly. A trip MUST be latched and
MUST NOT repeatedly issue effects. Rearm MUST require explicit intent and fresh
clear evidence without replaying a previous observation. No rule may request
automatic reclosure.

Verification intent (informative): test threshold boundaries, persistence,
hysteresis, gaps, missing/repeated samples, owner replacement, one-shot trips
and explicit rearm. Numeric intervention thresholds require separate application
validation before automatic action is enabled.


## RTC-DEV-037 — Calibrated physical offsets

A **physical offset** is a held absolute physical-mirror command contribution,
in the receiving instrument's declared units and complete command order. The
receiving RTC remains the sole owner of final conditioning and mirror transport.
A **mode projection** P maps the sending instrument's calibrated coefficients to
that physical order. Q is its checked left inverse; C maps those coefficients to
the receiving sensor's reconstructed residual. These names refer to scientific
mappings, not to a conversion into the receiving RTC's virtual mirror basis.

The receiving RTC MUST bind each contribution to a calibration identity, exact
schema, physical command order, P, Q, explicit disjoint mode authority, finite
command/coefficient limits, model-age limit and monotonic silence timeout. It
MUST reject an offset outside the calibrated physical span or branch authority.
Missing mappings MUST NOT be inferred from array lengths. Acceptance requires
finite Float32 complete vectors and a fresh, increasing acquisition sequence in
an explicitly armed domain and generation. Sequence gaps are allowed for these
absolute latest-value contributions; malformed transport is a fault.

Startup, stale data, disconnect, malformed data, changed source cohort and
protective recovery MUST clear the affected held contribution and disarm it.
A new source domain or generation MUST require explicit rearming. Monotonic
silence and upstream model-age checks MUST remain separate, including under
slow wall-clock simulation pacing. Disconnected CAL2 MUST NOT stall GPI2 frames.
Withdrawal MUST recheck the remaining Float32 total against the physical command
limit and every branch coefficient limit. If removing cancellation violates a
limit, the receiver MUST clear and disarm all remaining contributions before
submitting another total.

The receiving graph MUST adopt the physical offset and its calibrated sensor
reference correction in one parameter transaction. For reconstructed residual r,
its declared sign s defines r′ = r + s C Q u. This changes the sensor reference;
it does not inject a receiving-VDM command. Final physical addition follows
VDM-to-PDM completion and precedes existing final command conditioning. Ordinary
engineering offsets retain their separate identity. A staged transaction MUST
NOT be reported as observed active adoption. Protective recovery MAY admit one
exact-zero offset update while retaining the same calibration factors; it MUST
invalidate previous settled-reference evidence and require fresh evidence before
release.

Pending updates to the same physical offset support supersession before frame
adoption. A concurrent unrelated or mixed pending parameter transaction is
incompatible with this operation: if an offset must change or clear, the receiver
protectively stops its graph owner instead of resuming with stale values. Hold
and reset the offset source and receiver before applying cold configuration
changes; do not retry this incompatibility as an ordinary busy condition.

Acceptance requires deterministic contract/fault tests, a private-core return
path with independent branch cadences, and simultaneous-loop evidence that
omitting compensation cancels the slow offset while matched compensation retains
it. This is a simulation claim. It does not qualify hardware command order,
measured optical masks, actuator stroke or deadline performance.

Identifier authority: `PhysicalOffsets` owns `Calibration`, `Contribution`,
`Receiver`, `arm!`, `accept!`, `observe_clock!`, `expire!` and `disarm!` for this
contract. `AcquisitionIdentity`, `pts` and `duration` retain PipeWireAO's existing
metadata meanings. P/Q/C retain the equations above. “Bias manager”, alternate
wire envelopes, and receiving-VDM projection are not additional concepts here.

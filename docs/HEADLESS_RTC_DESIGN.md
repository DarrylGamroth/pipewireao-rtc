# Headless RTC application ownership

## Decision and scope

User decision on 2026-10-21, **RTC-ARCH-026**: the headless RTC application owns
its lifecycle and explicit application connections. This supersedes
RTC-ARCH-025's allocation of those responsibilities to the WirePlumber daemon.
It preserves RTC-ARCH-024's native control protocol and the observable states,
identity checks, source hold/release, bounded waits and cleanup requirements in
RTC-DEV-002/003/004/009/012/013/021/022/030/031. Historical results retain their
original providers and qualification scope.

The Julia `MediaSession` module owns session policy. Independent WirePlumber
may supply site or device policy. A simulated private session needs no device
manager. See the [architecture](architecture.md#accepted-workstation-integration-boundary)
for the ownership boundary and the [roadmap](roadmap.md#current-work) for
qualification status.

## Owners and interfaces

The following diagram shows authority, not frame scheduling:

```mermaid
flowchart LR
    Clients["GUI / CLI / Julia"]
    RTC["Headless RTC application"]
    PW["PipeWire core"]
    WP["Optional upstream WirePlumber device policy"]
    Science["FGN / JFG / simulator"]
    Systemd["systemd"]
    Clients -->|existing native controls| RTC
    RTC -->|explicit application links| PW
    RTC -->|bounded owner controls| Science
    WP -->|devices / access / shared routes| PW
    Science -->|buffers| PW
    Systemd -->|process lifetime| RTC
    Systemd -->|process lifetime| Science
```

MediaSession uses PipeWireAO.jl's public discovery, proxy, Link and main-loop
interfaces. It runs under systemd and owns the native session endpoint.

Scientific owners still apply values and report adoption. The RTC coordinates
operations while preserving request deadlines, correlation and unknown outcomes;
it does not persist session operation history, decode FITS or perform database
work in scientific callbacks. GUI/CLI/Julia retain the same live-control protocol.

## Correction-loop control — investigation, 2026-10-26

The RTC `Running` state describes application execution. Correction closure is
an independent runtime Boolean property, `closed`, on the scientific controller.
It uses the existing RTC-mediated property transaction, owner-generation
acknowledgement and query paths; no new native operation or lifecycle state is
introduced. Editing gain is not a substitute for loop control.

Opening holds the committed correction and mathematical integrator state while
frame processing, acquisition, reconstruction, diagnostics and required command
exchange continue. Reclosing retains that state and resumes the normal
constraint-feedback recurrence. Downstream temporal filters and the plant keep
evolving, so this does not promise an instantaneous hold of mechanical position.
There is no implicit zero, flat restoration, reset or gain change. Existing
startup behavior is preserved (`closed=true` unless explicitly configured).

The generic GUI session binding `correction_loops` references an exact graph and
qualified Boolean property. It supplies presentation only: native owner readback
is authoritative. Open/Close buttons use the same verified property path as
Settings, CLI and Julia clients. A submitted write is not active adoption;
unknown outcomes are retained and never retried automatically. Ordinary CPU JFG
owners support runtime transitions. Captured JFG owners retain their existing
prepare-a-new-owner requirement for property changes.

The current GPI coupled integrator provides one coordinated correction loop.
Independent device/mode-group closure needs an explicit allocation and feedback
policy; disabling a device after integration would allow hidden state buildup.
Separate clear/flat operations, bumpless transfer and device fault policies are
not delivered by the Boolean hold/resume contract.

CACAO's [modal filter implementation](https://github.com/cacao-org/cacao/blob/dev/AOloopControl/modalfilter.c)
separates `loopON` (opening freezes correction), `loopZERO` (explicitly clears
and publishes correction), gain and a finite step count. The local comparison
at `ecfb694cb319c9cfcde3727d35414715d122c482` confirms the separate update paths;
an open loop does not imply a zero mirror command.
The [MagAO-X operating procedure](https://magao-x.org/docs/handbook/operating/alignment.html)
closes the HO loop on a small mode set, increases the controlled mode set and
adjusts woofer offloading separately. Its [CACAO setup guide](https://magao-x.org/docs/handbook/operating/cacao.html)
also exposes distinct HO and low-order loop interfaces. These are logical loop
and mode-group operations, not a universal ordering of individual actuators.

The implementation and remaining design obligations follow these boundaries:

- Keep acquisition, reconstruction, diagnostics and required command exchange
  running while correction is open. Do not implement opening by stopping an
  execution group, disconnecting devices or omitting required command ports.
- Declare participating sensors, mode groups and correctors in instrument/RTC
  configuration. Permit coordinated closure and instrument-defined sequences;
  do not hard-code a GPI-specific order in the GUI or headless RTC.
- Define open/hold, explicit clear/flat restoration, integrator/filter reset or
  retention, and bumpless closure as separate semantics. Device bias/flat is not
  necessarily a vector of zeros. Opening on a fault needs an explicit
  profile/device policy rather than an assumed safe mechanical state.
- Keep the headless RTC authoritative, using the existing native control and
  owner acknowledgement paths. Report requested versus applied loop state and
  the frame where a transition takes effect. Every GUI, CLI and script uses
  that same interface.
- Extend the scientific controller's state transition contract with its owner.
  The current coupled integrator, stage allocation and clipping feedback must
  remain consistent when groups are disabled; multiplying a DM output by zero
  after integration would permit hidden state buildup.

The scientific `closed` property and generic GUI hold/resume controls implement
the coordinated-loop case. Richer participation, explicit flat/reset policies
and transition-frame reporting remain separate capabilities; they are not
implied by a property-generation acknowledgement.

### RTC correction-loop adoption tracking

An ordinary Julia graph owner can declare each qualified Boolean with
`--correction-property NODE:PROPERTY`. The RTC uses Hsm 0.3.2 to track `Open`,
`Closing`, `Closed` and `Opening`; an uninitialized or inconsistent observation
is `Unknown`. This is owner-local tracking of the existing native property
contract, not another lifecycle authority or a new native control operation.

The graph adapter reports a cold initial snapshot before admission, accepted
desired values after successful staging, and applied snapshots on its existing
native property notification path. It reconciles a previous adoption before
reporting the next accepted request. Applied values and native readback use
the same atomic snapshot. Hsm runs only on the serialized owner control thread,
never on the scientific processing or parameter worker paths.

Matching owner incarnation, requested/active generations and Boolean readback
confirm a transition. Submission alone cannot confirm it. Other-property writes
retain the current closure state; duplicate observations are harmless. Stale or
other-incarnation observations cannot confirm a change. Inconsistent facts latch
`Unknown` without retrying a command. A new owner gets new machines.

The native transaction slot continues to reject busy writes. The observer cannot
veto an already accepted write. An unexpected adapter-observer failure disables
further notifications and is logged without changing staging or native readback;
the RTC observer also contains its own failures. Native property readback remains
authoritative. The initial observer-only increment did not publish FSM status;
the operational extension below adds read-only status. Neither adds
transition-frame reporting or enables runtime writes to captured graphs.

### Hold, resume, flat restoration and controller reset

The ordinary coupled-loop controls retain the following semantics. The
2026-10-27 protective-recovery increment below implements scoped reference
restoration for explicitly configured simulated CPU graphs; it does not add a
general controller-reset command or physical-device authority.

| Operation | Scientific meaning | Completion and continuation |
| --- | --- | --- |
| Hold | Adopt `closed=false`; retain committed controller correction and mathematical state. Acquisition, validation, downstream allocation/filtering, command exchange and plant dynamics continue. | Exact Boolean/generation adoption establishes controller hold, not a frozen device command or mechanical position. |
| Resume | Adopt `closed=true`; continue retained recurrence with the current residual and preceding-frame constraint feedback. | Existing readiness and owner-incarnation checks apply. No reset, gain change or flat restoration is implied. |
| Protective recovery (selected CPU profile below) | Hold correction, then drive each declared corrector to its validated reachable reference through ordinary limits, slew and update-rate constraints. Reconcile controller correction, allocation histories and delayed feedback so old correction cannot return on resume. | Leave held. Distinguish reference adoption, command reached and physical settling; only report evidence the owner/device actually supplies. Zero is not a universal flat. |
| Controller-reset (proposed) | At a serialized quiescent boundary, initialize the declared controller mathematical state while preserving configuration, calibration and gains. Do not reset simulator acquisition or detector RNG. | Reset completion alone publishes no actuator command. Leave held and deny resume until a defined reference restoration or state-rebase operation makes controller output, allocation state and feedback coherent. |

Hold and resume reuse `closed`. Protective recovery uses the explicit scoped
owner controls described below; a standalone controller-reset operation remains
proposed. There is no alias from controller-reset to the existing session Reset
command.

Observed implementation constraints are important here. Scientific
`ClosedLoopCorrectionF32`/`ClosedLoopIntegratorF32` reset clears both controller
state and committed correction, and invalidates the preceding-feedback history.
It leaves configured gains and closure unchanged. Whole-graph reset also resets
allocation/filter/conditioner histories; it can restore a conditioner to its
initial command even while a physical device holds a different value. The native
session Reset is an admitted stopped-session operation that resets graphs and
the acquisition source. None implements the proposed controller-only operation.
`PdmSystemFlatF32` adds a configured bias on every command; changing that bias is
not an operation that removes existing correction or restores a mirror.

Physical-device reset/flat controls still require authoritative per-corrector
reference identity and units, exact scope, owner-side serialization, coherent
controller/allocation/feedback rebasing, and command-reached observations.
Refuse incompatible operations before effects. After uncertain effects, retain
an unknown outcome and require explicit reconciliation; do not automatically
repeat resets or restore an old correction. Physical settling cannot be inferred
from a successful property write.

### Hierarchy and history for later operation sequencing

The ordinary five-state adoption observer stays flat. The protective-recovery
coordinator below uses a composite state for shared readiness/fault handling
across the selected multi-step scientific operation. The native RTC retains inter-owner
admission and sequencing; systemd retains process supervision. This adds no
daemon and does not recreate session lifecycle or numerical graph execution.
The intended boundary is:

```mermaid
flowchart LR
    Intent["Requested operation / remembered intent"]
    Admission["Fresh RTC readiness and identity checks"]
    Owner["Serialized scientific owner operation"]
    Readback["Applied generation / command observation"]
    State["Hsm operational status"]
    Intent --> Admission
    Admission --> Owner
    Owner --> Readback
    Readback --> State
```

Hsm history can remember a previously qualified logical participation choice.
It does not checkpoint numerical state, calibration, actuator position or an
acknowledged command. Before entering a remembered operational state, history
restoration requires fresh owner, configuration and state-coherence checks.
Never restore an in-flight Opening,
Closing, reset or flat-restoration step by history, clear Unknown through
history, replay uncertain effects, or reuse an old adoption deadline.
Entry behaviors may manage timers/resources; command issuance must remain an
explicit admitted operation so a history transition cannot repeat it implicitly.
Shallow/deep history should be selected only after the composite structure and
desired restoration scope exist; neither is needed for the current flat observer.

The approved delivery and verification order is retained here; current evidence
and remaining qualification gates are tracked in the roadmap:

1. Deploy RTC 0.2.16's existing coupled-loop controls and verify actual native
   status, readiness refusal and matching-generation Open/Close adoption.
2. Preserve and test current hold/resume recurrence with nonzero correction,
   nonunit pole and changing feedback. Demonstrate that downstream dynamics can
   advance while controller state is held.
3. Define reference/reset/rebase ownership and implement the scientific owner
   seam before exposing new native operations. Test nonzero reference and
   conditioner current, absence of stale correction on resume, and unchanged
   calibration/acquisition state.
4. Add coordinated sequencing and hierarchy only with those operations; test
   cancellation, timeout, owner replacement and history re-entry without
   duplicate effects. Independent corrector closure remains a separate
   allocation/feedback design.

### Protective recovery for simulated CPU graphs — 2026-10-27

`CorrectionRecovery` adds a separate hierarchical operation coordinator; it does
not replace the ordinary `CorrectionLoops` adoption observer. Its operational
states are Open, Closed, Closing and the composite ProtectiveOpen, containing
Opening → RestoringReference → Verifying → Holding → Releasing. Only explicit
resume intent leaves Holding. Fault or an uncertain outcome latches Fault or
Unverified; history does not restore operations or numerical state. Entry/exit
behaviors record and clear phase timing, while admitted calls return one-shot
effects. Commands are never issued by entry or history behaviors.

The first native mutation is the scoped recovery request. It installs closure
inhibition and stages opening plus history reconciliation as one owner operation.
There is no preliminary ordinary hold: that would let another client reclose
with retained correction before recovery admission. Opening verifies the exact
forced-open generation from this request; RestoringReference then observes the
same scientific recovery, without issuing it again.

The optional `--recovery-node` declarations select participating temporal and
conditioner histories alongside the single declared `NODE:closed` controller.
JFG validates the supported command topology and complete causal-history scope
before exposing native recovery controls. Unsupported paths are refused rather
than assigned an inferred safe reference. Static flat/offset parameters remain
unchanged; command arrival is proved against their zero-correction composition.
This is command evidence, not mechanical settling.

The existing SPA Props interface publishes versioned controls under the reserved
`pipewireao-recovery` Node. Request tokens select one recovery; release tokens
name its scientific recovery generation. Native property transaction generations
also advance on release and remain distinct from the scientific generation.
Read-only state, closure inhibition, successful-frame sequence/time, reference
freshness and `close-guarded` status describe owner evidence. A guarded first
close is checked both before staging and at processing adoption. Reset, failed
frames, stale evidence and intervening updates cannot authorize that close from
cached proof. Successful first close disarms the guard; later ordinary nonzero
hold/resume keeps its original behavior.

For the first guarded close, the runner's native `properties_set` request
(operation 13) carries a third SPA Struct after the graph name and property
rows. Four Longs identify the owner instance, request token, scientific
recovery generation and adopted release property generation. One to sixteen
ordered Structs follow. Each contains a controller name (String) and its
expected property generation (Long). A partial close includes the entire
scope, including controllers already closed by this operation.

MediaSession compares these fields against a fresh Props snapshot while
holding the serialized session ticket. Both requested and active generations
must match. A stale or missing precondition prevents submission. Only the
requested Boolean properties reach the graph. An older two-field decoder
rejects the extended request. The client never retries without the guard.
[Native graph permissions](#managed-graph-permissions) prevent clients from
bypassing this check with a direct graph write.

Keep the same native connection and use absolute monotonic deadlines in
nanoseconds. After the first call reaches Holding, close only on explicit
operator intent.

```julia
import Clocks

clock = Clocks.SystemNanoClock()
recovery = PipeWireAORTC.CorrectionRecovery.protective_open!(
    connection, graph; deadline = Clocks.time_nanos(clock) + 5_000_000_000
)
# On explicit authorization, give resume its own deadline.
PipeWireAORTC.CorrectionRecovery.resume!(
    recovery; deadline = Clocks.time_nanos(clock) + 5_000_000_000
)
```

Every phase is bounded and owner/token/generation fenced. Unknown effects are
not retried. The optional `CorrectionSupervision` module evaluates explicitly
configured clipping fractions, persistence, hysteresis and freshness. Its default
is monitor-only and it emits a recommendation once per latched trip; it owns no
stream, daemon or actuator write. Automatic application binding and validated
intervention thresholds remain unselected. See RTC-DEV-032–036 and the current
roadmap evidence for qualification limits. Existing live applications are not
opted into recovery merely by updating the library.

#### Independent controllers sharing a command path — 2026-11-02

The selected extension uses one explicitly complete recovery scope for the
independent camera branches and shared conditioner. One owner transaction opens
all scoped controllers and reconciles their histories and retained branch outputs.
When both cameras are stopped, adoption still clears histories, but reference
verification waits for a genuine accepted camera event or times out. No synthetic
camera event or second processing scheduler is introduced.

The singular scope keeps its version-1 native property descriptor. An explicitly
plural scope uses descriptor version 2: `controller-count`, `controller-1` through
`controller-N`, and indexed `controller-I-close-guarded`, `controller-I-ready`,
`controller-I-observation-sequence` and
`controller-I-observation-monotonic-nanoseconds`. Named controller properties
retain their own requested/active generations. The client compares these exact
ordered tuples component by component; no scalar maximum or hash stands for
their adoption. This descriptor is unrelated to the retired acquisition schemas.

Global release requires fresh all-open command-reference evidence and leaves all
controllers open. Explicit resume can close a selected subset in one transaction.
Each controller retains its own first-close guard. After LLOWFS closes, SCC can
qualify later against fresh shared command/feedback evidence while LLOWFS continues
to contribute legitimately. SCC additionally requires a genuine post-recovery
fringed/unfringed pair; priming cannot establish readiness. A refused or uncertain
close retains its guard, leaves other controllers untouched and is not retried.
Ordinary hold/resume retains its existing behavior after that controller's guarded
first close. No GUI changes or physical-device recovery claim are part of this work.

### Operational controls for the existing coupled loop

The operational extension adds readiness admission and inspectable loop status
for the existing coupled correction property. Independent corrector participation,
instrument-defined closure sequences, flat/clear/reset policies and physical
device authority remain separate work. The current startup Boolean and scientific
hold/resume recurrence are preserved. The live application is not replaced as
part of source validation.

The native session remains the only command admission authority. In particular,
an expected refusal must occur before `operation.effects_issued` and the owner
`set_param` call. Throwing from the Julia graph setter is not a normal refusal:
the current native adapter treats a negative setter result as an owner fault.
PipeWire rejects direct writes to a managed graph before its setter runs.

This diagram shows the existing command path and the added status feedback:

```mermaid
flowchart LR
    Client["GUI / CLI / Julia"]
    RTC["Native RTC admission"]
    Graph["Graph property staging"]
    Processing["Plan adoption"]
    Hsm["RTC Hsm status"]
    Client --> RTC
    RTC -->|accepted command| Graph
    Graph --> Processing
    Processing -->|existing property notification| Hsm
    Hsm -->|read-only Props| RTC
    RTC -->|outcome and readback| Client
```

Status uses ordinary read-only `SPA_PARAM_PropInfo`/`SPA_PARAM_Props`, sharing
the exact graph snapshot used for applied property readback. No additional
operation, endpoint, polling daemon or session authority is introduced. The
protocol identifiers follow the existing `pipewireao.run-control` and
`pipewireao.reset-control` property conventions:

| Identifier | Type and meaning | Authority / scope |
| --- | --- | --- |
| `pipewireao.correction-control.version` | Int, version 1 | Native scalar property convention |
| `pipewireao.correction-control.owner-instance` | Long, bootstrap incarnation | Existing exact owner identity |
| `pipewireao.correction-control.P.state` | String, existing Hsm state | Explicit qualified Boolean property `P` |
| `pipewireao.correction-control.P.fault` | String, empty or fault description | Hsm observation/adoption failure |
| `pipewireao.correction-control.P.requested` | Bool, accepted desired closure | Existing requested/applied distinction |
| `--correction-timeout-ms` | Integer, 1–60000 ms; default 5000 | Adoption confirmation deadline |

Here `P` is the full declared `node:property` string, not an inferred node type
or a hard-coded instrument name. The existing `P` value remains the applied
Boolean; existing node requested/active generations are reused. Duplicating
those values in a second state record or adding another correction command was
rejected in favor of the established property interface.

For an RTC-mediated change to a declared correction property, admission requires
all of the following from fresh readback: a running admitted session, the graph's
execution group running, the owner's native run-control actual state running,
the declared bootstrap incarnation, a supported status version, Open or Closed
Hsm state with no fault, equal requested/active generations and matching desired
and applied Booleans. A denied row rejects the whole mixed property transaction
before any write. Other properties retain their existing policy. Legacy owners
without correction status retain their existing contract; partial or unsupported
correction status fails closed.

The getter checks observation availability and reconciles the supplied graph
snapshot before publishing status. A disabled observer cannot publish cached
healthy status. A closure awaiting confirmation expires on the first control
observation at or after its deadline and latches Unknown; a late readback does
not silently recover it. Duplicate callbacks do not extend the deadline.
Unrelated same-value property generations do not start a closure deadline.
There is no automatic retry, opening, flattening, reset or gain change on fault.
Native session timeouts and required-owner loss retain their existing fault
policy. A replacement owner starts with new state and a new incarnation.

RTC 0.2.14 places pending-state timing in Hsm `@on_entry`/`@on_exit` Behaviors.
Entering Opening or Closing records the original deadline and arms a one-shot
PipeWire `TimerSource`; leaving either state cancels it and clears the pending
timestamp. Matching readback, a fault and owner teardown all cancel the timer.
Same-value requests and duplicate observations do not enter a pending state or
extend its deadline. An early/stale wake only re-arms the remaining duration.

The timer is attached to the existing native bootstrap ThreadLoop after graph
construction and before admission. Its callback only requests graph property
publication using the public `notify_properties!` API. Native readback then
checks expiration and dispatches Hsm on the graph's serialized control thread.
It does not wait for frames, a Julia task on the blocked graph thread, a GUI or
another client command. No timer callback writes Hsm/scientific state, sends
an actuator command or retries a request. Observer timers close before the graph
filter and bootstrap loop, including exceptional preparation/shutdown paths.

The new identifiers are adopted library/control terms: `@on_entry` and
`@on_exit` are Hsm State Behaviors; `TimerSource` is the existing PipeWireAO
owned loop source; `attach_timers!` binds these cold resources to the RTC
observer. No new scientific schema or native command is added. The root
`@on_initial` still selects Unknown: Hsm 0.3.2 uses that initial Pseudostate
for a flat machine too, as shown by its flat LightSwitch example. There are no
composite operational states in this increment.

Implementation order and acceptance evidence:

1. Add the generic read-only graph publication seam, validating declarations,
   types, collisions and write protection; retain processing allocation checks.
2. Publish Hsm state/fault/requested status and add deterministic timeout tests,
   including unavailable observation and late/stale readback.
3. Add native pre-effect admission tests for stopped/unknown/faulted/wrong-owner
   cases and mixed transactions, then run combined CPU and native/private-core
   checks. Generation equality proves plan adoption, not a physical response or
   a transition frame; this increment makes neither claim.

## Managed graph permissions

MediaSession is the sole external writer for runner-owned graphs and for
external graphs with `run-control = session`. The graph host retains its own
execution and state. On an RTC-owned core the launcher renders `access.socket`,
claims the manager connection and unlinks its socket before starting any
graph or source. PipeWire takes ownership of a close-on-exec duplicate.
The normal socket remains available for discovery and control clients.

On an independent core the [site access module](../runtime/README.md#independent-core-permissions)
matches a single connection to the pinned user service's current MainPID.
MediaSession verifies both the Core declaration and its native Client
credentials and access label before publishing its endpoint. The daemon
releases that connection's authority on disconnect. Other clients can
publish their own Nodes even while the RTC is absent.

On an RTC-owned core new clients wait for MediaSession to grant permissions.
MediaSession checks the daemon's socket and UID, tracks Client IDs with their
object serials and sets permissions on individual globals. New objects start
with no grant. Clients can publish their own Nodes through `client-node` and
inspect Node, Port, Link and Client information. They have no Link factory.
This policy applies to every peer on the managed core, including diagnostic
clients and hosts that share it with application-controlled Nodes.
Read access alone prevents native parameter enumeration and subscription as
well as mutation. Execute would also permit destruction through the Registry.

An admitted controller marker with a matching daemon-reported PID gives its
client read, write and execute access to the session endpoint only. That
grant ends when the client loses its last admitted marker. Use native Status
and session commands for live control. The generation checks on recovery
Close still apply to requests from authorized clients.

This deployment trusts the private runtime directory, the launching account,
the daemon, the systemd user manager, its unit definitions and graph hosts.
An independent core without the pinned policy cannot host managed graphs.
The native permission boundary does not isolate mutually untrusted programs
running under the same account.

## Current naming and deployment

| Surface | Meaning and authority |
| --- | --- |
| `pipewireao-rtc` | Headless application executable; existing product name |
| `MediaSession` | Julia owner for discovery, application Links, readiness and lifecycle policy, using PipeWireAO.jl public APIs |
| `SessionConfiguration`, `SessionLaunch`, `SessionInstall`, `SessionRuntime`, `SessionCLI` | Application configuration and existing one-shot tooling, moved from their former `WirePlumber*` names |
| `session-runtime`, placement `session` | Deployment declaration and CPU placement for the headless application |
| `rtc/rtc.conf`, `RTC_CONFIG` | Invocation-local application configuration |
| `pipewireao.session` | Native relaxed SPA-JSON key for generated MediaSession policy |
| `PIPEWIREAORTC_JULIA`, `PIPEWIREAORTC_PROJECT` | Pinned Julia executable and project selected for the session process |

Each systemd invocation starts the generated Julia launcher with a sealed
configuration. The launcher execs the selected Julia runtime, preserving its PID
and systemd lifetime. The launch record pins the Julia executable, project and
exact arguments for process verification. Owner PID/start-time fences,
the native session endpoint and core/source-first cleanup remain in force. An
independent device-policy process must not own or reconnect the RTC's declared
application Links.

The [former host and bindings](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/HEADLESS_RTC_DESIGN.md#superseded-2026-10-21-implementation-and-acceptance-plan)
have their own historical acceptance criteria.

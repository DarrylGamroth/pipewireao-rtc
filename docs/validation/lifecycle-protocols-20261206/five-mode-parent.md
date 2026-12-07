# Five RTC lifecycle modes

The RTC parent can use exactly the five modes its clients see. An operator
asking for Status during Stop sees Running until the graph hold is confirmed.
A developer investigating a stalled Stop inspects the outstanding effect to
see which acknowledgement the session is waiting for. These are separate
questions with separate answers.

The prototype is `dad6329` on `experiment/rtc-five-mode-parent`. Its baseline
is the two-machine prototype at `dfb84f5`. Both use the same native command
protocol and the same installed-readiness handshake.
[Parent handlers](../../../src/media_session/machine.jl) · [Baseline design](command-allocations.md)

## What changes the parent mode?

```mermaid
stateDiagram-v2
    direction TB
    [*] --> Offline
    Offline --> Configuring : Boot
    Configuring --> Ready : Admission confirmed
    Ready --> Running : Start confirmed
    Running --> Ready : Stop or source end confirmed
    Configuring --> Fault : Startup failure or loss
    Ready --> Fault : Loss or uncertain result
    Running --> Fault : Loss or uncertain result
    Configuring --> Offline : Quit confirmed
    Ready --> Offline : Quit confirmed
    Running --> Offline : Quit confirmed
    Fault --> Offline : Quit confirmed
```

The constructor dispatches Boot. Launcher admission requires an inspection by
the same launcher and completion of preparation. Installed admission requires
the final confirmation described below. Start requires acknowledgements from
the graphs and sources. Stop requires acknowledgements from the sources and
graphs, in that order. SourceEnded first verifies that the source has finished.
A Stop issued in Ready can complete in Ready.

Each ordinary command captures its origin once. The outstanding **effect
ticket** is the record the RTC gives its worker for one step, such as holding
the graphs. It identifies the session, command and particular attempt and
carries the deadline. A stale acknowledgement cannot advance newer work.
While one step is outstanding, a competing ordinary command is refused,
Status and Groups can serve the last observation, and Quit can cancel the
operation. The parent derives the wire lifecycle from its active Hsm state.

## Which interactions need their own states?

Installed readiness occupies part of Configuring. Each waiting point admits
a different event or sender. The owner drains pending events before it sends
the final systemd readiness notification.
Historical handlers in `src/media_session/readiness.jl` at `dad6329` · [Host admission](../../../src/media_session/admission.jl)

```mermaid
stateDiagram-v2
    direction TB
    [*] --> Inactive
    Inactive --> VerifyingAdmission : Preparation complete
    VerifyingAdmission --> AwaitingReadyStatus : Controller verified
    AwaitingReadyStatus --> CheckingReadyStatus : Proof controller requests Status
    CheckingReadyStatus --> AwaitingReadyPublication : Held proof delivered
    AwaitingReadyPublication --> AnnouncingReady : Publication observed
    AnnouncingReady --> Inactive : Final confirmation
```

Leaving Configuring or starting Quit deactivates readiness. Only successful
final confirmation advances the installed session to Ready.

Shutdown and fault recovery share one protocol because they compete for the
same resources. A Quit can take over from ordinary compensation. Emergency
transport teardown must finish before another Quit can be accepted. The
publication fence has different rules again. Once control removal is
acknowledged, the parent enters Offline and the successful Quit reply is
available. A later publication failure records a diagnostic and cannot send a
second reply.
[Retirement handlers](../../../src/media_session/retirement.jl)

```mermaid
stateDiagram-v2
    [*] --> Inactive
    Inactive --> ShuttingDown : Quit accepted
    Inactive --> Recovering : Enter Fault
    ShuttingDown --> PublishingQuit : Controls removed
    ShuttingDown --> Recovering : First Hold failed before submission
    ShuttingDown --> EmergencyDisconnect : Cleanup outcome uncertain
    Recovering --> ShuttingDown : Quit accepted
    Recovering --> Inactive : Compensation settled
    Recovering --> EmergencyDisconnect : Transport teardown required
    EmergencyDisconnect --> Inactive : Disconnect settled
    PublishingQuit --> Inactive : Publication settled
```

While `ShuttingDown` is active, the outstanding effect orders the seven
cleanup acknowledgements. In Hsm, `PublishingQuit` is a child of
`ShuttingDown`. It inherits the duplicate-Quit refusal and overrides receipt
and loss handling.

| Responsibility | Two-machine baseline | Five-mode prototype |
| --- | ---: | ---: |
| Lifecycle parent, including declared ancestors | 12 | 5 |
| Installed readiness | 6 | 6 |
| Shutdown and fault recovery, separate from the parent | 0 | 5 |
| Total declared states | 18 | 16 |

Counts exclude the implicit Hsm roots and the separate native command ingress
machine. Two parent ancestors previously shared handler policy. In this
prototype root handlers test whether the session is admitted and the effect
slot is available. The owner routes retirement receipts and commits any
resulting lifecycle transition in the same dispatch. That routing is the cost
of the split. There is one owner task, one outstanding native effect, and no
additional queue, scheduler or sequencer.

## Verification

All 442 public replay checkpoints matched the baseline byte for byte,
including deadlines, cancellations, effect order, lifecycle values and
replies. The 38 Stop samples and the 53 admission and source-end samples
also matched byte for byte, including zero heap allocations in every sample.
Each allocation probe repeats on independently prepared machines.
[Public replay](../session-policy-20261206/replay.jl) · [Stop probe](measure-stop.jl) · [Admission probe](measure-admission.jl)

The 48-phase probe found one difference. Construction grew from 1,600 B in
four allocations to 1,648 B in five with the extra protocol instance.
All eight payload-bearing native commands took **0 B and 0 allocations** from
submission of an already-owned request through effect handling, completion
and typed reply delivery after warmup. The tests cover both inline and
streamed ndarray payloads. Native wire decoding, task scheduling and I/O
are outside that measurement.
[Allocation boundary and typed payload tests](../../../test/media_session_allocations.jl)

The 8,327 machine assertions include fresh, stale and mismatched events during
Quit, launcher loss while readiness is active, direct commands during cleanup
and a second Boot while the publication fence is outstanding. All 54 allocation
and snapshot checks and all 155 private PipeWire core and host checks passed.
The host checks exercise a settled fault's one-time diagnostic.
[Machine tests](../../../test/test_media_session.jl) · [Private-core checks](../../../test/media_session_private_core.jl)

The complete RTC package suite passed 19,133 assertions across 601 test
sets on its checked-in dependency lock (Hsm 0.3.3 and ValSplit 0.1.2).
A registered installation of `dad6329` passed all 140 direct-session
assertions under Linux user systemd, using a private PipeWire core and a
software detector. The fixture covered readiness notification, native Start
and Stop, reattachment, Quit, and interruption of startup.
[Installed-session fixture](../../../test/integration/portable_direct_session.jl)

## Precompilation and dispatch

Both revisions used Julia 1.13.4 on x86-64 Linux (znver3), the standard system
image, default Julia compilation and thread settings, Hsm 0.3.3, and ValSplit
source matching `feeee09`. Each built one RTC package image in an empty
writable depot with the same dependency caches. The startup and Quit probes
each ran in three fresh processes per revision, requiring the built image.
The table shows process medians. Warm timings are the median of 10,000 samples
per process after 100 warmups. Other jobs were active on this host.
[Individual measurements](five-mode-measurements.tsv) · [Startup probe](../../../benchmark/startup_preparing/measure_startup.jl) · [Quit probe](measure-quit.jl)

| Measurement | Two-machine baseline | Five-mode parent |
| --- | ---: | ---: |
| RTC image build, one sample | 109.6 s | 98.8 s |
| Native package image | 110,146,176 B | 111,879,200 B |
| Serialized Julia cache | 2,023,170 B | 2,026,017 B |
| Fresh package import | 1.283 s | 1.261 s |
| First machine construction and Boot, elapsed / JIT | 23.85 / 23.60 ms | 24.86 / 24.61 ms |
| First nine preparation receipts, elapsed / JIT | 21.69 / 21.31 ms | 21.10 / 20.71 ms |
| First complete Quit from Ready, elapsed / JIT | 63.50 / 63.15 ms | 62.62 / 62.28 ms |
| Warm nine preparation receipts | 2.185 µs, 0 B | 1.794 µs, 0 B |
| Warm Quit through the successful reply and publication fence | 3.326 µs, 0 B | 2.966 µs, 0 B |

Fresh calls include JIT for the concrete probe itself. Each Quit sample starts
from a newly prepared Ready session outside its measured interval and checks
the order of all seven cleanup effects and the final publication fence.
The native image grew by 1.57%. First calls still spent most of their time in
JIT on both designs. A single build per revision gives insufficient evidence
for a build-time speedup.

The historical startup probe fetched tickets via `something(machine.effect)`.
That optional property access took 1,728 B in nine allocations over nine
receipts on both revisions. Changing the read to the production owner's
`current_effect(machine)` brought the same measurements to zero while retaining
the same ticket snapshots and checking the same effects. Reading but omitting
the snapshot writes gave the same results with either accessor. The revised
probe selects the owner accessor when the tested RTC provides it and supports
the original accessor on earlier revisions.

The five-mode parent gives the operator and the code a single answer to
“What mode is the RTC in?” The price is explicit receipt routing and command
availability checks. Across the four production source files the prototype
adds 76 net lines. The design benefit is concentrated in the parent and in
the separation of a successful Quit from its transport fence.

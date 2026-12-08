# What belongs in the RTC session state machine?

The parent decides **which requests the session may accept, and what it must
do if something goes wrong**. The worker owns the individual native actions.
Its acknowledgement already identifies the requested action, the command it
belongs to and the particular attempt. Acknowledging the first of two actions
is enough to issue the second. A separate state earns its place when a change in admission, interruption or
recovery policy would otherwise be hard to see.

The original machine used one state per acknowledgement in several procedures.
Extracting just installed readiness reduced the parent from 42 to 38 declared
states. This prototype removes another 25 and retains the readiness child.
Of the remaining 13 parent declarations, 11 can be current. The other two,
`Managed` and `Admitted`, share event handling across descendants. The new
parent has 74 event handlers, down from 101. No new phase field, step counter,
workflow interpreter or operation journal was added. [Parent implementation](../../../src/media_session/machine.jl)

## Parent policy

| Responsibility | States that can be current | Why the distinction matters |
| --- | --- | --- |
| Startup and admission | `Offline`, `Configuring`, `InstalledReadiness` | Boot begins preparation. The launcher can admit once preparation finishes. Installed admission instead requires the designated controller's published held-status proof. |
| Admitted operation | `Ready`, `Running`, `Executing` | A ready session accepts Start and Reset. A running session accepts group controls. While a command is in flight, another command cannot take its place and read-only Status falls back to the cached observation. |
| Normal shutdown | `ShuttingDown`, `PublishingQuit` | A cleanup failure may require compensation or emergency disconnect. Once cleanup has succeeded and the Quit reply is issued, loss of an owner is expected. The remaining work is to check that the reply was published. |
| Fault handling | `Fault`, `EmergencyDisconnect`, `HeldFault` | Fault cleanup is still doing work. Emergency disconnect rejects a new Quit and waits for transport retirement. The settled fault can be reported once and can accept shutdown. |

```mermaid
flowchart LR
    O[Offline] -->|Boot| C[Configuring]
    C -->|launcher admits| R[Ready]
    C -->|controller verified| I[InstalledReadiness]
    I -->|publication confirmed| R
    R -->|Start| E[Executing]
    E -->|sources running| U[Running]
    U -->|Stop| E
    E -->|sources and graphs held| R
    S[ShuttingDown] -->|cleanup acknowledged| P[PublishingQuit]
    P -->|publication settled| O
    F[Fault] -->|cleanup settled| H[HeldFault]
    F -->|emergency retirement| D[EmergencyDisconnect]
    D -->|retirement settled| H
```

The figure shows the main paths. Shared handlers route Quit to shutdown and
required resource loss to fault handling from the applicable states. Group
control, reset, and queries also pass through `Executing`. The existing
five-state readiness child includes its inactive state. Each of its four
active phases waits for a different participant or message. Entering Ready
requires the final confirmation, even though the preceding Status reply to
the designated controller already says Ready.

## What disappeared

| Former parent states | Where progress is recorded now |
| ---: | --- |
| 3 startup steps | `Configuring` uses the active effect and the existing warmup flag to distinguish preparation, verification and waiting for launcher admission. |
| 12 ordinary command steps | `Executing` advances the acknowledged effect for the current command. A completed graph run issues a source run for Start but finishes a group request for group control. A completed graph hold finishes Stop but begins source reset for Reset. |
| 7 shutdown steps | `ShuttingDown` follows the fixed source-first cleanup order. The final publication remains a separate state because its error policy changes. |
| 3 fault cleanup steps | The failed or acknowledged effect identifies the recovery action. A failed source hold disconnects. A failed graph hold still allows link withdrawal. |

For example, Start crosses two native boundaries. In Ready the owner issues
`RunGraphs` and enters `Executing`. A matching graph acknowledgement issues
`RunSources`, with no change of parent state. Only the matching source
acknowledgement permits transition to Running. A late graph reply cannot
advance the command a second time. Stop still publishes the held lifecycle
at the original source-hold boundary while waiting for graph hold. These are
observable ordering decisions, preserved independently of the diagram.

A submachine is useful for the installed readiness conversation. Splitting
every command into another machine would give each procedure another active
state to maintain without removing its need to correlate acknowledgements.
There is one owner and one outstanding effect. Start requires the graph
acknowledgement before it can run the sources. Quit cancels the active command
before it starts holding resources. Giving Start and Quit orthogonal regions
would introduce coordination for an ordering the single owner already enforces.
The existing ingress protocol, which accepts and retires controller requests
while a command is in progress, is an example of a separately progressing
component. The parent calls the readiness child synchronously and keeps
authority over lifecycle and cancellation.

Eleven is the number of possible current states in this implementation.
For a lifecycle diagram shown to operators, the existing
reported modes (Offline, Configuring, Ready, Running and Fault) describe the
session. The implementation also has to decide what to do with a second
command, a late confirmation, or an owner disappearing during shutdown.

The clearest tradeoff is launcher admission. A distinct `AwaitingAdmission`
would make the instant at which the launcher is allowed to admit visible on
the diagram. Here the `Configuring` handler checks that this is a launcher
session, warmup has finished and there is no outstanding work. That predicate
is small, but the diagram alone no longer answers when Admit becomes legal.
Likewise, a reader tracing an ordinary command now follows the command and
its outstanding action in one completion handler. Both choices are open to
review independently of the number of states.

## Comparing behavior

The same [replay](replay.jl) ran in three separate Julia 1.13.4 processes,
each loading its own RTC revision with Hsm 0.3.3 and patched ValSplit
`feeee09`. The ticket-driven version (`e61570c`), readiness extraction with
inline storage (`e0cbaad`), and simplified parent (`bf6414b`) emitted
identical output at all 442 checkpoints. The final typed-receipt revision
(`9f9500f`) reproduced the same bytes. Every line records the externally
reported lifecycle, warmup, operation epoch and serial, absolute deadline,
mutation/fault facts, pending and cancelled work, and replies. The script
does not consult the private active state or translate names.

The replay covers both startup routes, commands from Ready and Running,
stale completions, every Quit action failing before and after submission,
and expiry during fault cleanup. The unit tests also exercise a partially
completed Stop. Holding sources publishes Ready while graph hold is still
outstanding. A failed unsubmitted graph hold can return the command handler
to Running. A later group command must still return there. This is why the
original command's entry state matters independently of the last lifecycle
published to clients. This inherited case can leave the public Ready lifecycle
and the private Running handler in disagreement. Both versions exhibit it.
[Behavior tests](../../../test/test_media_session.jl)

The full package suite on the compact parent (`bf6414b`) passed all 16,397
checks in 589 sets under its checked-in dependency lock. This run preceded the
localized receipt-storage correction. On the final source (`9f9500f`), the
controller and allocation selectors passed 5,650
checks across 33 test sets. The private PipeWire core and native host selectors
passed a further 92 and 63 checks respectively. They exercise discovery,
cancellation, cleanup and host termination with the matching software PipeWire
backend. The replay and these selectors used the standard Julia system image.

Both the independently registered readiness extraction (`50bc6b8`) and the
final compact parent (`9f9500f`) passed all 140 checks in the installed
direct-attachment fixture. Each Linux systemd run used a private PipeWire core,
a software detector and a Git-tree-pinned RTC in a disposable registry. It
published a live Ready locator, exercised operator control and native Quit,
checked capture-loan return, withdrew discovery after a forced exit and
rejected a mismatched provider thread placement. The direct fixture ran with
cached dependencies independently of the cold-install CLI tests. These are
software integration runs. [Installed fixture](../../../test/integration/portable_direct_session.jl)

To repeat the replay, run the same file with each package environment.
The expected SHA-256 of stdout is
`7338f83e75e2d2203d31049c9d883bc0bb2e9f5c34fc7613037b3b327c59b2b8`.

```sh
julia --startup-file=no --project="$ticket_project" "$replay" > ticket.trace
julia --startup-file=no --project="$child_project" "$replay" > child.trace
julia --startup-file=no --project="$policy_project" "$replay" > policy.trace
cmp ticket.trace policy.trace && cmp child.trace policy.trace
```

For comparisons that include the lifecycle hierarchy prototype, pass
`--omit-warmed` to the replay on both revisions. The prototype represents
that startup phase in its active state. Warmup and Admit replies are
included in both trace formats. The hash above uses the historical format.

## Steady-state allocation checks

On Linux x86-64 and Julia 1.13.4, preparation and the installed handshake
through public Ready each used **zero heap bytes and zero allocations** when
warmed. The controller fixture includes issuing, submitting and completing
the nine preparation actions. It constructs the normalized Status request,
accepts an already-owned proof and delivers the correlated reply through the
same typed visitor as the session owner. [Regression test](../../../test/media_session_allocations.jl)

A separate check measured all 21 successful completion steps across Start,
Stop, Reset, group control, Status, source end and Quit. It reads the current
work record, constructs the typed completion and dispatches it. Command
submission, worker execution and payload construction are outside this
measurement. Three full cycles warm each concrete case. Both measured cycles
reported **0 bytes, 0 allocations** on all 21 steps. The first compact version
boxed three receipt payloads at 16 bytes each. Keeping the typed result in
the completion handler removed those allocations. Retaining a Boolean reply
in the existing bounded slot also removed the prior 64-byte allocation
during Quit. An additional test checks delivery of that Boolean reply.

The native service still allocates in other operations. In the readiness
comparison, normalizing the incoming native request took 128 bytes, and
encoding and validating a Status reply took 21,312 bytes. Constructing a
machine and requesting an owned vector of replies also allocate.
[Command measurement](command-allocations.jl) · [Per-step results](command-allocations.tsv)

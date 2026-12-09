# Single-owner dispatch for the RTC session

The [rebase record](rebase.md) covers the current-main integration and subsequent corrections.

The original isolated worktree `experiment/rtc-owner-dispatch` branches from the clean
direct-admission prototype at `8183403`. The RTC implementation is `3e09cac`.

The task running the session’s AgentInvoker owns the lifecycle, native command
ingress and retirement machines. The machines still decide which commands
are allowed, whether an interrupted operation has an unknown outcome, and
which cleanup runs next. The change is in how effect workers report facts
and obtain permission to write. Exclusive task ownership serializes HSM
dispatch without a mutex. The HSM state and transition definitions are
identical to the direct-admission baseline.

## Ordering at a native write

1. A cooperative effect task prepares a request and waits in a slot shared
   by the session’s effect tasks. Parallel bootstrap workers use the same slot.
   Native callbacks continue to enqueue observations while workers wait.
2. The owner first records Quit progress already observed by the worker, then
   drains native observations and applies expiry. A staged Quit or required loss
   can retire the operation before its proposed write.
3. To service a write, the owner checks the active session, operation, epoch,
   effect and endpoint binding. A command with a relative wire budget receives
   the time remaining on its original deadline when the owner encodes it.
   The owner checks fresh time again, records submission in the HSM, and calls
   the native setter in the same turn.
4. The worker receives the result. A native send that throws still counts as
   submitted. The request is serviced once, including when the setter throws
   an interrupt. Cancellation and session close wake blocked workers. A retired
   job cannot use the slot of its successor.

The slot and its condition are allocated once per session. The supported
worker model uses cooperative tasks on the session’s OS thread. Native
read-only queries, startup topology construction and emergency transport
teardown remain effect work. PipeWire synchronization and the existing
native callback queue retain their own responsibilities.
[Agent duty cycle](../../../src/media_session/session.jl) · [Request service and native send](../../../src/media_session/transport.jl)

## Software verification

A paired private-core probe staged Quit, then gave a worker one turn with a
pending native write before invoking the Agent. On the baseline the worker
returned from the send and the HSM already recorded submission. On the
prototype the worker waited with the submission flag clear. The next owner
turn processed Quit and cancelled the worker. Both runs used a disposable
control Filter and the same event order. The host regression also covers
session close while a worker waits.
[Private-core host regression](../../../test/media_session_host.jl)

The behavioral replay matched all 438 direct-admission checkpoints byte for
byte, including startup, explicit Start, Stop, Quit, recovery, deadlines,
cancellations and replies. Focused transport tests cover three contending
workers, stale jobs, binding replacement, exact deadline equality, a shorter
per-command budget, and Quit diagnostics for acknowledged and unsent targets.
[Lifecycle replay](../session-policy-20261206/replay.jl) · [Transport regression tests](../../../test/media_session_transport.jl)

The full locked RTC package suite passed 18,574 assertions in 607 test sets
on Julia 1.13.4. The installed direct-session fixture passed 148 assertions
using the registered source for `3e09cac`. It exercised Status, Start, Stop, native Quit, failed
admission and locator withdrawal after process death. The host tests passed
90 assertions, including cancellation with a real pending PipeWire write.
The offline package-image workload passed all three checks. A fresh process
restricted to existing images passed all 207 transport and allocation assertions
in the patched-ValSplit environment.
[Installed direct-session fixture](../../../test/integration/portable_direct_session.jl) · [Offline workload](../../../test/precompile_workloads.jl)

## Warmed allocation boundary

Measurements used Julia 1.13.4 on x86-64 Linux, the standard system image,
one default thread and no interactive thread. The focused comparison uses
Hsm 0.3.3 and ValSplit patched at `feeee09`.

| Measured path | Heap bytes | Allocations |
| --- | ---: | ---: |
| Ten cooperative handoffs on an existing job with a prepared PipeWire POD, through owner authorization, a synchronous test setter and worker acknowledgement | 0 | 0 |
| Lifecycle preparation and admission on both startup routes | 0 | 0 |
| Each of the eight owned payload command types from submission through typed reply delivery, following either startup route | 0 | 0 |

The handoff measurement warms the same two task roles and verifies that all
ten writes ran and that the HSM recorded submission. The test setter isolates
the cost added by the handoff. Session and task construction, native binding
validation, protocol encoding and decoding, exceptions, and PipeWire I/O are
outside those counts. Authorization introduces an owner turn; the allocation
tests do not measure the additional scheduling latency.
[Cooperative handoff fixture](../../../test/media_session_transport.jl) · [Command and startup fixtures](../../../test/media_session_allocations.jl)

## Reproduction

From the RTC worktree, the following commands run the locked package suite
and the focused transport and allocation checks. For the latter, set
`rtc_project` to an RTC project with Hsm 0.3.3 and the patched ValSplit
source. The final command loads that project's existing package image.

```sh
julia --startup-file=no --project=. -e 'using Pkg; Pkg.test(; allow_reresolve=false)'
julia --startup-file=no --threads=1,0 --project="$rtc_project" -e 'using PipeWireAORTC'
julia --startup-file=no --threads=1,0 --compiled-modules=strict --pkgimages=existing --project="$rtc_project" -e 'include("test/media_session_transport.jl"); include("test/media_session_allocations.jl")'
```

The registered-installation selector includes the direct-session fixture
when invoked with `--direct-session`. It builds from Git and uses a Linux
user systemd manager, a private PipeWire core and a software detector.
[Registered installation](../../../test/runtime_install_registry.jl) · [Direct session](../../../test/integration/portable_direct_session.jl)

## Two-state command ingress

On `experiment/rtc-two-state-ingress`, the gate enters `Closing` when it
accepts Quit for dispatch. The pending and superseded requests retain their
own identities and deadlines. Compared with main at `3a96d006`, replaying
the same ingress cases produced identical ordered actions and published POD
bytes. The comparison mapped the former idle and busy substates to their
respective admission phase. The lifecycle replay also matched all 6,485
state observations and 587 replies across 22 cases. All 314 focused ingress
assertions and 171 private PipeWire core host assertions passed.

Warmed measurements used Julia 1.13.4 on x86-64 Linux, one thread, the
standard system image, and a cached clock before either deadline. Each cell
gives heap bytes / allocations for one call.

| Call and outstanding work | Main | Two-state prototype |
| --- | ---: | ---: |
| Timer tick, property write | 336 / 5 | 0 / 0 |
| Timer tick, Quit | 320 / 5 | 0 / 0 |
| Timer tick, Quit and superseded property write | 784 / 10 | 0 / 0 |
| Receive a pre-encoded native Quit, empty gate | 32,256 / 619 | 32,256 / 619 |
| Receive a pre-encoded native Quit, pending property write | 32,480 / 621 | 32,480 / 621 |

The tick now checks each request at its concrete type. The allocation
regression exercises the public `tick!` entry point and checks the retained
requests and queued actions. Run it with
`julia +1.13 --startup-file=no --threads=1 --project=test test/media_session_ingress.jl`
from the RTC checkout. In the separate lifecycle fixture, all eight
warmed Stop/Quit cases from owner submission through reply delivery used
zero heap bytes. [Ingress tests](../../../test/media_session_ingress.jl)

A direct gate caller can observe a difference after a malformed completion.
If Stop expires while the caller submits a mismatched reply for the
superseded group, both gates throw. A caller that catches the error and
immediately submits another ordinary command sees `EBUSY` on main and
admission on the prototype because the pending slot is empty. The session
owner constructs replies from the correlated request and closes the session
if an exception escapes. [Owner implementation](../../../src/media_session/session.jl)

## Lifecycle hierarchy

The prototype on `experiment/rtc-admitted-hierarchy` starts from
`f7961861`. It replaces the stored `Machine.warmed` field with two
children of `Configuring`. Code inspecting the active leaf during startup
now sees `Preparing` or `AwaitingAdmission`. Public Status and Warmup
replies still report `Configuring`. The `Admitted` parent shares command
handlers between `Ready` and `Running`. Ingress queues its initial records
on entry to `Open`. The retirement transition that accepts Quit queues
cancellation and the first source Hold.

On Julia 1.13.4 (Linux x86-64, one Julia thread, standard system image),
the lifecycle comparison matched 6,485 state observations and 587 replies
in 22 cases. The comparison mapped only the new startup leaf and dispatch
source names to `Configuring`. The 438 records from the
[policy replay](../session-policy-20261206/replay.jl) matched byte for byte
with `--omit-warmed` on both revisions. The 709 ingress records, including
published POD bytes and ordered actions, also matched. The private
PipeWire host passed 171 assertions.

After warmup both startup paths, the payload command round trips and the
eight Stop/Quit owner-side submission-through-delivery cases used zero
heap bytes. Cached Status delivery and refusal of a busy property request
also used zero bytes and zero allocations in both admitted modes, with the
original request still pending. [Allocation fixtures](../../../test/media_session_allocations.jl)

## Retirement outcomes and package-image dispatch

The December 8 comparison used RTC main at `86517cf6` and the same source
with the retirement handoff, session workloads and Hsm 0.3.4 (package tree
`fdaa2260236d3b5457da85b8e13227c8a6b4db10`). RTC accepts Hsm from 0.3.4
through later 0.x minor releases. The core, graph and science manifests
record the exact Hsm tree used for verification. The lifecycle still owns
the static transitions to Offline and Fault. Retirement reports Offline when
it queues the successful Quit reply and publication effect. A failed or
expired Quit, or a required owner loss during Quit, can report Fault.
Stale receipts, fault compensation and the final publication acknowledgement
leave the confirmed mode alone. The handoff uses no additional instance field.

The two revisions produced byte-identical lifecycle observations (6,485),
ordered replies (587) and case markers (22). The [policy replay](../session-policy-20261206/replay.jl)
also matched all 438 records, and the ingress fixture matched all 699 wire
and action records in this run. The existing owner-side allocation fixtures
covered Stop, Quit, busy commands and payload-bearing command delivery.
The ten successful preparation and admission receipts consumed zero warmed
heap bytes in all five measured traversals per revision.

The following first-call measurements used fresh Julia 1.13.4 processes on
Linux x86-64 with one Julia thread, the standard system image, stock Julia
command-line options for optimization and the repository's MediaSession
optimization setting. Each process loaded an existing RTC native image.
The values are milliseconds of compilation inside the standalone call.
Construction includes Boot. Native effects were supplied as in-memory receipts.

| RTC source and Hsm | Lifecycle construction | Ingress construction | Ingress tick | Quit submission with receipt time |
| --- | ---: | ---: | ---: | ---: |
| Main, registered 0.3.3 | 70.84 | 55.34 | 4.19 | 5.89 |
| Main, Hsm `a3a3d68` | 5.12 | 4.31 | 2.82 | 4.38 |
| Revised RTC, registered 0.3.3 | 71.82 | 60.64 | 0 | 0 |
| Revised RTC, 0.3.4 | 0 | 0 | 0 | 0 |

The nine preparation receipts and the installed admission receipt showed
zero first-call compilation in all four runs. The RTC native image was
107,321,208 bytes on main and 104,937,792 bytes with the complete change.
One package build and import with cached dependencies took 89.8 s and
118.8 s respectively. Other host activity overlapped these single builds,
so the timings do not isolate the cost of the added workloads. The check
covers the session methods in the table. Live service startup through Ready
has a separate [deployment measurement](../gpi2-default-admission-20261208/README.md).

To repeat the [native image test](../../../test/media_session_pkgimage.jl)
from the RTC checkout, run the following in separate processes.

```sh
julia +1.13 --startup-file=no --threads=1,0 --project=. -e 'using PipeWireAORTC'
julia +1.13 --startup-file=no --threads=1,0 --compiled-modules=strict --pkgimages=existing --project=. test/media_session_pkgimage.jl
```

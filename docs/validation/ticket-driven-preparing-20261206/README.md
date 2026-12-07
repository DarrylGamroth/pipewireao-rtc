# Tracking RTC preparation with the outstanding effect ticket

The experiment compares the local PipeWireAORTC 0.7.35 machine at
`c147e265` with `2cf4b622` on `experiment/ticket-driven-preparing`.
The separate commit `5a9a751` adds the measured precompile workload.
Both machine variants come from the same source tree. Thirteen uncommitted files in the
operator's checkout were excluded. Its local `main` was 68 commits behind
its tracking ref. The original state count and measurements apply to this
revision.

## Which states carry behavior?

Before admission, only one preparation effect can be outstanding. All nine
steps admit the same requests, share one absolute startup deadline, and have
the same rules for failure, loss and Quit. The old machine encoded progress
twice, in its active child of `Preparing` and in the ticket that the native
worker must return. The prototype keeps `Preparing` active, accepts a
matching on-time completion, then issues the next effect in the same
run-to-completion step. It adds no field. Each receipt still requires a
separate dispatch. The last receipt sets `warmed` and enters
`AwaitingAdmission` in launcher mode or issues `VerifyAdmission` and enters
`VerifyingAdmission` in installed mode. [Implementation](../../../src/media_session/machine.jl)

| | Original machine | Ticket-driven preparation |
| --- | ---: | ---: |
| Declared lifecycle-machine states, excluding the implicit root | 51 | 42 |
| Lifecycle-machine event handlers | 110 | 102 |
| Preparation effects and acknowledgements | 9 | 9 |
| State transitions between the first and last preparation tickets | 8 | 0 |

Hsm tracing and `Hsm.current` now report `Preparing` for all nine tickets.
For a detailed progress display, use the effect kind and ticket serial. On
expiry, use the retired ticket because the machine already holds the first
compensation ticket when its transition finishes. The November idle probe
now captures that ticket and checks both its kind and deadline. With a
3 s injected deadline, its hook on each revision identified `CaptureSources`
and observed settlement in `HeldFault`. The historical timing samples
belong to the original state hierarchy. [Expiry probe](../session-agent-idle-20261122/benchmark.jl)

## Behavioral comparison

- For launcher and installed startup, replayed all nine tickets, advanced
  an injected clock across turns, decoded native Status replies, attempted
  early Admit, and delivered mismatched and duplicate receipts. Both paths
  remained publicly `Configuring` through preparation and then followed
  their own admission handshake through `Ready`.
- At each of the nine steps in both modes, injected six interruptions covering
  effect failure, required-resource loss, owner Tick at the deadline,
  completion stamped at the deadline, timely completion processed at the
  deadline, and Quit. Checked which ticket was cancelled, one-shot delivery,
  replacement effect and epoch, failure reason, and fencing of late receipts.
- All 4,335 MediaSession checks in 26 testsets passed on each revision with
  both the repository lock and the patched ValSplit overlay. Comparing 169
  recorded checkpoints between revisions yielded 54 changed private state
  labels (three checkpoints per effect per mode). Every other recorded
  field matched. The archived selectors and receipts reproduce this comparison.
  [Test cases](../../../test/test_media_session.jl) · [Parity evidence](startup-preparation-parity.tar.gz)
- Using a disposable native PipeWire core, both revisions passed the same
  92 checks for owner discovery and startup cancellation, registry progress
  and link timeout, owned link cleanup, reporting a settled fault, and
  cleanup after a bound-object failure. These are controller and private-core
  software checks. Instrument startup to held Ready, hardware and accelerator
  execution were outside the measurement. [Private-core selector](../../../test/media_session_private_core.jl)
- The repository's full `Pkg.test(; allow_reresolve=false)` passed on the
  simplified machine with its original workload and repository lock (15,850
  checks, 583 test summaries). The 4,335-check selector also passed on the
  simplified machine with the added workload, loading its patched-ValSplit
  image in strict mode. [Suite, private-core, expiry and compilation logs](verification-logs.tar.gz)

## Package-image comparison

Both arms use stock Julia 1.13.4 on the same Linux x86-64 host, the standard
system image, Hsm 0.3.3 and the same patched ValSplit `feeee09`. Only the RTC
package image was rebuilt. Three builds per arm used fresh writable caches
and prebuilt dependencies. Fresh processes verified the mapped native image,
then measured import, construction including Boot, and all nine installed
preparation acknowledgements. Acknowledgements use the production machine
type and `complete!` entry point with synthetic `EffectCompleted{Nothing}`
records. The timer includes the calling benchmark method, whose first
invocation also compiles. The warmed driver retains the nine tickets in a
preallocated buffer and checks the `VerifyAdmission` ticket afterward.
Its allocations include RTC tickets and the benchmark path. [Harness, environment and raw measurements](../../../benchmark/startup_preparing/README.md)

| Median of three independent images and fresh processes | Original machine | Ticket-driven preparation |
| --- | ---: | ---: |
| RTC image build, s (range) | 97.7 (95.5–125.3) | 160.0 (87.4–165.5) |
| Native image, MiB | 122.30 | 117.50 |
| ELF machine code (`.text`), MiB | 8.36 | 8.12 |
| Serialized cache (`.ji`), bytes | 2,020,102 | 2,018,825 |
| Import, s (JIT, ms) | 1.339 (14.7) | 1.297 (15.3) |
| Constructor including Boot, ms (JIT, ms) | 10.78 (10.49) | 11.81 (11.53) |
| First nine acknowledgements, ms (JIT, ms) | 45.96 (45.30) | 125.03 (124.12) |
| Warm constructor, ns | 401 | 411 |
| Warm nine acknowledgements, µs | 3.05 | 4.37 |
| Warm constructor allocations / bytes | 7 / 800 | 7 / 800 |
| Warm nine acknowledgements allocations / bytes | 20 / 1,184 | 20 / 1,184 |

The prototype's native image was 4.80 MiB smaller (3.9%). Builds were slower
in two pairs and faster in one on a shared host. Import and construction also
varied. The first nine acknowledgements, however, took an additional
73–81 ms of JIT in **every** pair. A separate trace on the same images
found eight additional `_issue!` specializations, one for each successor
from `ConnectOwners` through `HoldGraphs`. Both arms compiled the testing
driver and seven ticket-constructor signatures. The new handler obtains the
next effect from the existing ticket's `AbstractEffect` field. The trace
explains where the extra first-use compilation went. The warmed traversal
also cost an extra 1.06–1.32 µs across the nine acknowledgements in the
three pairs. [Trace entries](../../../benchmark/startup_preparing/cold_issue_specializations.tsv)

### Compiling the nine receipts into the RTC image

In a separate comparison, both source trees received the same deterministic
`@compile_workload` at the end of `src/media_session/session.jl`. It constructs
an installed machine, supplies nine successful receipts, and checks that the
next ticket is `VerifyAdmission`. No native session is opened. Each arm used
one new image and three fresh Julia processes. Each
process ran the same import, Boot, acknowledgement and warmed probes as
above. [Per-process measurements](workload-measurements.tsv)

| With preparation exercised during precompilation | Original machine | Ticket-driven preparation |
| --- | ---: | ---: |
| Image build, s (one build) | 88.02 | 87.05 |
| Native image, MiB | 122.35 | 117.60 |
| Serialized cache, bytes | 2,021,697 | 2,020,420 |
| First nine acknowledgements, median ms (range) | 16.86 (16.41–17.24) | 16.18 (15.81–16.25) |
| Compilation within those acknowledgements, median ms | 16.42 | 15.72 |
| Warm nine acknowledgements, median µs | 2.90 | 3.98 |
| Warm nine acknowledgements allocations / bytes | 20 / 1,184 | 20 / 1,184 |

The separately traced first traversal compiled just the benchmark's
`Main.acknowledge!` on each revision. On this fixture, the targeted workload
eliminated the extra first-use compilation and retained a 4.76 MiB smaller
native image for the ticket-driven machine. The original design also benefited
from the workload. The single image per arm limits what this second comparison
can establish about build time. The warmed difference persisted, about 1 µs
per entire preparation.

To reproduce the additional workload comparison, use disposable checkouts
at `c147e265` and `5a9a751`. Apply just the workload commit to the former
with `git cherry-pick --no-commit 5a9a751` there, then run the same image
harness on these two checkouts. For the original comparison, use
`c147e265` and `2cf4b622` directly. [Workload source](../../../src/media_session/session.jl)

## Submachines and orthogonal components

Use a named state where it changes which events are legal, who may acknowledge
them or what compensation is safe. For example, a failed source hold during
fault handling requires emergency disconnect. A failed graph hold can proceed
to withdrawing links. Combining those two states would move a real policy
distinction into the failure handler. [Fault handling](../../../src/media_session/machine.jl)

The installed readiness handshake would be a reasonable *submachine* if
the parent diagram needs to be smaller. The parent could activate it on
installed admission and await ready, failure or cancellation. Inside it,
a designated controller must request Status, the machine must obtain held
proof, publication must succeed, and a final confirmation must complete.
Those inputs and outputs give it a testable boundary. A submachine for the
nine strictly ordered preparation effects would still need exactly the
progress already present in their tickets.

The **QP/C orthogonal component** pattern fits two protocols that must retain
state at the same time. A single owner forwards selected events synchronously
to a component and queues notifications back for a later owner turn, avoiding
reentry. RTC's `Ingress.Gate` tracks requests,
retirement and closing while the lifecycle machine can be configuring, ready
or running. `Session.drain!` coordinates the two and drains bounded actions.
Starting another task or making Hsm support multiple active regions would
add no independent progress to this nine-step sequence. The submachine and
component proposals are design assessments. The image comparison measures
ticket-driven preparation. [Ingress machine](../../../src/media_session/ingress.jl) ·
[Session owner](../../../src/media_session/session.jl) ·
[Quantum Leaps, Orthogonal Component, Rev. D](https://www.state-machine.com/doc/Pattern_Orthogonal.pdf)

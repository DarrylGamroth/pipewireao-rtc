# Payload commands from submission through reply delivery

The baseline is the two-machine prototype at `fc8fd2f`, and the revised
implementation is `9879b51`. The lifecycle and readiness machines handle
the same events on both revisions.

## What allocated

Julia's allocation profiler identified one effect object at the point where
each of the eight command paths issued native work. The pending ticket stored an
`AbstractEffect`, so retaining a new effect such as `RunGraphs("science", true)`
boxed the wrapper. The property dictionary, file dimensions and ndarray
data were already owned by the submitting side. A timely ndarray refusal
also constructed a Julia type expression while classifying the completion.
The four extra allocations in that branch accounted for 160 B.

| Warm owner turn | Baseline bytes / allocations | Revised bytes / allocations |
| --- | ---: | ---: |
| StartGroup, StopGroup (each) | 32 / 1 | 0 / 0 |
| Properties | 16 / 1 | 0 / 0 |
| PropertyGeneration, ParameterGeneration (each) | 32 / 1 | 0 / 0 |
| SetProperties, including a dictionary with a concrete scalar type | 32 / 1 | 0 / 0 |
| SetParameter, file-backed | 64 / 1 | 0 / 0 |
| SetParameterNdArray, inline vector | 96 / 1 | 0 / 0 |
| SetParameterNdArray, streamed three-dimensional array | 128 / 1 | 0 / 0 |
| SetParameterNdArray, timely refusal of an inline vector | 256 / 5 | 0 / 0 |

The immutable ticket now holds the native names and references directly.
The adapter visits the concrete effect while the session owner or its job
holds the ticket. Completion uses the effect type for its decision. A caller that explicitly
widens an effect parameter still receives that exact type. Retained and
cancelled receipts continue to carry their original arguments and controller
identity after the machine begins new work. The native ndarray keeps its
validated format, schema and data together. This allows one ticket layout
to handle arbitrary ranks without copying dimensions or array data on submission.
[Ticket and effect handlers](../../../src/media_session/machine.jl) · [Native execution](../../../src/media_session/session.jl)

## Measurement boundary

Julia 1.13.4 on x86-64 Linux used the standard system image, Hsm 0.3.3 and
ValSplit `feeee09` for the comparison. The full-path allocation selector
used one default thread and no interactive thread. The replay and 48-row
probe used the default thread pools. Each case warmed its concrete
command, payload, acknowledgement, result and visitor. The measured turn on a
fresh Running fixture constructs the `Request`, calls `submit!`, reads the
issued ticket, visits its concrete effect, acknowledges submission for writes,
calls `complete!` and consumes exactly one correlated typed reply through
`foreach_reply!`. Checks cover the reported lifecycle, token, effect identity,
outcome, native reply details and stale receipts after slot reuse. A separate
check delivers the retained job's ndarray after Quit cancels it.
[Allocation and snapshot tests](../../../test/media_session_allocations.jl)

The machine stores three ticket slots. On this build each ticket grew from
96 to 176 inline bytes, and the machine grew from 984 to 1,224 inline bytes.
Construction went from 1,360 B to 1,600 B in four allocations.
An escaping generic read of `ticket.effect` can materialize the wrapper.
Native execution uses the effect visitor. Native I/O, scheduling the effect
task, building result PODs, and encoding the reply have separate costs.

When the measurement also constructs a fresh validated ndarray from an
existing format and data, constructing it and completing the command takes
48 B in one allocation for the inline vector and 80 B in one for the streamed
array. The baseline took 96 B and 128 B respectively. Starting instead from
an encoded native request and decoding it before the same machine turn took
22,768 B in 416 allocations for the inline vector and 25,872 B in 484 for the
stream. The corresponding baselines were 23,040 B and 26,368 B with the same
allocation counts. The native decoder and the machine have different
ownership boundaries.

## Why the lifecycle machine declares twelve states

| States | Behavior |
| --- | --- |
| `Offline`, `Configuring`, `Ready`, `Running`, `Fault` | The five values on the wire. Configuring owns startup, Ready can start or reset, Running accepts group control, and Fault starts recovery. |
| `Managed`, `Admitted` | Shared ancestors. Managed handles resource loss and Quit across active modes. Admitted supplies queries and commands common to Ready and Running. |
| `Executing` | One command owns the pending native work. Status and Groups can use cached facts, while a competing write is refused. |
| `ShuttingDown`, `PublishingQuit` | Cleanup can still fail a Quit. After the successful reply, the remaining publication step can report a transport failure but cannot reverse that reply. |
| `EmergencyDisconnect`, `HeldFault` | One waits for emergency teardown. The other tells the host that recovery has settled and the fault can be reported. |

The declaration count includes those shared ancestors and protocol phases.
The installed readiness handshake has six additional states in its own machine.
[State declarations](../../../src/media_session/machine.jl) · [Host reaction to a settled fault](../../../src/media_session/session.jl)

## Verification

A fresh Julia process requiring the prebuilt patched-ValSplit package image
passed all 54 allocation and snapshot assertions. All 442 behavioral replay
checkpoints matched the baseline. All 38 Stop and 53 admission and source-end
samples also matched and allocated zero bytes. The broader 48-row probe found
only the eight submission improvements and the larger constructor. The private
PipeWire core and host selectors passed 155 assertions. The ndarray codec and
protocol selectors passed 72 assertions, including encoded golden records,
preserved immutable value identity and typed access to the format.
[Replay](../session-policy-20261206/replay.jl) · [Codec checks](../../../test/test_parameter_ndarray.jl)

The full RTC suite passed 17,001 assertions across 599 test sets using the
checked-in Manifest (Hsm 0.3.3 and ValSplit 0.1.2). A registered installation
of `9879b51` passed all 140 direct-session checks under Linux user systemd
with a private PipeWire core and a software detector. These exercised
admission, native Start and Stop, reattachment, Quit and interrupted startup.
[Installed-service checks](../../../test/integration/portable_direct_session.jl)

From the candidate checkout, run the focused selector and the complete package
suite with the matching native prefix. Use the matched environment for the
allocation comparison and the checked-in project for the package suite.

```sh
julia --startup-file=no --project="$rtc_project" -e 'using PipeWireAORTC'
julia --startup-file=no --threads=1,0 --compiled-modules=strict --pkgimages=existing --project="$rtc_project" test/media_session_allocations.jl
julia --startup-file=no --project=. -e 'using Pkg; Pkg.test(; allow_reresolve=false)'
```

# Two RTC machines for lifecycle and installed readiness

This prototype is commit `c483eaa` on `experiment/rtc-lifecycle-simplified`,
branched from the clean three-machine experiment at `2158bef`. The RTC
lifecycle machine handles ordinary commands and an installed readiness
machine owns the proof conversation. Both run on the same session owner.

| Declared states | Three-machine baseline | Two-machine revision |
| --- | ---: | ---: |
| Lifecycle, including shared ancestors | 13 | 12 |
| Installed readiness | 7 | 6 |
| Stop protocol | 4 | 0 |
| Total for these machines | 24 | 18 |

Clients see five lifecycle values in both designs, `Offline`, `Configuring`,
`Ready`, `Running` and `Fault`. The table includes Hsm states used for
shared command handling, shutdown and fault recovery. It excludes the
implicit Hsm roots and the separate transport ingress machine.

## One rule for stopping

Stop already owns one pending native operation. The operation is either
`HoldSources` or `HoldGraphs`, and its serial identifies the acknowledgement
that can advance it. Both stages admit the same commands, share a deadline
and use the same failure policy as other executing commands. The lifecycle
machine can therefore handle the whole request in `Executing`.

SourceEnded first queries the source and requires a completed, non-running
result. It then uses the same two holds as Stop. Between acknowledgements
Status reports the last confirmed RTC lifecycle. A source observation can
already show that the source has stopped while its graph hold is pending.
A rejected graph hold leaves the RTC in Running if it started there and no
mutation was submitted. An uncertain mutation takes the machine to Fault. Quit, resource loss or expiry
retires the outstanding operation and fences later receipts. A successful
final graph hold publishes Ready and emits one reply to the original caller.
Ordinary command completion and refusal both return to the last confirmed
lifecycle. Each command captures its origin once when it begins.
[Lifecycle and shared hold handlers](../../../src/media_session/machine.jl)

The Hsm root now handles the common refusal for commands unavailable in the
active state. Specific handlers still decide admission, cached Status and
Groups, and the special responses for launcher admission and Quit. Events
unrelated to the supplied command propagate unhandled.

## What the readiness protocol proves

Readiness retains phases where the legal sender, accepted event or failure
policy changes. It verifies the installed endpoint, waits for a Status request
from its dedicated controller, checks the actual held resources, waits for
discovery publication and verifies the final confirmation. In that same
dispatch, the parent enters Ready. Queued loss and shutdown events retain
priority over publication.

The proof controller now receives the actual Configuring lifecycle with the
freshly checked Status payload. It can ask for the held proof once after
verification. Extra Status requests from that controller during the proof are
refused. Other controllers keep their existing admission and cached-query
behavior. The native client matches its new request token, endpoint, controller
and operation. The admission code then checks the protocol phase, the held
result and the declared Link count. An old reply with identical Status
details cannot satisfy the fresh request.
Historical handlers in `src/media_session/readiness.jl` at `c483eaa` · [Native proof](../../../src/media_session/admission.jl)

## Comparison

The matched runs use Julia 1.13.4 on x86-64 Linux with the standard system
image, the default thread pools (one default and one interactive thread),
Hsm 0.3.3 and patched ValSplit `feeee09` on both revisions.

- Of 442 existing replay checkpoints, 437 were identical. Two differences
  show SourceEnded retaining Running while the graph hold is outstanding, one
  on each startup route. Three show Configuring on the held Status reply and
  the lifecycle recorded when each of two proof operations began. Both
  revisions use the same wire schema and enter Ready after admission. [Shared replay](../session-policy-20261206/replay.jl)
- The 38 warmed Stop samples matched the three-machine baseline byte for byte,
  including the reported lifecycle, allocation count and bytes. All used zero
  heap allocations. [Stop probe](measure-stop.jl)
- Across the broader 48-phase comparison the only allocation change was
  construction, from 1,408 B in five allocations to 1,360 B in four. Running
  the earlier driver on this revision requires updating its expectation for
  the proof reply to Configuring. The original driver is at commit `e961378`
  in `docs/validation/command-sequences-20261206/measure.jl`.

### Cached Status and Groups

The baseline builds a typed reply anew from a snapshot with an unknown
Julia type. An allocation trace on cached native Status identified both the
boxed native payload and the boxed request. The revision stores native
payloads in the same concrete form in an observation and a pending reply.
A cached request supplies its own token, operation and lifecycle. It reuses
the existing payload. Input observations still accept arbitrary Julia values,
and reply visitors still receive the typed `Reply` and original payload.
The same four cached-observation assertions failed on `b3164a6` and passed
on the final code. A separate regression covers a payload that itself happens
to have the private storage type.

| Warm owner operation | Three-machine baseline | Two-machine revision |
| --- | ---: | ---: |
| Publish an observation from two already-owned native facts | 32 B, 1 allocation | 0 B |
| Serve and visit cached native Status or Groups | 80 B, 2 allocations | 0 B |
| Serve and visit a missing fact in an empty observation | 64 B, 1 allocation | 0 B |
| Collect both native payloads and publish them | 5,040 B, 144 allocations | 5,008 B, 143 allocations |

The 53 additional command and receipt samples included all twelve busy command
families, repeated requests from the proof controller, cached Status from another
controller and stale SourceEnded receipts. All measured zero allocations on the
revision. Native collection, decoding and I/O have their own costs. [Admission and source-end probe](measure-admission.jl)

Custom Julia replies can still allocate. For a named tuple, an existing vector
and a nested reply, ordinary completion plus typed delivery used 112, 64 and
176 B respectively, compared with 112, 80 and 176 B on the baseline. Delivery
alone increased from 48 to 80 B, from 16 to 64 B and from 80 to 112 B as some
work moved from completion to the visitor. The eight existing payload-bearing
command submissions in the broad probe allocated 16–96 B each at this revision.
A subsequent change removes those allocations through typed reply delivery.
[Payload command measurements](command-allocations.md)

Reading the private machine observation field directly now exposes the stored payload
representation. Native Status, Groups and the `observe!` interface keep their
existing data formats.

The maintained tests exercise command refusal, stale successes and failures,
source-end proof interrupted by Quit, both time sources at the exact deadline,
matching the native request identity and retaining arbitrary nested reply
data. The allocation fixtures warm concrete handler calls with prebuilt
requests and results before measuring production dispatch and typed reply
delivery.
[Behavior tests](../../../test/test_media_session.jl) · [Allocation tests](../../../test/media_session_allocations.jl)

### Package and installed service checks

With the patched ValSplit environment, a process requiring the prebuilt
package image passed 6,226 MediaSession assertions. The private PipeWire
core and native host tests passed 155 assertions with one default thread
and no interactive thread.

The full RTC package suite passed 16,969 assertions across 597 test sets on
the checked-in Manifest. The registered build of `c483eaa` also passed all
140 installed-service assertions
with a software detector, a private PipeWire core and Linux user systemd.
The test exercised installed admission, Start, Stop, reattachment, Quit and
interrupted startup. Both the package and installed-service tests used
Hsm 0.3.3 and ValSplit 0.1.2. [Installed test](../../../test/integration/portable_direct_session.jl)

### Reproducing the checks

Use the baseline and candidate worktrees with separate Julia environments
that pin the same Hsm and patched ValSplit sources. Run the existing
`replay.jl` and `measure-stop.jl` in each environment. Compare stdout line by
line. The expected differing replay rows, counted from one, are 25, 52–54
and 68. Use the candidate's admission probe in both environments, passing
`Ready` for the baseline and `Configuring` for the candidate. The native
cache test measures publishing the facts and serving the replies, including
cases where either fact is absent.

```sh
julia --startup-file=no --project="$rtc_project" docs/validation/session-policy-20261206/replay.jl
julia --startup-file=no --project="$rtc_project" docs/validation/lifecycle-protocols-20261206/measure-stop.jl
julia --startup-file=no --project="$rtc_project" docs/validation/lifecycle-protocols-20261206/measure-admission.jl Configuring
julia --startup-file=no --project="$rtc_project" test/media_session_allocations.jl
julia --startup-file=no --project=. -e 'using Pkg; Pkg.test(; allow_reresolve=false)'
```

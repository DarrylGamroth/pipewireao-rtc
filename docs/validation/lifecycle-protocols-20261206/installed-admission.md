# Installed admission without a readiness state machine

The implementation is `db76c74` on the isolated branch
`experiment/rtc-installed-admission`, based on the five-mode parent at `a6b4804`. It removes the six-state
installed-readiness Hsm. The session still has its five lifecycle modes and
the five shutdown and recovery states. The native command ingress machine
has its own responsibilities and is excluded from these counts.

## One admission decision

The lifecycle stays in Configuring throughout preparation and admission.
Only the Configuring handler for `AdmissionRequested` can admit a prepared
session. Both callers bring evidence to that handler.

| Startup path | Evidence for the transition to Ready |
| --- | --- |
| Launcher | The Admit request comes from the same native controller that inspected warmup. All nine preparation receipts have arrived. The caller receives a correlated successful reply with lifecycle Ready. |
| Installed service | The public proof controller received a fresh Configuring Status confirming held execution and the declared Link count. Discovery was published, the native worker rechecked the owners and Links, and its final receipt still matches this startup and its deadline. |

The installed service keeps the identity of its verified controller, the
session and startup epoch, and the serial of its one allowed Status check.
An arriving Status from that controller starts `CheckHeldStatus`. Its reply
goes through the real command endpoint. The proof client matches the native
request token and validates the decoded reply. Other controllers retain the
same refusal or cached Status behavior they had on the baseline.

The owner processes pending loss and Quit before acting on discovery
publication. An old publication success or failure cannot advance or fault
a different startup. A single outstanding native effect still carries the
identity and deadline for its receipt. After the final check the installed
service delivers typed admission evidence to the parent and checks the fresh
monotonic clock before notifying systemd.
[Lifecycle admission](../../../src/media_session/machine.jl) · [Installed service](../../../src/media_session/admission.jl)

Removing the Hsm eliminates a second active state to keep synchronized with
Configuring. The native checks, the asynchronous exchange with the proof
client, and the distinction between a fresh reply and a cached observation
remain necessary under the public Status contract. Much of the installed
startup logic therefore remains in the service. The production changes total
64 additional lines across `src/`, including explicit proof correlation and
the typed Status validator.
[Installed startup contract](../../SYSTEMD_SESSION_STARTUP.md) · [Five-mode baseline](five-mode-parent.md)

## Verification

The comparison used Julia 1.13.4 on x86-64 Linux with the standard system
image, Hsm 0.3.3 and the same ValSplit source at `feeee09` on both revisions.
The baseline and candidate ran the same event sequences against their
respective admission owners. All 442 public replay checkpoints matched byte
for byte, including current effects, deadlines, epoch, cancellation, replies,
and outcomes. All 38 Stop samples and all 53 admission and source-end samples
also matched, including allocation counts.
[Replay](../session-policy-20261206/replay.jl) · [Stop probe](measure-stop.jl) · [Admission probe](measure-admission.jl)

| Warm operation | Heap bytes | Allocations |
| --- | ---: | ---: |
| Nine preparation receipts, either startup path | 0 | 0 |
| Launcher inspection and Admit through typed replies | 0 | 0 |
| Installed proof from verification through the final receipt, including decoded Status validation, with 0 or 513 Links | 0 | 0 |
| Each of eight owned payload command types from submission through typed reply delivery | 0 | 0 |

The Status validator in the five-mode baseline allocated 64 B in two
allocations for a decoded native reply with zero Links. Reading its outcome
and details from the abstract result field boxed values. The codec now names
its existing Status details type. The validator binds the result once and
checks that concrete type before reading either field. The decoded fields
and native wire representation stay the same. An additional isolated probe
measured zero bytes with 1,025 Links.
[Codec](../../../src/control/runner_codec.jl) · [Warmed owner and snapshot tests](../../../test/media_session_allocations.jl)

The allocation boundary starts with an existing machine, service proof and
owned inputs. Native request encoding and decoding, constructing the client,
systemd I/O, and scheduling the worker task have separate costs. The functional
tests exercise native request token matching and include expiry, stale receipts,
duplicate or wrong-controller requests, and late publication success or failure
from a different startup.
[Behavior tests](../../../test/test_media_session.jl)

The matched environment passed 8,438 machine assertions, 146 runner codec
assertions, and 155 private-core and host assertions. A fresh process requiring
the prebuilt RTC package image passed all 56 allocation and snapshot
assertions. A registered installation of `db76c74` passed all 140 direct
session assertions under Linux user systemd using a private PipeWire core
and a software detector. These exercise actual discovery, readiness
notification, native controls, reattachment and interrupted startup.
[Codec tests](../../../test/test_runner_codec.jl) · [Installed-session fixture](../../../test/integration/portable_direct_session.jl)

The full package suite on the checked-in dependency lock (Hsm 0.3.3 and
ValSplit 0.1.2) passed 19,235 assertions across 601 test sets.

To repeat the focused check, select the matching native SDK and run from
this worktree with the patched-ValSplit project as `rtc_project`.

```sh
julia --startup-file=no --project="$rtc_project" -e 'using PipeWireAORTC'
julia --startup-file=no --threads=1,0 --compiled-modules=strict --pkgimages=existing --project="$rtc_project" test/media_session_allocations.jl
```

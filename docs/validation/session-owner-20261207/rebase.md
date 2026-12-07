# Five-mode RTC on shared main

The active prototype is `experiment/rtc-owner-dispatch`. All 27 original commits
from `c147e26..5a0f3b0` were replayed on upstream `main` at `2873903`.
The integrated runtime is `6f4ac164` (RTC 0.7.44).
The parent keeps the confirmed Offline, Configuring, Ready, Running and Fault
modes. Ingress handles the native command protocol. Retirement handles Quit
and fault recovery. The session Agent owns dispatch for all three machines.
[Lifecycle](../../../src/media_session/machine.jl) · [Retirement](../../../src/media_session/retirement.jl) · [Session owner](../../../src/media_session/session.jl)

## Shared-main behavior and review findings

| Case | Behavior on the rebased prototype |
| --- | --- |
| Stop during StartGroup or StopGroup (OWNER-04) | The host retires the group request, reports whether a write was submitted, and starts the source Hold with a fresh operation. A late group receipt cannot complete Stop. |
| Systemd requests Quit (OWNER-05) | The first accepted Quit returns true. A duplicate returns false. The service records a systemd-initiated stop only for the accepted request. |
| Bootstrap endpoint withdrawal (OWNER-01) | A required endpoint that disappears before its correlated Stopped receipt fails Quit. Once the receipt is validated, the worker releases the captured incarnation before handing the acknowledgement back to the Agent. |
| Controller deadline during retirement (OWNER-02) | The owner checks fresh time again immediately before marking submission and closing the Filter. At exact deadline equality the controller remains open until independently authorized cleanup. |
| Queued scientific write expires (OWNER-03) | While the public ticket is valid, its failed reply reports an unknown outcome only after a prior submission. The public ingress gate keeps its existing separate expiry and controller-revocation rules. |
| Status and Groups | The Agent takes native observation snapshots on request. Idle turns preserve the previous snapshot. |
| Observation overflow and controller capacity | The first overflow retains its event type, size and queue occupancy. The local controller keeps its reserved admission order and a removal makes capacity available to waiting external controllers. |

The original review and paired failure probes are preserved at commit `92e2159`
on `review/rtc-owner-dispatch-20261207`.
[Transport regressions](../../../test/media_session_transport.jl) · [Host regressions](../../../test/media_session_host.jl) · [Lifecycle regressions](../../../test/test_media_session.jl)

## Software verification

The locked RTC suite passed 19,364 assertions in 627 test sets on Julia
1.13.4 on x86-64 Linux. The rebased machine also reproduced all 438
pre-rebase checkpoints byte for byte. The private PipeWire core passed 170
host assertions and 99 request-time inspection assertions. These include
group supersession, stale receipts, controller capacity, required endpoint
withdrawal and Status/Groups snapshots.
[Replay](../session-policy-20261206/replay.jl) · [Host](../../../test/media_session_host.jl) · [Inspection](../../../test/media_session_private_core.jl)

The registered installation at `6f4ac164` passed 346 cold-install and
relocation assertions and 204 installed direct-session assertions using a
software detector. After an RTC-only SIGKILL, the fixture started a fresh
RTC and called `systemctl --user stop`. Its main process completed cleanup,
wrote the stopped record, and removed its locator and links. The independent
core and provider retained their process and invocation identities.
[Registered installer](../../../test/runtime_install_registry.jl) · [Direct-session fixture](../../../test/integration/portable_direct_session.jl)

With Hsm 0.3.3 and ValSplit at `feeee09`, a fresh process using existing
package images passed all 234 transport and allocation assertions. With the
standard system image and one Julia thread, all eight payload commands
measured zero heap bytes and zero allocations after warmup from submission
through typed reply delivery. The same result held for the cooperative
write handoff, Stop superseding either group command before or after
submission, and the first and duplicate Quit. The handoff fixture uses a
prepared POD and synchronous test setter. Native wire encoding and PipeWire
I/O run in separate integration tests.
[Allocation tests](../../../test/media_session_allocations.jl) · [Handoff test](../../../test/media_session_transport.jl) · [Reproduction commands](README.md#reproduction)

CI line coverage on the locked dependencies exposed one 16-byte allocation
per startup at the handoff from graph discovery to source Hold. It also
exposed three allocations totalling 96 bytes for a property write with a
concretely typed scalar dictionary. Each preparation receipt now issues its
next effect directly. Property callbacks dispatch on the concrete dictionary
before constructing their effect. All 234 transport and allocation assertions
passed on Julia 1.13.4 with three threads, both with and without
`--code-coverage=@`.

## Experiment branches

| Purpose | Branch |
| --- | --- |
| Continue development | `experiment/rtc-owner-dispatch` |
| Original pre-rebase findings and probes | `review/rtc-owner-dispatch-20261207` |
| Readiness submachine comparison | `experiment/installed-readiness-submachine` |
| Sequencing comparison | `experiment/rtc-command-sequences` |

The seven clean historical checkouts were removed after verification. Their
branches still point to the original commits. In chronological order they are
`experiment/ticket-driven-preparing`, `experiment/rtc-session-policy`,
`experiment/rtc-lifecycle-protocols`, `experiment/rtc-lifecycle-simplified`,
`experiment/rtc-five-mode-parent`, `experiment/rtc-installed-admission`
and `experiment/rtc-direct-admission`. All seven commits are ancestors of the
original prototype at `5a0f3b0`.

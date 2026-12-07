# Installed RTC admission without a self-query

This worktree, `experiment/rtc-direct-admission`, branches from the clean
installed-admission prototype at `7906315`. Its implementation is `652c140`.

A prepared RTC needs a decision about whether commands can run. Each check of
a managed source, native Link, or installed service supplies evidence for that
decision. No command becomes available between those checks. They have one
deadline and the same response to Quit, required loss, or failure. That is why
one outstanding installed effect can cover them without creating another machine.

| Responsibility | Owner |
| --- | --- |
| Finish preparation and request installed verification | The Configuring handler, after all nine preparation acknowledgements |
| Establish that the public Filter is the unique named endpoint on the live core, bound to the expected client PID, instance, and session UUID | The native worker on the session’s existing PipeWire connection |
| Verify fresh holds on every managed source, exact negotiated Links, installed invocation, owner placement and unit stability | The native worker. Independent providers retain their own publication policy |
| Write discovery and recheck live evidence | The native worker under the original startup deadline. Cancellation or failure withdraws this invocation’s locator |
| Accept admission | The Configuring handler, from the current successful check or the launcher that inspected warmup. Both take the same edge to Ready |
| Reject premature Start, handle expiry or loss, and fence late work on Quit | The lifecycle HSM and its existing retirement protocol |
| Deliver readiness to systemd | The installed service, after the HSM enters Ready, native ingress reports Ready, and fresh time is still inside the deadline |

In the preceding prototype the installed process connected to itself, reserved
one public Status request for a proof controller, matched its reply, announced
publication and submitted a final confirmation. The service tracked a controller,
session epoch, Status serial, second task and publication result to run that
conversation. Direct admission has one effect, `VerifyAdmission`. The existing
effect record carries its session, epoch, serial and absolute deadline. The
service retains its deployment context, remote address and whether systemd was
notified. Five lifecycle modes and the existing retirement machine cover both designs.
The production diff removes 413 lines and adds 157, a net reduction of 256 lines.
[Lifecycle handlers](../../../src/media_session/machine.jl) · [Native admission](../../../src/media_session/admission.jl)

## Observable behavior

A Status request during preparation or installed admission returns the current
cached observation and reports Configuring. It cannot advance startup. Ready
means the lifecycle accepted a held configuration. Start is a separate command.
A fault confined to the public reply path can now escape startup detection.
An external client in the installed integration fixture discovers the RTC,
sends Status over the public endpoint, and checks its Ready lifecycle, held
execution and exact Link count.
[Installed service checks](../../../test/integration/portable_direct_session.jl)

The same replay produced 442 checkpoints on the baseline and 438 on direct
admission. All 438 common checkpoints matched. Four records disappeared from
the installed branch, covering verification completion, the private Status
request and its reply, and the event announcing publication. The final
confirmation became the completion of VerifyAdmission. For the remainder of
that installed run, the comparison accounts for exactly two fewer effect
serials and the replay's command tokens derived from them. It compares mode,
deadline, pending and cancelled work, errors, and replies. Both launcher startup
and failure replay compare without adjustment. Both repetitions of all 38 Stop samples also
matched, including bytes and allocation counts.
[Replay](../session-policy-20261206/replay.jl) · [Stop samples](measure-stop.jl)

## Verification

The focused checks use Julia 1.13.4 on x86-64 Linux, the standard system image,
Hsm 0.3.3 and the same patched ValSplit source at `feeee09` as the baseline.
The installed registry and full package suites use the repository lock. The
full package suite passed 18,433 assertions across 599 test sets.

| Warm path | Heap bytes | Allocations |
| --- | ---: | ---: |
| Nine preparation acknowledgements on either startup path | 0 | 0 |
| Launcher inspection and Admit through typed reply delivery | 0 | 0 |
| Installed verification receipt through the transition to Ready | 0 | 0 |
| Each of eight payload-bearing command types from owned submission through typed reply delivery, after either startup path | 0 | 0 |

A fresh Julia process required the prebuilt package image and passed all
66 allocation and snapshot assertions. Each measurement used one default
thread, no interactive thread, an existing machine, and owned command and
result data. The fixture warmed the concrete path before counting bytes and
allocations and checked the resulting mode, effect or reply. PipeWire encoding
and decoding, effect task creation, native queries, filesystem publication and
systemd calls are outside this measurement.
[Allocation fixture](../../../test/media_session_allocations.jl)

The private-core and host selectors passed 163 assertions. In particular,
the host test writes a real discovery locator, stages Quit alongside the
successful installed receipt and runs the normal owner loop. It verifies
withdrawal of the locator, cancellation of admission and absence of a Ready
notification. Separate effect tests query each managed source and reject a
running secondary source.
[Native host tests](../../../test/media_session_host.jl) · [Source and Link checks](../../../test/media_session_effects.jl)

The registered direct-attachment tests passed all 148 assertions under Linux
user systemd with a private PipeWire core and an independently publishing
software detector. They exercised external Status, explicit Start and Stop,
Quit, reattachment, interrupted startup and withdrawal after abrupt exit.
The offline precompilation selector passed all three checks, including
inference of the direct admission code without a live PipeWire core.
[Installed fixture](../../../test/integration/portable_direct_session.jl) · [Offline workload](../../../test/precompile_workloads.jl)

To repeat the warmed check with the matched Hsm/ValSplit project, set
`rtc_project` to that project and run from the RTC worktree.

```sh
julia --startup-file=no --project="$rtc_project" -e 'using PipeWireAORTC'
julia --startup-file=no --threads=1,0 --compiled-modules=strict --pkgimages=existing --project="$rtc_project" test/media_session_allocations.jl
```

The repository’s registered-installation selector includes the direct-session
fixture when run with `--direct-session`. It uses the current Git commit and
requires a Linux user systemd manager. The result above counts the direct-session
fixture. [Integration instructions](../../../test/integration/README.md)

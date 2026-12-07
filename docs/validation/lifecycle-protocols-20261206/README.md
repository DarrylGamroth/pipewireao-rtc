# RTC lifecycle and protocol machines

The prototype is commit `16444bc` on `experiment/rtc-lifecycle-protocols`.
It started in a clean worktree from the compact parent at `8afd525`.
The [two-machine revision](simplified.md) takes this prototype as its baseline.
One MediaSession owner drives three Hsm.jl instances. The lifecycle machine
decides which commands it can accept and which mode clients see. Each
protocol machine owns the order in which it can accept replies. The owner
delivers a successful protocol outcome to the lifecycle machine before it
takes the next external event.

| Decision | Machine that owns it |
| --- | --- |
| May this controller issue a command now? What lifecycle does Status report? | RTC lifecycle |
| Was the installed endpoint verified? Did the exact proof controller observe held Status and complete readiness publication? | Installed readiness |
| Has the source hold been acknowledged? Has the corresponding graph hold completed within the same Stop deadline? | Stop |
| Which native request is outstanding, and does this receipt belong to it? | The session keeps one existing effect slot and one deadline shared by the machines. |

## Installed readiness

The lifecycle stays in `Configuring` from boot through verification, the held
Status exchange, publication and final confirmation. The proof controller's
Status reply reports Ready as part of the existing handshake. Other clients
continue to see Configuring. Only a matching, in-budget `ConfirmReady`
completion lets the owner deliver `AdmissionConfirmed` and the lifecycle
enter Ready. Leaving Configuring resets the readiness machine. A late
publication or a duplicate receipt cannot admit the session.
Historical handlers in `src/media_session/readiness.jl` at `16444bc`

## Stop

Both Ready and Running inherit Stop from their common ancestor, `Admitted`.
Accepting Stop enters `Stopping`, a child of `Executing`. Its inherited
handlers already know how to reject competing mutations, answer cached Status,
honor the command deadline, and yield to Quit or required-resource loss.
The Stop machine issues an ordinary source hold on its first transition and
issues a graph hold after the matching source acknowledgement. The original
request, deadline and epoch span both holds. Each issued effect receives
its own serial. After the graph acknowledgement the owner delivers
`StopConfirmed`. Only then does the lifecycle change to Ready and reply to
the caller. An interrupted Stop resets its protocol when the lifecycle exits
Stopping. Native I/O continues to run in the existing effect executor.
The original Stop handlers are available with `git show 16444bc:src/media_session/stop.jl`.

| Stop from Running | Compact parent at `8afd525` | Prototype |
| --- | --- | --- |
| Source hold acknowledged, graph hold outstanding | Status reports Ready. Competing mutations are refused. | Status reports Running. Competing mutations are refused. |
| Graph hold refused, with neither hold submitted | Running-only commands are admitted, while Status and the refusal report Ready. | The machine resumes Running and the refusal reports Running. |
| Graph hold acknowledged | One successful Stop reply reports Ready. | One successful Stop reply reports Ready. |
| A hold was submitted and the outcome becomes uncertain | The machine enters Fault and reports the unknown outcome after compensation. | Same. |

The public states are still Offline, Configuring, Ready, Running and Fault.
The parent replaces its `InstalledReadiness` state with `Stopping`. Its number
of declared states stays at 13, including two shared ancestors that are never
current. The additional machine makes the two holds and the point of
confirmation explicit. Readiness benefits more from independent states because
the expected sender, legal event and response change during the conversation.
The two Stop holds share the same deadline, correlation and interruption rules.
This experiment supports keeping admission and lifecycle separate. A dedicated
protocol for every multi-step command would add state without that same benefit.

Preparation, automatic SourceEnded, Reset and Quit use their existing
implementations. In particular, after verifying end-of-source, SourceEnded
still publishes Ready at the source hold. Deciding whether it should share the
ordinary Stop confirmation rule would change that command's behavior.

## Behavior and allocation evidence

The [existing replay](../session-policy-20261206/replay.jl) compares the
public lifecycle, warmup, pending work, cancellations, deadlines and replies.
It covers launcher and installed startup, ordinary commands, fault handling and
Quit. It does not issue ordinary Stop. The [separate Stop probe](measure-stop.jl)
covers both starting modes, stale messages, refusal, expiry, loss and retirement.
The [behavior tests](../../../test/test_media_session.jl) also exercise the
exact deadline on both clocks, command admission while busy, and late outcomes
after interruption.

The paired software runs use Julia 1.13.4 on x86-64 Linux with one default
thread and one interactive thread, the standard system image, Hsm 0.3.3
and patched ValSplit `feeee09` on both revisions. The Stop probe warms
the same concrete operations on independent machines before
sampling. It measures owner dispatch with prebuilt requests and already
available native results. Ticket retrieval, completion construction and
typed reply visitation are included where used by the caller. The native
worker, transport, logging and cold package loading are outside that boundary.

- The 442 checkpoints have the same SHA-256 digest on both revisions,
  `7338f83e75e2d2203d31049c9d883bc0bb2e9f5c34fc7613037b3b327c59b2b8`.
- All 38 Stop samples take zero heap bytes and zero allocations after warmup.
  Required loss during either hold previously allocated one 16-byte object
  when it constructed the revoking source hold. Passing the two immutable hold
  values on separate branches removes that allocation. [Paired Stop results](stop.tsv)
- The installed readiness exchange and all nine preparation receipts take
  zero bytes after warmup. Of the 48 phases in the broader comparison, only
  construction changes, from 1,360 B in four allocations to 1,408 B in five.
  Eight existing payload-bearing command submissions each allocate one
  16–96 B effect object on both revisions. [Paired allocation results](allocation.tsv)

The complete package suite passed 16,928 assertions across 594 test sets
on the checked-in lock (Hsm 0.3.3, ValSplit 0.1.2). On the matched patched
environment the candidate passed 6,172 MediaSession assertions and 27
allocation and snapshot assertions. A fresh process requiring the prebuilt package image
reproduced all 38 Stop results. Readiness also allocated zero bytes for an early
publication, a stale verification receipt, a foreign controller's Status
request and timeout while waiting for proof. The private PipeWire core and
host selectors passed 155 assertions. The registered build of `16444bc`
also passed all 140 installed-service assertions using a software detector, a
private PipeWire core and Linux systemd. It exercised installed admission,
native Start and Stop, reattachment, Quit and interrupted startup.
[Installed test](../../../test/integration/portable_direct_session.jl)

To repeat the comparison, use separate RTC checkouts at the base and prototype
commits. Give each an environment with its RTC sources, the checked-in Hsm
version and the same patched ValSplit checkout. Run the same script in each
environment and compare stdout. The wider probe is available in this repository
at commit `e961378` (blob `3fd88e5df6c2192ea827762a1deabc0a10f8cacf`).

```sh
git show e961378:docs/validation/command-sequences-20261206/measure.jl > /tmp/measure-rtc.jl
julia --startup-file=no --project="$rtc_project" docs/validation/session-policy-20261206/replay.jl
julia --startup-file=no --project="$rtc_project" docs/validation/lifecycle-protocols-20261206/measure-stop.jl
julia --startup-file=no --project="$rtc_project" /tmp/measure-rtc.jl
julia --startup-file=no --project="$rtc_project" test/media_session_allocations.jl
```

The core package suite uses the checked-in Manifest. The two private-core
selectors use the matched native prefix and one default Julia thread.
The registered run exercised the direct-session subtest of the registry
selector. To run it together with the registry packaging checks, use
`--direct-session`.

```sh
julia --startup-file=no --project=. -e 'using Pkg; Pkg.test(; allow_reresolve=false)'
julia --startup-file=no --threads=1,0 --project="$rtc_project" test/media_session_private_core.jl
julia --startup-file=no --threads=1,0 --project="$rtc_project" test/media_session_host.jl
julia --startup-file=no --project=. test/runtime_install_registry.jl --direct-session
```

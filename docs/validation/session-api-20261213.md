# Session and simulator APIs, 13 December 2026

## Migrating clients

Use PipeWireAORTC 0.8 with AdaptiveOpticsSimPipeWireHIL 0.6. SPECULA
applications use SPECULAPipeWireHIL 0.2 with AdaptiveOpticsSim 0.4.2 or
later in the 0.4 series. Wire schemas, graph identity and command order are
unchanged.

| Former call | Supported interface |
| --- | --- |
| `SessionCLI.select_direct_session(id)` | `SessionClient.select_session(id)` verifies a fresh native Status. Close the returned connection in `finally`. |
| Nested connection fields | `SessionClient.selected_status(connection)` returns the verified selection snapshot. |
| Internal command codec | `SessionClient.parse_command(args)` and `SessionClient.request!` accept the same command vocabulary as the CLI. |
| `SessionRuntime.ready` | `SessionRuntime.session_status` reports the verified phase, project and control instance. |
| `SessionRuntime.running!` | `SessionRuntime.ensure_running!` requests Start only from Ready and verifies Running. |
| `SourceControl.pending` | `SourceControl.resolve_pending!` may cancel a staged request. Hold the loop lock through resolution. |
| `SPECULAPipeWireHIL.wait_for_streams!` | `wait_for_streams` waits for camera links and, in independent mode, command links. |

Supply absolute monotonic `Int64` nanoseconds as `deadline_ns` to selection,
request, status and conditional Start. Keep one deadline across retries.
`SessionClient.retryable_rejection` accepts only explicit refusals before
dispatch. A missing reply leaves the outcome unknown.

Source callbacks stage scalar requests. The exchange owner applies requests
between exchanges outside the lock, then publishes the result under the lock.
Resolving the same request again leaves it pending until publication. A
revocation retains the cancelled request's token for a separate rejection.

## Evidence

Reviewed from the four main branches in the adaptive optics workspace.
Dedicated worktrees under `build/api-delivery.qiE7x9rZ` isolated the RTC,
HIL and SPECULA changes on `codex/rtc-api-20261213`,
`codex/hil-api-20261213` and `codex/specula-api-20261213`. The RTC checkout
at `dee1d00a` had 13 unrelated configuration, documentation, workspace and
test edits. HIL at `a53f585` and SPECULA at `b9c4daf` were clean. The
instruments checkout at `1925af1` had four unrelated untracked CAL2 and
Copper files.

Julia 1.13.5 on Linux, CPU only. Julia 1.10 LTS is below the package minimum.
Repeated invalid preparation and controller counts 0, 1, 2, 16 and 17
reproduced 15 failed assertions before correction. The same 105 checks
passed after correction. Focused client, recovery, mailbox, package and
private-core tests passed 1,232 checks. Package and feedback composition
tests passed 128 checks, including rejection paths. SPECULA passed 138
checks with a Python test plant, including independent and grouped commands,
reset and status snapshots. These suites overlap.

The private test cores reported scheduling overruns under load. This evidence
covers software contracts only. No hardware, accelerator, installed service
or deadline qualification was performed.

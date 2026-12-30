# RTC structure review verification

[Tracker #125](https://github.com/DarrylGamroth/pipewireao-rtc/issues/125)
started from clean main at `4b9c9329` in a separate `rtc-125` worktree
on `codex/rtc-125`. Julia 1.13.5, PipeWireAO 0.10.1 and PipeWireAO_jll
5.0.2+0 on Linux. The project excludes Julia 1.10 LTS. These checks use
software fixtures on housekeeping CPUs and make no realtime or hardware claim.

## Managed SDK selection (#114)

The previous project admitted 5.0.1 despite the [queue startup failure](managed-links-20261229.md).
A disposable project using the RTC checkout and an exact 5.0.1 JLL pin now
fails resolution. Core, graph and science projects resolved 5.0.2+0 with
fresh manifests using the existing depot. The preflight checks the selected
daemon's compiled and linked versions, library and access module paths.
External installations must provide a coherent SDK. Replacing an individual
module in place is unsupported and is not detected by version output.

With a short TMPDIR and no SDK override, the [managed selectors](../../test/integration/README.md#managed-links)
passed 633 managed Link and 750 telemetry assertions. The portable FGN
preparation and cleanup test passed 29, independent core identity passed
13 and session configuration passed 246. The optional GUI reader was absent.

## Recovery (#115)

The original optional analysis probe wrote an unreadable launch record.
The production writer now compacts diagnostics after JSON encoding and the
cleanup coordinator processed that retained record through stopped state
with a fixture manager. The two cleanup tests call package methods directly.
An unreadable oversized record still permits only limited revocation.
An exact 1 MiB record fits. If indispensable facts grow beyond the limit,
including at completion, the new write fails and the last readable record
survives. This does not guarantee that new completion facts can always fit.
Portable managed preparation and cleanup passed 29 assertions.

## Deadline and startup test boundaries (#122)

Session configuration, runtime and systemd owner tests passed 264, 155 and
168 assertions. The tests invoke the real methods and substitute only the
manager, liveness, cgroup and subprocess observations. In a disposable copy,
changing the remaining-time check in SystemdOwners.checked from positive to
nonnegative produced six failures in the signed budget tests. The normal
implementation passed all 39 assertions in that group.

## Configuration and observation

- **#116** The optional analysis suite passed 143 assertions. Required outputs
  `science:out`, `science:out:0` and `science:out 0` keep their session
  interpretation with analysis enabled or disabled. Analysis-owned endpoints
  still use their own rules.
- **#117** The MediaSession object suite passed 274 assertions. The first
  Active callback uses monotonic receipt time, with strict expiry at equality.
  Tests cover both sides by 1 ns, delayed dispatch, stale identity and retirement.
  The live managed and telemetry selectors exercise replacement, reattachment,
  required loss and command delivery. They do not measure scheduling latency.
- **#118** Calibration endpoint tests passed 263 assertions. A cached source
  advanced silently after an early one-shot wake. Rearming lets the next wake
  observe expiry without transport traffic. The normal monotonic clock also
  timed out. A frozen source cannot establish expiry. Poll checks repeatedly.
  The capture extension uses its own wait and notification protocol and was
  left unchanged. Private-core capture passed 18 assertions.
- **#119** Control and calibration client checks passed 81 and 99 assertions.
  Session client coverage includes 17 canonical UUID assertions. The locator
  and configuration accept a canonical nil UUID and live identity rejects it.
  Newline, extra byte, case and embedded NUL fail at ingress. This preserves
  [the discovery contract and #105 evidence](../SESSION_DISCOVERY.md)
  for canonical names, file selection and fresh Status. At GUI revision `bdd1f4b`,
  `native_rtc/session/discovery.rs` checks length and lowercase layout.
  `transport.rs` additionally rejects nil. These match Julia by inspection.
  No Rust changes or new Rust execution are claimed.
- **#120** Session client, runtime and private-core tests passed 61, 155
  and 108 assertions. Stop, Reset and Start check typed completions against
  the selected incarnation and use one deadline. The CLI renders each
  verified reply. A Ready session must still be Ready when selected for
  Start, and ensure_running! requires a fresh Running observation.
- **#121** Fresh Julia processes passed definition (213), geometry (154)
  and export (283). Definition owns the common pupil checks. Mirror
  description and publication/simulation comparisons still need the selected
  deployment and retain their existing lookups.
- **#124** Session stop passed 99 assertions, including 16 site launcher
  assertions. The generated actions differ only on cooperative success.
  Fallback retains the captured project when cleanup fails. Existing
  installed scripts are unchanged.

## Local reproduction

Use the commands in [CI](../../.github/workflows/ci.yml) with
`TMPDIR=/var/tmp` and `OPENBLAS_NUM_THREADS=1`. For focused checks run
`julia --startup-file=no --project=test test/test_NAME.jl` replacing NAME
with analysis, calibration_endpoint, control_client, calibration_action_client,
session_client, session_configuration, session_runtime, session_stop,
systemd_owners, instrument_definition, instrument_geometry or instrument_export.
Use `test/media_session_objects.jl` for viewer checks.

## Owner coverage (#123)

On the original checkout, run the two [issue commands](https://github.com/DarrylGamroth/pipewireao-rtc/issues/123)
with `--code-coverage=@`. Count distinct (relative path, line number)
pairs with a positive counter under src and ext for each Julia PID,
before adding any managed Link selectors.

| Mode | Groups | Assertions | Lines hit | Unique to second mode |
| --- | ---: | ---: | ---: | ---: |
| Test project, source loading, 3 default threads | 11 | 181 | 440 | |
| Package project, compiled modules, 2 default threads | 11 | 181 | 358 | 0 |

Both import Test, PipeWireAORTC, Hsm, Agent and Clocks. Both select
the test's own OwnerRuntime preparation/finish methods and MonitorTransport
poll and endpoint methods. Mailbox contention uses cooperative tasks on
thread 1. The source run covers cleanup, cancellation, exclusion and signed
budgets in suite order. The standalone run can expose failures loading the
package with compiled modules, but bootstrap (92) and acquisition (85)
already load that environment with two threads and exercise real transports.
The package-image test (31), offline workloads (3), allocations and
private-core selectors remain independent. No elapsed-time saving is inferred.

## Integrated checks and limits

With an empty user depot and fresh project manifests, add General and
PackageRegistry as in CI and instantiate the root workspace, test/graph
and test/science. All three loaded PipeWireAO_jll 5.0.2+0 and the artifact's
`bin/pipewire-ao --version` reported compiled and linked 5.0.2.
Independent core identity (13), graph owner (124) and physical offset inputs
(32) passed in that depot.
The main matrix reused installed packages. Other local differences from
hosted CI include the existing user manager and running selectors in
separate processes with concurrent jobs.

| Check | Passed assertions |
| --- | ---: |
| Registered cold install and relocation | 316 |
| Installed attachment, restart, site promotion and rollback, Quit | 216 |
| Graph owner | 124 |
| CPU science cold and private core | 1,542 and 582 |
| Retained owner | 26 |
| Retained graph restart, withdrawal and reattachment | 40 |
| Physical offset inputs and observations | 32 and 147 |
| Systemd bus and stop | 60 and 5 |
| Native management endpoint and systemd | 217 and 11 |

- The instrumented managed selector expired during the first live parameter
  transfer on two runs and twice at `-O0`. The documented invocation without
  instrumentation passed twice consecutively, 633 each. Use it in CI to
  preserve the production five-second effect budget. This comparison does
  not isolate compilation from scheduling. Telemetry passed 750 under coverage.
- Systemd rejected the bus fixture's CPU 0 with exit 215/CPUAFFINITY.
  A temporary copy using CPU 8 passed. This host permits 8–15 and 24–31
  for housekeeping. No persistent affinity or user-manager changes were
  made. The disposable app's bin directory was outside PATH and
  ThreadPinningCore logged -22 during precompilation. The installed CLI ran.
- Meson passed its native test with matching Debian json-c development
  headers extracted locally. The unchanged management IPC test intermittently
  timed out querying a disconnected request's receipt and separately lost
  a child between checking and reading /proc. Both passed on repeat.
  Receipt lookup shares the operation try-lock, so a race with submission
  is plausible but unconfirmed. Neither issue is resolved by this series.
- The configuration store test deliberately removes a loose Git object.
  The resulting cat-file diagnostic is expected.

The uninterrupted core run passed 20,552 assertions across 705 test
summaries, including Aqua. It supersedes an interrupted diagnostic run.
On the integrated branch the core PID executed 17,895 distinct source
lines, including all 358 from the separate two-thread mock process.
That process was excluded from the combined reports. The coverage
checker tests passed 7 assertions. Merging the Julia, installed-application
and native management reports with `.github/check_coverage.jl` gave

| Included selectors | Covered / executable | Percent |
| --- | ---: | ---: |
| Without either new managed selector | 25,276 / 27,961 | 90.397% |
| With instrumented telemetry as in CI | 25,295 / 27,961 | 90.465% |

Both exceed the unchanged strict 90% threshold. The live parameter
transfer is a separate functional check in both comparisons. These are
local results. Hosted Actions has not run on this branch.

## Hosted coverage follow-up (2026-12-30)

[Merge run 52709799008](https://github.com/DarrylGamroth/pipewireao-rtc/actions/runs/52709799008)
passed both test jobs at `0db6e51b` but failed combined coverage.
Running the same checker on the four downloaded reports reproduced
25,043/27,974 (89.522%). Compared with the preceding successful run,
147 unchanged lines of session_launch.jl lost coverage.

In a clean worktree (`rtc-125-coverage`, branch `codex/rtc-125-coverage`),
the portable preparation fixture's no-op ExecStop led to SIGTERM during
Julia execution. The original 29 checks still passed. Local Julia 1.13.5
could emit coverage even after SIGTERM, so the missing hosted counters
alone cannot prove the precise point at which the runner lost them.

The fixture now requests a cooperative exit and waits for the service to
finish under the unit's existing stop timeout. ExecStopPost still runs
the real cleanup. Repeating the managed graph preparation step with the
old no-op stop failed the new session-close assertion. Cooperative stop
passed 30/30 with no SIGTERM to the fixture. Its preparation process
exercised 355 lines absent from the failed reports. The local diagnostic
combination with those reports reached 90.870%. The [hosted rerun](https://github.com/DarrylGamroth/pipewireao-rtc/actions/runs/52717205487)
at `ebcdacf8` passed all three jobs with 25,288/27,960 lines (90.443%).
Three further isolated local repeats passed 30/30 each. The service
recorded 2,811 source lines on every run, including 235 of the 245 lines
gained on GitHub. No production code or coverage rules changed.

## Management IPC follow-up (2026-12-30)

Started from clean `ebcdacf8` in `rtc-management-ipc` on
`codex/rtc-management-ipc`. The two intermittent failures above were
reproduced separately. Both concerned ordering in the acceptance test.

- **Disconnected get.** The companion admits one operation at a time,
  including receipt queries. In a disposable build, delaying get by 15 ms
  before the operation try-lock and holding a successful receipt lookup
  for 30 ms after acquiring it reproduced the timeout. The trace showed
  Busy for the disconnected get before any receipt was reserved. There
  was no admitted work to recover. The test now observes publication of
  the atomic reservation before querying over IPC. Only a Busy lookup
  is retried. The original get is never retried for recovery. The test
  checks the returned identity, complete state, successful recorded reply,
  duplicate rejection and exactly one effect.
- **Process retirement.** The first unmodified run failed opening
  `/proc/<pid>/stat` after the existence check. All three retirement waits
  now read once per observation. ENOENT and ESRCH mean the process is gone.
  A zombie also satisfies retirement. Other errors propagate.

The changes leave native admission, timeouts and durable storage unchanged.

Local verification used Julia 1.13.5 on Linux, three default threads, one
OpenBLAS thread, TMPDIR=/var/tmp and the CI debug build with coverage.
Julia 1.10 LTS is outside the project's compatibility range. The matching
Debian json-c 0.18 development package was extracted locally.

- Meson passed 1/1. With PIPEWIREAO_MANAGEMENT_BINARY set to the unmodified
  build, six consecutive fresh runs of
  `julia --startup-file=no --code-coverage=@ --project=. test/management_endpoint.jl`
  passed 219/219 each. The same invocation for `test/management_systemd.jl`
  passed 11/11 in three fresh runs.
- Two runs against the delayed diagnostic build passed 221/221 each.
  The extra pair of assertions checked the protocol and ID of an additional
  lookup. A separate local exercise started 100 short-lived children,
  observed each live, requested termination, waited for retirement and
  checked again after reaping. All 200 live and exited assertions passed.

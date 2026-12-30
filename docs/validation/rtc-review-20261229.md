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

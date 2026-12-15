# CPU isolation checks, 15 December 2026

The change extends the existing RTC-DEV-019 placement snapshot on top of
`6a82af29` on the `codex/rtc-isolation-20261215` branch. The dedicated
checkout started clean. The [deployment guide](../CPU_ISOLATION.md)
describes the site policy and service-account boundary.

## Reproduction

The checks used Julia 1.13.5, PipeWireAO 0.9.10, PipeWireAO_jll 4.0.13+0,
Linux 6.12.117 and systemd 257.13. From the project root, use the resolved
test workspace for the two focused suites. The last command requires a
Linux systemd user manager. It uses temporary files and disposable user
units with no elevated privileges.

```sh
julia --startup-file=no --project=. test/test_instrument_profiles.jl
julia --startup-file=no --project=. test/test_loop_placement.jl
julia --startup-file=no --project=. test/integration/cpu_isolation.jl
```

## Evidence and limits

The core suite passed 16,216 checks across 678 test sets, including Aqua.
The opt-in systemd test passed seven checks. The core run used three
default threads, a single OpenBLAS thread and the local workspace.

```sh
JULIA_NUM_THREADS=3,0 OPENBLAS_NUM_THREADS=1 julia --startup-file=no \
    --compiled-modules=existing --project=test test/runtests.jl
```

The new profile failed on the base revision with `invalid process scheduling
fields`. The updated profile tests verify role selection, envelope inclusion
and duplicate rejection. The placement tests inspect a real pinned child
and model an isolated ancestor with and without a delegated controller.
They cover a constrained descendant, a degraded or absent partition,
a mismatched effective mask, missing global isolation and split SMT siblings.

`systemd-analyze verify` accepted the slice, isolation service and a
dedicated user manager with its instance drop-in. In a fault injection
against temporary control files, failing `ExecStartPost` after a successful
claim left the simulated partition isolated when cleanup used `ExecStop`.
The same failure with `ExecStopPost` returned the partition to `member`.
The [integration test](../../test/integration/cpu_isolation.jl) also covers
normal shutdown, an existing reservation, empty or restricted masks and
housekeeping CPUs.

These checks do not install system units on a production host. They establish
admission behavior and service command handling. A deployment must still
verify the actual system-manager cgroup, per-thread placement, session
readiness and release on its target host. This record makes no timing,
physical device or hardware qualification claim.

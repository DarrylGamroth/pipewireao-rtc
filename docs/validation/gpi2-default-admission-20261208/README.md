# GPI2 restart with default Julia optimization and cached admission

The December 8, 2026 private-core comparison used the CPU simulator at 1 Hz
wall-time pacing, GPI2 declaration revision `865b1113b008ed150fe134a5a0cb5b988529d61a`,
Julia 1.13.4, and the standard system image. The RTC was pinned to CPU 13 and
the publisher to CPU 15 in both installations. The host YAML supplied publisher
placement and the installed admission verified the actual process placement.

The default-optimization and precompilation changes were evaluated together
on the experimental branch. The publisher placement change was reviewed
for delivery independently of that experiment.

## Ready timing

| RTC configuration | Fastest (s) | Median (s) | Slowest (s) | Over 10 s |
| --- | ---: | ---: | ---: | ---: |
| Main with publisher placement and startup timing counter | 12.947 | 12.949 | 14.078 | 3/3 |
| Candidate with Julia defaults and admission precompilation | 13.342 | 13.479 | 15.391 | 8/8 |

The baseline source came from `3d12c62b` with the publisher placement change
and a diagnostic timing wrapper. Its command-line optimization was default
and MediaSession retained its existing module-level `@optlevel 1`. Candidate
`12eeb3244764da2f937735e3fa56b089f86e9d7a` removed that override and uses stock Julia optimization. Tracing
was disabled for baseline timing runs and profiling was disabled for candidate
timing runs. The timing table uses the runs without tracing or profiling. This measures
the combined change to optimization and precompilation.

The simulator took 280.98 s from process launch to advancing
publication. The retained controller took 23.99 s from process
launch to Prepared. Every RTC Start began after both gates. The simulator
and controller kept their process identities across the comparison. Each
trial verified native held Ready, live priming with the integrator open, and
clean native Quit while the simulator continued publishing.
The preliminary fixture stopped before RTC timing when its simulator Connect
request expired during optical preparation. The completed fixture waited for
native Prepared before issuing Connect.

## Compilation

A live baseline trace recorded 6.99 s of cumulative
compilation through Ready, including 1.75 s of
recompilation. The largest individual records included 816 ms to recompile the
MediaSession entry point, 327 ms to compile direct attachment, 219 ms to
recompile its wrapper, and 156 ms to compile user-manager setup. Precompile
coverage targets sealed activation, the concrete direct-attachment and
systemd signatures, placement verification, owner record binding, and the
installed lifecycle receipts. The in-memory workload issues no native or
scientific effects.

RTC main-thread CPU at Ready had a median of 9.97 s in the
baseline and 9.72 s in the candidate. Runnable wait on the
shared host had medians of 0.31 s and 0.33 s.
The separate candidate CPU profile recorded 58.4% of
1,738 RTC userspace samples in visible Julia inference and
LLVM code-generation frames. This is a share of sampled CPU, with no assignment
of off-CPU time. The trace and profile use different measurement methods.

The focused export, persistent deployment, site-runtime owners and
MediaSession allocation selectors passed 603 software checks, including
warmed zero-allocation startup dispatch, payload handling, Stop and Quit.

## Candidate trials

| Trial | Start to Ready (s) | RTC main CPU at Ready (s) | Runnable wait (s) |
| ---: | ---: | ---: | ---: |
| 1 | 15.368 | 10.916 | 0.730 |
| 2 | 15.391 | 10.734 | 0.571 |
| 3 | 13.959 | 9.389 | 0.557 |
| 4 | 13.342 | 9.711 | 0.263 |
| 5 | 13.539 | 10.269 | 0.251 |
| 6 | 13.419 | 9.694 | 0.351 |
| 7 | 13.408 | 9.728 | 0.312 |
| 8 | 13.374 | 9.684 | 0.277 |

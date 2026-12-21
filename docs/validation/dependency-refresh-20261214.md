# RTC dependency refresh, 14 December 2026

## Scope

PipeWireAORTC 0.9.0 at `1f3abf12` on `main` was the starting point.
The checks ran on branch `codex/rtc-dependency-refresh-20261214` in
`/var/tmp/rtc-refresh.9EfAVbLC/rtc`. The original checkout's 13 modified
configuration, workspace, usage and test files stayed outside the run.

Julia 1.13.5 resolved fresh environments from the projects. Julia 1.10.14
(LTS) is outside RTC's compatibility range. The graph and science test projects use the local
RTC and registered dependencies. The root's compatibility ranges already
allow these versions. The changes select the following exact test versions
without raising minimum requirements for existing consumers.

| Dependency | Previous | Checked | Environment |
| --- | --- | --- | --- |
| FilterGraphAlgorithms | 0.13.13 | 0.13.14 | Graph and science |
| FilterGraphPipeWire | 0.5.22 | 0.5.23 | Graph and science |
| FilterGraphs | 0.11.8 | 0.11.9 | Graph and science |
| AdaptiveOpticsSim | 0.4.2 | 0.4.3 | Science |
| Proper | 0.4.4 | 0.4.6 | Science |

Both projects selected PipeWireAO 0.9.10 and PipeWireAO_jll 4.0.13+0.
Science retained AdaptiveOpticsCalibration 0.18.1 and AdaptiveOpticsSimPipeWireHIL
0.6.1. The core workspace also resolved Agent 0.4.1, Clocks 0.4.0,
DBInterface 2.8.0, FITSIO 0.17.5, Hsm 0.3.4, JSON 1.13.4, PrecompileTools
1.4.0, SQLite 1.11.0, ThreadPinning 1.1.1, YAML 0.4.18 and Aqua 0.8.19.

## Resolution

The initial registry snapshots were DarrylGamrothRegistry `b939517c` and
General tree `0826f397f0dc7796a23e84c96787143094c94613`.
With General refreshed to `2299ec4a51169c599ec81d4f78d39d89d63281d2`,
`Pkg.status(; outdated = true, mode = Pkg.PKGMODE_MANIFEST)` reported only
the following upstream constraints across the core workspace, graph,
science, CUDA, AMDGPU, benchmark and CI coverage projects.

| Resolved dependency | Newer release | Constrained by |
| --- | --- | --- |
| CEnum 0.5.0 | 1.0.0 | Hwloc |
| SimpleChains 0.4.8 | 0.5.0 | FilterGraphAlgorithms |
| SPIRV_Tools_jll 2025.4.0+0 | 2026.4.0+0 | KernelAbstractions |
| LLVMDowngrader_jll 0.12.2+1 | 0.13.0+0 | AMDGPU |

## Reproduction

Use the [core and install checks](../../AGENTS.md#validation), the
[graph project](../../test/graph/README.md) and the
[CPU science selectors](../../test/science/README.md).
Set `OPENBLAS_NUM_THREADS=1`, `JULIA_LOAD_PATH=@:@stdlib` and
`JULIA_PKG_PRECOMPILE_AUTO=0`. Use `TMPDIR=/var/tmp` for private cores.
The first core, private-core science, retained-owner and offset-input runs
timed out during socket startup with a nested temporary directory. The RTC
helper timed out there and started with a 91-byte socket path under `/var/tmp`.

For each accelerator, copy the science Project into a separate temporary
directory, set its RTC source to the checkout's absolute path and add
only that backend's UUID and compatibility range from the RTC Project.
Instantiate each project and run `test/captured_optical_preparation.jl`
with `--startup-file=no --threads=2,0` and `PIPEWIREAORTC_TEST_BACKEND`
set to `cuda` or `amdgpu` respectively.

## Detector replay

With the updated packages at `99b7eb14`, the first optical test passed 22
checks and failed four image comparisons on **each** accelerator. It compared
the independent CPU graph with shared GPU propagation after enabling photon
and readout noise. The first reported pixel was −2.8014662 on the CPU and
2.0648642 on both GPUs. Both GPUs reproduced their own images exactly
on reset. This comparison does not establish a regression in any dependency.

AdaptiveOpticsSim 0.4.3 documents different advancement of the CPU random
stream and device counters in `docs/deterministic-simulation.md`. In
[the detector test at `504c5e0b`](../../test/captured_optical_preparation.jl),
the independent reference now uses the same target as shared propagation.
Each backend still checks metadata, image values, exact seeded reset and
noise-free replay against the CPU. Tolerances remain `rtol = 8e-5` and
`atol = 1e-8`. JuliaFormatter 2.14.8 passed in check mode.

| Accelerator | Shared exposures | Optical replay | Seeded reset |
| --- | ---: | ---: | ---: |
| CUDA 6.6.0, GeForce RTX 3080 | 26 | 272 | 8 |
| AMDGPU 2.13.1, Radeon 680M | 26 | 272 | 8 |

The AMD run used ROCm_Runtime 10.2.1 with the host's existing
`HSA_OVERRIDE_GFX_VERSION=10.3.0`. These are functional tests on a shared
host. Neither cadence nor target hardware was qualified.

## Software checks

The [CI workflow](../../.github/workflows/ci.yml) identifies the individual
native selectors. The graph and science groups overlap, so each count below
belongs to its own invocation.

| Check | Passed |
| --- | ---: |
| Core workspace including Aqua | 16,214 |
| Package image dispatch | 31 |
| Offline precompile workloads | 3 |
| Native controls, bootstrap, acquisition and session integration, 17 selectors | 1,039 |
| CPU graph owner | 120 |
| Cold CPU science including 300 optical preparation checks | 1,477 |
| Private-core CPU science | 494 |
| Retained owner | 26 |
| Physical offset inputs | 32 |
| Physical offset return path | 147 |
| systemd bus | 60 |
| systemd Stop and Quit | 122 |
| Managed FGN preparation and cleanup | 23 |
| Installed retained graph and composition | 40 |
| Registered installation and relocation | 346 |
| Installed direct session | 204 |
| Coverage report tooling | 7 |

The first private-core science run with a short path passed 479 checks
and missed the analysis exit deadline after input withdrawal. The full group
passed on repeat with fewer concurrent jobs, the same versions, four default
threads, one interactive thread and unchanged deadlines. This leaves the
cause of the missed deadline unresolved.

One core run and two registered installation runs ended with signal 15
without final results. Both checks completed on `504c5e0b` with
`JULIA_NUM_THREADS=3,0`. The core suite used `Pkg.test(; allow_reresolve=false)`.
Its missing Git object diagnostic came from the deliberate
[retrieval failure test](../../test/test_configuration_store.jl).

A transient systemd user service ran the registry selector with
`--direct-session`. The CLI in the disposable Pkg Apps depot was outside
`PATH` as expected. The selector invoked it by absolute path. The
[installed session check](../../test/integration/portable_direct_session.jl)
covered software detector admission, native Quit, discovery withdrawal
after abrupt exit and rejection of a missing provider thread. Existing
instrument environments and deployments were left unchanged.

The benchmark project loaded HdrHistogram 0.4.0 and JSON 1.13.4.
The CI tooling check used CoverageTools 1.4.2. No performance measurement
or project-wide coverage percentage is claimed.

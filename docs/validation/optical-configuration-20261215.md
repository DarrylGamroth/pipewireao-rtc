# Optical configuration precompilation

On 15 December 2026 the optics extension was tested in a separate checkout
of PipeWireAORTC at `22c2c62f`. The main checkout had changes to development
configuration, documentation and test files. Those files were left alone.
The new workload runs entirely in memory on the CPU when the extension is
precompiled. It exercises a two-channel response graph. The file loader
is compiled by signature, without opening any application files.

## Verification

Julia 1.13.5, one Julia thread and one BLAS thread were used with the
local AdaptiveOpticsSim changes based on `27c6f97b`, Proper `a31961e`,
AdaptiveOpticsCalibration 0.18.1 and AdaptiveOpticsSimPipeWireHIL 0.6.1.
Julia 1.10.14 is outside the project's compatibility range.

With only RTC loaded, `test_instrument_settings_transforms.jl`,
`test_instrument_configuration_bindings.jl` and
`test_instrument_components.jl` passed 179 checks. Loading AOS before
the metadata suite had violated its explicit import isolation check.
The separate command below passed 298 CPU checks in the science environment
with those local sources.

```sh
PIPEWIREAORTC_TEST_BACKEND=cpu julia --startup-file=no --project="$ENV_DIR" \
    test/captured_optical_preparation.jl
```

## Cost and scope

The extension package image grew from 0.25 to 13.29 MiB. The AOS preparation
benchmark in `benchmarks/results/platform/2026-12-15-radeon-memory` used
SPIDERS and GPI2 from `adaptive-optics-simulations` at `63de441`. Its
separate first-call traces recorded 170 → 119 and 244 → 195 entries with
`InstrumentConfiguration.` in their signatures. AOS graph preparation
also changed during this comparison. The measurements cover the combined
changes and do not isolate the RTC contribution.

Both graphs captured every node on AMDGPU 2.13.1 with the Radeon 680M.
They reproduced their output sums across revisions and their initial
frames after reset. The check used no live PipeWire service or hardware
control loop. CUDA was excluded.

## Reusing the loader with AMDGPU

The follow-up started from the clean `codex/instrument-latency` checkout
at `f04b2b30`. AOS was based on `d78d19eb` with a shared capture callback
and direct bilinear sampling of measured mirror influences. This removed
the last dependency on Interpolations and StaticArrays in the benchmark
environment. Proper remained at `a31961e`. No package versions changed.

With the smaller dependency set, the Julia invalidation log showed that
the new GPU methods for `all` and `any` invalidated instrument validation
on abstract metadata arrays. Reversing the import order still left about
1.4 GiB of compiler allocations for `precompile(load_simulation, (String,))`.
The optional `PipeWireAORTCOpticsAMDGPUExt` asks Julia to compile that
signature after AOS and AMDGPU are available. It introduces no package
dependency, instrument input, device initialization or runtime branch.

The extension's package image was 3.87 MiB. A fresh loader probe after
importing the full science stack still allocated 524.7 MiB compiling code.
A separate prototype using a standalone module cached the complete signature
but needed a 7.68 MiB image and a separate import. The measured graphs used
the extension alone.

The optional extension loaded in two fresh Julia processes with both
packages present. With the reduced environment and one Julia thread,
`test/test_package.jl` passed 77 checks, `test/test_instrument_influences.jl`
passed 16 and `test/instrument_influences_science.jl` passed 45. The last
suite ran in a separate process so it could load AOS after the RTC. Both
CPU processes verified that the extension remained inactive and AMDGPU
was absent.

The AOS graph driver in `benchmarks/results/platform/2026-12-15-radeon-memory`
used the same fitted SPIDERS and optical-reference GPI2 inputs as above.
Against AOS alone, the extension reduced host allocations for the first
instrument declaration from 2.26 to 1.38 GB for SPIDERS and from 3.46 to
2.59 GB for GPI2. Across all stages the two combined changes reduced
process instructions by 9.2% and 6.2% compared with the original pair
of revisions. The host became busy after the baseline. End-to-end wall
time increased, and a speedup remains unverified.
The comparisons include capture and reset checks on the Radeon. Neither
a live PipeWire service nor a hardware control loop was exercised. CUDA
remained unloaded.

## Shared configuration workload

The next run started from clean `codex/instrument-latency` at `a4c0df04`
with AOS `c5b77025`, Proper `a31961e`, Julia 1.13.5 and AMDGPU 2.13.1.
The two optics extensions share a small in-memory declaration. It exercises
YAML parsing, settings validation for scalar and array values, and graph
resolution. Only the base optics extension builds the CPU response graph.
The AMDGPU extension repeats the configuration calls after array methods
become available. No service, device, external prescription or instrument
asset is needed to build the workload.

In separate fresh processes we traced the same SPIDERS and GPI2 inputs as
above before changing AOS. The comparison covers the loader, settings and
selected graph document. It excludes imports and system construction.
The baseline traces come from the preceding configuration probes at the
same revisions. All three products agreed exactly with the saved CPU
inputs for each graph.

| Radeon configuration | SPIDERS | GPI2 |
| --- | ---: | ---: |
| Settings allocations, decimal MB | 301.69 → 1.37 | 422.59 → 1.19 |
| Recompilation records during loading and settings | 25 → 0 | 28 → 0 |
| Total host allocations across the three stages, decimal MB | 1359.83 → 867.39 | 2565.37 → 1909.54 |

The traces still contain first-time compilations. The CPU optics extension
image grew from 14.15 to 14.71 MiB and the AMDGPU image from 3.86 to
7.96 MiB in this environment. Rebuilding and loading the stack took 78 s
under load, including dependency imports. This is a one-time observation.

With the AOS ZEMAX precompile changes in place, the following selectors
ran under the same resolved science environment. Each used a separate
Julia process, `--startup-file=no -t1` and one BLAS thread. The core
selector included `test_package`, `test_instrument_components`,
`test_instrument_settings_transforms` and
`test_instrument_configuration_bindings` from `test/` in fresh modules.
All 256 checks passed with AOS and AMDGPU absent. Running
`test/captured_optical_preparation.jl` with `PIPEWIREAORTC_TEST_BACKEND`
set to `cpu` and `amdgpu` passed 300 and 308 checks respectively. The
selector checks extension activation, seeded detector replay, reset and
external optical preparation. The combined application measurements
are in the AOS `2026-12-15-radeon-memory` results. No service or hardware
control loop was run. CUDA remained unloaded.

## In-memory optical document conversion

The second pass replaced the JSON writer and parser at the prepared component
and optical graph boundaries with the decoder's existing normalization pass.
A mutable copy can receive detector sampling and optional profile settings
without changing the generator's document. Mirror names and descriptions
use the same ordered traversal.

On the original instrument branch based on `5bb10c40`, all 315 captured
optical preparation checks passed on the Radeon 680M. The AOS benchmark
[records the joint changes](https://github.com/DarrylGamroth/AdaptiveOpticsSim.jl/blob/f5f2ef6d/benchmarks/results/platform/2026-12-15-radeon-memory/README.md#optical-document-conversion-and-graph-construction)
to configuration and graph admission. It includes both the reduction in
GPI2 configuration allocations and the higher temporary allocations during
graph construction. These are offline simulation results.

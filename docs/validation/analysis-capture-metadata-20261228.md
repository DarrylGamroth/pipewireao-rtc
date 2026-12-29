# Finite analysis capture on SDK 5

[RTC #113](https://github.com/DarrylGamroth/pipewireao-rtc/issues/113)
follows the [Link verification](selected-links-20261228.md). Work started
from clean main at `fb11e9be2e4755d20cebada6468d80ac0cb4d988` in
`~/workspaces/codex/worktrees/rtc-113` on `codex/rtc-113-capture-metadata`.
A clean archive of the binding excluded the sibling profiling edits.

## Why the first frame failed

The original [private-core test](https://github.com/DarrylGamroth/pipewireao-rtc/blob/fb11e9be2e4755d20cebada6468d80ac0cb4d988/test/analysis_capture_private_core.jl#L83-L135)
reached `PIPEWIREAO_ANALYSIS_READY name=capture-unused links=7`.
The first output, `mean`, then failed with
`InvalidStateException: output cannot preserve required source metadata`.

A temporary copy of FilterGraphPipeWire 0.6.2 recorded the first source and
destination layouts at `_preflight_output_slots!` in `src/graph_node.jl`.
It sampled the type and size of each record, source validity against the
output requirements, and the result of `metadata_fits(destination, source)`.
Sizes below are bytes. The table records allocated slots, including optional
records that may have no value on that frame.

| Record | Type | Source | Native discard | Explicit Stream |
| --- | --- | ---: | ---: | ---: |
| Header | 0x001 | 32 | 32 | 32 |
| AcquisitionIdentity | 0x300 | 40 | absent | 40 |
| ExposureTiming | 0x301 | 24 | absent | 24 |
| ReferenceTimestamp | 0x305 | 24 | absent | 24 |

Source validation passed in both runs. The first missing slot was
AcquisitionIdentity. The discard destination failed the copy capacity check.
All six explicit destinations passed it. Supplying values for the three
records could not create the missing slots.

The SDK 5 [discard contract](https://github.com/DarrylGamroth/PipeWireAO/blob/337bd2bb1623747af6822b1d9c7844525a6b12fe/docs/discard.md)
advertises no custom records. [Buffer negotiation](https://github.com/DarrylGamroth/PipeWireAO/blob/337bd2bb1623747af6822b1d9c7844525a6b12fe/src/pipewire/buffers.c#L279-L285)
requires both peers to advertise them. The ordinary RTC graph profile
made the three slots optional at negotiation. FilterGraphPipeWire then
preserved the source of each derived output, which requires space for every
source record. Thus Link readiness and failure at first publication are
consistent.

## Ownership and regression boundary

[RTC analysis](../../ext/analysis.jl) knows which finite-capture outputs
have no declared peer. It uses the same selection for sink creation and
for the output `propagation = :drop` policy. Header remains mandatory.
RTC retains the profile declarations so the graph constructor still rejects
an attempt to drop required records. The frame observer reads the graph's
admitted sample metadata independently of the sink buffers. No per-frame
logic, graph engine, binding or native SDK changed.

The old mixed case explicitly connected a second native discard sink to
`mean`. That sink also lacks custom slots. The test retains this combination
as a negative case. It must fail preservation, leave an incomplete receipt,
publish no artifacts and leave the independent node alive. The valid mixed
case uses the [explicit Stream fixture](../../test/helpers/analysis_capture_fixture.jl)
on `mean` and five owned discard sinks. The Stream checks identity,
exposure duration and reference time. See the [configuration guidance](../JULIA_DEPLOYMENT_USAGE.md#streaming-statistics-and-acquired-artifacts).

## Verification

Linux private software cores, Julia 1.13.5 and PipeWireAO_jll 5.0.0+0
(native revision `337bd2bb1623747af6822b1d9c7844525a6b12fe`,
artifact `619e9d3b458ffa48cdec0006d252bb6f6098ea9b`). The Project excludes
Julia 1.10 LTS. These are functional software checks. They do not qualify
hardware or timing.

| Dependency | Version | Git tree or revision |
| --- | --- | --- |
| FilterGraphAlgorithms | 0.14.2 | `ec7af61a51327350dca4db0fb61c15f085fae652` |
| FilterGraphs | 0.12.2 | `8cd25dfde7e68c26facada4020ff3ed4f701dffc` |
| FilterGraphPipeWire | 0.6.2 | `801a5b03471d981eef2409ef71b480d51b078f71` |
| PipeWireAO_jll | 5.0.0+0 | `10b7538fc523e549fa12225948c721d02b26616a` |
| PipeWireAO graph selectors | 0.10.0 | commit `9120346317174d2cf40f01ed3b943c82ed45cd7d` |
| PipeWireAO science suite | 0.10.0 | registered tree `7791fb847d7f0ab0bf85133f4561bf03ecd30fce` |

Use the temporary graph project from [the reproduction](https://github.com/DarrylGamroth/pipewireao-rtc/issues/113)
with its RTC source pointing at the checkout under test. Run from that
checkout with the matching native prefix. The final tests used unmodified
packages. The diagnostic copy was only used to record the layouts above.

```sh
export TMPDIR=/tmp
for name in analysis_capture_private_core analysis_capture_explicit_private_core \
            analysis_links analysis_metadata analysis_statistics analysis_synchronized_inputs
do
    julia --startup-file=no --threads=3,0 --project="$work/graph" "test/$name.jl"
done
```

- The [discard selector](../../test/analysis_capture_private_core.jl) passed
  71 assertions. The two valid cases registered eight samples with the
  expected FITS mean, units and acquisition generation. Each case observed
  seven Links before publication and zero after exit. A discontinuous Header
  yielded `invalid_metadata` without artifacts.
- The [explicit selector](../../test/analysis_capture_explicit_private_core.jl)
  passed 21 assertions. It verified the three FITS products and metadata
  delivery. Missing factory checks retained prompt incomplete receipts.
- The original submissions without extra metadata values passed 31 checks
  when rerunning the automatic discard, rejection and missing-factory cases.
- Link policy, metadata, statistics and synchronized input checks passed
  61, 20, 50 and 3 assertions respectively.

The [maintained CPU science suite](../../test/science/README.md)
now runs both capture selectors. On 29 December the registered
`--threads=4,1 test/science/runtests.jl private_core` run passed 582
assertions, including the 71 and 21 above. The first combined run had
one failure in the analysis import check. A fresh Julia process loaded
neither GPUCompiler nor KernelAbstractions with the analysis dependencies,
then loaded both with the calibration and simulator dependencies. Running
the discard fixture first checks the isolated analysis import contract
without weakening that assertion.

The registered core package suite passed 16,842 assertions across 688
test summaries with `Pkg.test(; allow_reresolve=false)`. The missing Git
object diagnostic comes from the [deliberate retrieval failure](../../test/test_configuration_store.jl)
in the configuration store tests.

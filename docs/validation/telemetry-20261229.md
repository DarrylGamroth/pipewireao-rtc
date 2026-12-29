# Telemetry export and observation loss on SDK 5.0.1

[RTC #103](https://github.com/DarrylGamroth/pipewireao-rtc/issues/103) concerns
the queue policy visible to observers. [RTC #104](https://github.com/DarrylGamroth/pipewireao-rtc/issues/104)
concerns which connections the session requires. These decisions are independent.

## Export and playback

Before the change, a raw module and a telemetry template each accepted
`queue.max-buffers = 3` with `playback.props = { queue.max-buffers = "1" }`.
Both exported the misleading value. The raw export also omitted storage and
overflow. [Native policy publication](https://github.com/DarrylGamroth/PipeWireAO/issues/14)
corrects the live properties on SDK 5.0.1, which could hide an invalid export.

[Queue configuration](../../src/deployment/queue_configuration.jl) now
validates both forms after substitution and template expansion. Capacity uses
the [SDK 5 bound and decimal representation](https://github.com/DarrylGamroth/PipeWireAO/blob/d22dd53cd4545bc52578e0176feffaafcea3e400/src/modules/queue/module-queue.c#L2126-L2149).
The [export tests](../../test/test_mode_inheritance.jl) check omitted, equivalent
and contradictory properties, explicit metadata and naming, loop and group
selection, optional loading and capture ownership. A conflict names the queue
and field. Export never changes lease or backpressure into lossy copying.

The template previously rejected an explicit `node.sync-group` while raw
declarations retained it. The template now accepts this key on both endpoints.
The live test checks separate capture and playback sync groups on all five
queues. The independently selected `node.group` still controls the required
playback driver check.

The [live selector](../../test/integration/telemetry.jl) combines raw modules
with a selected mode, writes and decodes the resulting SPA configuration and
loads those modules on a fresh daemon. All three exported fields matched bound
playback Node info for every row.

| Queue | Storage | Overflow | Capacity | Eligible for RTC analysis |
| --- | --- | --- | ---: | --- |
| Detector, raw | copy | drop-oldest | 1 | Yes |
| Command, template | copy | drop-oldest | 1 | Yes |
| Retained | lease | drop-oldest | 1 | No |
| Blocked | copy | backpressure | 1 | No |
| History | copy | drop-oldest | 3 | No |

The existing [analysis checks](../../src/analysis/Analysis.jl) still inspect
module arguments as well as any advertised endpoint policy. A general
bounded viewer and a capacity-one analysis route have different requirements.

## Failure boundary

MediaSession admitted three required Links on a private software core.
One connected a camera to detector capture. The other two carried the same
command output to an actuator sink and to command capture. A test Filter
acknowledged native SourceControl requests. The test submitted lifecycle
commands at the MediaSession machine and exercised real discovery, negotiated
formats, source receipts and required Link withdrawal.

* The no-viewer control received 16 ordered commands of 32,768 bytes each.
  After the first eight, Stop held the source and Reset advanced the generation
  from one to two at sequence zero. The same cohort passed held verification
  before the second Start.
* The detector and command viewer cases held a playback buffer while another
  four frames passed, detached, continued without a viewer and reattached
  with a new Link identity. Both generations delivered fresh playback.
  All command Header sequences, payload bytes and source control histories
  through the final frame matched the no-viewer case.
* Four separate Running sessions lost the detector capture Link, command
  capture Link, actual actuator Link or command queue capture Node. Each
  entered Fault. The source received revocation while surviving Links still
  existed and acknowledged a stopped cursor at sequence eight. Withdrawal
  left zero Links and no cleanup failure. Reset in Fault was refused. Quit
  reached Offline. A fresh core and session repeated the baseline.
* The SDK [module permission mask](https://github.com/DarrylGamroth/PipeWireAO/blob/d22dd53cd4545bc52578e0176feffaafcea3e400/src/pipewire/module.h#L27)
  lacks the [execute permission needed for registry removal](https://github.com/DarrylGamroth/PipeWireAO/blob/d22dd53cd4545bc52578e0176feffaafcea3e400/src/pipewire/impl-core.c#L99-L109).
  Attempted module removal left capture present. The queue fault test
  therefore removes the actual capture Node. It does not unload a module.

[RTC-DEV-006](../operations.md#rtc-dev-006--optional-observation) now describes
this existing behavior. Passivity controls scheduling. Declaring a capture
Link makes it required. Optional scalar publication remains with the publisher.
No new routing owner or lifecycle exception is needed.

## Reproduction and limits

The clean `rtc-telemetry` worktree on `codex/telemetry-103-104` started at
`b647cee9311ab6ce6ccda0307c6e6b99419b7ec6` on main. Results include the
changes on this branch. Unrelated profiling work stayed outside the worktree.
Julia 1.13.5 used PipeWireAO.jl 0.10.1 and PipeWireAO_jll 5.0.1+0. The RTC
project excludes Julia 1.10 LTS.

From the repository root with the project registries installed, run

```sh
export TMPDIR=/var/tmp
julia --startup-file=no --project=. -e 'using Pkg; Pkg.instantiate(; workspace=true)'
export PIPEWIREAO_PREFIX="$(julia --startup-file=no --project=. -e 'using PipeWireAO; print(PipeWireAO.LibPipeWire.PipeWireAO_jll.artifact_dir)')"
julia --startup-file=no --project=. -e 'using Pkg; Pkg.test(; allow_reresolve=false)'
julia --startup-file=no --project=. test/integration/managed_links.jl --telemetry
julia --startup-file=no --project=test/graph -e 'using Pkg; Pkg.instantiate()'
julia --startup-file=no --threads=3,0 --project=test/graph test/latest_output_private_core.jl
```

The package suite passed before the final sync-group allowlist change.
The configuration store's missing-object test deliberately triggers a failed
`git cat-file` lookup. After the allowlist change all 709 focused export, mode,
metadata, composition and analysis tests passed. The telemetry selector passed
750 checks on each of three consecutive runs. The separate optional scalar
publisher tests passed 74, including replacement of its optional input Link.
The [independent managed-core selector](../../test/integration/README.md#managed-links)
passed 633 checks using the RTC site access module built against the same
SDK and a temporary systemd user unit, without a GUI executable.

The direct test needs an unrestricted private socket to inject failures.
The restricted regression exercises manager-owned viewer attachment separately.
The RTC-owned restricted socket configuration still needs the
[post-5.0.1 access fix](https://github.com/DarrylGamroth/PipeWireAO/commit/735539aae9187427447cc46a79a21c8869163602).
These were functional software tests on housekeeping CPUs. Deterministic
Streams supplied detector and command frames. They do not qualify a scientific
controller, physical device, installed instrument, latency or jitter.

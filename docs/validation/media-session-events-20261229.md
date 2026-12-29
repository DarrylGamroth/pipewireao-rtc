# MediaSession object events on SDK 5

29 December 2026 · [RTC #112](https://github.com/DarrylGamroth/pipewireao-rtc/issues/112) ·
[Binding parity report](https://github.com/DarrylGamroth/PipeWireAO.jl/issues/13#issuecomment-8179236740) ·
[Native parameter clear failure](https://github.com/DarrylGamroth/PipeWireAO/issues/19)

## Shared owner-side merge

RTC requires [PipeWireAO.jl 0.10.1](https://github.com/DarrylGamroth/PipeWireAO.jl/tree/v0.10.1).
[MediaSession](../../src/media_session/objects.jl) checks the binding serial
and object ID or the Link sequence, ID and four raw endpoints, then calls
`PipeWireAO.merge_info` once per accepted event. It applies admission,
loss reporting and retirement in queue order. This preserves an intervening
error even if a good event has already arrived. The raw event retains its
own mask. The accumulated value shares read-only payloads with prior
events. Removal discards the snapshot for that binding.

The binding now owns the five merge paths, initial defaults, cumulative
masks and explicit clears. This release also includes the
[selected Link helper](selected-links-20261228.md), so all five callers
use the selected Node and Port globals directly through Common.
[RTC-DEV-003](../operations.md#rtc-dev-003--exact-topology-realization-and-cleanup)
still governs exact topology and cleanup.

The adoption started from clean RTC `69b92781d478040310dfb55be9448f1a391d83d8`
in `~/workspaces/codex/worktrees/rtc-merge-info` on `codex/rtc-merge-info`.
The binding release and native SDK used separate clean sources to exclude
ongoing profiling edits. The core, graph and science environments resolved
the [registered tree](https://github.com/DarrylGamroth/PackageRegistry/commit/7f6c1ee4f9992e562e5ece0db82372e3e609bf34)
`d41e5b38a474ad9a18da7728fb6e5f18db49ea2d`.

The object selector passed 259 assertions in each of three runs with the
same binding source. First run the original RTC. Then, in a temporary copy
of the test module, evaluate the original merger and the new helper with
the same previous value and raw delta. Check the type and every field with
`isequal` and pass the shared result to the owner. Finally run the new
RTC alone. All 187 compared events matched in the paired run, including
62 Node, 71 Port, 45 Link, 5 Client and 4 Factory updates. Rejected raw
Link events never reached the merger. The owner tests checked their fault
and recovery decisions separately.

### Checks on the corrected SDK

Julia 1.13.5 on Linux x86-64 loaded the [corrected SDK 5](https://github.com/DarrylGamroth/PipeWireAO/blob/287ae45fce7786a2876a11b6eff5b0d714648d77/docs/review/parameter-clear.md)
at `287ae45fc`. RTC requires Julia 1.13 and excludes 1.10 LTS. The
published PipeWireAO_jll 5.0.0+0 artifact predates that native fix.
Use the [binding's isolated artifact override](https://github.com/DarrylGamroth/PipeWireAO.jl/blob/v0.10.1/docs/INFO_MERGE_VALIDATION.md)
and its SDK environment variables before running the following commands
from RTC. Keep the registered binding in the workspace.

```sh
julia +release --startup-file=no --project=. -e 'using Pkg; Pkg.instantiate(; workspace=true)'
julia +release --startup-file=no --project=. --threads=3,1 test/media_session_objects.jl
julia +release --startup-file=no --project=. -e 'using Pkg; Pkg.test(; allow_reresolve=false)'
rtc-run bash -c 'taskset -pc $$'
rtc-run taskset -c 2 julia +release --startup-file=no --project=. \
    --threads=1,0 benchmark/media_session_events.jl
```

| Check | Passed assertions |
| --- | ---: |
| RTC core suite with the registered binding | 16,902 across 692 summaries |
| Private core, acquisition, host and process | 108, 38, 182 and 22 |
| Transport, allocations and parameter transfer | 163, 80 and 18 |
| Graph analysis Links, explicit capture and latest output | 61, 21 and 74 |
| Science calibration transport and named transport | 33 and 120 |
| Binding tracker fixtures and [callback comparison](../../benchmark/media_session_events.jl) | 156 and 66 |

The extension runs caught three callers still passing `core` to
`Common.selected_link`. All five graph and science selectors above passed
after updating those callers. On CPU 2, staging raw events took 0.679 µs
per event versus 19.791 µs for immediate snapshots using the batch method
below. These measurements exclude queue draining and owner-side merging.

A separate managed callback check compared the shared result with the
native tracker after listener teardown. With matching parameter counters,
all 30 checks passed for Node, Port and Device through a populated list,
an unrelated property change, two clears and repopulation. The native
introspection suite passed all six checks.

## Original comparison at RTC #112

The [earlier implementation](https://github.com/DarrylGamroth/pipewireao-rtc/blob/69b92781d478040310dfb55be9448f1a391d83d8/src/media_session/objects.jl#L212-L315)
merged the five types locally. The following observations describe that
revision and the original SDK 5 binary.

## What distinguished the paths

The [queued decision tests](../../test/media_session_events.jl) stage a whole
burst, then check the owner after each event. The [original callback comparison](https://github.com/DarrylGamroth/pipewireao-rtc/blob/69b92781d478040310dfb55be9448f1a391d83d8/benchmark/media_session_events.jl)
sends the same native inputs to a raw listener and the binding tracker.
It saves each immediate snapshot, closes the listeners, drains the RTC
queue and compares every raw and accumulated field, including masks.
It checks the expected differences explicitly. The binding has no
per-event snapshot subscription at the tested revision.

| Object | Sequence and observed result |
| --- | --- |
| Node | PROPERTIES alone ignores unmasked state and counts. Separate input and output count updates accumulate. ERROR followed by RUNNING before drain records loss in RTC. Polling after the burst misses ERROR. |
| Port | Change output to input with unchanged properties. RTC detects a captured identity change. Native accumulation keeps the first direction. After removal and ID reuse a delayed callback with the old serial leaves the replacement untouched. |
| Link | Deliver PROPERTIES, FORMAT and PAUSED separately. Only the third admits the valid ndarray Link. Follow with ERROR, a cleared or invalid Format, or an endpoint mismatch, then a good event. Each fault remains recorded once through recovery and retirement. Both accumulators keep output Node 1 when the raw ID changes to 99. Validate the Link ID and all four raw endpoint IDs before merging. |
| Client | No tracker. A mask-zero event preserves properties. A masked empty dictionary clears them and can invalidate captured identity. |
| Factory | No tracker. Change the name on a mask-zero update. RTC observes the identity change while retaining properties. [Native accumulation](https://github.com/DarrylGamroth/PipeWireAO/blob/337bd2bb1623747af6822b1d9c7844525a6b12fe/src/pipewire/introspect.c#L322-L348) keeps the original name, type and version. |

For Node and Port, send `ParamInfo(3, 1, 99, 41)` then
`ParamInfo(3, 7, 88, 51)`. RTC preserves the supplied user and sequence
pairs. The tracker returns `(1, 0)` then `(2, 0)`. This is a value
difference. The direction test isolates a separate admission difference.

A PARAMS update with one entry followed by a masked empty list worked in
RTC for both types. The SDK 5 trackers aborted separately in
`pw_node_info_merge` and `pw_port_info_merge`. Both standalone C tests
in [PipeWireAO #19](https://github.com/DarrylGamroth/PipeWireAO/issues/19)
also exited 134 on glibc 2.41. The native zero-length resize released
the old list before the failure branch tried to free it again. Keep
these aborting checks separate from the in-process comparison. Repeat
them on the corrected SDK before adopting native merging.

A malformed Link state produced a listener error without queuing a
partial record. Binding tests exercise failed conversion, recovery and
close during delivery. Saved properties, parameters and a copied Format
POD remained readable after proxy and core teardown. The callback
fixture uses a scalar POD to test ownership. The RTC tests exercise
actual ndarray Format validation.

## Bounded callback cost

On `rtc`, the worker launcher admitted CPUs 1–7. The comparison ran on
CPU 2 under normal scheduling with one Julia thread. After a warm-up,
each trial injected 2,048 state-only Node updates with three properties
and one parameter retained from an earlier event. The snapshot case
ran the existing tracker and immediately staged its current value,
without an additional raw validator. The raw case staged the owned
delta. Queue draining was outside the timed region.

| Path | Median batch time per event | Julia allocation per event | Queue charge | Retained Julia queue |
| --- | ---: | ---: | ---: | ---: |
| Raw | 0.671 µs | 1,424 B | 442,368 B | 360,616 B |
| Immediate snapshot | 20.065 µs | 5,344 B | 1,255,424 B | 1,271,928 B |

Times are medians of 21 batch averages. A separate before/after pair
gave 0.661/0.668 µs raw and 19.820/19.828 µs snapshot. Allocation is
the last batch's Julia allocation divided by the count. Queue charge
sums per-record sizes. Retained size uses `Base.summarysize(queue)` at
peak occupancy including storage and the first overflow marker. The
queue rejects event 2,049. [Transport tests](../../test/media_session_transport.jl)
also exercise the independent byte bound with a reduced limit. Defaults
are 2,048 events and 4 MiB. These numbers exclude native heap use, server
delivery, end-to-end latency and hardware timing. They describe the original
tracker and this workload. The [binding validation](https://github.com/DarrylGamroth/PipeWireAO.jl/blob/v0.10.1/docs/INFO_MERGE_VALIDATION.md) measures owner-side merging separately.

## Verification and reproduction

Started from clean RTC `main` at `42600ac0fa78b65524f234f537a0881ff10ce4f7`
in `~/workspaces/codex/worktrees/rtc-112` on `codex/rtc-112-event-parity`.
The separate PipeWireAO and PipeWireAO.jl profiling edits were excluded.
Used Julia 1.13.5 on Linux x86-64. The project requires Julia 1.13
and excludes 1.10 LTS. Native PipeWireAO_jll 5.0.0+0 resolved to artifact
`619e9d3b458ffa48cdec0006d252bb6f6098ea9b`.

| Check | Passed assertions |
| --- | ---: |
| Object decisions, including 97 new assertions and private-core Link withdrawal | 259 before and 259 after |
| Pinned binding tracker fixtures and RTC callback comparison | 156 and 66 |
| MediaSession machine, controls, ingress, transport, effects and allocations | 4,746, 353, 534, 163, 107 and 80 |
| Single-threaded private core, acquisition, host and process | 108, 38, 182 and 22 |

The before run loaded the original `objects.jl` in the same object
test module. The registered PipeWireAO 0.10.0 build also passed the
259 object checks. The registered core suite passed 16,797 assertions
across 692 summaries with `Pkg.test(; allow_reresolve=false)`. The
[missing object test](../../test/test_configuration_store.jl) deliberately
removes a stored object and produces the Git retrieval diagnostic.

To reproduce the original comparison, use RTC commit `69b92781`.
Follow the [core setup](../../AGENTS.md#local-checks) for the registry
suite. For the source comparison, set `binding` to a local PipeWireAO.jl
checkout containing the tested revision. Run from the RTC root in Bash.
Use a short temporary path for private sockets.

```sh
work=$(mktemp -d)
mkdir "$work/binding" "$work/core"
git -C "$binding" archive 9120346317174d2cf40f01ed3b943c82ed45cd7d |
    tar -x -C "$work/binding"
julia +release --startup-file=no --project="$work/core" -e '
    using Pkg, TOML
    rtc = TOML.parsefile("Project.toml")
    deps = rtc["deps"]
    deps[rtc["name"]] = rtc["uuid"]
    sources = Dict("PipeWireAORTC" => Dict("path" => pwd()),
                   "PipeWireAO" => Dict("path" => ARGS[1]))
    open(Base.active_project(), "w") do io
        TOML.print(io, Dict("deps" => deps, "sources" => sources))
    end
    Pkg.instantiate()
' "$work/binding"
export PIPEWIREAO_PREFIX=$(julia +release --startup-file=no --project="$work/core" \
    -e 'using PipeWireAO_jll; print(PipeWireAO_jll.artifact_dir)')
for selector in objects controls ingress transport effects allocations; do
    julia +release --startup-file=no --project="$work/core" --threads=3,1 \
        "test/media_session_$selector.jl" || exit 1
done
for selector in test_media_session media_session_{private_core,acquisition_private_core,host,process}; do
    julia +release --startup-file=no --project="$work/core" --threads=1,0 \
        "test/$selector.jl" || exit 1
done
rtc-run bash -c 'taskset -pc $$'
rtc-run taskset -c 2 julia +release --startup-file=no --project="$work/core" \
    --threads=1,0 benchmark/media_session_events.jl
```

The benchmark imports private fixtures only from the pinned binding test
checkout. Production and ordinary RTC tests use public binding interfaces.

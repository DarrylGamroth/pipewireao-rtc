# CUDA graphs through installed RTC owner services

On 15 December 2026 we ran the four graphs on a Ryzen 7 6800H and
GeForce RTX 3080. The user manager started separate PipeWireAO core and
graph services from installed unit files. All placement checks passed
before and after streaming. The CUDA polling
worker used CPU 6 on GPI2 and SPIDERS. The FIFO 20 data loops ran on its
SMT sibling, CPU 7. Copper and CAL2 have no separate polling worker
in this comparison. The user manager was shared, with no isolated
cpuset. The replay source and command receiver were software endpoints.
These results exclude physical hardware and the full MediaSession lifecycle.

## Sustained command delivery

Each row spans 30 seconds after two seconds of warmup. Latency in µs
starts at scheduled release and ends at receipt of the last required command.
GPI2 requires three commands. Copper starts at the first of two blocks.
Percentiles cover delivered commands. Misses equal late deliveries plus
drops. Drops equal source skips plus frames submitted with no complete
command. Every delivered frame also had its complete supervision set.
A row with drops cannot establish a qualified latency bound.

| Graph | Hz | Owner | Due | Received | Median | p99 | Max | Misses | Late | Drops | Source skips | Missing after submission |
| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| CAL2 LLOWFS | 500 | Julia | 15,000 | 15,000 | 231.49 | 351.82 | 1,634.85 | 0 | 0 | 0 | 0 | 0 |
| CAL2 LLOWFS | 500 | Rust | 15,000 | 15,000 | 203.09 | 736.60 | 1,022.98 | 0 | 0 | 0 | 0 | 0 |
| CAL2 LLOWFS | 2000 | Julia | 60,000 | 59,716 | 201.20 | 411.71 | 8,817.18 | 463 | 179 | 284 | 284 | 0 |
| CAL2 LLOWFS | 2000 | Rust | 60,000 | 59,995 | 144.26 | 184.11 | 2,924.39 | 6 | 1 | 5 | 5 | 0 |
| GPI2 | 2000 | Julia | 60,000 | 59,981 | 287.72 | 319.41 | 602.92 | 20 | 1 | 19 | 2 | 17 |
| GPI2 | 2000 | Rust | 60,000 | 59,969 | 288.65 | 331.76 | 824.15 | 44 | 13 | 31 | 23 | 8 |
| Copper progressive | 474 | Julia | 14,220 | 13,888 | 1,197.79 | 2,148.01 | 2,461.79 | 523 | 191 | 332 | 332 | 0 |
| Copper progressive | 474 | Rust | 14,220 | 14,220 | 1,322.36 | 1,465.90 | 1,587.11 | 0 | 0 | 0 | 0 | 0 |
| SPIDERS dense | 100 | Julia | 3,000 | 3,000 | 121.55 | 274.73 | 430.08 | 0 | 0 | 0 | 0 | 0 |
| SPIDERS dense | 100 | Rust | 3,000 | 3,000 | 93.57 | 183.36 | 336.18 | 0 | 0 | 0 | 0 | 0 |
| SPIDERS dense | 2000 | Julia | 60,000 | 58,071 | 75.69 | 185.32 | 1,168.80 | 1,932 | 3 | 1,929 | 271 | 1,658 |
| SPIDERS dense repeat | 2000 | Julia | 60,000 | 59,997 | 68.46 | 82.90 | 521.27 | 5 | 2 | 3 | 3 | 0 |
| SPIDERS dense | 2000 | Rust | 60,000 | 60,000 | 66.24 | 78.55 | 121.23 | 0 | 0 | 0 | 0 | 0 |
| SPIDERS dense repeat | 2000 | Rust | 60,000 | 59,984 | 66.72 | 78.69 | 437.56 | 16 | 0 | 16 | 16 | 0 |

## Interpretation

We ran Julia before Rust in the first 2 kHz SPIDERS trial, then reversed
the order with fresh services. The initial Julia window lost up to 33
commands in succession. In the Julia repeat the only three missing
commands coincided with skipped releases. The repeat
p99 was 82.9 µs for Julia and 78.7 µs for Rust. All 16 Rust drops
in that repeat came from a single sequence of skipped releases. The shared host and
sequential trials do not establish a language or kernel cause.

Each of the 332 dropped Julia Copper exposures lacked at least one
scheduled input packet. They occurred within the first 11 seconds. All CAL2 drops
also coincided with a source skip. The two GPI2 runs had both source
skips and losses after submission. A missing command after submission
does not identify which stage failed.

## Verification and reproduction

A separate numerical comparison covers 456 GPI2 frames
with a shared history, 122 accepted Copper exposures, 61 SPIDERS frames
after excluding three invalid inputs and 256 CAL2 frames. The greatest
GPI2 difference was 3.18 × 10⁻¹² m. Copper reconstruction and the two
SPIDERS feedback outputs agreed exactly. CAL2 commands and residuals
agreed exactly. Both Copper backends withheld the same six exposures
and recovered on the next valid input. Both SPIDERS backends rejected
NaN and both signs of infinity. All timed SPIDERS deliveries matched
their dense references bitwise. The CAL2 checks replayed the recurrence
using each run's admitted history. Stateful GPI2 and Copper timing runs
check output identities, finiteness and completeness. Their cross-backend
numerical comparison uses the separate common-history run.

## Scope and provenance

This exercises the [owner placement](../CPU_ISOLATION.md) part of RTC-DEV-019.
The isolated reservation is a separate admission option. MediaSession startup
and mirror hardware remain outside this measurement. Each capture used a
private PipeWireAO socket, a paced in-memory replay and a software receiver
for commands and supervision. The launcher rendered the process policy
with `InstrumentExport.combine_profile`, generated the installed owner units
with `SystemdOwners.owner_service_unit` and checked `Placement.snapshot`
before releasing data and after drain. The timer used FIFO 10. The CUDA
polling thread used SCHED_OTHER. A missed release could not trigger a burst
of stale frames. We recorded 544,440 scheduled exposures, including both
SPIDERS repeats. The 30 runtime-linked units across setup, qualification and
measurement were all inactive and unlinked after the run.

The graph owners used the following revisions on Linux 6.12.117 with
systemd 257.13, Julia 1.13.5 and NVIDIA driver 620.70.06.

- PipeWireAORTC `3fb23353` on the tree merged by PR 78.
- PipeWireAO ndarray module `ccdea1bac` with conditional groups.
- filtergraph-rs `05ac17d` plus pre-existing shape rejection changes.
- JuliaFilterGraph `baa7ce1` plus pre-existing callback and metadata changes.

The extra changes were present in the graph checkouts before placement
work. The measured binaries cannot be reproduced from the commits alone.
The private measurement record retains the service definitions, effective
thread snapshots, graph and replay identities, ledgers, per-second counts
and compressed captured outputs. The SHA-256 digests below identify the
exact inputs to that record.

| Artifact | SHA-256 |
| --- | --- |
| `libfiltergraph_fgn_cuda.so` | `056e119d142199b0f2f67eb4d05f4da289d1ced23fc8acc87c4b28a084d752c6` |
| `libpipewire-module-ndarray-filter-chain.so` | `5a174c78008d8636c224715701414f02a46ffc8775f61e05251e6d20396dd240` |
| `callback/rust.patch` | `10438b14f03538111ecb62496d4ea8623ede7a1ff9b40b3fc7e02551d5383977` |
| `callback/worker.patch` | `f8846e35a5eff083e8aff97979c6535ee2e447fd69845096e7d044f4a1a27671` |

The local RTC suite passed 16,278 checks in 680 test sets including Aqua.
Reproduce the service and placement tests in the resolved RTC workspace
with the following commands.

```sh
JULIA_NUM_THREADS=3,0 OPENBLAS_NUM_THREADS=1 julia --startup-file=no \
    --compiled-modules=existing --project=test test/runtests.jl
julia --startup-file=no --project=. test/test_systemd_owners.jl
julia --startup-file=no --project=. test/test_loop_placement.jl
```

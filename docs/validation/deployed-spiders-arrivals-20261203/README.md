# Deployed SPIDERS CPU graphs with independent camera arrivals

Julia and Rust each ran the deployed SCC and 20 × 20 ML-LLOWFS through one shared controller on a private PipeWire core. Across five 100 Hz runs, every valid frame the camera published produced exactly one command and one state. Both matched the archived SpiderMan service when it processed the same events in the order captured. Camera publication and event order varied under load.

## Graph and recovery

The two owners used identical science declarations, the same fitted calibrations and the same seven RTC Links. The SCC selected 22,080 pixels from each differenced 416 × 380 image. The ML branch cropped a 34 × 47 image and estimated 14 modes. Each branch projected into the same 468-actuator residual space. The core queued accepted residuals for the shared 414-coordinate controller, which retained its constraint feedback internally. When both inputs arrived in the same processing cycle, SCC took precedence by declaration order. MediaSession admitted all seven Links and withdrew them on Quit in every run. Capture used a software sink.

The latest Rust release tested, v0.3.1, still stopped ML processing on a dark crop. The candidate rejects that sample and preserves acquisition metadata across region extraction, ML and system-flat addition. Both owners withheld dark and in-crop NaN frames, accepted the out-of-crop NaN case, and recovered on the next valid input. The transport candidate also handles a synchronous consumer that stalls and returns buffers later. All seven producer Ports negotiated reliable delivery and exclusive ownership. The Rust workspace passed 768 tests and the transport passed 12 focused native tests. [Released baseline](../deployed-spiders-cpu-20261202/README.md) · [Rust changes](https://github.com/DarrylGamroth/filtergraph-rs/pull/24) · [PipeWireAO changes](https://github.com/DarrylGamroth/PipeWireAO/pull/5)

## 100 Hz replay on a Ryzen 7 6800H

Each run scheduled 1,000 camera slots independently of capture. The ten-frame corpus repeated 100 times, with 800 valid and 200 rejected slots. The PipeWire quantum was 96 samples at 48 kHz (2 ms). Process placement, single-threaded BLAS, replay contents and graph settings were fixed. Each owner first exercised the ten startup events. Runs marked “tie” also exercised simultaneous SCC and ML inputs before pacing. Host load varied between runs. All five used Rust candidate `4cd9c21` when selecting Rust and the same server library and arrival module from `e97998b`. Julia used FilterGraphAlgorithms 0.13.6, FilterGraphs 0.11.0 and FilterGraphPipeWire 0.5.16 with PipeWireAORTC 0.7.40.

| Owner and startup | Host load¹ | Camera slots published | Valid commands / 800 | Publication to command, p50 / p99 / max (ms) | Scheduled slot to command, p99 (ms) | Commands ≥ 10 ms from slot |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Rust, tie | 2.7 → 2.1 | 1,000 | 800 | 2.75 / 3.67 / 4.50 | 4.67 | 0 |
| Julia, tie | 16.6 → 24.8 | 995 | 797 | 3.20 / 19.00 / 34.65 | 19.98 | 90 |
| Julia | 25.6 → 30.1 | 997 | 797 | 3.61 / 24.41 / 36.47 | 25.48 | 126 |
| Rust | 26.9 → 27.4 | 997 | 798 | 3.14 / 17.63 / 21.48 | 18.99 | 60 |
| Julia, tie repeat | 1.7 → 2.0 | 1,000 | 800 | 1.54 / 3.10 / 3.25 | 4.16 | 0 |

¹ Linux one-minute load average at run start and end on 16 logical CPUs. Publication time was sampled after the camera callback filled the outgoing buffer. Command time was sampled on entry to the capture callback. Latency and deadline counts include received valid commands. The camera and command columns account separately for slots with no camera submission. A backend speed comparison requires repeatable host load. Target-host deadline qualification remains open.

## Order and numerical accuracy

The independent comparison joined each header sequence to its archived service residual and replayed the integrator and mixer from reset. Across 4,038 updates including startup, maximum absolute differences were 8.27 × 10⁻⁷ in normalized actuator command and 1.31 × 10⁻⁶ in controller state. The command tolerance was 2 × 10⁻⁵. The state tolerance was 2 × 10⁻⁵ plus 10⁻⁴ times the peak absolute reference state. All 8,076 command and state records preserved camera identity, generation, exposure number and duration, header timestamp and marker.

The two lower-load runs also matched scheduled camera order. In the three busier runs, eight valid camera slots missed publication. On 26 occasions an SCC update appeared immediately ahead of an earlier-published ML frame. Command and state always had the same order. Running the reference strictly in scheduled order gave a command discrepancy as large as 0.0198, even though every captured update agreed in actual order. The endpoint traces leave the precise location of each order reversal unresolved. An instrument that requires chronological control needs an explicit policy for late camera frames.

The separate evidence archive is `rtc-spiders-arrivals-20261203`. It retains the raw source and capture ledgers, binaries, manifests, failed controls, a relocatable non-actuating session and the reference replay. Its replay bundle begins with SHA-256 `51124752c91350fc`, and its raw evidence bundle begins with `eb7704d76bf8d4a8`.

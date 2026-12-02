# Controller priming on a private PipeWire core

The standalone CAL2 trial uses two Julia graph owners, the installed calibration
and an independently running CPU optical simulator. A test driver paces the
simulator pupil to isolate the LLOWFS exposure, the first SCC exposure and the
next complementary SCC exposure. Neither owner runs synthetic frames during
RTC activation. The command probe reads each captured graph's native Props,
submits Close through MediaSession and checks the requested and active property
generations. The instrument is the non-actuating development profile.

The shared gate and Julia producer match RTC commit `744e71d`. The trial
staged that runtime before the final configuration change that allows more
than 16 guarded controls on a graph. CAL2 declares one per graph.
[Controller gate](../../../src/media_session/correction.jl) ·
[Julia status producer](../../../ext/correction_priming.jl) ·
[Integration procedure](../../../test/integration/README.md#standalone-cal2-live-priming)

## CAL2 admission and Close

| Private-core checkpoint | SCC | LLOWFS |
| --- | --- | --- |
| Ready with all ten declared Links admitted | Open, unprimed, generation 0 | Open, unprimed, generation 0 |
| First usable LLOWFS residual, exposure 7 | Close refused, generation 0 | Open and primed, zero physical offset |
| First SCC exposure after Start, unfringed 2 | Close refused, generation 0 | Open and primed |
| Complementary fringed SCC exposure 3 | Primed while open. Explicit Close adopted at generation 1 | Open at generation 0 |

The two SCC images share an acquisition domain and generation. The first
carries a low electrical trigger and the second a high trigger. The paired
SCC residual carries the second exposure's identity. Both early requests
received the live-measurement refusal. Stop returned Ready and Quit returned
Offline. All ten RTC Links were removed. The independent simulator then
published LLOWFS exposure 17 on the same domain and generation. The command
probe ran with a paced source fixture and native output taps. The reusable
Julia pupil feeder was separately checked against the application configuration.
[Camera and command receipts](cal2-live-priming.json)

## Native FGN

The native check used the released PipeWireAO 4.0.10 host and Rust bundle
`5e19954`. A native subscriber observed the read-only Boolean start false
and become true on a complete acquisition with the PipeWire marker. The
property generations stayed at 1/1 throughout priming. Explicit Close
advanced both to 2 and produced the first numerical command `[3, -2]`.
The private-core probe passed ten assertions. The C graph-host regression
also exercised two native controllers, malformed input, read-only writes
and a guarded controller configured closed at startup.
[Native implementation, validation and test procedure](https://github.com/DarrylGamroth/filtergraph-rs/pull/12)

These runs cover separate Julia CAL2 graphs and native FGN controller
instances. A single retained multi-camera Julia composition still needs
owner support for observing each branch.
[Retained composition scope](../../reviews/20261202-project/REVIEW.md#repair-disposition)

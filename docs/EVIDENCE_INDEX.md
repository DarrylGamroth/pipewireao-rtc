# Delivery evidence catalog

| Engineering question | Verification record |
| --- | --- |
| How does RTC verify the managed SDK and recovery changes? | [RTC structure review](validation/rtc-review-20261229.md) |
| How were lost coverage and intermittent management IPC failures investigated? | [Managed preparation shutdown](validation/rtc-review-20261229.md#hosted-coverage-follow-up-2026-12-30) and [receipt and reaping races](validation/rtc-review-20261229.md#management-ipc-follow-up-2026-12-30) |
| Which session records can Julia and Rust select? | [Discovery and fresh Status on SDK 5.0.1](SESSION_DISCOVERY.md#discovery-verification-on-29-december-2026) |
| Can a displaced Stop expire without faulting a new Quit? | [Deadline boundaries, controller loss and cleanup](validation/stop-quit-20261229.md) |
| Which telemetry policy reaches observers and which losses fault a session? | [Queue export and live observation faults](validation/telemetry-20261229.md) |
| Who owns viewer and bulk parameter Links on restricted cores? | [Managed Link creation, overlap and teardown](validation/managed-links-20261229.md) |
| Do Julia and Rust agree on session messages? | [Versioned cases, reader verdicts and reverse verification](../test/data/native-session-v1/README.md) |
| Does the shared object merger preserve MediaSession decisions? | [Per-event parity and SDK 5 verification](validation/media-session-events-20261229.md#shared-owner-side-merge) |
| Why did finite capture fail after all seven Links were ready? | [SDK 5 discard and explicit metadata layouts](validation/analysis-capture-metadata-20261228.md) |
| Can a Link bind a replacement between discovery and submission? | [Selected endpoints on SDK 5](validation/selected-links-20261228.md) |
| Can MediaSession apply a scalar SRTC proposal while the graph runs? | [Scalar and array worker checks](validation/srtc-worker-20261226.md#scalar-properties-27-december-2026) |
| Can a slow calibration worker publish through the parameter owner and recover a withdrawn loan? | [Session and private-core checks](validation/srtc-worker-20261226.md) |
| What happens when a UI disappears during a read? | [Ingress and isolated TUI checks](validation/ui-loss-20261220.md) |
| What can a client inspect inside a controller? | [Session topology and Classic payload size](validation/graph-metadata-20261218.md) |
| What changed in Julia admission and first preparation? | [CPU comparison, checks and preserved records](validation/julia-rtc-simplification-20261216.md) |
| How does a coupled controller select and verify its calibration? | [Instrument validation and RTC bundle admission](validation/modal-control-20261214.md#graph-ownership) |
| How do slope rejection, filtered cleanup and saturation interact? | [Modal calibration and CPU graph checks](validation/modal-control-20261214.md) |
| Which RTC dependencies and accelerator backends were checked on 14 December? | [Package resolutions, device replay and installation](validation/dependency-refresh-20261214.md) |
| What does the optical configuration workload precompile? | [Instrument startup and graph preparation](validation/optical-configuration-20261215.md) |
| How did the installed CUDA graph owners handle sustained replay and missed inputs? | [Worker placement and delivery](validation/cuda-workers-20261215.md) |
| How does admission distinguish pinning from a whole-core reservation? | [CPU isolation and systemd cleanup](validation/cpu-isolation-20261215.md) |
| Which public calls select the admitted RTC and handle source revocation? | [RTC 0.8 and HIL migration](validation/session-api-20261213.md) |
| How does an admitted client reserve calibration writes and change simulator conditions? | [Live calibration controls and private-core checks](validation/live-calibration-20261213.md) |
| Can an opt-in observation output feed GPI2 vibration spectra? | [Export, power, private CPU timing and live spectra](validation/observation-spectra-20261213/README.md) |
| Can a stopped graph drain outstanding work during Reset? | [Control tests with a deterministic clock](../test/media_session_controls.jl) cover drain refusals, callback failures, stop identity, fresh tokens and deadline expiry. |
| How quickly does the installed GPI2 RTC report Ready and complete Start, Stop and Quit after PR 71? | [External timings, native replies and retirement](validation/gpi2-installed-lifecycle-20261209/README.md) |
| Which session dispatch paths load from a native package image? | [Retirement outcomes, first-call JIT and allocations](validation/session-owner-20261207/README.md#retirement-outcomes-and-package-image-dispatch) |
| Does the shared RTC start in under 10 s with default optimization and cached admission? | [GPI2 restart timings and JIT attribution](validation/gpi2-default-admission-20261208/README.md) |
| Does a dedicated CPU for the parameter publisher bring GPI2 under 10 s to Ready? | [Matched affinity trials and startup CPU profiles](validation/gpi2-publisher-affinity-20261208/README.md) |
| Does the five-mode RTC preserve Stop, cooperative Quit and native withdrawal on shared main? | [Rebase and verification](validation/session-owner-20261207/rebase.md) |
| Can one RTC task own dispatch and scientific write authorization? | [Single-owner handoff, cancellation order and allocations](validation/session-owner-20261207/README.md) |
| Which installed admission checks belong in the lifecycle HSM? | [Direct admission, cancellation and warmed allocation checks](validation/lifecycle-protocols-20261206/direct-admission.md) |
| Can installed and launcher startup share one Ready transition? | [Service-owned native Status and allocation checks](validation/lifecycle-protocols-20261206/installed-admission.md) |
| Can the parent contain exactly the five modes its clients see? | [Five lifecycle modes, protocol diagrams and comparison](validation/lifecycle-protocols-20261206/five-mode-parent.md) |
| What allocated in native payload commands, and what do the twelve lifecycle declarations represent? | [Command allocations and lifecycle states](validation/lifecycle-protocols-20261206/command-allocations.md) |
| Which protocol phases can the lifecycle owner remove while preserving fresh proof and command admission? | [Two-machine design and verification](validation/lifecycle-protocols-20261206/simplified.md) |
| When can installed readiness or an ordinary Stop change the public RTC lifecycle? | [Lifecycle and protocol machines, behavioral replay and warmed allocations](validation/lifecycle-protocols-20261206/README.md) |
| Which session states change how the RTC handles outside events? | [Parent design, acknowledgement ordering and behavioral replay](validation/session-policy-20261206/README.md) |
| Can a single Preparing state track RTC startup through the outstanding effect ticket? | [Behavioral parity and package-image comparison](validation/ticket-driven-preparing-20261206/README.md) |
| How much startup belongs to the simulator, retained graph or RTC, and what did Classic's observation overflow show? | [GPI2 and Copper restart timings and Classic incident](validation/retained-graph-startup-20261205/README.md) |
| Can the RTC replace either released CPU owner for the fitted CAL2 graph on one core? | [Live Julia → Rust → Julia replay](validation/cal2-live-owner-switch-20261204/README.md) |
| Do the fitted CAL2 CPU backends agree on mirror command units, clipping, feedback and rejection? | [CAL2 mirror-command replay](validation/cal2-mirror-command-replay-20261203/README.md) |
| Can the deployed SPIDERS cameras independently step one controller through Julia or Rust, and how often do commands arrive within 10 ms? | [Shared RTC session, command accuracy and 100 Hz timing](validation/deployed-spiders-arrivals-20261203/README.md) |
| Can both CPU backends reproduce the deployed SPIDERS SCC and ML-LLOWFS setpoints and recover from rejected camera events? | [Deployed SPIDERS sensor-to-setpoint replay](validation/deployed-spiders-cpu-20261202/README.md) |
| Do the fitted CAL2 CPU owners keep up at 100 Hz with rolling rejection and live calibration replacement? | [Paced Julia and Rust replay](validation/paced-cpu-owners-20261202/README.md) |
| Can an RTC use the same scientific graph and session Links with Julia or Rust? | [CPU owner replay and fitted CAL2 live links](validation/shared-cpu-graph-20261202/README.md) |
| Can one installed instrument follow a site runtime update and roll back across restarts? | [Registered runtime, private-core activation and shutdown checks](https://github.com/DarrylGamroth/pipewireao-rtc/pull/54) |
| Can LLOWFS data or a single SCC exposure authorize SCC closure? | [Standalone CAL2 and native FGN priming](validation/controller-primed-20261202/README.md) |
| Which shared defects were found and repaired after 0.7.37? | [Original findings, repair disposition and checks](reviews/20261202-project/REVIEW.md#repair-disposition) |
| How long does managed CAL2 CPU startup and Quit take when both controllers prime on live frames? | [Service timing, first usable exposures and failure cleanup](validation/cal2-managed-live-prime-20261127/README.md) |
| Does native Quit return a pending capture loan while its provider stays up? | [Shared CPU Quit regression and Classic CUDA check](validation/shared-quit-20261126/README.md) |
| What passed on CPU with RTC 0.7.33, and where does CPU pacing matter? | [CAL2 restart, Classic controls, Copper feedback and GPI2 pacing](validation/cpu-qualification-20261126/README.md) |
| Does an installed RTC admit its declared Links, quit cleanly and release its retained graph? | [Classic CPU admission and service shutdown](reviews/20261125-installed-session/REVIEW.md) |
| Does CAL2 keep publishing through native Quit and RTC reattachment with the bundled queue? | [Installed CAL2 camera sequences, open-loop priming and buffer withdrawal](validation/cal2-bundled-queue-20261125/README.md) |
| How quickly can CAL2 attach to a publishing simulator and detach? | [Installed package cache](validation/native-admission-queries-20261124/README.md#installed-package-cache) and [direct attachment measurements](validation/cal2-installed-attach-20261124/README.md) |
| What was the latency from the first live LLOWFS input to output? | [First-frame and steady-state measurements](validation/cal2-open-frame-latency-20261124/README.md) |
| How was open-loop startup exercised across instruments? | [Classic, GPI2 and SPIDERS graph checks](validation/direct-session-launch-20261124/instruments.md) and [CAL2 live priming and first corrections](validation/open-loop-startup-20261123/README.md) |
| What happened on the first DM edit, first correction and GPI2 shutdown? | [Native NDArray integration](validation/rtc-ndarray-integration-20261123/README.md) |
| Where were the 500 µs deadlines missed on the GPI2 replay? | [Matched traced and untraced windows](validation/gpi2-traced-replay-20261122/README.md) |
| How did SCC mode count, camera dropout and mirror saturation affect SPIDERS? | [Fitted CUDA simulator results](#spiders-fitted-cuda-simulator--2026-11-1718) |

Use the dated directories in [validation](validation/) and [reviews](reviews/)
for other runs. Each report records its configuration and distinguishes software
tests, simulation and instrument measurements.

## Calibration and optical reference verification — 2026-11-21

RTC `e546dcc` corrected SHA-256 checks on nested FITS references and the
expectations for managed optical inputs. The core suite passed 10,580 checks
in that cohort. [Calibration usage](CALIBRATION_METHOD_USAGE.md) ·
[Bundle tests](../test/test_calibration_bundle.jl) ·
[Optical tests](../test/test_external_optical_instrument.jl)

## SPIDERS fitted CUDA simulator — 2026-11-17/18

These runs used the RTC 0.7.23 cohort. Individual reports identify the
patches and calibration used. Camera timing below is in model time.

- On two held-out trajectories, the 112-mode self-coherent camera (SCC)
  controller reduced mean unfringed dark-hole contrast by 14.05% and 13.55%
  relative to 64 modes. Adding 32 lab-derived modes raised contrast by 5.31%
  and 5.13% relative to 112. These comparisons used the fitted simulator
  with photon noise disabled. [64 vs. 112 modes](https://github.com/DarrylGamroth/pipewireao-rtc/blob/66158056901d5715db7c9ecf0537e7243f542bea/docs/validation/spiders-fringe-banks-20261117/README.md) ·
  [112 vs. 144 modes](https://github.com/DarrylGamroth/pipewireao-rtc/blob/66158056901d5715db7c9ecf0537e7243f542bea/docs/validation/spiders-lab-mode-bank-20261117/README.md)
- During a 1.5 s pause in SCC input, LLOWFS delivered all 150 expected
  updates. The first returning SCC exposure primed the chopped pair. The
  opposite phase yielded a new correction 30 ms later.
  [Dropout and native command receipts](https://github.com/DarrylGamroth/pipewireao-rtc/blob/66158056901d5715db7c9ecf0537e7243f542bea/docs/validation/spiders-multirate-20261118/README.md)
- Restoring the sensor reference after a one-update pulse left all 1,197
  subsequent mirror commands clipped. In the protective Reset trial,
  Release left both integrators open. After a fresh pair on the calibrated
  flat and sequenced reclosure, the final three model seconds reached mean
  contrast 1.12484 × 10⁻⁵ against 1.12586 × 10⁻⁵ in the uninterrupted run.
  A separate ordering left SCC guarded when LLOWFS moved the mirror first.
  [Recovery verification](https://github.com/DarrylGamroth/pipewireao-rtc/blob/66158056901d5715db7c9ecf0537e7243f542bea/docs/validation/spiders-multirate-20261118/protective/verification.log) ·
  [Guarded close](https://github.com/DarrylGamroth/pipewireao-rtc/blob/66158056901d5715db7c9ecf0537e7243f542bea/docs/validation/spiders-multirate-20261118/reclose-order/README.md)
- The registered MLLOWFS estimator reproduced all 14 lab coefficients on one
  archived crop. [Estimator comparison and scope](https://github.com/DarrylGamroth/pipewireao-rtc/blob/66158056901d5715db7c9ecf0537e7243f542bea/docs/validation/spiders-multirate-20261118/modal-sensing.md)

## Retrieve historical records

The [published catalog](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/EVIDENCE_INDEX.md)
opens the documentation and its linked evidence together at the recorded revision.
It includes the retired WirePlumber prototype, earlier control migrations,
calibration campaigns and their reviews. The four November 9 GPI2 replay
reports also link to their original raw archives and keep their SHA-256 checksums.

From a clone with project history, read an old document or recover an archive
without changing the checkout. For example, from the repository root:

```sh
rev=5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea
git show "$rev:docs/WIREPLUMBER_SESSION_DESIGN.md"
run=docs/validation/gpi2-connected-20261109
git show "$rev:$run/evidence.tar.gz" > evidence.tar.gz
sha256sum -c "$run/evidence.tar.gz.sha256"
```

For the complete catalog immediately before this cleanup, use
`git show e69c39a:docs/EVIDENCE_INDEX.md`. To locate other versions of a file,
use `git log --all -- path/to/file`.

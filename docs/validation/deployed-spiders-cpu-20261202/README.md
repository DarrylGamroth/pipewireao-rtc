# Deployed SPIDERS SCC and ML-LLOWFS on CPU

Both Julia and Rust reproduced the archived SpiderMan service setpoints for eight valid camera events within 1.50 × 10⁻⁸ in normalized actuator units. The released Rust host stopped its ML branch on a dark frame. A later valid ML acquisition could not produce a correction in that session. Julia continued, as did the independent native SCC branch.

## Fitted graph and comparison

The saved Goldeye input was 34 × 47 pixels. Its 20 × 20 crop fed the deployed 240,584-parameter model, producing 14 coefficients and a 468-actuator residual. The SCC input was an already-differenced 416 × 380 CRED2 image with 22,080 selected pixels and the saved FP32 reconstructor. Each accepted event stepped the same 414-coordinate integrator once and produced a 468-actuator BAX307 setpoint. Camera order and initial playing state were replay inputs. The separate 112-mode simulation uses a two-output centroid.

The control compared each accepted event against the saved ML service outputs or independent SCC arithmetic, followed by the archived integrator and mixer reference in event order. The table shows maximum absolute differences across the same eight valid events.

| Output | Julia | Rust 0.3.0 |
| --- | ---: | ---: |
| ML coefficient | 2.105 × 10⁻⁷ | 1.314 × 10⁻⁷ |
| ML actuator residual | 4.378 × 10⁻⁸ | 3.074 × 10⁻⁸ |
| SCC actuator residual | 6.557 × 10⁻⁷ | 1.193 × 10⁻⁷ |
| Final normalized actuator setpoint | 1.491 × 10⁻⁸ | 1.491 × 10⁻⁸ |

## Rejection and recovery

The ten-event replay mixed SCC and ML arrivals, including two consecutive ML images, a dark image at event 5, a NaN inside the crop at event 7, and a NaN outside the crop at event 8. Julia withheld 5 and 7, preserved its feedback, and produced the reference setpoint on all eight valid events. A separate two-camera arrival delivered after event 10 also reproduced both ordered updates when SCC ran first. The exercised constraint feedback was zero throughout.

On the released native host the dark image returned `EINVAL` from ML inference, causing a PipeWire filter error. SCC still supplied its event 6 setpoint. The valid event 8 received no ML residual and the harness ended there. A fresh control submitted just the eight valid events in their original order, including the frame with a NaN outside the crop. All eight native setpoints and all four ML mode vectors passed the service comparison. A direct call to the released Rust plugin confirmed that both dark and in-crop NaN samples returned `EINVAL` with empty output. A well-formed subsequent input immediately succeeded on the same instance. A wrong-sized buffer separately returned `EMSGSIZE`.

## Deployment boundary

This was a single-stepped live PipeWire comparison. The Julia run used one benchmark adapter around the three prepared graphs. The native run used the three released Rust component graphs with a test relay. The relay forwarded each actual branch residual and prior shared feedback to the common controller. Both used the same model topology, calibration and saved frame contents. No measured values were fed back from the numerical reference.

The archived three-graph hardware replay has no directly loadable common RTC graph entry for this event routing. Julia's normal graph owner does not accept the three prepared graphs as one object. The released native loader refused a flat graph with both branch writers on the shared residual input. Native numerical comparisons used header sequence and timing only. The first native shared-controller update returned `ENOENT` when the residual carried acquisition identity, exposure duration, or both. Three separate runs exercised these cases. The different test adapters and these behavior gaps leave sustained camera-to-setpoint latency and full RTC interchangeability open for SPIDERS. [Released RTC](https://github.com/DarrylGamroth/pipewireao-rtc/releases/tag/v0.7.40) · [Julia model schema](https://github.com/DarrylGamroth/JuliaFilterGraph/pull/14) · [Rust model schema](https://github.com/DarrylGamroth/filtergraph-rs/pull/11)

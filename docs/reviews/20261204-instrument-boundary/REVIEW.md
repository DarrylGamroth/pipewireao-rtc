# Instrument-independent runtime review

Reviewed PipeWireAORTC at `e39de61`, the instrument repository at `8a16c57`
and the public HIL package at `f1d46d7`. The review followed configuration,
export, activation, admission, execution, calibration and shutdown. It
covered the Julia RTC and extensions, the native management companion,
installed launchers and the instrument build and run tools.

MediaSession owns the same admission, state machine, run controls and teardown
for each declared session. It matches declared owners, Nodes, Ports and Links.
systemd supervises processes. PipeWire schedules and transports frames. FGN
and FilterGraphs execute their declared graphs. Sensor kinds and SCC priming
are selected by capabilities or schema, which any instrument can declare.
[Session controls](../../../src/media_session/controls.jl) ·
[Sensor declaration](../../../src/instruments/schema.jl) ·
[Graph priming](../../../ext/PipeWireAORTCGraphExt.jl)

| Finding | Disposition |
| --- | --- |
| RTC-RV-08 · Copper had a second finite simulation loop in the instrument repository. | Remove the loop and use the public HIL runner for both acquisition modes. The portable simulation still supplies its own declared source ports and uses an externally provisioned controller. Copper has no current managed RTC profile in the instrument repository. |
| RTC-RV-09 · The SPIDERS developer preview installed an instrument-specific package and startup preferences. | Remove the preview. Nominal and fitted profiles have separate YAML graph selections and use the same registered HIL owner. |
| RTC-RV-10 · Calibration and finite correction lifecycle v1 accept only the published Classic and Copper identities. | This is an active protocol restriction, separate from ordinary RTC admission. Keep the published IDs intact until the acquisition protocol can accept declared identities and its consumers can be checked together. [Wire profile](../../ACQUISITION_LIFECYCLE_CONTROL.md) · [Deployment validation](../../../src/configuration/deployment_configuration.jl) |
| RTC-RV-11 · The instrument repository's managed run convenience command stages a fresh user service and sends Run. | The registered operator CLI and installed service already cover managed deployment and held startup. Migrate the convenience command's callers to that path before retiring it. [Deployment](../../../README.md#deploy-an-instrument-from-its-definitions) |

The project instructions require common runtime and deployment behavior for
all instruments. Named profiles remain data. Numerical regression tests may
use actual instrument assets through the shared interfaces.

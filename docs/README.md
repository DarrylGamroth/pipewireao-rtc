# PipeWireAO RTC task index

PipeWireAORTC runs the non-actuating development RTC. MediaSession owns
lifecycle, admission and declared Links. PipeWireAO transports detector and
command arrays. FGN and FilterGraphs execute the instrument's scientific graphs.

| Task | Where to start |
| --- | --- |
| Install the operator app | [Requirements](../README.md#requirements) and [Pkg Apps](../README.md#install-the-operator-cli-with-pkg-apps) |
| Deploy an instrument or roll back a site release | [Runtime selection and deployment](SYSTEMD_SESSION_STARTUP.md#select-a-runtime-and-deploy) |
| Install a portable export from Julia | [Package interfaces](JULIA_DEPLOYMENT_USAGE.md#package-interfaces) and [staged installation](JULIA_DEPLOYMENT_USAGE.md#start-a-fresh-staged-installation) |
| Start, stop or update an installed service | [systemd startup and shutdown](SYSTEMD_SESSION_STARTUP.md) |
| Attach to a simulator that is already publishing | [Independent source binding](HIL_CONFIGURATION.md#attach-an-rtc-to-an-already-publishing-source) |
| Configure the initial loop state and acquire a live measurement | [CAL2 open-loop startup](HIL_CONFIGURATION.md#start-cal2-with-correction-open) and [graph service lifetime](OWNER_BOOTSTRAP_DESIGN.md#graph-service-lifetime-across-rtc-sessions) |
| Find and control a running RTC | [Discovery](SESSION_DISCOVERY.md), [operator commands](../README.md#native-session-control) and [correction controls](JULIA_DEPLOYMENT_USAGE.md#open-and-close-correction) |
| Register artifacts or query management receipts | [Management endpoint](MANAGEMENT_ENDPOINT.md), [installation](../runtime/README.md#compiled-management-companion) and [catalog usage](JULIA_DEPLOYMENT_USAGE.md#headless-artifact-registration) |
| Load FITS inputs or update graph parameters | [FITS calibration inputs](JULIA_DEPLOYMENT_USAGE.md#fits-calibration-inputs) and [scalar recipes](CONTROL_ENVELOPE.md#scalar-srtc-properties) |
| Prepare and validate a calibration bundle | [Bundle and method usage](CALIBRATION_METHOD_USAGE.md) and [live acquisition](JULIA_CALIBRATION_ACQUISITION.md) |
| Export a graph with a pinned calibration | [Graph bundle validation](CALIBRATION_METHOD_USAGE.md#export-a-calibrated-graph) |
| Change a protocol or the scientific ownership boundary | [Architecture decisions](architecture.md), [operating requirements](operations.md) and [control envelope](CONTROL_ENVELOPE.md) |
| Run software or private-core checks | [Validation commands](../AGENTS.md#validation) and [integration checks](../test/integration/README.md) |
| Select the released CPU graph backends for the RTC | [Graph-owner environment and Rust bundle](../test/graph/README.md) |
| Find outstanding work or reproduce a measurement | [Current roadmap](roadmap.md#current-work) and [verification records](EVIDENCE_INDEX.md) |

The architecture and operating contract define the `RTC-ARCH-*` and
`RTC-DEV-*` requirements. Each verification record identifies the instrument,
software versions and operating conditions it covers.

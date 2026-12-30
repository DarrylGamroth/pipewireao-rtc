# PipeWireAORTC

[![CI](https://github.com/DarrylGamroth/pipewireao-rtc/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/DarrylGamroth/pipewireao-rtc/actions/workflows/ci.yml)
[![codecov](https://codecov.io/gh/DarrylGamroth/pipewireao-rtc/branch/main/graph/badge.svg)](https://codecov.io/gh/DarrylGamroth/pipewireao-rtc)
[![Aqua QA](https://raw.githubusercontent.com/JuliaTesting/Aqua.jl/master/badge.svg)](https://github.com/JuliaTesting/Aqua.jl)

PipeWireAORTC runs a headless adaptive optics real-time controller (RTC)
for development with simulated or independently supervised instruments.
**The current profile is non-actuating.** Physical-device operation and
safe-state recovery require separate qualification.

The Julia `MediaSession` module admits owners, creates the declared PipeWire
Links and controls the session lifecycle. systemd user services supervise
processes. PipeWireAO transports arrays, and FGN or FilterGraphs runs
the scientific graphs. The GUI and command line are clients of the same
native controls.

[Task index](docs/README.md) · [Architecture](docs/architecture.md) ·
[Operating contract](docs/operations.md) · [Roadmap](docs/roadmap.md#current-work)

## Requirements

- Linux with a systemd user manager and `waitpid` from util-linux for installed sessions.
- Julia 1.13 and the General and [DarrylGamrothRegistry](https://github.com/DarrylGamroth/PackageRegistry) registries.
- For this checkout, PipeWireAO.jl 0.10.1 or later in 0.10 and
  PipeWireAO_jll 5.0.2 or later in SDK 5. Keep the daemon, libraries and
  modules together. SDK 5.0.2 fixes startup of the managed telemetry queue.

PipeWireAORTC 0.10.12 raises the minimum SDK and binding versions. When
upgrading from 0.10.11, update the application environment and check the
resolved Manifest against [Project.toml](Project.toml) before deployment.

## Install the operator CLI with Pkg Apps

Add any missing registries, then install the registered operator app.

```sh
# Run each registry command only if that registry is absent.
julia --startup-file=no -e 'using Pkg; Pkg.Registry.add("General")'
julia --startup-file=no -e 'using Pkg; Pkg.Registry.add(Pkg.RegistrySpec(url="https://github.com/DarrylGamroth/PackageRegistry.git"))'

julia --startup-file=no -e 'using Pkg; Pkg.Apps.add("PipeWireAORTC")'
export PATH="$HOME/.julia/bin:$PATH"
pipewireao-rtc-session --help
pipewireao-rtc-session sessions
```

If you use a custom Julia depot, add its `bin` directory to `PATH`.
Pkg Apps installs the CLI in its own environment. The service uses the
Julia project selected at deployment.

## Deploy an instrument from its definitions

Start with an instrument directory, a portable profile, a host profile
and an instantiated Julia environment. The [deployment guide](docs/SYSTEMD_SESSION_STARTUP.md#select-a-runtime-and-deploy)
covers site runtime selection, fixed installations, graph qualification
and rollback. Use a fresh destination for each installation.

1. Select the runtime and deploy the instrument with the operator CLI.
2. [Link the generated units and start the instance](docs/SYSTEMD_SESSION_STARTUP.md#start-and-stop-an-installed-rtc).
3. Verify **Ready** before starting acquisition. An independent simulator
   can [keep publishing across RTC restarts](docs/HIL_CONFIGURATION.md#attach-an-rtc-to-an-already-publishing-source).

## Launch an exported session package

For a portable export, supply the export directory, matching SDK prefix
and a fresh destination.

```sh
pipewireao-rtc-session install --package "$export_dir" \
  --pipewire-prefix "$prefix" --destination "$install_dir"
```

To install and start a temporary instance from Julia, use
[`SessionRuntime.start!`](docs/JULIA_DEPLOYMENT_USAGE.md#start-a-fresh-staged-installation).

## Native session control

Run `pipewireao-rtc-session sessions` and set `session_uuid` to the intended
session's UUID. A [discovery record](docs/SESSION_DISCOVERY.md) is a locator.
Selection verifies the live endpoint and requests fresh Status. The first
`--` passes the command's own separator through Pkg Apps.

```sh
pipewireao-rtc-session -- control --session "$session_uuid" -- status
```

Choose the operation you need. Start and Stop control acquisition.
[Opening or closing correction](docs/JULIA_DEPLOYMENT_USAGE.md#open-and-close-correction)
is a separate operation.

| Intent | Command |
| --- | --- |
| Start acquisition from Ready | `pipewireao-rtc-session -- control --session "$session_uuid" -- session-start` |
| Hold acquisition and return to Ready | `pipewireao-rtc-session -- control --session "$session_uuid" -- session-stop` |
| Hold, reset and start the simulation | `pipewireao-rtc-session restart --session "$session_uuid"` |
| Withdraw the session | `pipewireao-rtc-session -- control --session "$session_uuid" -- quit` |

Restart uses one verified connection and one deadline. A failed or unknown
outcome stops the sequence. Never automatically replay an uncertain command.
See [shutdown and cleanup](docs/SYSTEMD_SESSION_STARTUP.md#cleanup) for
systemd stop and recovery.

## Development and testing

From the repository root, load the checkout and list sessions without
starting a service.

```sh
julia --startup-file=no --project=. -e 'using Pkg; Pkg.instantiate(; workspace=true)'
julia --startup-file=no --project=. session_cli.jl sessions
```

- [Julia interfaces and examples](docs/JULIA_DEPLOYMENT_USAGE.md#package-interfaces)
  cover deployment, calibration, FITS inputs and graph controls.
- [Local checks](AGENTS.md#local-checks) cover the core package.
  [CPU science](test/science/README.md), [graph owners](test/graph/README.md)
  and [integration tests](test/integration/README.md) have their own prerequisites.
- [CI](.github/workflows/ci.yml) runs core and CPU science jobs on pull
  requests and pushes to `main`. Combined Julia and native management
  line coverage must exceed 90%. See the [evidence catalog](docs/EVIDENCE_INDEX.md)
  for the scope of each qualification.
- [rtc.code-workspace](rtc.code-workspace) opens related repositories
  together. Each keeps its own history and Julia environment.

## Upgrading from 0.9 to 0.10

Regenerate exports and update sessions and clients together. Recovery Close
checks the expected controller generations. Route managed graph writes through
MediaSession. Keep legacy extrapolator readers with their instrument fixtures.
See [simulation migration](docs/HIL_CONFIGURATION.md#migrate-an-rtc-application),
[mirror response options](docs/HIL_CONFIGURATION.md#set-a-mirror-response-before-export)
and [scalar SRTC properties](docs/CONTROL_ENVELOPE.md#scalar-srtc-properties).

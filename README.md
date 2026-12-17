# PipeWireAORTC

[![CI](https://github.com/DarrylGamroth/pipewireao-rtc/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/DarrylGamroth/pipewireao-rtc/actions/workflows/ci.yml)
[![codecov](https://codecov.io/gh/DarrylGamroth/pipewireao-rtc/branch/main/graph/badge.svg)](https://codecov.io/gh/DarrylGamroth/pipewireao-rtc)
[![Aqua QA](https://raw.githubusercontent.com/JuliaTesting/Aqua.jl/master/badge.svg)](https://github.com/JuliaTesting/Aqua.jl)

`pipewireao-rtc` is the headless, non-actuating adaptive-optics application. It
owns admission, lifecycle and declared application links through its Julia
`MediaSession` module and public PipeWireAO interfaces. Independent WirePlumber
may provide site-configured device policy separately. The Julia package provides
configuration, installation and native clients. systemd user
services own process lifetime and resource policy. PipeWireAO schedules NDArray transport;
FGN and FilterGraphs execute the scientific graphs. AOS/HIL supplies simulated instrument
sources and sinks; AOC supplies calibration algorithms.

The Rust Statig runner and Julia `DeploymentRunner` are retired. Scientists
continue to develop typed algorithms and ordinary graph configurations. The GUI
and command-line tools act as clients of the same headless RTC authority.

## Start here

- [Deploy an instrument from its definitions](#deploy-an-instrument-from-its-definitions)
- [Start and stop the installed RTC](docs/SYSTEMD_SESSION_STARTUP.md)
- [Find the relevant design, operating contract or test](docs/README.md)
- [Current work and qualification](docs/roadmap.md#current-work)

## Development workspace

Open [rtc.code-workspace](rtc.code-workspace) to edit the shared RTC package,
REVOLT application, scientific graph packages, PipeWireAO, the WirePlumber
upstream/package integration, GUI and the Classic, Copper and GPI 2.0 plants
together. The `rtc` folder is the
checkout containing this workspace file; opening it in a worktree selects that
worktree explicitly. Each repository retains its own history and dependencies.
The workspace does not start services or select a Julia deployment environment.

The [simulation integration contract](docs/REGISTERED_RTC_MIGRATION.md#independent-simulators-and-rtc-definitions)
separates instrument definitions, controller graphs, session connections and
optional GUI views.

## Julia package API

The shared Julia package is `PipeWireAORTC` (UUID
`a3e2c7da-f73f-4284-8482-36ac422b34e6`). Update `using PipeWireAODeployment`
to `using PipeWireAORTC` and resolve the environment after upgrading. Existing
native protocol names and v1 records retain their identities.

Version 0.7.1 selects the updated optional graph dependency cohort, which
uses `FilterGraphAlgorithms` 0.12, `FilterGraphs` 0.10
(UUID `8053475d-7091-4a8a-adbc-8ed688b6da8d`) and `FilterGraphPipeWire` 0.5.
`FilterGraphs` replaces the former `JuliaFilterGraph` package identity;
`FilterGraphPipeWire` now also owns the standalone launcher previously supplied
by `FilterGraphIsland`. The `filtergraph-island` command keeps its name.
Programmatic admission uses `FilterGraphPipeWire.prepare_service_graph(path;
initial_parameters=...)`; command parsing belongs to launchers. This source
cohort requires PipeWireAO 0.9.2 and native SDK/JLL 4.0.2. Development validation can
select local package sources. Installed applications resolve the released cohort
from the existing custom registry.

The callable session modules use application names. Update former
`WirePlumber*` module references to the following bindings when upgrading:

New applications select the RTC package and its dependencies through their sealed
Project/Manifest. PipeWireAO provides the selected native libraries and runtime
assets. Classic records the selected native prefix and seals its registered
package pins. Development and release tooling require Julia 1.13 or newer.

| Module | Purpose |
| --- | --- |
| `SessionConfiguration` | Generate and write native session configuration |
| `SessionInstall` | Install a sealed session package |
| `SessionRuntime` | Start, attach, inspect and stop an installed session |
| `SessionClient` | Send controls to a selected session |
| `ConfigurationStore` | Register and retrieve Git artifacts through a SQLite catalog |
| `ConfigurationStoreCLI` | Headless management interface used by GUI, CLI and scripts |
| `CalibrationAcquisition` | Sequence calibration acquisition actions |
| `SessionCLI` | Translate command arguments and reports |
| `OwnerBootstrapRuntime`, `ParameterSource`, `SourceControl` | Cold admission, parameter publication and source controls |
| `Artifacts` | Select FITS images and prepare owned arrays and transient wire bytes |
| `GraphOwner` | Optional FilterGraphPipeWire process with RTC admission and FITS bindings |

## Registered applications

A deployment selects `runtime = { kind = registered project = "." }` in
`deployment.conf`. Its Project and Manifest resolve registered packages,
including PipeWireAORTC; the application does not bundle a copy of the RTC
package or its test workspace. Instrument identity, simulation declarations,
RTC configuration, graphs and profiles remain authored in the instrument
repository. The shared build tool prepares those files against the registered
application environment. The native PipeWireAO prefix is supplied explicitly
at installation. The installer generates its launcher and exact systemd unit;
the registered Julia dependency supplies the implementation. Existing sealed
SDK deployments retain their recorded runtime and require their matching tools.

A *sealed application* in the validation reports is a deployment snapshot.
The export records the instrument configuration, graphs, calibration files
and runtime inputs. The Julia Manifest pins the package versions and source
trees. When a Git snapshot is configured, the installer checks the files
against that exact commit. This lets another installation reproduce the same
inputs and makes it possible to check exactly what changed between two runs.

A development checkout can run against a separately supervised simulator.
Restarting the RTC service reuses its installation while the simulator keeps
publishing. Create a new snapshot to deploy changed inputs or record a
reproducible instrument test. The previous snapshot remains available for
comparison or rollback if retained.
Applications without a Git snapshot still validate files, schemas and
scientific data on load.

`GraphOwner.main` accepts graph options and `--fits-bindings PATH`. It publishes
Preparing before loading optional graph packages. Simulation runs in a separate
AdaptiveOpticsSimPipeWireHIL process using the declared PipeWire ports. See
[standalone HIL configuration and migration](docs/HIL_CONFIGURATION.md).

### Install the operator CLI with Pkg Apps

With Julia 1.13 and DarrylGamrothRegistry available, install the operator CLI
from the registry.

```sh
julia --startup-file=no -e 'using Pkg; Pkg.Apps.add("PipeWireAORTC")'
export PATH="$HOME/.julia/bin:$PATH"
pipewireao-rtc-session sessions
```

If the depot is elsewhere, use its `bin` directory. Use a leading `--` when
an RTC command contains its own argument separator.

```sh
pipewireao-rtc-session -- control --session SESSION -- status
```

Pkg Apps installs the operator command in its own Julia environment. The RTC
service loads the runtime chosen at deployment. Julia callers can use
`PipeWireAORTC.SessionCLI.main(["sessions"])`.

### Deploy an instrument from its definitions

The scientist supplies an instrument directory containing the detector and
mirror declarations, RTC configuration, named graphs, calibration assets and
a portable profile. The site provisions a Julia runtime environment with a
registered Project and Manifest, the matching native PipeWireAO prefix, and a
host profile with CPU placement and device bindings. Multiple instruments can
reuse one site environment when their dependencies are compatible.

Use compatible package ranges in each instrument's optional `Project.toml`.
The site maintains one registered Julia environment containing the packages
the instruments use. Instantiate it in the depot available to the service
account. With a CLI and RTC that support `select-runtime`, prepare the selected
release once and install each instrument into a new destination.

```sh
pipewireao-rtc-session select-runtime --site-runtime "$site" --environment "$site_environment"
pipewireao-rtc-session deploy --instrument "$instrument" \
  --profile "$instrument/profiles/$mode/profile.yaml" --host "$host_profile" \
  --site-runtime "$site" --pipewire-prefix "$prefix" --destination "$install_dir"
```

The first command prints the immutable release directory. Keep that path for
rollback. Run `select-runtime` again to promote an update. For an installed
profile that declares graph qualification, such as CAL2, include its installation
in the promotion command. Repeat `--qualify-installation` for each such profile,
or for a service that uses its own Julia executable, depot or CPU target.

```sh
pipewireao-rtc-session select-runtime --site-runtime "$site" --environment "$site_environment" \
  --qualify-installation "$cal2_install_dir"
```

Qualification exercises the declared graphs against their installed calibration
before changing the site selection. Admission checks that result on restart.
The next service start adopts the selected release. A running observation keeps its
original runtime through Quit. To roll back, pass the earlier printed directory
to `select-runtime --environment` with the same `--site-runtime`. Releases share
installed Julia packages and the site's compiled caches. Selection does not
start instruments or change calibration files.

To keep a fixed installation, use `deploy --environment "$site_environment"`
in place of `--site-runtime "$site"`. Existing fixed installations opt in by
deploying once to a new destination. A portable export can also be installed
with `install --package EXPORT --site-runtime "$site" --pipewire-prefix "$prefix"
--destination NEW_DIR`. That form checks the exported Project's requirements.
The selected runtime must load the same native library as the installed
PipeWireAO prefix. Coordinate a native SDK change with the core and providers.
For a deployment with independently prestarted graph services, include the
instrument's graphs in its planned restart after promotion.
[Retained controller restart](docs/SYSTEMD_SESSION_STARTUP.md#keep-controller-graph-services-running-across-an-rtc-restart)

For a batch of fixed installations, load the registered package once in the
instantiated environment using the service account's Julia executable, depot
and CPU target. Skip this step when a compatible package image is already
available. The installer can then reuse that image and still verifies each
installed cache. See the [CPU measurements](docs/validation/julia-rtc-simplification-20261216.md#installation-and-restart).

```sh
julia --startup-file=no --threads=1,0 --project="$site_environment" -e 'using PipeWireAORTC'
```

Link the generated units once for your chosen instance. On every subsequent
launch, start the installed service. MediaSession verifies its live owners and
Links and reports Ready with the integrators open.

```sh
systemctl --user start "pipewireao-session@$instance.service"
pipewireao-rtc-session sessions
pipewireao-rtc-session -- control --session "$session_uuid" -- status
```

The instance name selects the service. Take the session UUID from the discovery
listing for the native command. An independent simulator can continue publishing
across RTC restarts. A new hardware interface or algorithm requires a compatible driver or
graph plugin. Simulator-specific build options remain with the simulator tools.
[Service activation and independent providers](docs/SYSTEMD_SESSION_STARTUP.md#startup)

Root `session_*.jl`
files are thin command entry points; their implementation loads with the package
from `src/configuration/`, `src/deployment/` and the `src/*_cli.jl` modules.
Control protocol codecs, clients and endpoints live under `src/control/`.
Correction sequencing lives under `src/correction/`. Graph hosting lives under
`src/graphs/`. Cold readers for calibration assets live under `src/simulation/`.
The registered application environment is the supported launch path for new
deployments. Existing sealed SDK deployments retain their recorded runtime and
must use the matching older tools; the registered installer does not migrate
their package contents.

RTC 0.7.1 requires FilterGraphAlgorithms 0.12, FilterGraphs 0.10,
FilterGraphPipeWire 0.5.2, PipeWireAO 0.9.2 and the native/JLL 4.0.2 SDK.
The [0.7.1 release record](docs/validation/filtergraphs-010-20261107/publication.md)
tracks publication and final public-registry verification. RTC 0.7.0 retains
FilterGraphs 0.9 in its sealed cohort.
The development manifest and exported applications resolve package dependencies
from the custom registry. See the [FilterGraphs 0.10 migration](docs/validation/filtergraphs-010-20261107/README.md)
and [artifact release verification](docs/validation/rtc-cohort-402-20261106/README.md)
for source identities, checks and qualification limits. Installed applications
keep their existing sealed dependencies until explicitly rebuilt and installed.

The 0.7 API cleanup removes the `Native` prefix from Julia control modules:
for example, use `SessionClient`, `ControlClient` and `ParameterSource` in place
of their former `Native*` names. See the [complete migration mapping](docs/reviews/20261104-package-cleanup/REVIEW.md#pkg-04--public-names-repeat-the-selected-transport).
Update source callers and regenerate deployments with the matching package
version; existing sealed applications retain their pinned APIs and files.

Use Julia help for callable contracts, including optional science entry points
before their extensions load. For example, enter
`?PipeWireAORTC.CalibrationAcquisition.Plan` or
`?PipeWireAORTC.InstrumentConfiguration.prepare_system` at the REPL. Docstrings
describe ownership, units and lifecycle effects; the architecture and operating
contract remain authoritative for system requirements.

### FITS calibration inputs

```julia
using PipeWireAORTC.Artifacts
reference = FITSArtifact("artifacts/reference-slopes.fits"; hdu=1, axes=(2, 1))
prepared = prepare(reference, Float32, (188, 2))
slopes = prepared.data  # owned logical subaperture × axis array
```

Multidimensional FITS inputs require explicit axis order, including square
matrices. Preparation validates bounds, finite values and exact integer/Boolean
conversion, retaining hashes and FITS units in `prepared.provenance`. It performs
no calibration or unit conversion and creates no packed artifact files.

Sparse parameter-source configuration version 2 accepts `initial_artifact`
instead of version 1's `initial_payload_path`. A selection has `path`, optional
one-based `hdu`, and explicit multidimensional `axes`; relative paths resolve
against the configuration file. This is cold FITS preload support. Native v1 live
requests retain their raw-file contract; FITS live replacement remains a separate
owner/adoption interface. See [migration contracts and evidence gates](docs/REGISTERED_RTC_MIGRATION.md).

<a id="launch-a-sealed-session-package"></a>

## Launch an exported session package

Instantiate the one-shot tooling environment:

```sh
julia --startup-file=no --project=. -e 'using Pkg; Pkg.instantiate()'
```

A session export includes its scientific configurations, calibration artifacts,
owner declarations, generated RTC launcher and registered Project/Manifest.
Instantiate its selected dependencies before launch; RTC and scientific code load
from those packages. The selected PipeWireAO prefix supplies the native runtime.
The start helper installs to a fresh stage, starts an exact systemd instance,
and returns after held admission. The helper exits; the headless RTC remains
the session authority.

```sh
julia --startup-file=no --project=. -e '
    using PipeWireAORTC
    W = PipeWireAORTC.SessionRuntime
    println(W.start!(ARGS[1], ARGS[2]))
' /absolute/exported-package /absolute/fresh-stage
```

The default PipeWireAO prefix is `/opt/pipewireao`. Select another installed
prefix with the helper's `prefix` keyword. A Julia-only install can use
`PipeWireAO.LibPipeWire.PipeWireAO_jll.artifact_dir` as its native prefix.
The selected native prefix must provide PipeWireAO 4.0.13 or later in the 4.x series.
It supplies both the queue module and the discard SPA factory.
Select additional SPA plugins through the application's native configuration.

A site-managed prefix supplies the daemon and its native modules. The Julia environment still resolves its JLL packages.
To use the site PipeWireAO library in every Julia process as well, configure
a deployment-depot artifact override to an ABI-compatible SDK with the JLL's
expected directory layout.

Startup verifies actual process incarnations, native readiness and declared
placement before acquisition is released. Packages missing the headless RTC or
required library assets are rejected.
Old sealed deployments keep their recorded runtime; generate a new package to
use this ownership change. There is no fallback to the WirePlumber daemon.

Cold Julia/CUDA compilation can need a longer preparation budget. A sealed
profile may explicitly set `startup-timeout-ms` (1000–3600000); the default is
300000. This setting applies to systemd startup, owner admission and initial
session publication. The caller's absolute deadline must also cover installation
and startup. Live controls and acquisition retain their existing deadlines.
Budgets above five minutes require the matching RTC owner policy.

Classic's instrument authoring files and shared build commands live in the
[instrument repository](../../adaptive-optics-simulations/README.md). Its
physical identity, optical simulation definitions, RTC configuration, graphs
and deployment profiles stay there as data. The root build tool resolves
PipeWireAORTC through the selected registered application Manifest; it does not
copy the RTC source tree into the generated application. The current Classic
instrument project pins RTC 0.4.4, so it needs a coordinated package and
launcher declaration update before adopting this dependency-only deployment
contract. Do not treat the documented historical Classic build as proof of a
build against the current package. Existing sealed output remains on its
recorded runtime.
The former `revolt-classic-rtc` application repository is superseded by
`adaptive-optics-simulations/revolt-classic`; its checkout is no longer required.
Dated validation records retain their original application paths and revisions.
The former `REVOLTRTC.jl` launcher is retired; older sealed packages retain
their recorded runtime and are not migrated by this command.

## Native session control

List candidate sessions with the Julia client:

```sh
julia --startup-file=no --project=. session_cli.jl sessions
```

Explicit selection proves the exact live endpoint and fresh Status. Commands
use native PipeWire serialization; JSON on stdout is only a local report.

```sh
julia --startup-file=no --project=. session_cli.jl control --session UUID -- status
julia --startup-file=no --project=. session_cli.jl control --session UUID -- session-start
julia --startup-file=no --project=. session_cli.jl control --session UUID -- session-stop
julia --startup-file=no --project=. session_cli.jl control --session UUID -- reset
julia --startup-file=no --project=. session_cli.jl control --session UUID -- properties GRAPH
julia --startup-file=no --project=. session_cli.jl control --session UUID -- quit
```

Restart the simulation in its existing session with the installed launcher:

```sh
./bin/pipewireao-rtc-session restart --session UUID
```

Restart holds the source and controller graphs, resets them to Ready, then
starts the new run. It sends all three commands over the verified session
connection. The JSON report includes the native replies and elapsed times
to the reset Ready state and to Running, in nanoseconds. A failed or unknown
completion stops the sequence.

Gain updates and sparse ndarray parameter publication use the same endpoint.
Submission and graph adoption are separate observations. Clients never
reconnect or repeat a request after an unknown outcome. Normal Quit requests
headless RTC withdrawal; systemd cleanup reconciles the exact owned cohort.
Emergency `systemctl --user stop UNIT` is process cleanup, not proof of a
successful public shutdown.

See [headless artifact registration](docs/JULIA_DEPLOYMENT_USAGE.md#headless-artifact-registration) for catalog and script usage.

## Source layout

| Path | Responsibility |
| --- | --- |
| `Project.toml` | Julia package identity, dependencies and compatibility bounds |
| `src/control/` | Control codecs, clients, endpoints and cold admission |
| `src/correction/` | Correction-loop control, recovery, supervision and physical offsets |
| `src/graphs/` | Scientific graph preparation and execution entry point |
| `src/simulation/` | Simulation entry point and pupil-source configuration |
| `src/diagnostics/` | Phase timing capture |
| `runtime/` | C native runtime and local management companion |
| `test/` | Package tests and native protocol records under `test/data/` |
| `assets/deployment/` | Generic systemd, PipeWire and parameter-source resources |
| `configs/` | Retained development graph/session configurations |
| `session_*.jl` | One-shot native session and systemd installation commands |

Session lifecycle policy lives in the headless RTC process under `runtime/`. The RTC Rust crate is
retired: the GUI owns its native Rust client, and calibration driving uses the
shared Julia implementation. Existing sealed SDKs retain their original files
and launchers. Current instrument definitions are in the
[instrument repository](../../adaptive-optics-simulations/README.md), with reusable
preparation and deployment in this package. Dated guides preserve historical procedures.
Current qualification requires evidence from the shared runtime.

## Qualification scope

The following historical checks used the former WirePlumber-owned runtime;
they do not qualify the new headless host. Copper complete-frame CPU FGN/JFG
with CUDA AOS passes the recorded 512-exchange
scientific checks and exact retained per-engine prefixes, plus live gain/matrix
adoption. Simulator tail allocation/GC counters are zero. These checks do not
establish target timing, physical authority, every failure case, Classic or
row-block parity under the new session owner, or the full calibration campaign.
The algorithms and accepted artifacts remain with their scientific owners.
Historical runner reports retain their original revision and scope.

## Finite source control

`SourceControl` owns the existing native v1 source run/reset/query mailbox
and retained snapshots. The implementation was moved from the REVOLT HIL
resources without changing wire keys, IDs or request/response semantics.
Instrument owners apply accepted requests between completed exchanges and
publish under their source loop lock. Scientific stepping and reporting remain
with each instrument; callbacks stage only bounded scalar requests.

## Continuous integration

Pushes to `main` and pull requests run the Julia package tests, Aqua, native
management tests, and RTC control tests on private PipeWire cores. On `main`,
a separate CPU job runs the [science extension tests](test/science/README.md)
with read-only access to their dependencies. CI combines Julia's execution
counts from all jobs before CoverageTools accounts for untested functions in
`src/` and `ext/`. It adds native coverage for `runtime/management.c`, uploads
the report to Codecov using GitHub OIDC, and requires more than 90% line coverage.

## Fault qualification tests

[RTC fault tests](test/integration/README.md) cover session lifecycle fault paths
and opt-in installed-session sink/link loss and graph-owner exit. They run in
isolated sessions and preserve the headless RTC/systemd authority boundary.
Physical-device safe-state and recovery qualification remain outside the current
non-actuating profile.

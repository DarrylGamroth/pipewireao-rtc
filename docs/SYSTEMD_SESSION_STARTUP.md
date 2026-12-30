# Ordinary systemd services for session startup

Under RTC-ARCH-026 the headless RTC owns admission, application Links and
source release. Systemd owns process lifetime.

For deployments with a dedicated service account, the system manager can
[reserve whole CPU cores](CPU_ISOLATION.md) before the user manager starts.
Host profiles can require the RTC to verify the reservation at admission.

## Select a runtime and deploy

Supply an instrument directory containing the detector and
mirror declarations, RTC configuration, named graphs, calibration assets and
a portable profile. The site provides a Julia runtime environment with a
registered Project and Manifest, the matching native PipeWireAO prefix, and a
host profile with CPU placement and device bindings. Multiple instruments can
reuse one site environment when their dependencies are compatible.

Use compatible package ranges in each instrument's optional `Project.toml`.
The site maintains one registered Julia environment containing the packages
the instruments use. Instantiate it in the depot available to the service
account. Prepare the selected release once and install each instrument
into a new destination.

Set `site` to the site runtime directory and `site_environment` to the
instantiated Julia project. Set `instrument` to the instrument directory,
`mode` to a profile name and `host_profile` to the host YAML file. Use
absolute paths for the native SDK prefix (`prefix`) and the new installation
directory (`install_dir`).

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
instrument's graphs in the [planned restart](#keep-controller-graph-services-running-across-an-rtc-restart) after promotion.

For a batch of fixed installations, load the registered package once in the
instantiated environment using the service account's Julia executable, depot
and CPU target. Skip this step when a compatible package image is already
available. The installer can then reuse that image and still verifies each
installed cache. See the [CPU measurements](validation/julia-rtc-simplification-20261216.md#installation-and-restart).

```sh
julia --startup-file=no --threads=1,0 --project="$site_environment" -e 'using PipeWireAORTC'
```

After deployment, set `app` to `install_dir` and [link the generated units](#start-and-stop-an-installed-rtc).

## Startup

Use the [SDK and Julia versions for this checkout](../README.md#requirements).
For an RTC-owned managed core, preparation checks the daemon's compiled
and linked versions and the selected access module before starting the core.
Keep an external prefix, its modules and the Julia client's libraries on
the same SDK build. The version check cannot detect individual modules
replaced in place. Fixed installations keep their pinned runtime. Site
installations select a release at the start of each invocation.

Use the generated `Type=notify` session unit with `NotifyAccess=main`,
its activation digest and the cooperative stop hook. Persistent graph
services also require readiness notification and cooperative shutdown.
Reinstall the application after regenerating its export. Restart managed
owners as a cohort. Keep retained service files until their processes and
cgroups have exited.

Installation validates the deployment, topology, Julia environment and selected
executable. It writes `systemd/session-activation.json` and binds its SHA-256
digest into the generated session unit. The document records the installed
paths, validated profile and file identities, including the calibration and
application manifests. Reinstall after changing these inputs.

The installer loads the pinned RTC with the selected Julia executable and
retains the package images loaded by that import under `rtc-package-cache/`
in the installed Julia project. Files already built on the same filesystem
can be hard-linked. The installer builds missing images and checks the
result in a fresh Julia process using `--compiled-modules=strict`. This
check runs offline, before the operator selects the service. It starts no
graph, exercises no simulated input and requires no custom sysimage.

A fixed installation uses one launcher with strict cache loading for the
operator and service hooks. A site-managed service pins its cleanup hook
to the Julia project selected for that invocation. Changing the site release
affects subsequent starts.
If Julia cannot use the required images, the command exits and Julia reports
which package it could not load. Install a fresh copy under the deployment's
Julia environment before selecting it. Keep the sources and native artifacts
from the pinned Manifest available. Static profile settings for
`JULIA_DEPOT_PATH`, `JULIA_LOAD_PATH` and `JULIA_CPU_TARGET` are checked
during installation. Fixed installations default to the active project and
Julia standard libraries (`JULIA_LOAD_PATH=@:@stdlib`), matching the cache
verification process. Direct profile settings can override this value. Supply
manager-level depot and CPU target settings to the installer too.
Settings that depend on an invocation become known at service start.
Julia can still compile individual methods on their first call. If that causes
a missed startup or command deadline with a verified cache, trace the affected
call in a fresh process. Add the concrete method signatures or a representative
call to the existing package build workload and repeat the measurement.
[MediaSession workload](../src/media_session/session.jl) ·
[Julia package precompilation](https://docs.julialang.org/en/v1/manual/modules/#Module-initialization-and-precompilation)

Pass `--julia-sysimage /absolute/path/to/image.so` to install with an application
sysimage. Build it with the selected Julia runtime from the exact application
Project and Manifest, with `PipeWireAORTC` preloaded. Use the same registered
package depot paths for the build and installation. Installation checks each
preloaded package and extension against the Manifest's resolved source path.
Bundled standard libraries resolve through the selected Julia installation.
Installation records the image's SHA-256 and file identity in the activation
seal. Keep the image at the recorded path. The main RTC invocation selects that image
explicitly and checks its mapping at admission and before native Quit. Retained
graph owners and management commands use their regular Julia environments.

Systemd starts the installed MediaSession as its main process. The process
checks the document digest, installed file identities, its exact command
line and systemd invocation. Existing deployments use the service template
shipped with their pinned RTC.

A direct attachment uses the fixed `systemd/rtc.conf` in the installed
application. The installer writes the topology and private core address
and adds the declared RTC environment to the generated service.
The installer records the verified topology, node ownership, instrument
publication properties and Link negotiation order in the activation document.
MediaSession binds the sealed plan to live PipeWire Nodes and Ports and checks
their negotiated Formats and identities before admission.
Direct activation requires a reachable user D-Bus
broker at the address selected by libsystemd. MediaSession subscribes to the
user systemd manager before reading the declared services' properties. It
checks the CoreInfo process ID on the PipeWire connection that will publish
its control endpoints. Before announcing held Ready it checks placement,
native Links and any service changes observed during admission. It then closes the manager
connection. The launch receipt goes in the unit's stable runtime directory.

For a managed source, MediaSession starts the private core, confirms its
socket and retains its identity. It starts the remaining held owners through
one systemd target. The target preserves independently supervised services. A mixed deployment may
attach to an independent provider and still start an invocation-owned
controller cohort. With a managed cohort, the RTC applies declared
session-only environment settings after starting the owners and re-executes
the pinned command under the same PID.

The installed RTC service uses `Type=notify`. Its main process stays in
Configuring while the declared PipeWire Links negotiate and the graph
controllers acknowledge Hold. The lifecycle HSM then requests one installed
admission check. The worker identifies the actual public endpoint, queries
each managed source to confirm it is held, and verifies owner identity and CPU
placement. An independent source can keep publishing while its RTC graph is
held. The worker publishes discovery and rechecks the units, endpoint and Links
under the original startup deadline.

Only the lifecycle HSM can admit the session. A matching successful check or
an authorized launcher’s Admit selects the same Configuring to Ready transition.
Quit cancels admission. A required loss, failed check or expired installed
startup enters fault recovery. The service signals Ready to systemd after the
HSM accepts the receipt. Science execution still requires Start.

Public Status is an operator command. During configuration it reports the most
recent observation. Installed startup no longer sends a command to itself, so
a failure confined to public reply delivery can remain undetected at startup.
The installed integration test exercises that path from an external native client.

## Use one CPU graph with a Julia or native owner

For a flat CPU graph, keep the scientific node labels, configuration, properties,
links and exported ports in one `filter.graph` file. Give the file the same
`node.name` that the session declares. The Julia owner takes this file as its
graph argument and resolves the labels through its algorithm registry.

For a native owner, select the bundle in the session's graph entry. For example,
these fields can accompany the graph's existing ports and node name:

```text
factory = pipewireao.fgn-native
module = libpipewire-module-ndarray-filter-chain
config.path = "${CONTROLLER_GRAPH}"
plugin.path = "${CONTROLLER_BUNDLE}"
```

Set `CONTROLLER_GRAPH` to the rendered graph file in the invocation directory.
Declare `CONTROLLER_BUNDLE` in the deployment profile's `environment` and set
it to the installed absolute path of the Rust FGN bundle. At startup the RTC
adds this path to each ndarray node that omits `plugin`, in the native host's
private configuration. An explicit per-node `plugin` continues to select that
library. The original graph file and calibration remain available to the Julia
owner.

The native graph entry also accepts `graph.rate = "100/1"` (Hz) when the
ndarray filter-chain module supports this option. The RTC copies the rate
into the host module arguments. External data ports without a plugin-declared
rate use that fraction. Sparse calibration ports keep their declared formats.
The Julia owner accepts the same deployment rate through `--rate`.

Owner selection takes place at deployment. Both owners must support the graph's
labels, array layouts, port rates and metadata, and each session must declare
the ports it actually exposes. Julia compositions require a composition-capable
owner.

## Keep controller graph services running across an RTC restart

This procedure requires an independent core. For session-controlled graphs,
configure the [independent core access module](../runtime/README.md#independent-core-permissions)
before starting the core. Pin the exact session unit and restart that same
unit on subsequent activations. Sessions without managed graphs need no
additional access module.

Set the three [independent core and source bindings](HIL_CONFIGURATION.md#attach-an-rtc-to-an-already-publishing-source) in the installer environment
and pass `--persistent-graph-owners` when installing the RTC. The installer
writes a service named `pipewireao-graph-<application>-<role>.service` for each
selected graph alongside the session template. Link the generated graph unit
files into the same user manager as the session. With `app` set to the absolute
installation path, run the following before starting the RTC.

```sh
systemctl --user link "$app"/systemd/pipewireao-graph-*.service
systemctl --user daemon-reload
```

Start the independent core. Start the source and graph units independently
so the controllers can prepare while the source starts publishing.

```sh
graph_units=("$app"/systemd/pipewireao-graph-*.service)
systemctl --user start "${graph_units[@]##*/}"
```

For an installation following a shared site runtime, a routine RTC restart
can reuse controllers already running the same release. When the site selects
a new release, restart the instrument's retained controllers and its RTC in one
systemd transaction. The existing unit ordering starts the graph services
before the RTC. Coordinate this step with any other session using those same
controllers. The independent source and core can continue publishing.

```sh
systemctl --user restart "${graph_units[@]##*/}" "pipewireao-session@$instance.service"
```

A retained graph on a different release prevents Ready. Controllers launched
by the RTC automatically inherit its selected runtime. For those installations
the ordinary RTC service restart is sufficient.

Start all declared graph units in one request to prepare them in parallel.
With newly installed graph units, systemd waits until each graph has loaded
its calibration, built its open workspace and published native Prepared.
Starting the RTC also pulls in any stopped generated graph units. Every RTC activation checks the
loaded unit and process identity, installed inputs, actual placement and fresh
native endpoints. A changed installation requires a matching graph service
deployment and fresh admission.

To attach a new installation to an existing set of graph services, use
`--graph-installation /absolute/path/to/graph-application` in place of
`--persistent-graph-owners`. Keep the same core, socket and source bindings.
The installer checks the graph declarations, node contracts, placement and
calibrated inputs against the existing installation and records its manifest
digest. Start the referenced services before starting the new RTC. For a
site-owned bootstrap service, repeat `--external-owner role=unit.service` for
the deployment roles it supplies. The service must implement persistent
bootstrap using the instance derived from its systemd invocation. See the
[native owner contract](OWNER_BOOTSTRAP_DESIGN.md#graph-service-lifetime-across-rtc-sessions).

For a site-runtime deployment, an independently supervised Julia graph owner
that uses the application's runtime must launch the installed Julia executable
with the same physical `--project` directory as the RTC. Set
`--startup-file=no` and `JULIA_LOAD_PATH=@:@stdlib`. Use Julia's default system
image and leave preload options out of the unit. If the unit sets
`JULIA_BINDIR`, use the directory containing the resolved Julia executable.
The site owns and trusts the external service's Julia entry point. The RTC
checks the process and loader settings at attachment and again before Ready.

Stopping the RTC or sending it native Quit withdraws that session's Links and
releases its graph attachments. The graph services stay active and prepare
fresh held attachments with correction open. To take the entire instrument
offline, stop the RTC first, then stop the graph units explicitly and stop the
independent source and core under their respective service owners.

On a newly installed graph service, systemd requests shutdown in its private
runtime directory. The bootstrap monitor observes the request even while the
graph is waiting for its first controller. The graph owner wakes, closes its
PipeWire objects on the owning thread and exits. The stop hook waits for that
process with `/usr/bin/waitpid --exited` from util-linux. Its 40 s fallback
timeout allows an outstanding Quit reader its full 30 s protocol budget.
Reinstall the graph
unit with the updated RTC package to enable this shutdown path.

Persistent graph services support complete-frame CPU execution with session
run control. Each correction must declare the live output that primes it.
Recovery state and composed branch graphs are reconstructed for each
attachment. The installer checks the declared branch and shared graph files.
Compositions with live priming also need a FilterGraphPipeWire build that
reports current camera arrivals and output availability to the frame observer.
The [instrument qualification record](validation/direct-session-launch-20261124/instruments.md)
identifies the builds exercised. Row-block processing, accelerator capture
and physical offset receivers use their existing deployment mode. The
[bootstrap contract](OWNER_BOOTSTRAP_DESIGN.md#graph-service-lifetime-across-rtc-sessions)
defines the observable behaviour for another implementation.

## Place the NDArray parameter publisher

For an instrument with declared runtime parameter sources, set
`scheduling.processes.parameters` in the host YAML alongside the `session`
placement.

```yaml
scheduling:
  processes:
    parameters:
      cpus: [15]
      leader-cpu: 15
```

Choose CPUs for the deployment host. When `parameters` is omitted, the
publisher inherits `session` placement. Export and reinstall the application
so the generated service and the exact admission contract both carry the
selected placement.

## Start and stop an installed RTC

Choose a unique instance name in the user service manager. Some profiles also
generate runtime parameter publisher and analysis units. Link their exact
instances with the same instance name as the RTC. The instance files let each
instrument use its own installed template.

```sh
app=/absolute/path/to/installed-rtc
instance=cal2-lab
unit="pipewireao-session@$instance.service"
(
    set -e
    link_instance() (
        template=$1
        target="${template%@.service}@$instance.service"
        set -C
        cat "$template" > "$target"
        systemctl --user link "$target"
    )
    for template in "$app"/systemd/pipewireao-parameters-*@.service "$app"/systemd/pipewireao-analysis-*@.service; do
        if [ -f "$template" ]; then
            link_instance "$template"
        fi
    done
    link_instance "$app/systemd/pipewireao-session@.service"
    systemctl --user daemon-reload
)
```

After linking the instance, start the service and inspect its native Status.
Use the UUID from the listing for the intended session. The systemd instance
name selects the service. The UUID selects the native endpoint.

```sh
systemctl --user start "$unit"
pipewireao-rtc-session sessions
# Set session_uuid from the listing before continuing.
pipewireao-rtc-session -- control --session "$session_uuid" -- status
```

Use [native commands](../README.md#native-session-control) to run, hold or
quit the session. To stop the service from systemd, use the following command.
It requests [cooperative cleanup](#cleanup). A successful service stop alone
does not establish a correlated native Quit completion.

```sh
systemctl --user stop "$unit"
```

Use `SessionRuntime.attach` from the installed application project to open an
existing active unit. `SessionRuntime.start!` creates a fresh installation and
starts a unique staged unit.

```julia
using PipeWireAORTC

handle = PipeWireAORTC.SessionRuntime.attach("pipewireao-session@cal2-lab.service")
```

## First live correction

Graph owners connect without executing the offline synthetic qualification
frames. Ready confirms that the graph and required Links are present and held.
Start releases the graph to process frames. Managed acquisition starts with it.
An independent source has already been publishing. A graph configured with
correction priming starts open and waits for an accepted live measurement from the declared camera for
each loop. The operator sends Close after the owner reports primed. An invalid
measurement clears priming for its camera, and Reset clears priming for all of
the owner's cameras.

Managed controller activation supports CPU graphs. Live priming uses
complete-frame CPU graphs and CPU compositions. The optical simulator can use
an accelerator and still supply live exposures to those CPU controllers.
Managed startup rejects captured CUDA and AMDGPU controller graphs before
graph preparation because capture executes a frame on synthetic input. The
direct GPU API remains available for offline qualification and replay.

Classic qualifies a fresh usable measurement according to its calibrated
Shack–Hartmann pipeline. The slopes and validity must belong to the same
acquisition. The slopes must be finite and at least one currently active
subaperture must pass the calibrated validity decision. Only that evidence
permits an operator's explicit Close request. The graph applies the existing
per-lenslet thresholds and retains the existing zero-fill behavior for
invalid slopes.

## Timing a Julia controller startup

Use the generated owner command when measuring installed startup. Export
stages a workload for each recognized Julia graph owner. For supported
complete-frame CPU graphs the installer builds the workload's package image
and the [launcher](../src/deployment/graph_startup.jl) loads it before
`GraphOwner.main`. A direct call to `GraphOwner.main` bypasses this image
even with a cached RTC package.

Julia checks dependency build IDs when reading compiled images. On installation
the owner keeps the dependency images Julia used in its own graph depot.
The shared depot can then evict those images. Package compatibility still
comes from the Project and the selected environment. Operators need no
particular precompiled build of a science package. Package sources and
artifacts must remain available.

A missing or incompatible graph image allows source loading and can add
compilation time to startup. This fallback neither runs the offline workload
nor replaces installation qualification. Regenerate and reinstall after
changing the graph or its environment. Keep qualification checks enabled.

MediaSession starts `ConnectOwners` after discovering the bootstrap Nodes.
For each owner it waits for Prepared and controller admission, sends Connect
and waits for the matching Connected reply. These waits overlap. Inspect the
last owner to become ready before investigating Link negotiation, which
runs later. See the [mixed CPU measurements](validation/julia-rtc-simplification-20261216.md#graph-owner-startup).

Set `PIPEWIREAORTC_GRAPH_STARTUP_TIMING=1` in the session service environment
for the activation being measured. The launcher passes it to each Julia
graph owner. Read that owner's systemd journal for the invocation. Look for
`Graph startup cache` followed by the owner role and the selected `.ji` path
or `source fallback`. Check each role separately. A file on disk alone
cannot tell you whether Julia accepted it. Subsequent phase records name
the graph.

| Journal phase | Work measured |
| --- | --- |
| `load FilterGraphPipeWire` | Load the package that runs the scientific graph and connects it to PipeWire. |
| `prepare graph` | Build the declared algorithms, bind their calibrated parameters and prepare the execution graph. |
| `enter prepared graph` | Enter the Julia method specialized for that graph and its runtime options. First-use compilation before its first statement is inside this interval. |
| `configure graph node` | Determine the public ports, metadata, clocks and any correction, supervision or display observers from the declaration. |
| `construct graph node` | Construct the disconnected PipeWire filter, its buffers and callback state for this controller process. |
| `attach graph observers` | Check the correction observer and attach its timers to the owner's control loop, when configured. |
| `warm up graph` | Record that activation skips synthetic qualification. Installation runs the configured checks for supported complete-frame CPU graphs. |

Use wall time to locate a delay. The detailed phases also report CPU time
consumed by all threads in the graph process, Julia's compilation counter
and, on Linux, time the calling thread spent runnable while waiting for a CPU.
These counters overlap. A thread change makes the run-queue interval unavailable.
The graph owner's Prepared message precedes connecting the node and admitting
the session. Measure systemd Ready, the first live detector frame and the first
applied correction separately. The timing hooks run during owner startup.

## Cleanup

`systemctl --user stop` writes the invocation's
stop request in its private runtime directory. MediaSession reads the request
on its control task and submits it to the same HSM that handles operator
native Quit. The HSM coordinates source hold and outstanding command adoption,
graph stop, Link withdrawal and terminal owner acknowledgements within its
five-second effect deadline. Native Quit publishes its correlated Offline
completion after those effects. The local stop request records
`systemd_stop` in the launch ledger, and the service stop waits for MainPID
to exit. A Julia signal could interrupt an owner task that is already
retiring resources. The handoff uses a shell and
`/usr/bin/waitpid --exited` from util-linux. systemd's stop timeout bounds the
wait and permits forced recovery.

MediaSession closes its PipeWire connection and withdraws discovery before
retiring the managed cohort. It cancels invocation-owned starts, checks the
private core and source before stopping consumers, waits for owner cgroups
to empty, and removes the invocation's target and runtime unit definitions.
The successful ledger records the RTC's PID as `cleanup_pid`. Direct
attachment releases that session's Links and native claims. Independent
sources, cores and retained graph service processes keep their identities.
systemd retires direct attachment's RTC-scoped parameter and analysis units.

The launch ledger and retained final snapshot each have a 1 MiB serialized
limit. If diagnostics exceed the available space, look for
`diagnostics_truncated` and inspect the service journal. If required facts
alone cannot fit, the write fails and preserves the previous readable record.
A retained final snapshot is historical evidence. It cannot authorize cleanup
of a running invocation.

The installed post-exit hook checks both a clean process exit and the
retirement receipt for the same invocation before skipping the Julia
cleanup client. The small request and completion files live in the unit's
private runtime directory and carry the unique invocation ID in their names.
An interrupted activation, failed shutdown or abrupt exit runs the
emergency hook. A managed fallback revokes owned ingress before stopping
consumers, and fences consumer and file cleanup if the ledger is unreadable
or ownership is uncertain. The direct fallback retires the exact
invocation's discovery locator.

See the [verification index](EVIDENCE_INDEX.md) for tested deployments and
the limits of the software checks.

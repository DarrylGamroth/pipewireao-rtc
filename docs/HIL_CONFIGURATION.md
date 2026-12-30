# Standalone simulation configuration

AdaptiveOpticsSimPipeWireHIL runs configured simulations over PipeWire without
an RTC runtime dependency. AOS owns numerical models, graphs and model time.
In an RTC deployment, MediaSession owns admission and the declared Links
to simulator endpoints.

Schema 1 retains the lockstep frame/command product. Schema 2 supports current
external-pupil and clocked-optical execution, independent camera exposures,
chopping, detector responses and compiled optical models. Both use ordinary AOS
graph YAML and exact typed FITS bindings. No graph language or numerical
executor is added. The higher-level instrument/settings resolver remains in RTC
for cold export; HIL neither imports nor copies it.

## Set a mirror response before export

For managed simulations, use AdaptiveOpticsSimPipeWireHIL 0.6.7 or later
in the 0.6 series. The following versions introduced each mirror model.
Choose a compatible pair that includes every feature used by the instrument.

| Mirror feature | PipeWireAORTC | AdaptiveOpticsSim (AOS) |
| --- | --- | --- |
| Temporal response | 0.10.7 | 0.7.1 |
| Calibrated spatial settling modes | 0.10.8 | 0.7.2 |
| Molecular gas damping | 0.10.9 | 0.7.3 |
| Reynolds film damping | 0.10.10 | 0.7.4 |
| Finite edge resistance (`reynolds_edge`) | 0.10.11 | 0.7.5 |

Add a `responses` entry to the simulation definition. Its key is the graph
input name. The input must feed the `pdm_command` port of a measured,
coordinate Gaussian or grid Gaussian mirror. The example uses illustrative
values for a 1 kHz plant and a 4 kHz mirror clock.

```yaml
frame_period_s: 0.001
responses:
  pdm_command:
    kind: temporal_dm
    ticks_per_frame: 4
    shaping: [1, 2, 1]
    natural_frequency_hz: 900
    damping_ratio: 0.3
    creep: {time_constant_s: 60, fraction: 0.02}
```

The CPU graph keeps the existing command and surface schemas. It samples
one demand per frame, holds it through the equal drive intervals and
publishes one end-of-frame OPD. `ticks_per_frame` defaults to one.
The period comes from the simulation. Individual response clocks cannot
override it. Removing the entry restores the static mirror. Ideal HIL
calibration omits plant responses. Existing `kind: second_order` vector
stages remain separate and require their own schema.

All effects are optional. AOS normalizes nonnegative shaping weights in
current-to-oldest order. Specify both resonance parameters together.
For a shared stroke curve use `stroke: {commands: [-1, 0, 1], coefficients: [-0.9, 0, 1]}`.
Alternatively use a declared array binding name as `coefficients` for
a matrix with one row per knot and one column per physical actuator.
Each creep or thermal term accepts a mapping or a list of mappings.
A creep `fraction` and thermal `power_weights` can be scalars or names of
vector bindings. Thermal modes require `time_constant_s`, `power_weights`
and an `opd_per_power` binding for a full pupil grid in metres per unit
of weighted squared drive. Use the physical command order for all vectors.
Only enable heating if drive and bias have a calibrated power interpretation.

Bindings are part of prescription identity and portable export. The
resolver translates them to AOS construction roles. Repeat calibration
checks whenever the prescription changes. See the
[AOS response equations](https://github.com/DarrylGamroth/AdaptiveOpticsSim.jl/blob/v0.7.3/docs/api-reference.md#temporal-deformable-mirrors).

### Spatial settling modes

Add one or more calibrated mode
shapes to a temporal mirror. This example assumes 277 physical commands.
Replace the illustrative numbers and file with measurements for the
operating bias, gas, pressure and temperature.

```yaml
responses:
  pdm_command:
    kind: temporal_dm
    ticks_per_frame: 8
    settling_modes:
      - shape: focus_shape
        natural_frequency_hz: 900
        damping_ratio: 0.15
bindings:
  focus_shape:
    kind: fits
    path: calibration/focus.fits
    hdu: 1
    type: Float32
    axes: [1]
    shape: [277]
```

Each binding is a nonzero direction in physical actuator coefficient order.
AOS normalizes the vectors and requires mutual orthogonality. The shared
resonance pair, if present, acts on the remaining stroke. Otherwise that
component follows the drive immediately. Spatial modes and shared dynamics
act after stroke conversion and before spatial influence multiplication.
The exported graph still produces one surface per model frame. A scheduler
can use the AOS single-tick node to evaluate intermediate surfaces.

### Molecular gas damping

Omit `gas` and
`gas_geometry` for a measured total damping ratio. With gas enabled,
provide the **vacuum** damping ratio of each resonance to avoid counting
gas losses twice. This illustrative mirror has one shared resonance.

```yaml
responses:
  pdm_command:
    kind: temporal_dm
    ticks_per_frame: 20
    natural_frequency_hz: 250
    damping_ratio: 0.02
    gas:
      model: squeeze_film
      pressure_pa: 10
      temperature_k: 300
      components:
        - mole_fraction: 1
          molar_mass_kg_mol: 0.004003
          collision_diameter_m: 2.6e-10
    gas_geometry:
      effective_mass_kg: 1.0e-9
      characteristic_length_m: 8.0e-6
      normal_area_m2: 2.0e-6
      gaps:
        - area_m2: 1.0e-6
          gap_m: 8.0e-6
          escape_length_m: 1.4e-4
```

Use `kinetic` for exposed surface drag or `squeeze_film` to add vented
gap losses. A pressure of zero retains only structural damping. List
components by mole fraction with a total of one. These inputs describe
helium using approximate hard-sphere properties.

The gas applies to the mirror. Put `gas_geometry` on every settling mode
and on the shared resonance if present. Count both faces in the effective
normal area, including the moving surfaces facing gaps. Add the total
`tangential_area_m2` for sliding surfaces. AOS checks the molecular flow
and relaxation limits during preparation. For effective areas, escape
length calibration and validity, see the
[AOS gas model](https://github.com/DarrylGamroth/AdaptiveOpticsSim.jl/blob/v0.7.3/docs/api-reference.md#molecular-gas-damping).
Changing the load changes the prescription identity. Recheck calibration
before using a revised plant.

### Reynolds film damping

Use the Reynolds model for a thin rectangular gas film
vented on all four edges. This example uses room-temperature air at one
atmosphere and a translating patch. The mechanical parameters are illustrative.

```yaml
responses:
  pdm_command:
    kind: temporal_dm
    ticks_per_frame: 20
    natural_frequency_hz: 250
    damping_ratio: 0.02
    gas:
      model: reynolds
      pressure_pa: 101325
      temperature_k: 293.15
      components:
        - mole_fraction: 1
          molar_mass_kg_mol: 0.02897
          collision_diameter_m: 3.8e-10
          dynamic_viscosity_pa_s: 1.81e-5
    gas_geometry:
      effective_mass_kg: 1.0e-7
      motion: piston
      gaps:
        - length_m: 5.0e-4
          width_m: 5.0e-4
          gap_m: 1.3e-5
```

Use the damping ratio in vacuum. Specify each species' dilute gas
viscosity at the given temperature. The dimensions describe each
independently vented rectangle. For `tilt` the normal displacement
varies along the length from one extreme to the opposite extreme.
Use effective mass referenced to edge displacement. For spatial modes
provide a separate `gas_geometry` on each mode and one for the shared
resonance if present. Keep the common `gas` on the response.

For finite flow resistance at open edges, set `model: reynolds_edge`
and supply the operating pressure, for example `pressure_pa: 300` in
the same gap.
It pairs a channel viscosity law with a pressure drop beyond each edge.
Use it when comparing transitional flow (0.1 ≤ Kn ≤ 10) against measurements.
Keep `reynolds` for an ambient-pressure perimeter. Neither choice models
a sealed cavity. There is no automatic switch with pressure.

AOS checks the Knudsen number, thin-gap geometry, pressure relaxation
and gas stiffness bound at preparation. See the
[Reynolds model and limits](https://github.com/DarrylGamroth/AdaptiveOpticsSim.jl/blob/v0.7.5/docs/api-reference.md#reynolds-film-damping).
Changes to the model, pressure, viscosity or film geometry change prescription identity.
Check calibration before using the revised plant.

## Export existing authoring once

For an external pupil, write a transport selection such as `hil.yaml`:

```yaml
schema_version: 2
mode: external_pupil
pipewire:
  remote: simulation-core
  pupil_node_name: simulation-pupil
  sensor_node_names:
    llowfs: simulation-llowfs
    scc: simulation-scc
  sensor_buffers: 3
  reference_clock: realtime
```

Names must match the physical paths in the authored simulation. Optional
`chopping` selects an existing unfringed graph, initial optical phase and
independent electrical trigger polarity:

```yaml
chopping:
  scc:
    unfringed_graph: scc_unfringed
    initial_phase: fringed
    trigger_high_is_fringed: true
```

Resolve the authoring with the existing compiler:

```julia
using PipeWireAORTC, AdaptiveOpticsSim, AdaptiveOpticsSimPipeWireHIL

manifest = PipeWireAORTC.InstrumentConfiguration.export_simulation(
    "instrument/generated/simulation.yaml",
    "build/simulation";
    configuration = "hil.yaml",
)
```

Use the executable authored graph declaration when no generated optical model
is needed. The exporter loads optional Proper only when selected graphs need
it. Settings use the existing `settings` keyword. A mapping can also supply
`configuration` directly.

Export resolves the declared optical/response/source graphs and bindings once,
retains physical pupil/sensor contracts and copies compiled models with unchanged
content hashes. It verifies the independent HIL loader before exposing a new
directory. The destination must not exist. Authoring files remain unchanged;
export opens no core and starts no services. Regenerate products from authoring
rather than editing generated payloads or hashes.

For the earlier lockstep product, pass the existing `PipeWireHILConfiguration`
instead of a mapping or filename. `simulation_graph="production"` selects its
ordinary AOS graph; its schemas and command scale must match the authored wire
contract.

## Clocked optical source

A clocked selection replaces the pupil input with a command sink and a declared
AOS source graph. It has no `pupil_node_name`, because that node does not exist:

```yaml
schema_version: 2
mode: clocked_optical
pipewire:
  remote: simulation-core
  sensor_node_names:
    llowfs: simulation-llowfs
    scc: simulation-scc
  sensor_buffers: 3
  reference_clock: realtime
  command:
    node_name: simulation-command
    schema: example.mirror-command/1
    buffers: 3
    properties:
      optics.command-units: m
source:
  graph: source
  command_input: command
  amplitude_binding: source_amplitude
  pupil_axes: [2, 1]
  period_ns: 2000000
  command_limit: 0.000001
  pacing_period_ns: 2000000
```

These example graph/binding names, schema and command limit must match the
actual simulation. Commands are copied without unit conversion. `period_ns`
advances model time; `pacing_period_ns` delays the next permitted step after
actual completion, so it is not a wall-cadence guarantee. The source graph stays
on the host; selected optical/response graphs use the requested compute target.
Accelerator optics require captured execution, with no stream fallback.

The loader checks source-command and detector-response schemas against public
AOS boundary contracts before numerical preparation. Raw or relative intensity
cannot acquire calibrated-pixel meaning merely by changing a schema string.
Model axes, physical planes and detector response remain scientific declarations.

## Run independently

An optical consumer needs HIL and the declared scientific dependencies:

```julia
using AdaptiveOpticsSimPipeWireHIL: Simulation, ExternalPupil
using Proper # when the configured optical graph requires it

prepared = Simulation.prepare(Simulation.load("build/simulation/simulation.yaml"))
Simulation.run!(prepared; frames = 100) do execution, streams, now_ns
    # A separate session authority admits and links these endpoints.
    ExternalPupil.Run(ExternalPupil.snapshot(execution).deadline_ns)
end
```

The optical callback returns `Run(deadline)`, `Hold()` or `Stop()`. Return the
execution's deadline to retain its configured completion-relative pacing.
Controls run serially with science; `reset!` belongs at this boundary. The frame
budget counts actual source advances, including an upstream generation change;
Hold and reset do not consume it. Lockstep retains its Boolean admission callback.
Stream lifetime is closed on completion, stopped admission or failure. Create
caller-owned links through a separate session connection.

Loading checks bounded YAML, confined paths, hashes, exact array types and
logical dimensions. It owns snapshots of graph, binding and compiled model
assets; each graph role receives independent mutable numerical state. Compiled
assets are materialized privately for AOS construction/preparation and then
removed; repeated preparation recreates them from the verified snapshots. The
product can be moved and loaded after the original source has been deleted.
Optical preparation opens no core and builds the model and buffers.
The first live inputs produce the first camera exposures. Offline qualification
can explicitly exercise the numerical warmup and reset. Science runs outside
PipeWire callbacks.

Sensor and source streams honor the selected reference clock. These labels
identify host timestamp readings; they do not establish clock synchronization
or physical acquisition time. Execution/capture properties are refreshed from
actual prepared owners, including after changing the compute target.

### Attach an RTC to an already-publishing source

This procedure requires an independent core. For session-controlled graphs,
configure the [independent core access module](../runtime/README.md#independent-core-permissions)
before starting the core. Pin the exact session unit and restart that same
unit on subsequent activations. Sessions without managed graphs need no
additional access module.

Provision a private PipeWire core and a detector or HIL service as separate
user services. Start each with its own lifetime. The core must provide any
queue and factory Nodes that the instrument declares as core-owned. The source
service's MainPID must own the declared data Nodes. Configure both services
to meet the placement declared in the instrument profile. The RTC checks
placement again at admission. A clocked optical source
advances its model clock with the most recently accepted command. An external
pupil source needs an independently delivered stream of timestamped pupils.
A lockstep frame/command simulation still needs its matching command peer.

On an installation with independent-source support, bind the three site values
when installing the RTC, or set them in a drop-in for its service instance.
For example, a site using two separately started services could use this drop-in.

```ini
[Unit]
After=ao-private-core.service ao-simulator.service

[Service]
Environment=PIPEWIREAORTC_CORE_UNIT=ao-private-core.service
Environment=PIPEWIREAORTC_CORE_SOCKET=%t/ao-private/core
Environment=PIPEWIREAORTC_SOURCE_UNIT=ao-simulator.service
```

Use an absolute socket path when setting the installer environment directly.
The socket and its private parent directory must belong to the service user.
Installation with these bindings records them in the RTC unit and prepares
only the controller startup assets. Install and prepare the simulator under
its own service. Existing sealed applications can supply the primary source's
data port declarations. A new RTC-only deployment can declare its primary
owner with `role` and `control-protocol: external-stream`. Its instrument
declares exact Node names, ports, formats and Links in the usual way.

Each RTC activation verifies both service incarnations and admits fresh Links
to the live source. Start, Stop and Reset apply to RTC-owned processing.
Quitting withdraws RTC-owned Links and services. The simulator retains its
process, model time, acquisition generation and separately owned connections.
A replacement RTC repeats admission against the current live endpoints.
This mode supports one independent primary source. Profiles requiring managed
auxiliary acquisition or explicit source End use the managed launch contract.

### Start CAL2 with correction open

With the live-priming CAL2 profile, installation tests the configured SCC
and LLOWFS controllers against their calibration. It passes synthetic
exposures to each graph, checks the required physical-offset output and
discards the results. The installer runs this test even if Julia can
reuse a compiled package image. The graph services skip that test on
ordinary RTC restart.

Service Ready means the replacement RTC has admitted the expected live
source, controller ports, Links and placement. The operator can now
Start processing. Both correction loops start open. LLOWFS needs one
usable exposure, while SCC needs both members of a valid chopped pair.
While open, neither controller integrates the residual. Each controller's
read-only `correction:closed.primed` property reports whether its graph has
observed a usable modal residual from its own camera while open. MediaSession
reads this property on the graph that receives the Close request. An LLOWFS
measurement cannot authorize SCC closure. A close request before SCC's valid
pair is refused. Submit a new close request
when the loop is ready. A fresh RTC starts both loops open. Within an
existing session, Reset clears the priming evidence and preserves the
applied closure setting. Open the loop first to repeat open-loop priming.
Operate each loop independently through its `correction:closed` property.

## Migrate an RTC application

Export the simulation from the selected instrument declaration before changing
its application profile. Use the generated manifest in a separate HIL project
with the selected science dependencies. Match the remote, node names, shapes,
element types, schemas, command units and metadata to the receiving RTC profile
or SPA plugin. The session authority owns links and admission.

The instrument selects the scientific inputs, controller graphs, calibration
and deployment profile. Match command ordering, units, rate, layout and
acquisition identity at both ends. Optional GUI observations must never
hold up acquisition.

RTC reads managed simulation declarations for a selected graph (version 3),
external pupil (4), pupil source (5) or clocked optics (6). These version
numbers describe `simulation.conf`. The standalone HIL schemas above have
their own numbering. The exporter and startup reader validate the same
declaration after profile overrides. Regenerate package-based simulations
from the instrument definition and explicit RTC configuration.

For a managed instrument profile, select `kind: hil` and start the HIL package's
`src/managed.jl` launcher in a separate process. The launcher publishes
Preparing before loading HIL and AOS. Its optional PipeWireAORTC extension
accepts the prepared `simulation.conf`, the private remote and the
specified control and bootstrap identities. Cold authoring and calibration preparation use the
shared configuration APIs. HIL owns simulation execution and publishes the
data and source-control Nodes. RTC verifies the incarnation, admits the
endpoint set and creates the Links.

The same device boundary applies to cameras and DMs. A driver publishes the
Nodes and Ports that carry device data. A filter graph host publishes its graph
Nodes and Ports. RTC binds the declared endpoints and coordinates lifecycle
through their controls. A PipeWire `Device` object can describe the physical
driver's device. Links connect Ports.

The profile keeps its original endpoint names, metadata and source-control
protocol. A version-5 pupil-source profile supplies the existing
`--physical-offsets` receiver configuration. The managed HIL extension uses
that receiver and publishes the scientific pupil and declared applied command.
The ordinary standalone loader and callback API serve independent consumers.

A managed version-6 clocked source can enable `applied_command_observation`.
When enabled, declare `simulator-<mirror>-applied:output_1` as a Float32
ndarray source with the `applied_pdm_command` schema and link it to the
observation queue. Each sample reports the physical command used by a
completed model step, in its declared command units.

The [optical configuration record](reviews/20261107-hil-optical-configuration/REVIEW.md)
records exact source cohorts and CPU/CUDA, relocation, schema and private-core
checks. RTC selectors are `test/simulation_export.jl`,
`test/simulation_optical_export.jl` and `test/simulation_compiled_export.jl`.
HIL owns parser, optical preparation, compiled asset and native runner checks.
These establish software behavior, not hardware or real-time qualification.

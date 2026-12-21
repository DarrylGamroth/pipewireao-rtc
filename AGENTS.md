# PipeWireAORTC agent instructions

## Start here

- Check the branch, revision and full worktree status. Preserve unrelated edits
  and running processes. Use a dedicated branch and worktree for substantial work.
  Edit sibling repositories only when the task includes them.
- Start with the [task index](docs/README.md) and the affected sections of the
  [architecture](docs/architecture.md), [operating contract](docs/operations.md)
  and [current roadmap](docs/roadmap.md#current-work). Use `rg` to locate
  requirements and follow the relevant delivery dependencies. Preserve the
  identities and meanings of `RTC-ARCH-*` and `RTC-DEV-*`.
- Update the roadmap's **Current work** section when delivery status changes.
  Use the [evidence index](docs/EVIDENCE_INDEX.md) to find or record dated
  results. Reuse evidence only within its source, dependency, configuration
  and measurement scope. Leave the inactive full-RTC archive alone unless the
  task changes scope.

## Ownership

- PipeWireAORTC is one instrument-independent RTC runtime. Every instrument
  uses the same deployment, admission, state machine, controls and shutdown
  paths. Instrument YAML, graph declarations and calibration assets select
  the behavior. Names identify declared objects and must never select
  implementation branches, hard-coded dimensions or default control policy.
- Add capabilities through shared, validated contracts. Keep reusable
  scientific algorithms in their owning packages. Do not add an
  instrument-specific runner, simulator loop, controller package, startup
  image, service lifecycle or runtime dependency. Instrument-specific tests
  may qualify real profiles through the same public interfaces.
- This repository owns the non-actuating development RTC. Under RTC-ARCH-026,
  [MediaSession](src/media_session/MediaSession.jl) is the sole application
  authority for lifecycle, exact admission, declared PipeWire Links and
  execution groups. Use the public PipeWireAO.jl bindings to native APIs.
  Keep RTC policy in MediaSession and implement new transport behavior in
  native PipeWireAO before exposing it in the binding. systemd owns process
  lifetime. GUI and CLI tools are clients. Independent WirePlumber may provide
  site/device policy. Keep Lua, libwireplumber and retired coordinators out of
  the RTC runtime.
- PipeWireAO owns NDArray transport, negotiation and data scheduling. FGN and
  FilterGraphs own graph execution. Scientific packages own transport-neutral,
  array-testable Algorithms. External graph and device owners expose public,
  versioned contracts. Compose declared complete-frame and row-block owners
  through those contracts. Keep frame processing and scheduling outside the RTC
  runner and keep SPA callbacks and worker machinery out of Algorithms.
- Implement controller algorithms in FilterGraphAlgorithms for Julia and
  filtergraph-rs for Rust. Keep controller graphs, policies and their
  scientific validation in
  [adaptive-optics-simulations](https://github.com/DarrylGamroth/adaptive-optics-simulations).
  PipeWireAORTC manages graph admission, bindings and lifecycle through
  [generic graph contracts](docs/CALIBRATION_METHOD_USAGE.md#export-a-calibrated-graph).
- [AdaptiveOpticsSimPipeWireHIL](https://github.com/DarrylGamroth/AdaptiveOpticsSimPipeWireHIL)
  owns simulator execution and startup settings. Use its public repository for
  HIL development and its registered releases for instrument environments.
  RTC retains cold export, calibration assets and native source-control and
  bootstrap contracts for independent providers. For an already-publishing
  input, use the
  [independent service binding](docs/HIL_CONFIGURATION.md#attach-an-rtc-to-an-already-publishing-source).
  Verify live endpoints and placement on each RTC activation. The provider owns
  its process, publication and model clock across RTC restarts. Follow the
  [offset calibration contract](docs/operations.md#rtc-dev-027--simulation-derived-calibration-offsets)
  for simulated and declared hybrid inputs.
- RTC owns calibration projections, native live acquisition and its clients,
  preparation evidence, bundle validation and export. Shared instrument tools
  own dark, lamp, qualification, offline optical and interaction campaigns and
  bundle staging. AdaptiveOpticsCalibration owns numerical reductions.
- Physical-device authority, durable recording, remote access and target-host
  qualification remain deferred.

## Implementation

- Follow the [Julia design conventions](docs/architecture.md#julia-design-conventions),
  including [.JuliaFormatter.toml](.JuliaFormatter.toml). Put `using`, `import`,
  `export` and `public` at the top. Include child modules before importing them
  and preserve optional package loading and import-order checks. Use `#` for
  implementation comments. Document public and exported functions with a
  triple-quoted docstring, indented signature and imperative summary. Describe
  units, ownership and failure behavior where relevant.
- Keep shared Julia code in `src/`, package tests in `test/` and native protocol
  records in `test/data/`. Use Julia for maintained scripts and scripting tests.
  Reuse public interfaces and codecs. Use upstream PipeWire terms with Julia
  naming, retain exact wire and historical report fields, and name test inputs
  by their domain role.
- Document the operations and invariants of each abstract interface beside
  its definition. Dispatch on concrete domain types. Use type parameters to
  keep related values consistent, as in `FeedbackPlan{R}` and
  `FeedbackApplication{R}`. Use traits for independent capabilities such
  as the request states admitted by a control profile.
- Normalize declarations and native records at ingress. Keep correlated
  facts together and define each shared check in its owning module. For
  indexed calibration, pass the result digest to `CalibrationBundles.read_snapshot`.
  For live controls, reuse admission rules and obtain fresh evidence at
  each decision. Preserve the partial ordering of coupled-controller
  generations.
- Use Hsm.jl for Julia control state machines. Public operations dispatch domain
  events and state handlers decide phase-dependent behavior. Keep scientific
  commands outside entry and exit handlers, preserve one-shot effects, and use
  internal handling for updates that keep the existing entry deadline. Record
  consequential execution-boundary exceptions and their verification evidence.
- Give each long-lived cross-thread controller a single Agent.jl owner of its
  Hsm and mutable state. Use bounded typed messages, replies or immutable
  snapshots. Define queue capacity, full and closed behavior, and shutdown
  acknowledgements. Keep native callbacks nonblocking, retain required PipeWire
  locks for native transactions and release those locks before waiting for
  replies. Keep scientific execution on the PipeWire data thread. Use the
  public native command endpoint for blocking calibration graph workers and
  reclaim their storage after explicit release and task completion. Cold-bound
  calibration nodes omit live sparse Parameter Ports.
- Use Clocks.jl monotonic time for control deadlines. Sample the owned cached
  clock once per duty cycle, preserve producer receipt times and validate
  transport deadlines with fresh time. Preserve public units and deterministic
  clock injection. Keep elapsed time separate from epoch and reference times.
- Use native PipeWire serialization for live controls (RTC-ARCH-024 and
  RTC-DEV-030). Preserve finite deadlines, exact correlation and unknown
  outcomes without an operation journal or a durable write gate. Artifact
  provenance and management receipts have separate contracts. Require live
  protocol evidence for readiness.
- Use the same positive [numeric acquisition ID](docs/ACQUISITION_LIFECYCLE_CONTROL.md)
  in the owner declaration, snapshots and client. Select the
  [session by UUID](docs/SESSION_DISCOVERY.md) and verify its live identity
  with fresh Status. For a runtime handle, use `SessionRuntime.ensure_running!`
  to request Start only from Ready and verify Running.
- Use bounded YAML for human-authored instrument, RTC, simulation, profile,
  calibration and GUI configuration, and relaxed SPA-JSON for native PipeWire
  configuration. Keep instrument declarations and named graphs in the
  instrument repository. Prefer compatible bounds in instrument Projects.
  Deploy the registered RTC from the site-selected release or a fixed
  application Project/Manifest. Keep copied SDK runtimes and the
  development test workspace out of new payloads. Preserve existing sealed
  applications and their pinned launchers.
- Change the authoritative source or generator, then regenerate affected
  outputs, hashes and receipts with the supported tooling. Locate the generation
  path before editing, and review source and output diffs together. Start
  generated text with a `Generated` header where the format permits comments.
  Add regeneration guidance where known. Use FITS header cards or
  schema-supported provenance for strict formats and preserve binary layouts.

## Validation

### Local checks

Use Julia 1.13 or newer as allowed by [Project.toml](Project.toml). Add
General and [DarrylGamrothRegistry](https://github.com/DarrylGamroth/PackageRegistry)
if absent. Match the native prefix to the resolved libraries. From the
repository root, [instantiate the workspace](.github/workflows/ci.yml) and run
the core tests.

```sh
julia --startup-file=no --project=. -e 'using Pkg; Pkg.instantiate(; workspace=true)'
julia --startup-file=no --project=. -e 'using Pkg; Pkg.test(; allow_reresolve=false)'
```

Choose focused checks by behavior.

- For [cold export and profiles](test/test_instrument_export.jl), use the core suite.
  To export offline without an RTC registry entry, explicitly set
  `PIPEWIREAO_PREFIX` to a compatible SDK and run
  `julia --startup-file=no --project=. test/runtime_install.jl --prepare-only`.
- Use the [CPU science](test/science/README.md) and [graph owner](test/graph/README.md)
  environments for optional extensions. [Compiled simulation export](docs/HIL_CONFIGURATION.md)
  needs matching HIL test sources. For standalone
  [captured optical preparation](test/captured_optical_preparation.jl), select
  `PIPEWIREAORTC_TEST_BACKEND=cpu`, `cuda` or `amdgpu` with matching dependencies.
- For the C management companion, use
  [Meson and private-socket checks](runtime/README.md#compiled-management-companion).
- For documentation changes, check local links and anchors, Markdown structure,
  whitespace, final newlines and requirement IDs. Render changed Mermaid
  diagrams with the local Podman image
  `ghcr.io/mermaid-js/mermaid-cli/mermaid-cli:latest`, mounting source read-only
  and writing to a temporary directory. Keep diagrams VS Code-compatible.

### Private cores and installed sessions

Use a short `TMPDIR` such as `/var/tmp` for private core socket paths,
including those in the core suite.
Follow the [integration guide](test/integration/README.md) for MediaSession
and the instrument README for builds, calibration and private cores. Live and
hardware checks are opt-in. Preserve running processes and failed gates.
Report functional, numerical, allocation, cadence, latency and hardware
results within their own validation scopes.

- The [CPU science runner](test/science/README.md) matches calibration and
  offset daemons to the client JLL. For standalone offset tests, match
  `PIPEWIREAO_HIL_TEST_PREFIX` to the client. Inputs use the HIL helper and
  the return path uses RTC's `with_control_private_core`.
- For standalone calibration, match `PIPEWIREAO_PREFIX` to the client. Use
  `--threads=3,1` for `calibration_transport.jl` and `--threads=4,1` for
  `calibration_named_transport.jl` and `calibration_readiness.jl` to reserve
  an interactive control thread. Use three default threads for
  `test_calibration_capture_private_core.jl`.

### Commit and installation verification

Commit each coherent change after local checks pass. Preserve dependency order
and published history. For installation and relocation, run
`julia --startup-file=no --project=. test/runtime_install_registry.jl`
after committing. The [selector](test/runtime_install_registry.jl) registers
`HEAD` under `/var/tmp` and checks installed dependency trees against the
workspace lock. Tracked files under `src/`, `ext/` and `assets/` and the root
`Project.toml` must match `HEAD`. The selector uses the PipeWireAO JLL unless
`PIPEWIREAO_PREFIX` selects a compatible SDK. Pass an optional LCOV path
for registered CLI coverage.

Add `--direct-session` with a Linux systemd user manager to admit a software
detector on a private core and verify native Quit. Reinstall generated units
after moving an application with absolute service paths.

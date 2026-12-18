# Source inventory: headless RTC review

Selected historical excerpts. The [original record](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/reviews/20261014/INVENTORY.md) preserves the full context and the original scope of each measurement.

Inventory prepared 2026-10-14 for static review. This is a source and dependency map, not an architecture assessment or qualification. No tests, services, benchmarks, or network operations were run. Paths and counts below reflect the checkouts as observed; dirty files are explicitly called out.

## Repositories and provenance

| Checkout | Branch / HEAD | Working tree at inventory time |
|---|---|---|
| `/home/dgamroth/workspaces/codex/pipewire/pipewireao-rtc` (review subject) | `main`, `f7777e8154f9593b793edb50b5162df05161b9aa` | Modified `README.md`, `src/PipeWireAODeployment.jl`; untracked `src/native_source_control.jl`. These are current-tree-only unless committed after capture. |
| `/home/dgamroth/workspaces/codex/pipewire/REVOLTRTC.jl` (sibling HIL checkout) | `main`, `9c3e51ce6d943719ffa9aec180f18b34cfb26a1b` | Modified `assets/deployment/hil/simulator_owner.jl`, `test_owner_loop.jl`, `test_source_control.jl`; deleted `assets/deployment/hil/source_control.jl`. Do not treat these sibling edits as RTC source. |
| `/home/dgamroth/workspaces/codex/pipewire/JuliaFilterGraph.jl` (scientific packages) | `main`, `97ead7c36ba0ee69e548164ca7a719658ff6968c` | Dirty: modified deployment, docs, FilterGraphAlgorithms, FilterGraphPipeWire, JuliaFilterGraph and SpidersAlgorithms files; untracked `__pycache__`, `gmon.out`, FilterGraphPipeWire extension/test files and SpidersAlgorithms source/test files. |
| `/home/dgamroth/workspaces/codex/pipewire/pipewireao-gui` (GUI client) | `main`, `566b521a49c5f12faddb4c48d884c7c67fa1d7a2` | Modified `docs/workstation-review.md`; source tree clean at observation. |

The RTC checkout has no `src/native_source_control.jl` in the recorded commit (the observed file is untracked); the current module file includes it. Its README also has an uncommitted change. No diff was captured, so review claims about either dirty file must distinguish current checkout from HEAD. The REVOLT HIL tree has four local changes as listed; deleted source-control HIL path is absent in its working tree.

## RTC source shape and public surface

Static line counts count physical lines in Julia files only (including comments and blank lines). Current worktree at inventory time:

| Area | Files | Lines | Cohesive contents |
|---|---:|---:|---|
| `src/*.jl` | 31 | 8,284 | Package entry point; config/placement; systemd owner supervision; runtime/science export; native control, runner, session, bootstrap, source, acquisition and calibration protocol/runtime/client; WirePlumber lifecycle. |
| `test/*.jl` | 41 | 5,473 | Package tests and native/control/session/lifecycle/systemd integration-style test programs. |
| `tests/**/*.jl` | 9 | 2,297 | Live private-core providers/observers (not the package `test/` suite). |
| `scripts/*.jl` | 3 | 346 | Preparation/setup entry points. |
| `assets/deployment/hil/*.jl` | 1 | 41 | Parameter-source HIL entry point. |
| `deployment/wireplumber/*.jl` | 2 | 577 | WirePlumber realization link/lifetime checks. |

The top-level `src/PipeWireAODeployment.jl` includes modules in this order: `Common`, `Placement`, `SystemdOwners` (which itself includes `systemd_units.jl` and `systemd_unit_files.jl`), `RuntimeExport`, `ScienceExport`, native control codec/runner/client/endpoint, session codec/profile, owner bootstrap codec/runtime, `NativeSourceControl`, parameter source, bootstrap client, acquisition lifecycle codec/runtime/client, calibration action codec/client, calibration acquisition/CLI, runner commands, session discovery/client, deployment configuration, and WirePlumber session runtime. The current-tree `NativeSourceControl` include is absent at recorded Git HEAD by virtue of being untracked.

Named submodules expose mostly module-local APIs. Entry point and CLI exports observed: package-root helpers `package_root`, `resource_root`, `source_relative_path` are defined but not exported; submodule exports include `SystemdOwners` coordinator/service APIs, `CalibrationAcquisition` plan/timeouts/acquire/document/cancellation, native codec/client/runtime types and operations, `DeploymentConfiguration` profile/validation/config APIs, `WirePlumberSessionRuntime` handle/session operations, and `RunnerCommands.parse/render`. Top-level executable module is `WirePlumberCLI` in `wireplumber_cli.jl` (`main`, invoked under `PROGRAM_FILE` guard); it includes `wireplumber_configuration.jl`, `wireplumber_launch.jl`, and `wireplumber_install.jl`. Other CLI/main hooks are `wireplumber_launch.jl` (`WirePlumberLaunch.main`), `wireplumber_install.jl` (`WirePlumberInstall.main`), and `src/calibration_cli.jl` (`CalibrationCLI.main`). Package-generated installed launchers dispatch to the named module main via `exit(PipeWireAODeployment.<owner>.main(ARGS))` in `src/deployment_configuration.jl`.

## Import/include edges and owner boundaries

- Package dependencies declared in RTC `Project.toml`: `PipeWireAO` (compat `0.6.17`, source pin `rev = "1417b69"`), `JSON3`, `SHA`, `Sockets`, `StructTypes`, `TOML`, `ThreadPinning`, and `UUIDs`. RTC `Manifest.toml` resolves PipeWireAO `0.6.17`. The code imports PipeWireAO from control/runner/session codecs, clients/endpoints, owner bootstrap/acquisition/source runtimes, discovery and CLI; it specifically imports `with_thread_loop_lock` in native session client, acquisition lifecycle client, and `wireplumber_cli.jl`. `ThreadPinning` is imported by owner bootstrap runtime. Other stdlib imports include SHA, Sockets, TOML, UUIDs, JSON3 and StructTypes.
- Core `src/*.jl` has no imports of `JuliaFilterGraph`, `FilterGraphAlgorithms`, `FilterGraphPipeWire`, `SpidersAlgorithms`, AdaptiveOpticsSim or GUI crates. These appear at the process boundary in `tests/live_private_core/` providers. `julia_graph_provider.jl`, `revolt_julia_graph_provider.jl`, and `latest_hold_julia_graph_provider.jl` import `FilterGraphAlgorithms`, `FilterGraphPipeWire`, `JuliaFilterGraph`, and PipeWireAO. `external_hil_provider.jl` imports `AdaptiveOpticsSim.AlgorithmGraphs`, `AdaptiveOpticsSimPipeWireHIL`, PipeWireAO. `revolt_hil_provider.jl` adds REVOLTClassicSim and its HIL adapter. `aos_hil_provider.jl` imports AdaptiveOpticsSim / AlgorithmGraphs, AdaptiveOpticsSimPipeWireHIL, PipeWireAO, LinearAlgebra and Printf and has a source-relative include under `pkgdir(AdaptiveOpticsSim)` for HIL reference systems. This is test/HIL runtime boundary code, not an import edge from the RTC package module.
- `wireplumber_cli.jl` imports PipeWireAODeployment, PipeWireAO's `with_thread_loop_lock`, and JSON3; its three local top-level includes form its one-shot CLI boundary. The scientific integrations are launched as separate Julia owner processes in deployment configuration/providers, rather than included into `src/PipeWireAODeployment.jl`.
- GUI checkout is `/home/dgamroth/workspaces/codex/pipewire/pipewireao-gui` (revision above). `src/main.rs` declares GUI-local `native_rtc` and `rtc_adapter` modules and panel/UI modules. `src/rtc_adapter.rs` imports sibling `native_rtc::control`, `native_rtc::session::{client,discovery,transport}` and the target-neutral `pipewireao_gui::rtc::*` model. `src/native_rtc/mod.rs` exposes local control/session modules and value types; native transport code imports the Rust `pipewire` crate. RTC-specific panels live under `src/view_panel/rtc.rs`, `rtc_graph_controls.rs` and `rtc_session_picker.rs`; session routing/lifecycle presentation is in `src/main/rtc_session.rs` and `panel_lifecycle.rs`. No import from GUI source into RTC Julia modules or scientific Julia packages was found. GUI `AGENTS.md` states the GUI owns inspection and bounded observation, while RTC owns lifecycle and graph realization; mutations require fresh native session verification and explicit operator opt-in.

## Scientific package checkout and paths

The sibling checkout contains separate Julia packages under `JuliaFilterGraph.jl/julia/`; tests and HIL providers refer to packages by Julia package names. Their local `Project.toml` declarations establish:

| Package | Local path | Version | Direct deps / relationship |
|---|---|---:|---|
| `FilterGraphAlgorithms` | `.../JuliaFilterGraph.jl/julia/FilterGraphAlgorithms` | `0.5.6` | AdaptiveOpticsCalibration, GenericLinearAlgebra, LinearAlgebra; weak GPU deps AMDGPU/CUDA/KernelAbstractions. |
| `JuliaFilterGraph` | `.../JuliaFilterGraph.jl/julia/JuliaFilterGraph` | `0.2.4` | FilterGraphAlgorithms, ThreadPinning; weak GPU extensions. |
| `FilterGraphPipeWire` | `.../JuliaFilterGraph.jl/julia/FilterGraphPipeWire` | `0.1.2` | FilterGraphAlgorithms, JuliaFilterGraph, PipeWireAO, UnsafeArrays; optional ForwardDiff extension. |
| `SpidersAlgorithms` | `.../JuliaFilterGraph.jl/julia/SpidersAlgorithms` | `0.1.0` | FilterGraphAlgorithms, LinearAlgebra, SimpleChains, Statistics; local path source for FilterGraphAlgorithms. |

This package map documents source ownership and dependency declarations only. JFG is at `main` / `97ead7c36ba0ee69e548164ca7a719658ff6968c` with dirty changes above, so working files may differ from HEAD. It does not assert that each RTC profile selects or runs each package. `aos_hil_provider.jl` imports AdaptiveOpticsSim packages outside the listed JFG subpackages; exact source/dependency revision for those external packages was not established here.

## Runtime source copying and inventory code

`src/science_export.jl` defines `RUNTIME_ENTRIES = ("Project.toml", "Manifest.toml", "src", "test", and four top-level WirePlumber CLI/launcher/install/configuration Julia files)`. `copy_deployment_runtime` removes legacy launcher/service artifacts, copies these entries to `<package>/julia`, and copies deployment `hil` and `templates` resources while ignoring `.git`, `__pycache__`, test-prefixed HIL files, and `.py` files. `RESOURCE_ENTRYPOINTS` is empty; the session service template is explicitly copied. It does not copy the sibling scientific package source trees into this runtime bundle. `orchestration_sources()` enumerates and SHA-256 hashes the declared runtime entries except package tests, plus all deployment resources; it rejects symlinked operational files/directories. `source_relative_path` in package root maps a file under package root to `julia/<relative path>` and rejects outside paths.

`src/deployment_configuration.jl::validate_runtime` checks required package files/resources and iterates installed `src` for completeness against the current package's `src`; it also checks deployment templates/HIL completeness. WirePlumber runtime staging in ScienceExport copies upstream runtime scripts, executable/library/modules and excludes upstream `tests`/`test` directories. These are the principal cross-owner copy and runtime-inventory locations found by static search.

## Private sibling-path probes

Two realization test files include `../julia/test/native_control_private_core.jl` relative to `deployment/wireplumber/`; that resolves to `pipewireao-rtc/julia/test/native_control_private_core.jl`, absent in the RTC checkout. The observed JFG checkout has `julia/JuliaFilterGraph/test/...`, not this path. No such private-core helper was found in either supplied repository by the path probes. This is a path expectation to inspect during review, not a claim that those tests were executed or currently fail.

The RTC tree currently has `assets/deployment/hil/parameter_source.jl`. The sibling REVOLT tree's `assets/deployment/hil/source_control.jl` is deleted in its working tree and `simulator_owner.jl` is modified. These similarly named runtime/HIL sources belong to the distinct REVOLT checkout and must not be conflated with RTC source.

## Existing static test coverage map

This is a filename-level inventory; no coverage percentages or behavior claims are inferred and no test command was run.

- Package entry and shared/config/export: `test/test_package.jl`, `test/test_common.jl`, `test/test_runtime_export.jl`, `test/test_wireplumber_configuration.jl`, `test/test_installed_wireplumber.jl`, `test/test_systemd_owners.jl`, `test/test_runner_commands.jl`, `test/test_calibration_acquisition.jl`, `test/test_calibration_install.jl`.
- Control codec/client/endpoint: `test/test_native_control_codec.jl`, `test/test_native_control_client.jl`, `test/native_control_endpoint.jl`, `test/native_control_endpoint_faults.jl`, `test/native_control_private_core.jl`, `test/native_control_envelope_proof.jl`.
- Runner/session discovery and lifecycle: `test/test_native_runner_codec.jl`, `test/native_runner_endpoint.jl`, `test/native_runner_monitor.jl`, `test/native_runner_destructor.jl`, `test/test_native_session_client.jl`, `test/test_native_session_discovery.jl`, `test/native_production_shutdown.jl`, `test/native_sync_deadline_proof.jl`.
- Owner bootstrap / source / acquisition / calibration protocol: `test/test_native_owner_bootstrap_codec.jl`, `test/native_owner_bootstrap.jl`, `test/native_owner_bootstrap_idle.jl`, `test/native_owner_bootstrap_churn.jl`, `test/native_owner_bootstrap_churn_peer.jl`, `test/native_owner_bootstrap_sealed.jl`, `test/native_owner_terminal.jl`, `test/test_native_acquisition_lifecycle_codec.jl`, `test/test_native_acquisition_lifecycle_client.jl`, `test/native_acquisition_lifecycle_client.jl`, `test/native_calibration_action_endpoint.jl`, `test/test_native_calibration_action_codec.jl`, `test/test_native_calibration_action_client.jl`.
- Systemd stop and orchestration cases: `test/native_systemd_stop.jl`, `test/native_systemd_stop_owner.jl`, `test/native_systemd_stop_launcher.jl`, plus `test/runtests.jl` aggregator.
- Live-private-core providers (`tests/live_private_core/`): `observer.jl`, `stepped_vector_source.jl`, `external_contract_provider.jl`, `external_hil_provider.jl`, `julia_graph_provider.jl`, `latest_hold_julia_graph_provider.jl`, `revolt_hil_provider.jl`, `revolt_julia_graph_provider.jl`, `aos_hil_provider.jl`. These exercise separate process/provider scenarios and import optional scientific/HIL packages, distinct from package unit tests.
- WirePlumber realization checks: `deployment/wireplumber/test_realization_links.jl`, `deployment/wireplumber/test_realization_lifetime.jl`.

## User Julia package/depot inventory

Workspace source checkouts under `/home/dgamroth/workspaces/codex/` were inspected in addition to depot installs. Workspace HEAD/status and Project versions are recorded below; dirty workspaces may differ from committed HEAD. The active global Julia environment is `/home/dgamroth/.julia/environments/v1.12`; it declares Agent, Clocks and Hsm and resolves Agent `0.4.1`, Clocks `0.4.0`, Hsm `0.3.1`. It is separate from RTC Project/Manifest; depot packages can lag workspace source.

| Library | Workspace source checkout and separate depot candidates | Dependency notes / source availability |
|---|---|---|
| Hsm | Workspace `/home/dgamroth/workspaces/codex/Hsm.jl`, branch `explore/issue-8-orthogonal-regions`, HEAD `bb00ed87a0cd67c65e9198d028c5ff921678f825`, Project `0.3.1`; dirty source/semantics/tests plus untracked region tests. Depot active Hsm `0.3.1` at `~/.julia/packages/Hsm/J43KO`, manifest tree `67026872fa3d80d0cf336db72a1288279e1dc82c`; older depot candidates `Fi50d` `0.1.6`, `m2exe` `0.1.5`, `PbNcf` `0.2.1` (different UUID). | Depends on ValSplit. Hsm `AGENTS.md` specifies UML/PSSM semantics, run-to-completion, and type/allocation obligations; its guidance describes a one-region model. Not an RTC dependency. |
| HdrHistogram | Workspace `/home/dgamroth/workspaces/codex/HdrHistogram.jl`, `main`, HEAD `184f4ed5d62749a59f2bd361932b24b047530db9`, Project `0.4.1`, clean. Depot copies `cIJi0`/`cbpel` are older `0.4.0`; absent from global v1.12 and RTC manifests. | Workspace Project deps Atomix, Base64, CodecZlib, Printf; Plots weak dep. |
| Agent | Workspace `/home/dgamroth/workspaces/codex/Agent.jl`, `main`, HEAD `71e3af4e5c112f0433e03d57a570bc74ffd05ccc`, Project `0.4.1`, clean. Depot active `MwI1T` same version/tree `f2bacca171b41af041eba411ade9a8e9f9e82f99`; older candidates TiWre `0.3.3`, cK2Wt `0.3.7`, yzITB `0.3.6`. | StableTasks dependency; weak ThreadPinning extension. Not in RTC Project. |
| Clocks | Workspace `/home/dgamroth/workspaces/codex/Clocks.jl`, `main`, HEAD `f3d3777b0611adb28a1e54245e5857ad74d708a8`, Project `0.4.0`, clean. Depot active `8Dy9a` same version/tree `89539d1efa5ea79acc58e8cbd8f9a6ea381fc148`; older `WiALQ` `0.3.0`, `ctocL` `0.2.1`. | Workspace `0.4.0` Project has no direct deps; depot `0.2.1` depends on Hwloc and LibUV_jll. |
| StaticKV | Workspace `/home/dgamroth/workspaces/codex/StaticKV.jl`, `main`, HEAD `56ae4148d3e8bd8717d864fbd20c4ebe6817ecec`, Project `0.7.0`, clean. Depot `JwVt0` same version; absent from global v1.12 and RTC manifests. | Depends on Clocks and MacroTools; declared Clocks compat is `0.2`, while workspace Clocks is `0.4.0` (compat alone does not establish runtime incompatibility). |
| RtcFramework | Workspace `/home/dgamroth/workspaces/codex/RtcFramework.jl`, `main`, HEAD `09a5e4ac0dda4132bfc7934d126c20800e616f30`, Project `0.1.11`; untracked `spiders.xml`. Also local-registry metadata exists. | Direct deps include Aeron, Agent, Clocks, EnumX, FunctionWrappers, Hsm, SnowflakeId, SpidersFragmentFilters, SpidersMessageCodecs, StaticKV, UnsafeArrays and WrappedUnions. Not in RTC Project/Manifest or global v1.12 environment. |
| TimerWheels | No workspace source path among the specified repositories and no installed depot source directory found; local registry metadata at `~/.julia/registries/DarrylGamrothRegistry/T/TimerWheels/Package.toml` (UUID `aebde43d-366d-4353-b020-04442e269197`). | Not in RTC Project/Manifest or global v1.12 environment. |
| SnowflakeId | Workspace `/home/dgamroth/workspaces/codex/SnowflakeId.jl`, branch `feature/clocks-0.4-compat`, HEAD `6e7c844f0330bc27d66bf682384d192f23678f87`, Project `0.2.0`, clean. Depot has `010MW` `0.1.6`, `jxvpJ` `0.1.7`, `xYPo1` `0.2.0`; absent from global v1.12 and RTC manifests. | Workspace `0.2.0` depends on Clocks with compat `0.3, 0.4`; depot `0.1.x` also depended on Hwloc with Clocks `0.2` compat. |

The RTC root package itself does not declare Hsm, HdrHistogram, Agent, Clocks, StaticKV, RtcFramework, TimerWheels or SnowflakeId. Workspace source versions/state are primary for source review; the global manifest describes separate installed versions and depot packages may lag workspaces. TimerWheels was located only in the local registry. No remote registry refresh or package resolution occurred.

Repository-local instructions found: RTC `AGENTS.md` (scope, authority and validation); GUI `AGENTS.md` (detachable inspection/client GUI, RTC lifecycle authority, fresh verification before mutations, snapshots instead of native leases); Hsm `AGENTS.md` (UML/PSSM semantics and performance contracts). No `AGENTS.md` was found at JFG root or in the other six library workspaces. These instruction summaries are inventory context, not review findings.

# Retained dirty RTC worktree disposition

Selected historical excerpts. The [original record](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/validation/terminal-shutdown-20261009/RETAINED_WORKTREES.md) preserves the full context and the original scope of each measurement.

Read-only comparison on 2026-10-09. Active source was `/home/dgamroth/workspaces/codex/pipewire/pipewireao-rtc-julia-package` at `ca27a55` (`Retain terminal owner controls until reader release`), with pre-existing untracked `docs/validation/terminal-shutdown-20261009/`. The three retained RTC worktrees were inspected at `0377007` (live observation), `f8dbb47` (progressive requal), and `f3f0815` (session discovery). No files or refs were changed. The `deployment/julia` layout in these older RTC worktrees was moved to package-root `src/`, `test/`, and `assets/` in active history by `3101c5a`.

## Summary recommendation

- **Live observation:** its code was committed as `c4c47ee`, then removed from the active implementation by `354ae53` when WirePlumber became the session authority. The active package retains the historical validation and review records. The local edits mostly rewind later qualification/evidence and native-control state relative to `c4c47ee`; they are not current implementation. Preserve no unique code solely for current runtime use. If retaining a historical snapshot, use the active committed evidence rather than the local downgraded copy.
- **Progressive requalification:** the active branch already contains the generated capacity result and its conclusions. The three untracked local files are absent from active history. The two profile files encode a unique diagnostic CPU placement and may be useful only if that experiment is resumed. The summarizer script is orphaned/stale in this repo: it imports `run_copper_baseline`, which is absent from active `benchmark/`, and its report output is already present in active benchmark data. Do not treat it as an active capability.
- **Session discovery:** implementation, tests, documentation and navigation are already in the active package under their new paths and have evolved beyond the dirty copies. The untracked handoff is byte-identical to the active package copy. These dirty files do not appear to add current source functionality.

## Per-worktree evidence and path mapping

### `pipewireao-rtc-live-observation` (`0377007`)

Tracked dirty paths: `deployment/hil/Project.toml`, `owner_protocol.jl`, `simulator.jl`, `test_owner_protocol.jl`; `deployment/julia/src/PipeWireAODeployment.jl`, `deploy.jl`, `hil_export.jl`; `deployment/julia/test/runtests.jl`, `test_deploy.jl`, `test_exports.jl`; `docs/operations.md`, `docs/roadmap.md`. Untracked: `deployment/julia/src/observation_boundary.jl`, `deployment/julia/test/test_observation_boundary.jl`, `test_observation_loop.jl`, and `docs/LIVE_OBSERVATION_VALIDATION.md`.

### `pipewireao-rtc-progressive-requal` (`f8dbb47`)

Only untracked paths: `benchmark/profiles/ryzen-6800h-copper-streaming-mvm.cpu`, `benchmark/profiles/ryzen-6800h-copper-streaming-mvm.json`, `benchmark/summarize_copper_capacity.py`.

### `pipewireao-rtc-session-discovery` (`f3f0815`)

Dirty tracked path: `docs/README.md`. Untracked: `deployment/julia/src/native_session_discovery.jl`, `deployment/julia/test/test_native_session_discovery.jl`, `docs/DISCOVERY_INTEGRATION_HANDOFF.md`, `docs/NATIVE_SESSION_DISCOVERY.md`.

- The current package already includes the implementation at `src/native_session_discovery.jl`, its tests at `test/test_native_session_discovery.jl`, and selected runtime integration in `src/wireplumber_session_runtime.jl`, with package includes/tests wired in `src/PipeWireAODeployment.jl` and `test/runtests.jl`.
- Comparing local source/test to active root-layout files shows the active code has evolved: terminology moves from “supervisor” to “session”; `FreshSupervisorStatus` becomes `FreshSessionStatus`; `existing_registry_directory` is added; the active test removes the manual include shim and adds permission-mode coverage. These local files are an older pre-package snapshot, not extra current code.
- `docs/DISCOVERY_INTEGRATION_HANDOFF.md` is byte-identical to the active package file. Local `docs/NATIVE_SESSION_DISCOVERY.md` is older/different from the active version. The dirty `docs/README.md` is an older path/navigation index; active `docs/README.md` already indexes native session discovery under the current `src/` and documentation structure.
- Disposition: duplicate/superseded implementation and docs; no unique current behavior found in the local changes.

## Caveat

This is a source/history disposition, not a content recovery or cleanup authorization. Local changes remain untouched. The progressive MVM placement profiles are the one clearly unique candidate artifact; determine whether that experiment is still intended before removing that dirty worktree or its files.

# Independent REVOLT Julia package — 2026-10-08

Selected historical excerpts. The [original record](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/validation/julia-instrument-split-20261008/README.md) preserves the full context and the original scope of each measurement.

## Implemented boundary

- Shared native clients, acquisition driving, parameter descriptions, file-copy
  helpers and one-shot systemd/session tools remain in `PipeWireAODeployment`.
- REVOLT uses those bindings directly. Its parameter type is the same shared
  type; its staging entrypoint is a local forwarding function, allowing isolated
  test substitution without changing shared behavior.
- Fresh SDKs contain distinct `julia/` and `revolt/` projects. Pkg resolves the
  relative shared dependency before sealing. The resolver child sets its own
  `JULIA_LOAD_PATH=@:@stdlib`, preserving the selected exported environment.
- Instrument startup checks the instrument runtime identity, source/resource
  closure and commands before shared installation and WirePlumber admission.
- Source evidence includes both projects with distinct prefixes. Capture checks
  both source roots; replay loads both projects. Shared templates stay shared.
- Current usage guides invoke instrument commands from the independent project.
  The obsolete fault-preparation helper referencing retired coordinators is
  removed; its historical evidence links the original source revision.

## Verification scope

Direct software suites passed 1,557 shared assertions and 1,362 instrument
assertions. Both strict `Pkg.test(allow_reresolve=false)` runs passed with
Julia 1.12.7 and the pinned operational dependencies.
The 85 package assertions and six cold-bridge assertions cover independent
loading, composed provenance, export, relocation through paths containing spaces,
installed re-export, identity/version/missing-source/wrapper rejection and source
preservation. Isolated Pkg execution additionally exposed missing test dependency
declarations and an inherited subprocess load path; retained failure logs and
the final rerun distinguish those fixes from successful direct execution.

Expected caught diagnostics for non-Git provenance and duplicate YAML keys remain
in the software logs. They do not constitute live session failures.

See [review dispositions](REVIEW.md) and [byte-preservation receipt](https://github.com/DarrylGamroth/pipewireao-rtc/blob/6a82af292ffc9a772be0e37bd5f21831f17ad346/docs/validation/julia-instrument-split-20261008/receipt.json).
Current delivery status belongs to [the roadmap](../../roadmap.md#current-work).

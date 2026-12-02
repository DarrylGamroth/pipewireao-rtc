#!/usr/bin/env bash
set -euo pipefail

# Some public packages are still registered with SSH URLs.
export GIT_CONFIG_COUNT=1
export GIT_CONFIG_KEY_0=url.https://github.com/.insteadOf
export GIT_CONFIG_VALUE_0=git@github.com:
export GIT_TERMINAL_PROMPT=0
export JULIA_PKG_USE_CLI_GIT=true
julia --startup-file=no --project=test/science -e '
    using Pkg, TOML
    Pkg.Registry.add("General")
    Pkg.Registry.add(RegistrySpec(url="https://github.com/DarrylGamroth/PackageRegistry.git"))
    manifest = joinpath(dirname(Base.active_project()), "Manifest.toml")
    locked = TOML.parsefile(manifest)
    Pkg.resolve()
    resolved = TOML.parsefile(manifest)
    # A Julia patch release may update its writer version in the lock.
    delete!(locked, "julia_version")
    delete!(resolved, "julia_version")
    locked == resolved || error("Science dependency lock is stale. Resolve test/science and commit its manifest.")
    Pkg.instantiate()'

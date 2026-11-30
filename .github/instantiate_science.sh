#!/usr/bin/env bash
set -euo pipefail

# Some public packages are still registered with SSH URLs.
export GIT_CONFIG_COUNT=1
export GIT_CONFIG_KEY_0=url.https://github.com/.insteadOf
export GIT_CONFIG_VALUE_0=git@github.com:
export GIT_TERMINAL_PROMPT=0
export JULIA_PKG_USE_CLI_GIT=true
julia --startup-file=no --project=test/science -e '
    using Pkg
    Pkg.Registry.add("General")
    Pkg.Registry.add(RegistrySpec(url="https://github.com/DarrylGamroth/PackageRegistry.git"))
    Pkg.instantiate()'

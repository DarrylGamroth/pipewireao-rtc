# CPU science checks

This project runs RTC's optional science extensions with registered CPU-only
dependencies. Use Julia 1.13 and a Linux host supported by the PipeWireAO
artifact. The HIL package uses a system C compiler to build its command
receiver. The project selects the current RTC checkout. Instantiation writes
the resolved dependency trees to a local manifest.
AdaptiveOpticsCalibration, AdaptiveOpticsSimPipeWireHIL and JuliaFilterGraph
are public. The [CI setup script](../../.github/instantiate_science.sh)
uses HTTPS for packages registered with SSH URLs. It targets a fresh depot.

Add General and [DarrylGamrothRegistry](https://github.com/DarrylGamroth/PackageRegistry)
to the Julia depot if they are absent, then instantiate the project from the
RTC repository root.

```sh
julia --startup-file=no -e '
using Pkg
Pkg.Registry.add("General")
Pkg.Registry.add(RegistrySpec(url="https://github.com/DarrylGamroth/PackageRegistry.git"))'
JULIA_PKG_USE_CLI_GIT=true JULIA_LOAD_PATH='@:@stdlib' julia --startup-file=no --project=test/science \
  -e 'using Pkg; Pkg.instantiate()'
```

Use separate processes for cold preparation and the private-core test groups.
The selectors bind their temporary daemons to the registered PipeWireAO
artifact used by the Julia client. Use a short temporary directory so the
private socket paths fit the Unix domain socket limit.

```sh
export TMPDIR=/var/tmp
export JULIA_LOAD_PATH='@:@stdlib'
export OPENBLAS_NUM_THREADS=1
julia --startup-file=no --project=test/science --threads=4,0 test/science/runtests.jl cold
julia --startup-file=no --project=test/science --threads=4,1 test/science/runtests.jl private_core
julia --startup-file=no --project=test/science --threads=3,0 test/science/runtests.jl retained_owner
julia --startup-file=no --project=test/science --threads=3,0 test/science/runtests.jl physical_offset_inputs
julia --startup-file=no --project=test/science --threads=4,0 test/science/runtests.jl physical_offsets
```

To check installed retained graph services, run the following on a disposable
Linux host with a systemd user manager, `waitpid`, and permission for the
declared service limits (RT priority 95 and 4 GiB locked memory).

```sh
julia --startup-file=no --project=test/science --threads=3,0 test/integration/retained_graph_service.jl
```

To collect Julia coverage as in CI, add `--code-coverage=@` before the
script. Start with a clean checkout so earlier counters do not contribute.
See the [workflow](../../.github/workflows/ci.yml) for report aggregation.

The private cores exercise software transport and lifecycle on
disposable sockets. Installed-session, instrument-data, timing, and hardware
qualification use the [integration checks](../integration/README.md) and
instrument-specific procedures.

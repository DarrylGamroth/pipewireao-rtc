# CPU science checks

This project runs RTC's optional science extensions with registered CPU-only
dependencies. Use Julia 1.13 and a Linux host supported by the PipeWireAO
artifact. The HIL package uses a system C compiler to build its command
receiver. The project selects the current RTC checkout. Instantiation writes
the resolved dependency trees to a local manifest.
It requires authenticated Git access to `AdaptiveOpticsCalibration.jl`,
`AdaptiveOpticsSimPipeWireHIL.jl`, and `JuliaFilterGraph.jl`. These repositories
must be accessible when instantiating the full project.
AdaptiveOpticsSim also depends on AdaptiveOpticsCalibration for the
optics-only checks.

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

For RTC coverage, add
`--code-coverage=@ --code-coverage=/absolute/path/to/selection-%p.info`
before the script in each command. Use a separate trace name per selection.
The process ID separates results from the test process and its Julia children. The private cores exercise software transport and lifecycle on
disposable sockets. Installed-session, instrument-data, timing, and hardware
qualification use the [integration checks](../integration/README.md) and
instrument-specific procedures.

## Modal control

The [modal recipe and control example](../../docs/MODAL_CONTROL.md) uses
AdaptiveOpticsCalibration revision `e91eefd53bb0e003049816ba11e5d68e8b4a31f4`.
That local change adds projected reconstruction and centroid noise estimation
to the 0.18.1 source. The published 0.18.1 supports the calibrated graph tests
and skips the new calibration round trip. The `modal` selector requires both.
It prepares the controller through the standard graph extension, exports
the declared policy and verifies the pinned FITS bindings without loading
the simulator packages.

From the RTC root, set `AOC_SOURCE` to the companion checkout. Prepare an
isolated copy of the science Project with both local sources and run the
CPU selector. This leaves the registered test project unchanged.

```sh
export MODAL_ENV="$(mktemp -d)"
julia --startup-file=no --project="$MODAL_ENV" -e '
using Pkg, TOML
project = TOML.parsefile("test/science/Project.toml")
project["sources"]["PipeWireAORTC"]["path"] = pwd()
project["sources"]["AdaptiveOpticsCalibration"] = Dict("path" => abspath(ENV["AOC_SOURCE"]))
open(joinpath(ENV["MODAL_ENV"], "Project.toml"), "w") do io
    TOML.print(io, project)
end
Pkg.activate(ENV["MODAL_ENV"])
Pkg.instantiate()'
julia --startup-file=no --project="$MODAL_ENV" --threads=3,0 test/science/runtests.jl modal
```

Use the same environment for the example. It requires neither a PipeWire core
nor an accelerator. Retire the temporary environment after completing the checks.

# Released CPU graph owners

This environment runs the RTC with FilterGraphAlgorithms 0.14.0,
FilterGraphs 0.12.0, FilterGraphPipeWire 0.6.0, and the PipeWireAO 4.0.13
SDK. It uses this checkout for the RTC. The [CPU science environment](../science/README.md)
keeps the preceding graph releases because AdaptiveOpticsSim 0.4.6 requires
FilterGraphAlgorithms 0.13 and FilterGraphs 0.11 in that environment.
Both run the camera priming tests. The graph-owner selector uses the SDK
from its own manifest for native configuration parsing.

From the repository root, add the General and
[DarrylGamroth registries](https://github.com/DarrylGamroth/PackageRegistry),
instantiate the project, then verify the RTC graph-owner interface.

```sh
julia --startup-file=no --project=test/graph -e 'using Pkg; Pkg.instantiate()'
julia --startup-file=no --threads=3,0 --project=test/graph test/science/runtests.jl graph_owner
```

For the native graph owner, build the FGN bundle from the
[filtergraph-rs 0.3.4 source release](https://github.com/DarrylGamroth/filtergraph-rs/releases/tag/v0.3.4)
and select the installed bundle through the deployment's `plugin.path`
binding. The RTC renders the library path and wire rate at launch.
Select the Julia owner by launching the graph with the environment
above. Both owners expose the same authored graph ports and use the
session's declared Links and calibration bindings.

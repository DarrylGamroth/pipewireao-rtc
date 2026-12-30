# CPU graph owners on SDK 5

This environment runs this RTC checkout with FilterGraphAlgorithms 0.14.2,
FilterGraphs 0.12.2, FilterGraphPipeWire 0.6.2, PipeWireAO 0.10.1 and
PipeWireAO_jll 5.0.2. The [CPU science environment](../science/README.md)
uses the same graph and SDK versions.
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
[filtergraph-rs 0.4.0 source](https://github.com/DarrylGamroth/filtergraph-rs/commit/d385566ab8c152c582fcb0368d34481d5065dc33)
and select the installed bundle through the deployment's `plugin.path`
binding. The RTC renders the library path and wire rate at launch.
Select the Julia owner by launching the graph with the environment
above. Both owners expose the same authored graph ports and use the
session's declared Links and calibration bindings.

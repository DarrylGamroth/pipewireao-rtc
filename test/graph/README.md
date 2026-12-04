# Released CPU graph owners

This environment runs the RTC with FilterGraphAlgorithms 0.13.9,
FilterGraphs 0.11.2, FilterGraphPipeWire 0.5.17, and the PipeWireAO 4.0.12
SDK. It uses this checkout for the RTC. The [optics test environment](../science/README.md)
uses the simulator release's FilterGraphs 0.10 compatibility range.
Keep graph owners and simulator owners in their respective environments
when they connect through PipeWire.

From the repository root, add the General and
[DarrylGamroth registries](https://github.com/DarrylGamroth/PackageRegistry),
instantiate the lock, then verify the RTC graph-owner interface.

```sh
julia --startup-file=no --project=test/graph -e 'using Pkg; Pkg.instantiate()'
julia --startup-file=no --threads=3,0 --project=test/graph test/test_graph_owner_integration.jl
```

For the native graph owner, build the FGN bundle from the
[filtergraph-rs 0.3.4 source release](https://github.com/DarrylGamroth/filtergraph-rs/releases/tag/v0.3.4)
and select the installed bundle through the deployment's `plugin.path`
binding. The RTC renders the library path and wire rate at launch.
Select the Julia owner by launching the graph with the environment
above. Both owners expose the same authored graph ports and use the
session's declared Links and calibration bindings.

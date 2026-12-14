const Loops = PipeWireAORTC.CorrectionLoops

function status_value(props, suffix)
    name = Loops.STATUS_PREFIX * suffix
    return PipeWireAO.pod_value(
        only(last(pair) for pair in props.values if first(pair) == name)
    )
end

function correction_graph()
    mktemp() do path, io
        write(
            io,
            """
  filter.graph = {
      nodes = [ {
          type = ndarray
          name = correction
          label = closed-loop-correction-f32
          config = { state_length = 2 hidden_mode_count = 1 }
      } ]
      links = []
      inputs = [ "correction:residual-error" "correction:constraint-feedback"
                 "correction:shape-to-hidden" "correction:hidden-to-shape" ]
      outputs = [ "correction:correction" "correction:controller-state" ]
  }
  """,
        )
        flush(io)
        return FilterGraphs.prepare_graph(
            path; algorithms = FilterGraphAlgorithms.algorithms()
        )
    end
end

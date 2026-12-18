# Compile file-backed admission by signature. The in-memory response below
# exercises dynamic YAML and settings calls without reading instrument assets.
precompile(Instruments.load_simulation, (String,))

function configuration_workload()
    source = """
    schema_version: 1
    id: response
    frame_period_s: 0.001
    defaults:
      profile: basic
      count: 2
      enabled: true
      frequency: 40.0
      gains: [1.0, 2.0]
      channels: [1, 2]
      labels: [left, right]
    settings_schema:
      type: object
      properties:
        profile: {type: string}
        count: {type: integer}
        enabled: {type: boolean}
        frequency: {type: number}
        gains: {type: array, items: {type: number}}
        channels: {type: array, items: {type: integer}}
        labels: {type: array, items: {type: string}}
    profiles: {basic: {nodes: [], parameters: []}}
    bindings: {drive: {kind: zeros, shape: [2], type: Float32}}
    graphs:
      production:
        schema_version: 1
        name: plant
        nodes:
          - name: response
            type: second_order_response_f32
            config:
              natural_frequency_hz: 40.0
              damping_ratio: 1.0
              sample_period_s: 0.001
              count: 2
              schema: drive.f32/1
        inputs: [{name: drive, destination: response.input, binding: drive}]
        outputs: [{name: position, source: response.output}]
    """
    path = directory = ""
    authoring = Instruments.Common.parse_yaml(collect(codeunits(source)), path)
    document = deepcopy(authoring)
    physical = Instruments.Common.parse_json(
        """{"deformable_mirrors": {}, "wavefront_sensors": {"sensor": {}}}"""
    )
    instrument = (; path, directory, document = physical)
    (; graphs, templates) =
        Instruments.expand_simulation_components!(document, physical, directory)
    Instruments.validate_simulation(document, physical, directory, graphs)
    declaration = (; path, directory, document, instrument, authoring, graphs, templates)
    configured = Instruments.settings(declaration, NamedTuple())
    graph = Instruments.graph_document(
        declaration, configured; simulation_graph = "production"
    )
    return (; declaration, configured, document = graph)
end

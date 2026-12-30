# frozen_string_literal: true

module NextGraph
  # lutaml.jsonschema — JSON Schema → JSON Schema dialect model through the
  # lutaml plugin family.
  class LutamlJsonschema < GraphProcessAction
    method_name "jsonschema"

    def call
      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError, "lutaml.jsonschema: source model has no file"
      schema = plugin.load_model(:jsonschema, path: path)
      GraphModel.new(id: result_id, kind: result_kind, content: schema,
                     path: path, provenance: provenance)
    rescue LoadError => e
      raise GraphActionError, "lutaml.jsonschema: #{e.message}"
    end

    private

    def plugin
      NextGraph::Plugins.plugin("lutaml")
    end
  end
end

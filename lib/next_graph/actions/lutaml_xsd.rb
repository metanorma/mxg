# frozen_string_literal: true

module NextGraph
  # lutaml.xsd — XML Schema → XSD schema model through the lutaml plugin
  # family.
  class LutamlXsd < GraphProcessAction
    method_name "xsd"

    def call
      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError, "lutaml.xsd: source model has no file"
      schema = plugin.load_model(:xsd, path: path)
      GraphModel.new(id: result_id, kind: result_kind, content: schema,
                     path: path, provenance: provenance)
    rescue LoadError => e
      raise GraphActionError, "lutaml.xsd: #{e.message}"
    end

    private

    def plugin
      NextGraph::Plugins.plugin("lutaml")
    end
  end
end

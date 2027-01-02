# frozen_string_literal: true

module NextGraph
  # lutaml.express — EXPRESS schema source (.exp) → schema model through
  # the lutaml plugin family.
  class LutamlExpress < GraphProcessAction
    method_name "express"

    def call
      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError, "lutaml.express: source model has no file"
      schema = plugin.load_model(:express, path: path)
      GraphModel.new(id: result_id, kind: result_kind, content: schema,
                     path: path, provenance: provenance)
    rescue LoadError => e
      raise GraphActionError, "lutaml.express: #{e.message}"
    end

    private

    def plugin
      NextGraph::Plugins.plugin("lutaml")
    end
  end
end

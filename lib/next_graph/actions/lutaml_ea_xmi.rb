# frozen_string_literal: true

module NextGraph
  # lutaml.ea-xmi — Enterprise Architect XMI export → UML model through the
  # lutaml plugin family.
  class LutamlEaXmi < GraphProcessAction
    method_name "ea-xmi"

    def call
      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError, "lutaml.ea-xmi: source model has no file"
      document = plugin.load_model(:ea_xmi, path: path)
      GraphModel.new(id: result_id, kind: result_kind, content: document,
                     path: path, provenance: provenance)
    rescue LoadError => e
      raise GraphActionError, "lutaml.ea-xmi: #{e.message}"
    end

    private

    def plugin
      NextGraph::Plugins.plugin("lutaml")
    end
  end
end

# frozen_string_literal: true

module NextGraph
  # lutaml.diagram — LutaML-UML diagram source (.lutaml) → LutaML model
  # through the lutaml plugin family.
  class LutamlDiagram < GraphProcessAction
    method_name "diagram"

    def call
      source = inputs.fetch("source")
      document = load_document(source)
      GraphModel.new(id: result_id, kind: result_kind, content: document,
                     path: source.path, provenance: provenance)
    rescue LoadError => e
      raise GraphActionError, "lutaml.diagram: #{e.message}"
    end

    private

    def plugin
      NextGraph::Plugins.plugin("lutaml")
    end

    def load_document(source)
      if source.path
        plugin.load_model(:diagram, path: source.path)
      elsif source.content
        plugin.load_model(:diagram, content: source.content.to_s)
      else
        raise GraphActionError,
              "lutaml.diagram: source model has no file or content"
      end
    end
  end
end

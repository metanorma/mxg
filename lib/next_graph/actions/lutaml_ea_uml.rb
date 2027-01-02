# frozen_string_literal: true

module NextGraph
  # lutaml.ea-uml — Enterprise Architect UML model (XMI, QEA, LUR) → UML
  # model through the lutaml plugin family.
  class LutamlEaUml < GraphProcessAction
    method_name "ea-uml"

    def call
      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError, "lutaml.ea-uml: source model has no file"
      document = plugin.load_model(:ea_uml, path: path)
      GraphModel.new(id: result_id, kind: result_kind, content: document,
                     path: path, provenance: provenance)
    rescue LoadError => e
      raise GraphActionError, "lutaml.ea-uml: #{e.message}"
    end

    private

    def plugin
      NextGraph::Plugins.plugin("lutaml")
    end
  end
end

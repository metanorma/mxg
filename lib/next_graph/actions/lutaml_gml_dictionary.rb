# frozen_string_literal: true

module NextGraph
  # lutaml.gml-dictionary — GML dictionary → GML dictionary model through
  # the lutaml plugin family.
  class LutamlGmlDictionary < GraphProcessAction
    method_name "gml-dictionary"

    def call
      source = inputs.fetch("source")
      path = source.path or
        raise GraphActionError,
              "lutaml.gml-dictionary: source model has no file"
      dictionary = plugin.load_model(:gml_dictionary, path: path)
      GraphModel.new(id: result_id, kind: result_kind, content: dictionary,
                     path: path, provenance: provenance)
    rescue LoadError => e
      raise GraphActionError, "lutaml.gml-dictionary: #{e.message}"
    end

    private

    def plugin
      NextGraph::Plugins.plugin("lutaml")
    end
  end
end

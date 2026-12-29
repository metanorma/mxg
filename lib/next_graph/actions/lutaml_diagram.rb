# frozen_string_literal: true

module NextGraph
  # lutaml.diagram — LutaML-UML diagram source (.lutaml) → LutaML model.
  class LutamlDiagram < GraphProcessAction
    method_name "diagram"

    def call
      require "lutaml/lml"

      source = inputs.fetch("source")
      document = parse_source(source)
      GraphModel.new(id: result_id, kind: result_kind, content: document,
                     path: source.path, provenance: provenance)
    end

    private

    def parse_source(source)
      if source.path
        ::Lutaml::Lml.parse(File.new(source.path, encoding: "UTF-8"))
      elsif source.content
        ::Lutaml::Lml.parse(source.content.to_s)
      else
        raise GraphActionError,
              "lutaml.diagram: source model has no file or content"
      end
    end
  end
end

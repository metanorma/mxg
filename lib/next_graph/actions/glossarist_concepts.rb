# frozen_string_literal: true

module NextGraph
  # glossarist.concepts — load Glossarist managed concepts from a root of
  # YAML concept files (or a single concept file) into a concept set
  # through the glossarist plugin family.
  class GlossaristConcepts < GraphProcessAction
    method_name "concepts"

    def call
      model = inputs.fetch("concepts")
      path = model.root || model.path or
        raise GraphActionError,
              "glossarist.concepts: model node has neither root nor file"
      concepts = plugin.concept_set(path)
      GraphModel.new(id: result_id, kind: result_kind, content: concepts,
                     path: model.path, root: model.root,
                     provenance: provenance)
    rescue LoadError => e
      raise GraphActionError,
            "glossarist.concepts: glossarist is not available (#{e.message})"
    end

    private

    def plugin
      NextGraph::Plugins.plugin("glossarist")
    end
  end
end

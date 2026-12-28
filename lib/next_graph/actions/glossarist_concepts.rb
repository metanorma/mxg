# frozen_string_literal: true

module NextGraph
  # glossarist.concepts — load Glossarist concepts from a root of YAML
  # concept files through the real Glossarist library.
  class GlossaristConcepts < GraphProcessAction
    method_name "concepts"

    def call
      model = inputs.fetch("concepts")
      root = model.root or raise GraphActionError, "glossarist.concepts: model node has no root"
      concepts = GlossaristModelProvider.load_concepts(root)
      GraphModel.new(id: result_id, kind: process.method.output_kind, content: concepts,
                     provenance: provenance)
    end
  end
end

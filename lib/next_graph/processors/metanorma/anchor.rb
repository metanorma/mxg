# frozen_string_literal: true

module NextGraph
  class MetanormaProcessor < Processor
    # An anchor — a referenceable anchor id in a Metanorma document: a
    # cross-reference need targets it, an anchored node (section, figure,
    # table, …) provides it. Same class on both sides.
    class Anchor < GraphReference
      def initialize(id:, namespace: nil)
        super(kind: "metanorma:anchor@1", id: id, namespace: namespace)
      end
    end
  end
end

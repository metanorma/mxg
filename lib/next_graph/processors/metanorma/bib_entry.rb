# frozen_string_literal: true

module NextGraph
  class MetanormaProcessor < Processor
    # A bibliographic entry — a referenceable bibliography entry id: a
    # citation need references it, the bibliography entry provides it. Same
    # class on both sides.
    class BibEntry < GraphReference
      def initialize(id:)
        super(kind: "metanorma:bib-entry@1", id: id)
      end
    end
  end
end

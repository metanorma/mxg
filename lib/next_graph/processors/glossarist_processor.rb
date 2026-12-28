# frozen_string_literal: true

module NextGraph
  # The glossarist processor — the Glossarist concept model: managed
  # concepts and concept sets.
  class GlossaristProcessor < Processor
    processor_name "glossarist"
    actions GlossaristConcepts
  end
end

# frozen_string_literal: true

module NextGraph
  # The provenance of a graph model — how the node was produced: the
  # processor and method of the step that produced it (with the step id),
  # the input.yml source of a data-source model, or the output that wrote
  # an artifact. Recorded, not part of the model.
  class GraphProvenance
    attr_reader :processor, :method, :step, :source, :output

    def initialize(processor: nil, method: nil, step: nil, source: nil, output: nil)
      @processor = processor
      @method = method
      @step = step
      @source = source
      @output = output
    end
  end
end

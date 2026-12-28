# frozen_string_literal: true

module NextGraph
  # The need role — a graph object references a referenceable entity (a
  # GraphReference; e.g. MetanormaProcessor::Anchor), with an optional
  # locator (e.g. a bibliography clause). The same reference class is used
  # by the provide that satisfies it.
  class InformationNodeNeed
    attr_reader :reference, :clause

    def initialize(reference:, clause: nil)
      unless reference.is_a?(GraphReference)
        raise ArgumentError, "a need references a GraphReference, got #{reference.class}: #{reference.inspect}"
      end

      @reference = reference
      @clause = clause
    end

    def kind
      @reference.kind
    end

    def label
      @reference.id
    end
  end
end

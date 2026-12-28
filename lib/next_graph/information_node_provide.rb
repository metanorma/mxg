# frozen_string_literal: true

module NextGraph
  # The provide role — a graph object anchors a referenceable entity (a
  # GraphReference; e.g. MetanormaProcessor::Anchor), with an optional
  # clause provenance. The same reference class is used by the need it
  # satisfies.
  class InformationNodeProvide
    attr_reader :reference, :clause

    def initialize(reference:, clause: nil)
      unless reference.is_a?(GraphReference)
        raise ArgumentError, "a provide anchors a GraphReference, got #{reference.class}: #{reference.inspect}"
      end

      @reference = reference
      @clause = clause
    end

    def kind
      @reference.kind
    end

    def id
      @reference.id
    end
  end
end

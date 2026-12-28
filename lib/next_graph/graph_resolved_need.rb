# frozen_string_literal: true

module NextGraph
  # A resolved need — a InformationNodeNeed satisfied by a InformationNodeProvide of the same
  # referenceable entity class (e.g. both reference the same BibEntry). The
  # need's reference class is the provide's reference class; GraphLinker
  # produces these for the needs × provides join.
  class ResolvedNeed < InformationNodeNeed
    attr_reader :need, :provide, :source_id, :target_id

    def initialize(need:, provide:, source_id:, target_id:)
      unless need.is_a?(InformationNodeNeed)
        raise ArgumentError, "resolved needs take a InformationNodeNeed, got #{need.class}: #{need.inspect}"
      end
      unless provide.is_a?(InformationNodeProvide)
        raise ArgumentError, "resolved needs take a InformationNodeProvide, got #{provide.class}: #{provide.inspect}"
      end
      unless need.reference.class == provide.reference.class
        raise ArgumentError,
              "a need and its provide must share the reference class: " \
              "#{need.reference.class} vs #{provide.reference.class}"
      end

      super(reference: need.reference, clause: need.clause)
      @need = need
      @provide = provide
      @source_id = source_id
      @target_id = target_id
    end
  end
end

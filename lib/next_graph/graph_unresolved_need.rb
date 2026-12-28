# frozen_string_literal: true

module NextGraph
  # An unresolved need — a need of a node with no matching provide in the
  # model graph: a missing cross-reference, a diagnostic.
  class GraphUnresolvedNeed
    attr_reader :need, :node_id

    def initialize(need:, node_id:)
      @need = need
      @node_id = node_id
    end

    def label
      need.label
    end
  end
end

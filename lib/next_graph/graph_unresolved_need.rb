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

    # the diagnostic model for the unresolved need
    def diagnostic
      GraphDiagnostic.warning(
        "unresolved need #{label.inspect} (#{need.kind}) in node #{node_id}",
        code: "mxg:link/unresolved-need",
        message_ref: "mxg.link.unresolved-need",
        params: { "need" => label, "kind" => need.kind, "node" => node_id },
        remediation: "provide the referenced target or declare the citation",
      )
    end
  end
end

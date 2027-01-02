# frozen_string_literal: true

module NextGraph
  # An ambiguous need — a need matched by more than one provide in the
  # model graph (for example a document-local citation anchor such as a
  # bibliography entry id repeated across documents). The linker raises
  # on ambiguity by default; the build's link phase records it instead
  # and surfaces it as a diagnostic.
  class GraphAmbiguousNeed
    attr_reader :need, :node_id, :provider_ids

    def initialize(need:, node_id:, provider_ids: [])
      @need = need
      @node_id = node_id
      @provider_ids = Array(provider_ids)
    end

    def label
      need.label
    end

    # the diagnostic model for the ambiguous need
    def diagnostic
      GraphDiagnostic.warning(
        "ambiguous need #{label.inspect} (#{need.kind}) in node #{node_id} — " \
        "#{@provider_ids.size} provides: #{@provider_ids.join(', ')}",
        code: "mxg:link/ambiguous-need",
        message_ref: "mxg.link.ambiguous-need",
        params: {
          "need" => label, "kind" => need.kind, "node" => node_id,
          "providers" => @provider_ids
        },
        remediation: "disambiguate the referenced target (scope the anchor to " \
                     "one document or qualify the reference)",
      )
    end
  end

  # The resolution — the result of the needs × provides join over the
  # model graph: the resolved needs (ResolvedNeed: a InformationNodeNeed satisfied by
  # a InformationNodeProvide), the unresolved needs (GraphUnresolvedNeed) and
  # the ambiguous needs (GraphAmbiguousNeed) — the diagnostics.
  class GraphResolution
    attr_reader :resolved, :unresolved, :ambiguous

    def initialize(resolved: [], unresolved: [], ambiguous: [])
      @resolved = resolved
      @unresolved = unresolved
      @ambiguous = ambiguous
    end

    def resolved?
      @unresolved.empty? && @ambiguous.empty?
    end

    # the unresolved and ambiguous needs as typed diagnostics
    def diagnostics
      @unresolved.map(&:diagnostic) + @ambiguous.map(&:diagnostic)
    end

    # the unresolved needs per need kind (a GraphRecord of kind → count)
    def unresolved_counts
      counts = []
      (@unresolved + @ambiguous).each do |item|
        pair = counts.find { |kind, _| kind == item.need.kind }
        pair ? pair[1] += 1 : counts << [item.need.kind, 1]
      end
      GraphRecord.new(counts)
    end
  end
end

# frozen_string_literal: true

module NextGraph
  # The resolution — the result of the needs × provides join over the
  # model graph: the resolved needs (ResolvedNeed: a InformationNodeNeed satisfied by
  # a InformationNodeProvide) and the unresolved needs (GraphUnresolvedNeed) — the
  # diagnostics.
  class GraphResolution
    attr_reader :resolved, :unresolved

    def initialize(resolved: [], unresolved: [])
      @resolved = resolved
      @unresolved = unresolved
    end

    def resolved?
      @unresolved.empty?
    end

    # the unresolved needs as typed diagnostics
    def diagnostics
      @unresolved.map(&:diagnostic)
    end

    # the unresolved needs per need kind (a GraphRecord of kind → count)
    def unresolved_counts
      counts = []
      @unresolved.each do |item|
        pair = counts.find { |kind, _| kind == item.need.kind }
        pair ? pair[1] += 1 : counts << [item.need.kind, 1]
      end
      GraphRecord.new(counts)
    end
  end
end

# frozen_string_literal: true

module NextGraph
  # The graph object interface — every node in the graph is a graph object
  # of the same shape: id, kind, content, attributes, children, attach_to,
  # needs, provides, provenance. needs and provides are native attributes
  # read out of the node's content, never declared: typed InformationNodeNeed /
  # InformationNodeProvide instances, never strings; provenance is a GraphProvenance.
  class GraphObject
    attr_reader :id, :kind, :content, :attributes, :children, :attach_to,
                :needs, :provides, :provenance, :origin
    attr_accessor :aliases

    def initialize(id: nil, kind: nil, content: nil, attributes: nil,
                   children: nil, attach_to: nil, needs: nil, provides: nil,
                   aliases: nil, provenance: nil, origin: nil)
      @id = id
      @kind = kind
      @content = content
      @attributes = attributes || GraphRecord.new
      @children = children || []
      @attach_to = attach_to
      @needs = []
      @provides = []
      Array(needs).each { |need| add_need(need) }
      Array(provides).each { |provide| add_provide(provide) }
      @aliases = normalize_aliases(aliases)
      @provenance = provenance
      @origin = origin
    end

    def add_need(need)
      unless need.is_a?(InformationNodeNeed)
        raise ArgumentError, "needs are InformationNodeNeed instances, got #{need.class}: #{need.inspect}"
      end

      @needs << need
    end

    def add_provide(provide)
      unless provide.is_a?(InformationNodeProvide)
        raise ArgumentError, "provides are InformationNodeProvide instances, got #{provide.class}: #{provide.inspect}"
      end

      @provides << provide
    end

    private

    def normalize_aliases(list)
      Array(list).map(&:to_s).map(&:strip).reject(&:empty?).uniq
    end
  end
end

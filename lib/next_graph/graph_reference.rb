# frozen_string_literal: true

module NextGraph
  # A referenceable thing — the shared class object on both sides of a
  # reference: a need references it, a provide anchors it. One class per
  # entity type (MetanormaProcessor::Anchor, MetanormaProcessor::BibEntry,
  # …), one kind per entity; the need/provide roles are InformationNodeNeed /
  # InformationNodeProvide wrappers around the same reference.
  class GraphReference
    attr_reader :kind, :id, :namespace

    def initialize(kind:, id:, namespace: nil)
      @kind = kind
      @id = id
      @namespace = namespace
    end

    def label
      @id
    end

    def ==(other)
      other.is_a?(self.class) && other.id == @id &&
        other.namespace == @namespace
    end
    alias eql? ==

    def hash
      [self.class, @namespace, @id].hash
    end
  end
end

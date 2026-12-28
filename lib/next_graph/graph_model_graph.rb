# frozen_string_literal: true

module NextGraph
  # The model graph — the built models seen as one graph: every node is a
  # GraphModel with its kind, content, needs, provides and provenance. The
  # semantic layer of the processing graph: the needs × provides join is
  # read off this graph (GraphLinker).
  class GraphModelGraph
    include Enumerable

    def initialize(models)
      @nodes = GraphCollection.new
      models.each { |model| add_model(model) }
    end

    def nodes
      @nodes
    end

    def each(&block)
      @nodes.each(&block)
    end

    def [](id)
      @nodes[id]
    end

    def key?(id)
      @nodes.key?(id)
    end

    def size
      @nodes.size
    end

    private

    # every model node — top-level targets and their nested child models —
    # is part of the semantic graph; duplicate ids (a child that is also a
    # built target) are indexed once
    def add_model(model)
      return if model.nil? || @nodes.key?(model.id)

      @nodes << model
      Array(model.children).each do |child|
        add_model(child) if child.is_a?(GraphObject)
      end
    end
  end
end

# frozen_string_literal: true

module NextGraph
  # The resolved DAG — the targets to build for the requested outputs, in
  # dependency order. A node per target: the target, the process that
  # produces it (nil for a data-source target — a graph root) and the
  # target names its input ports require (the edges). Iterating yields the
  # nodes after the targets they require (a topological order).
  class GraphDag
    include Enumerable

    def initialize(nodes)
      @nodes = nodes
    end

    def each(&block)
      @nodes.each(&block)
    end

    def nodes
      @nodes
    end

    def targets
      GraphCollection.new.tap do |collection|
        @nodes.each { |node| collection << node.target }
      end
    end

    def processes
      @nodes.map(&:process).compact
    end

    def order
      @nodes.map(&:id)
    end

    def node(id)
      @nodes.find { |node| node.id == id }
    end

    def key?(id)
      !node(id).nil?
    end

    def size
      @nodes.size
    end

    def empty?
      @nodes.empty?
    end
  end
end

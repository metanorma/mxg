# frozen_string_literal: true

module NextGraph
  # A node of the resolved DAG: the target, the process that produces it
  # (nil for a data-source target — a graph root), and the target names its
  # input ports require.
  class GraphDagNode
    attr_reader :target, :process, :requires

    def initialize(target, process, requires)
      @target = target
      @process = process
      @requires = requires
    end

    def id
      @target.id
    end

    def kind
      @target.kind
    end

    def source?
      @process.nil?
    end
  end
end

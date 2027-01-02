# frozen_string_literal: true

module NextGraph
  # A graph target — a model node in the workflow graph: its name (the
  # target id), its model kind, its nested child targets, and what it comes
  # from — a source GraphInput (input.yml) or the GraphProcess whose
  # `output` names it.
  class GraphTarget < GraphObject
    attr_reader :producers
    attr_accessor :input

    def initialize(id, kind = nil, children: nil, attributes: nil, aliases: nil, origin: nil)
      super(id: id, kind: kind, children: children, attributes: attributes,
            aliases: aliases, origin: origin)
      @producers = []
    end

    def add_producer(process)
      @producers << process
    end

    def producer
      @producers.first
    end

    def source?
      !@input.nil?
    end

    def produced?
      !@producers.empty?
    end
  end
end

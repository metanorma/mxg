# frozen_string_literal: true

module NextGraph
  # A graph process — a workflow step: its own id, the graph processor and
  # its method that it calls, the targets its input ports require, its
  # args, and the target its `output` names (a step is a step; an output is
  # an output).
  class GraphProcess < GraphObject
    attr_reader :processor, :method, :input, :args, :output

    def initialize(id:, processor:, method:, input: nil, args: nil, output: nil, origin: nil)
      super(id: id, origin: origin)
      @processor = processor
      @method = method
      @input = input || GraphRecord.new
      @args = args || GraphRecord.new
      @output = output
    end

    # the target names a port requires (always a list)
    def input_refs(port)
      val = @input[port]
      val.is_a?(Array) ? val : [val]
    end

    # every target name this step's input ports require
    def required_targets
      @input.values.flat_map { |v| v.is_a?(Array) ? v : [v] }
    end
  end
end

# frozen_string_literal: true

module NextGraph
  # A graph output — an artifact definition from output.yml: a process
  # instance over a graph processor method (the `files.write` engine) that
  # writes a model as an artifact at a destination. Its `id` is the artifact
  # id; `input` binds the method's declared input ports to targets; `args`
  # carries the method's args (`destination`).
  class GraphOutput < GraphObject
    attr_reader :processor, :method, :input, :args

    def initialize(id:, processor:, method:, input: nil, args: nil, origin: nil)
      super(id: id, origin: origin)
      @processor = processor
      @method = method
      @input = input || GraphRecord.new
      @args = args || GraphRecord.new
    end

    # the target names a port takes (always a list)
    def input_refs(port)
      val = @input[port]
      val.is_a?(Array) ? val : [val]
    end

    # the kind of the model an output artifact writes (the method's output
    # kind; files.write actually writes its input model's kind)
    def output_kind
      method.output_kind
    end

    def required_targets
      @input.values.flat_map { |v| v.is_a?(Array) ? v : [v] }
    end
  end
end

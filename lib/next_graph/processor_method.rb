# frozen_string_literal: true

module NextGraph
  # A method of a graph processor — the typed process: named input ports
  # with the kinds they ingest, one output port with the kind it produces,
  # and the args schema (ProcessorMethodArgument declarations).
  class ProcessorMethod
    attr_reader :processor, :name, :description, :inputs, :output, :args

    def initialize(processor:, name:, description: nil, inputs: [], output:, args: [])
      @processor = processor
      @name = name
      @description = description
      @inputs = inputs
      @output = output
      @args = args
    end

    def input_port(name)
      @inputs.find { |port| port.name == name }
    end

    # the kind of the target a step calling this method produces
    def output_kind
      @output.kinds.first
    end

    def output_kinds
      @output.kinds
    end

    # the action class that implements this method (nil when the reference
    # runner implements none)
    def action
      processor.action(@name)
    end

    # the effective args of a process: the given args with the declared
    # defaults filled in for the declared args not given
    def resolve_args(given)
      given = given || GraphRecord.new
      pairs = given.map { |name, value| [name, value] }
      @args.each do |arg|
        pairs << [arg.name, arg.default] if !given.key?(arg.name) && arg.default?
      end
      GraphRecord.new(pairs)
    end
  end
end

# frozen_string_literal: true

module NextGraph
  # The error hierarchy: a graph that cannot be loaded, validated, resolved
  # or executed raises a GraphError subclass with the reason (and the
  # GraphOrigin position when known), and a namespaced diagnostic code.
  class GraphError < StandardError
    DEFAULT_CODE = "mxg:error/general"

    attr_reader :origin, :detail, :code
    attr_accessor :diagnostics, :exit_code

    def initialize(message = nil, origin: nil, code: nil)
      @origin = origin
      @detail = message
      @code = code.to_s.empty? ? self.class.default_code : code.to_s
      @exit_code = 1
      super(positioned(message, origin))
    end

    def self.default_code
      const_defined?(:DEFAULT_CODE) ? const_get(:DEFAULT_CODE) : GraphError::DEFAULT_CODE
    end

    private

    def positioned(message, origin)
      return message unless message && origin
      return message if message.start_with?(origin.position)

      "#{origin.position}: #{message}"
    end
  end

  # a config declaration is missing or inconsistent (processor, method,
  # output port)
  class GraphConfigError < GraphError
    DEFAULT_CODE = "mxg:config/error"

    def initialize(message = nil, origin: nil, code: nil)
      super
      @exit_code = 2
    end
  end

  # the graph failed validation (kinds, ports, args, targets, cycles)
  class GraphValidationError < GraphError
    DEFAULT_CODE = "mxg:validation/error"
  end

  # a flavor package manifest or package declaration is missing or invalid
  class FlavorPackageError < GraphConfigError
    DEFAULT_CODE = "mxg:flavor/error"
  end

  # the target graph could not be resolved: unknown target or a cycle
  class GraphResolutionError < GraphError
    DEFAULT_CODE = "mxg:resolution/error"
  end

  # the executor or an action failed
  class GraphExecutionError < GraphError
    DEFAULT_CODE = "mxg:execution/error"
  end

  # a process action failed
  class GraphActionError < GraphExecutionError
    DEFAULT_CODE = "mxg:action/error"
  end
end

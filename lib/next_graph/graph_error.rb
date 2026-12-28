# frozen_string_literal: true

module NextGraph
  # The error hierarchy: a graph that cannot be loaded, validated, resolved
  # or executed raises a GraphError subclass with the reason.
  class GraphError < StandardError; end

  # a config declaration is missing or inconsistent (processor, method,
  # output port)
  class GraphConfigError < GraphError; end

  # the graph failed validation (kinds, ports, args, targets, cycles)
  class GraphValidationError < GraphError; end

  # the target graph could not be resolved: unknown target or a cycle
  class GraphResolutionError < GraphError; end

  # the executor or an action failed
  class GraphExecutionError < GraphError; end

  # a process action failed
  class GraphActionError < GraphExecutionError; end
end

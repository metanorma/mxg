# frozen_string_literal: true

module NextGraph
  # agent operations (#46) — the agent-facing, machine-readable interface
  # over the graph and the projection outputs: a typed request/response
  # protocol (lutaml-model) over the same model APIs the CLI uses:
  #   resolve  — resolve a node by address, id, alias or revision pin
  #   query    — select nodes with a typed projection Query/Predicate
  #   diff     — compare two graph snapshots by stable address + variant
  #   evaluate — evaluate a projection Definition → OutputModel summary,
  #              or a formula node with instance bindings
  #   validate — validate a graph snapshot's node families, identities,
  #              required fields and relations
  module Agent
    autoload :GraphSnapshot,       "next_graph/agent/graph_snapshot"
    autoload :NodeRecord,          "next_graph/agent/graph_snapshot"
    autoload :RelationRecord,      "next_graph/agent/graph_snapshot"
    autoload :VariantRecord,       "next_graph/agent/graph_snapshot"
    autoload :PayloadRecord,       "next_graph/agent/graph_snapshot"

    autoload :NodeView,            "next_graph/agent/node_view"
    autoload :RelationView,        "next_graph/agent/node_view"
    autoload :AncestorView,        "next_graph/agent/node_view"

    autoload :OutputModelSummary,  "next_graph/agent/output_model_summary"
    autoload :EmissionSummary,     "next_graph/agent/output_model_summary"
    autoload :RouteSummary,        "next_graph/agent/output_model_summary"
    autoload :FormulaEvaluationSummary, "next_graph/agent/output_model_summary"

    autoload :Request,             "next_graph/agent/protocol"
    autoload :Response,            "next_graph/agent/protocol"
    autoload :Change,              "next_graph/agent/protocol"
    autoload :FieldChange,         "next_graph/agent/protocol"
    autoload :DiagnosticRecord,    "next_graph/agent/protocol"

    autoload :NodeSet,             "next_graph/agent/operations"
    autoload :OperationSupport,    "next_graph/agent/operations"
    autoload :ResolveOperation,    "next_graph/agent/operations"
    autoload :QueryOperation,      "next_graph/agent/operations"
    autoload :DiffOperation,       "next_graph/agent/operations"
    autoload :EvaluateOperation,   "next_graph/agent/operations"
    autoload :ValidateOperation,   "next_graph/agent/operations"

    autoload :Loader,              "next_graph/agent/loader"

    # Run a typed Request against its embedded graph snapshot(s) and return
    # the typed Response. Unknown operations and malformed requests answer
    # with an error Response and a typed diagnostic.
    def self.execute(request)
      if request.nil?
        return error_response(nil, "request is required", "mxg:agent/invalid-request")
      end

      case request.operation.to_s
      when "resolve"
        ResolveOperation.new(request.graph)
                        .call(target: request.target, pin: request.pin)
      when "query"
        QueryOperation.new(request.graph).call(request.query)
      when "diff"
        DiffOperation.new(request.before_graph, request.after_graph).call
      when "evaluate"
        EvaluateOperation.new(request.graph).call(
          definition: request.definition,
          parameters: request.parameters || {},
          profiles: request.profiles || {},
          formula: request.formula,
          environment: request.environment,
          contract: request.contract,
        )
      when "validate"
        ValidateOperation.new(request.graph).call
      else
        error_response(
          request.operation.to_s,
          "unknown agent operation #{request.operation.inspect} " \
          "(supported: #{Request::OPERATIONS.join(', ')})",
          "mxg:agent/unknown-operation",
          remediation: "use one of #{Request::OPERATIONS.join(', ')}",
        )
      end
    end

    # an error Response carrying one typed agent diagnostic
    def self.error_response(operation, message, code, params: nil, remediation: nil)
      diagnostic = GraphDiagnostic.error(
        message, code: code, params: params, remediation: remediation,
        channel: "agent",
      )
      Response.build(
        operation: operation.to_s.empty? ? nil : operation.to_s,
        status: "error",
        diagnostics: [DiagnosticRecord.from_diagnostic(diagnostic)],
      )
    end
  end

  # a failure of an agent-facing operation (invalid graph/query/request or
  # a failed response): deterministic exit code 1 through the mxg CLI.
  class AgentError < GraphError
    DEFAULT_CODE = "mxg:agent/error"
  end
end

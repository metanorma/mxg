# frozen_string_literal: true

require "digest"
require "json"

module NextGraph
  # Agent interface over the graph (#55): the stable, typed, protocol-level
  # service API an external agent calls to drive the M4 agent operations
  # (resolve, query, diff, evaluate, validate) and the M5/M6 services
  # (SignedPackage, Federation, ConformanceRunner, Archive) over a
  # published graph.
  #
  # The protocol has three parts:
  #
  #   Request   — protocol version, request id, operation, credential and
  #               typed arguments (the same graph/query/definition/pin
  #               shapes as NextGraph::Agent)
  #   Response  — request/operation echo, protocol status (ok / error /
  #               unauthorized / forbidden / limited), the typed Result,
  #               typed DiagnosticRecords, Usage and a reproducibility
  #               Receipt (request/output SHA-256, principal, scope,
  #               determinism and the artifacts produced)
  #   Service   — authenticates the request against an AuthPolicy declared
  #               as data (principals, token digests, scopes, limits),
  #               dispatches to the operation Registry and enforces the
  #               per-principal request-size, graph-size and rate limits.
  #
  # `AgentInterface::PublishedGraph` loads a graph snapshot out of a
  # verified signed package, so an agent can run the query → evaluate →
  # validate workflow against a published, tamper-evident graph.
  #
  # JSON is rendered through GraphCanonical (sorted keys, compact, no
  # wall-clock timestamps), so the same request produces byte-identical
  # JSON when the environment is deterministic; the credential is never
  # included in receipts or rendered responses.
  module AgentInterface
    PROTOCOL_VERSION = "1"

    class Error < GraphError
      DEFAULT_CODE = "mxg:interface/error"
    end

    autoload :Request,              "next_graph/agent_interface/protocol"
    autoload :Response,             "next_graph/agent_interface/protocol"
    autoload :Receipt,              "next_graph/agent_interface/protocol"
    autoload :ArtifactReceipt,      "next_graph/agent_interface/protocol"
    autoload :Usage,                "next_graph/agent_interface/protocol"
    autoload :Capability,           "next_graph/agent_interface/protocol"
    autoload :Capabilities,         "next_graph/agent_interface/protocol"

    autoload :Result,               "next_graph/agent_interface/results"
    autoload :ConformanceSummary,   "next_graph/agent_interface/results"
    autoload :RequirementOutcome,   "next_graph/agent_interface/results"
    autoload :TestOutcome,          "next_graph/agent_interface/results"
    autoload :PackageSummary,       "next_graph/agent_interface/results"
    autoload :FederationSummary,    "next_graph/agent_interface/results"
    autoload :ArchiveSummary,       "next_graph/agent_interface/results"
    autoload :ArchiveModelSummary,  "next_graph/agent_interface/results"
    autoload :ArchiveArtifactSummary, "next_graph/agent_interface/results"
    autoload :RerenderSummary,      "next_graph/agent_interface/results"
    autoload :RenderedArtifactSummary, "next_graph/agent_interface/results"

    autoload :Limits,               "next_graph/agent_interface/auth"
    autoload :Principal,            "next_graph/agent_interface/auth"
    autoload :AuthPolicy,           "next_graph/agent_interface/auth"

    autoload :PublishedGraph,       "next_graph/agent_interface/published_graph"

    autoload :Operation,            "next_graph/agent_interface/operations"
    autoload :OperationResult,      "next_graph/agent_interface/operations"
    autoload :Registry,             "next_graph/agent_interface/operations"
    autoload :CapabilitiesOperation, "next_graph/agent_interface/operations"
    autoload :ResolveOperation,     "next_graph/agent_interface/operations"
    autoload :QueryOperation,       "next_graph/agent_interface/operations"
    autoload :DiffOperation,        "next_graph/agent_interface/operations"
    autoload :EvaluateOperation,    "next_graph/agent_interface/operations"
    autoload :ValidateOperation,    "next_graph/agent_interface/operations"
    autoload :PackageVerifyOperation, "next_graph/agent_interface/operations"
    autoload :PackageSignOperation, "next_graph/agent_interface/operations"
    autoload :FederationResolveOperation, "next_graph/agent_interface/operations"
    autoload :ArchiveVerifyOperation, "next_graph/agent_interface/operations"
    autoload :ArchiveRerenderOperation, "next_graph/agent_interface/operations"

    autoload :Context,              "next_graph/agent_interface/service"
    autoload :Service,              "next_graph/agent_interface/service"

    class << self
      # run a typed Request against a Service (the default open service
      # when none is given) and return the typed Response
      def execute(request, service: nil)
        (service || Service.new).handle(request)
      end

      # canonical deterministic JSON of a response (sorted keys, compact)
      def render(response)
        unless response.is_a?(Response)
          raise ArgumentError,
                "expected an AgentInterface::Response, got #{response.class}"
        end

        "#{GraphCanonical.json(response.to_hash)}\n"
      end

      def digest(response)
        Digest::SHA256.hexdigest(render(response))
      end

      # the request value with the credential removed: what digests and
      # size limits are computed over, so tokens never reach receipts
      def request_payload(request)
        unless request.is_a?(Request)
          raise ArgumentError,
                "expected an AgentInterface::Request, got #{request.class}"
        end

        value = GraphCanonical.value(request.to_hash)
        return {} unless value.is_a?(Hash)

        value.reject { |key, _| key == "credential" }
      end

      def request_sha256(request)
        GraphCanonical.digest(request_payload(request))
      end

      # normalize a GraphDiagnostic or Agent::DiagnosticRecord
      def diagnostic_record(diagnostic)
        return diagnostic if diagnostic.is_a?(Agent::DiagnosticRecord)

        Agent::DiagnosticRecord.from_diagnostic(diagnostic)
      end

      def error_diagnostic(message, code:, params: nil, remediation: nil)
        GraphDiagnostic.error(
          message, code: code, params: params,
          remediation: remediation, channel: "interface",
        )
      end
    end
  end
end

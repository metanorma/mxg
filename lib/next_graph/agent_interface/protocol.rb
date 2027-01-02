# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module AgentInterface
    # The typed request envelope of the agent interface: the protocol
    # version, request id, operation name, bearer credential and the typed
    # arguments for the operation (graph snapshot(s), typed projection
    # query/definition/pin, conformance kit and evidence, package/archive
    # root, federation identifier, …). The graph/query/definition/pin
    # attributes use the same shapes as the #46 NextGraph::Agent protocol.
    class Request < Lutaml::Model::Serializable
      attribute :protocol_version, :string, default: PROTOCOL_VERSION
      attribute :request_id, :string
      attribute :operation, :string
      attribute :credential, :string

      attribute :target, :string
      attribute :pin, Projection::RevisionPin
      attribute :query, Projection::Query
      attribute :definition, Projection::Definition
      attribute :parameters, :hash
      attribute :profiles, :hash
      attribute :graph, Agent::GraphSnapshot
      attribute :before_graph, Agent::GraphSnapshot
      attribute :after_graph, Agent::GraphSnapshot

      attribute :kit, ConformanceRunner::Kit
      attribute :evidence, ConformanceRunner::Evidence, collection: true,
                                                         default: -> { [] }

      attribute :root, :string
      attribute :output_dir, :string
      attribute :package_id, :string
      attribute :lineage_records, :hash, collection: true, default: -> { [] }
      attribute :signed_at, :string

      attribute :identifier, :string
      attribute :vocabulary, :string
      attribute :edition, :string

      key_value do
        map "protocol_version", to: :protocol_version
        map "request_id", to: :request_id
        map "operation", to: :operation
        map "credential", to: :credential
        map "target", to: :target
        map "pin", to: :pin
        map "query", to: :query
        map "definition", to: :definition
        map "parameters", to: :parameters
        map "profiles", to: :profiles
        map "graph", to: :graph
        map "before", to: :before_graph
        map "after", to: :after_graph
        map "kit", to: :kit
        map "evidence", to: :evidence
        map "root", to: :root
        map "output_dir", to: :output_dir
        map "package_id", to: :package_id
        map "lineage_records", to: :lineage_records
        map "signed_at", to: :signed_at
        map "identifier", to: :identifier
        map "vocabulary", to: :vocabulary
        map "edition", to: :edition
      end

      def graphs
        [graph, before_graph, after_graph].compact
      end

      def graph_nodes
        graphs.map { |snapshot| Array(snapshot.nodes).size }.max || 0
      end
    end

    # One artifact produced by an agent operation, with its checksum,
    # output location, input models and lineage digest.
    class ArtifactReceipt < Lutaml::Model::Serializable
      attribute :artifact_id, :string
      attribute :kind, :string
      attribute :checksum, :string
      attribute :output, :string
      attribute :models, :string, collection: true, default: -> { [] }
      attribute :lineage_sha256, :string
      attribute :matches, :boolean

      key_value do
        map "artifact", to: :artifact_id
        map "kind", to: :kind
        map "checksum", to: :checksum
        map "output", to: :output
        map "models", to: :models
        map "lineage_sha256", to: :lineage_sha256
        map "matches", to: :matches
      end
    end

    # The reproducibility record of one response: the operation and its
    # version, the authenticated principal and scope, whether the
    # operation is deterministic, the request and output SHA-256 digests
    # and the artifacts produced (with their checksums and lineage).
    class Receipt < Lutaml::Model::Serializable
      attribute :operation, :string
      attribute :operation_version, :string
      attribute :principal, :string
      attribute :scope, :string
      attribute :deterministic, :boolean
      attribute :request_sha256, :string
      attribute :output_sha256, :string
      attribute :artifacts, ArtifactReceipt, collection: true,
                                              default: -> { [] }

      key_value do
        map "operation", to: :operation
        map "operation_version", to: :operation_version
        map "principal", to: :principal
        map "scope", to: :scope
        map "deterministic", to: :deterministic
        map "request_sha256", to: :request_sha256
        map "output_sha256", to: :output_sha256
        map "artifacts", to: :artifacts
      end

      def reproducible?
        deterministic == true
      end
    end

    # The usage of a response: the request size and graph size, and the
    # principal's rate-limit window if a call limit applies.
    class Usage < Lutaml::Model::Serializable
      attribute :request_bytes, :integer
      attribute :graph_nodes, :integer
      attribute :calls_in_window, :integer
      attribute :calls_limit, :integer
      attribute :window_seconds, :integer
      attribute :max_nodes, :integer
      attribute :max_request_bytes, :integer

      key_value do
        map "request_bytes", to: :request_bytes
        map "graph_nodes", to: :graph_nodes
        map "calls_in_window", to: :calls_in_window
        map "calls_limit", to: :calls_limit
        map "window_seconds", to: :window_seconds
        map "max_nodes", to: :max_nodes
        map "max_request_bytes", to: :max_request_bytes
      end

      def remaining_calls
        return nil if calls_limit.nil?

        [calls_limit.to_i - calls_in_window.to_i, 0].max
      end
    end

    # One operation capability declared by the service.
    class Capability < Lutaml::Model::Serializable
      attribute :name, :string
      attribute :version, :string
      attribute :description, :string
      attribute :scope, :string
      attribute :mutating, :boolean
      attribute :deterministic, :boolean

      key_value do
        map "name", to: :name
        map "version", to: :version
        map "description", to: :description
        map "scope", to: :scope
        map "mutating", to: :mutating
        map "deterministic", to: :deterministic
      end

      def public?
        scope.to_s.empty?
      end
    end

    # The capabilities document returned by the `capabilities` operation:
    # the protocol version, service name and the operation capabilities in
    # deterministic name order.
    class Capabilities < Lutaml::Model::Serializable
      attribute :protocol_version, :string, default: PROTOCOL_VERSION
      attribute :service, :string
      attribute :operations, Capability, collection: true, default: -> { [] }

      key_value do
        map "protocol_version", to: :protocol_version
        map "service", to: :service
        map "operations", to: :operations
      end

      def operation(name)
        operations.find { |item| item.name.to_s == name.to_s }
      end

      def names
        operations.map { |item| item.name.to_s }
      end
    end

    # The typed response envelope: the protocol/request echo, the protocol
    # status (ok / error / unauthorized / forbidden / limited), the typed
    # Result, typed diagnostics, the reproducibility Receipt and the Usage
    # of the authenticated principal's limits.
    class Response < Lutaml::Model::Serializable
      STATUSES = %w[ok error unauthorized forbidden limited].freeze

      attribute :protocol_version, :string, default: PROTOCOL_VERSION
      attribute :request_id, :string
      attribute :operation, :string
      attribute :status, :string
      attribute :result, Result
      attribute :diagnostics, Agent::DiagnosticRecord, collection: true,
                                                        default: -> { [] }
      attribute :receipt, Receipt
      attribute :usage, Usage

      key_value do
        map "protocol_version", to: :protocol_version
        map "request_id", to: :request_id
        map "operation", to: :operation
        map "status", to: :status
        map "result", to: :result
        map "diagnostics", to: :diagnostics
        map "receipt", to: :receipt
        map "usage", to: :usage
      end

      def ok?
        status.to_s == "ok"
      end

      def error?
        status.to_s == "error"
      end

      def unauthorized?
        status.to_s == "unauthorized"
      end

      def forbidden?
        status.to_s == "forbidden"
      end

      def limited?
        status.to_s == "limited"
      end

      def valid?
        ok? && Array(diagnostics).none?(&:error?)
      end

      def errors
        Array(diagnostics).select(&:error?)
      end

      def warnings
        Array(diagnostics).select(&:warning?)
      end
    end
  end
end

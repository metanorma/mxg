# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Agent
    # One diagnostic of an agent response, in the same typed shape as the
    # runner's diagnostic reports (code, severity, message, params,
    # position, remediation, channel).
    class DiagnosticRecord < Lutaml::Model::Serializable
      attribute :code, :string
      attribute :severity, :string
      attribute :message, :string
      attribute :message_ref, :string
      attribute :params, :hash
      attribute :position, :string
      attribute :path, :string
      attribute :line, :integer
      attribute :section, :string
      attribute :id, :string
      attribute :channel, :string
      attribute :remediation, :string

      key_value do
        map "code", to: :code
        map "severity", to: :severity
        map "message", to: :message
        map "message_ref", to: :message_ref
        map "params", to: :params
        map "position", to: :position
        map "path", to: :path
        map "line", to: :line
        map "section", to: :section
        map "id", to: :id
        map "channel", to: :channel
        map "remediation", to: :remediation
      end

      def self.from_diagnostic(diagnostic)
        from_hash(GraphDiagnosticReport.diagnostic_report(diagnostic))
      end

      def error?
        severity.to_s == GraphDiagnostic::ERROR
      end

      def warning?
        severity.to_s == GraphDiagnostic::WARNING
      end

      def info?
        severity.to_s == GraphDiagnostic::INFO
      end
    end

    # One changed field of a node between two graph snapshots: the field
    # (kind, title, content_hash, variant.<axis>, aliases, attributes.<key>,
    # payload.<field>) and its before/after values.
    class FieldChange < Lutaml::Model::Serializable
      attribute :field, :string
      attribute :before_value, :string
      attribute :after_value, :string

      key_value do
        map "field", to: :field
        map "before", to: :before_value
        map "after", to: :after_value
      end
    end

    # One node-level difference between two graph snapshots, keyed by the
    # node's stable address and variant: added, removed or changed (with
    # the typed field changes).
    class Change < Lutaml::Model::Serializable
      TYPES = %w[added removed changed].freeze

      attribute :type, :string
      attribute :address, :string
      attribute :id, :string
      attribute :kind, :string
      attribute :variant, VariantRecord
      attribute :node, NodeView
      attribute :fields, FieldChange, collection: true, default: -> { [] }

      key_value do
        map "type", to: :type
        map "address", to: :address
        map "id", to: :id
        map "kind", to: :kind
        map "variant", to: :variant
        map "node", to: :node
        map "fields", to: :fields
      end
    end

    # The structured request of an agent operation: resolve (target or
    # revision pin), query (typed projection query), diff (before/after
    # graph snapshots), evaluate (projection definition + parameter
    # bindings + profiles over a graph snapshot, or a formula node with
    # instance bindings) or validate (a graph snapshot).
    class Request < Lutaml::Model::Serializable
      SCHEMA_VERSION = "1"
      OPERATIONS = %w[resolve query diff evaluate validate].freeze

      attribute :schema_version, :string, default: SCHEMA_VERSION
      attribute :operation, :string
      attribute :target, :string
      attribute :pin, Projection::RevisionPin
      attribute :query, Projection::Query
      attribute :definition, Projection::Definition
      attribute :parameters, :hash
      attribute :profiles, :hash
      attribute :formula, Projection::Formula::FormulaNode
      attribute :environment, :hash
      attribute :contract, Projection::Formula::EvaluationContract
      attribute :graph, GraphSnapshot
      attribute :before_graph, GraphSnapshot
      attribute :after_graph, GraphSnapshot

      key_value do
        map "schema_version", to: :schema_version
        map "operation", to: :operation
        map "target", to: :target
        map "pin", to: :pin
        map "query", to: :query
        map "definition", to: :definition
        map "parameters", to: :parameters
        map "profiles", to: :profiles
        map "formula", to: :formula
        map "environment", to: :environment
        map "contract", to: :contract
        map "graph", to: :graph
        map "before", to: :before_graph
        map "after", to: :after_graph
      end
    end

    # The structured response of an agent operation: the operation and
    # status, node views (resolve/query), typed changes (diff), the
    # OutputModel summary (evaluate), the revision pin echo and the typed
    # diagnostics. Valid? is the gate: errors fail, warnings report.
    class Response < Lutaml::Model::Serializable
      SCHEMA_VERSION = "1"

      attribute :schema_version, :string, default: SCHEMA_VERSION
      attribute :operation, :string
      attribute :status, :string
      attribute :nodes, NodeView, collection: true, default: -> { [] }
      attribute :changes, Change, collection: true, default: -> { [] }
      attribute :output_model, OutputModelSummary
      attribute :formula, FormulaEvaluationSummary
      attribute :pin, Projection::RevisionPin
      attribute :diagnostics, DiagnosticRecord, collection: true, default: -> { [] }

      key_value do
        map "schema_version", to: :schema_version
        map "operation", to: :operation
        map "status", to: :status
        map "nodes", to: :nodes
        map "changes", to: :changes
        map "output_model", to: :output_model
        map "formula", to: :formula
        map "pin", to: :pin
        map "diagnostics", to: :diagnostics
      end

      def self.build(operation:, status:, nodes: [], changes: [],
                     output_model: nil, formula: nil, pin: nil,
                     diagnostics: [])
        new(
          schema_version: SCHEMA_VERSION,
          operation: operation,
          status: status,
          nodes: nodes,
          changes: changes,
          output_model: output_model,
          formula: formula,
          pin: pin,
          diagnostics: diagnostics,
        )
      end

      def valid?
        Array(diagnostics).none?(&:error?)
      end

      def passed?(strict: false)
        valid? && (!strict || Array(diagnostics).none?(&:warning?))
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

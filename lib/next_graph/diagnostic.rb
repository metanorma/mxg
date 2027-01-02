# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # A typed diagnostic in the next-graph diagnostic model: the stable,
  # serializable record shared by the execution-profile policy, the JSON
  # sink and the Precono structured channel. The JSON serialization is the
  # lutaml-model mapping below (use #to_json / .from_json, not hand-rolled
  # hashes).
  #
  # Severity is the log severity scale: 0 fatal (abort), 1 error (artifact
  # would be invalid), 2 warning (artifact still valid), 3 info/hint.
  # Policy is one of error / warning / info / suppressed.
  class Diagnostic < Lutaml::Model::Serializable
    STAGES = %w[parse lift composition validation presentation].freeze
    POLICIES = %w[error warning info suppressed].freeze
    LEVELS = { 0 => "fatal", 1 => "error", 2 => "warning", 3 => "info" }.freeze
    LEVEL_SEVERITY = { "fatal" => 0, "error" => 1, "warning" => 2,
                       "info" => 3 }.freeze
    SEVERITY_POLICY = { 0 => "error", 1 => "error", 2 => "warning",
                        3 => "info" }.freeze

    # Where in the source a diagnostic points: file, 1-based line and
    # column. Any of them may be unknown (nil).
    class SourceSpan < Lutaml::Model::Serializable
      attribute :file, :string
      attribute :line, :integer
      attribute :column, :integer

      json do
        map "file", to: :file, render_empty: true
        map "line", to: :line
        map "column", to: :column
      end

      key_value do
        map "file", to: :file
        map "line", to: :line
        map "column", to: :column
      end
    end

    attribute :rule_id, :string
    attribute :category, :string
    attribute :stage, :string
    attribute :node_anchor, :string
    attribute :node_id, :string
    attribute :source_span, SourceSpan
    attribute :severity, :integer
    attribute :policy, :string
    attribute :message_ref, :string
    attribute :params, :hash
    attribute :channel, :string
    attribute :citation, :string
    attribute :message, :string
    attribute :remediation, :string
    attribute :context, :string
    attribute :causes, Diagnostic, collection: true

    json do
      map "rule_id", to: :rule_id, render_empty: true
      map "category", to: :category, render_empty: true
      map "stage", to: :stage, render_empty: true
      map "node_anchor", to: :node_anchor, render_empty: true
      map "node_id", to: :node_id, render_empty: true
      map "source_span", to: :source_span
      map "severity", to: :severity
      map "policy", to: :policy, render_empty: true
      map "message_ref", to: :message_ref, render_empty: true
      map "params", to: :params
      map "channel", to: :channel, render_empty: true
      map "citation", to: :citation, render_empty: true
      map "message", to: :message, render_empty: true
      map "remediation", to: :remediation, render_empty: true
      map "context", to: :context, render_empty: true
      map "causes", to: :causes, render_empty: true
    end

    key_value do
      map "rule_id", to: :rule_id
      map "category", to: :category
      map "stage", to: :stage
      map "node_anchor", to: :node_anchor
      map "node_id", to: :node_id
      map "source_span", to: :source_span
      map "severity", to: :severity
      map "policy", to: :policy
      map "message_ref", to: :message_ref
      map "params", to: :params
      map "channel", to: :channel
      map "citation", to: :citation
      map "message", to: :message
      map "remediation", to: :remediation
      map "context", to: :context
      map "causes", to: :causes
    end

    # Build a diagnostic from the taxonomy defaults for +rule_id+, with
    # explicit overrides for the position, node, message and severity.
    def self.build(rule_id, message:, source_span: nil, node_anchor: nil,
                   node_id: nil, params: nil, remediation: nil, severity: nil,
                   policy: nil, stage: nil, category: nil, channel: "mxg",
                   message_ref: nil, context: nil, causes: nil, citation: nil)
      spec = DiagnosticTaxonomy.rule(rule_id)
      effective_severity = severity || spec[:severity]
      new(
        rule_id: spec[:rule_id],
        category: category || spec[:category],
        stage: stage || spec[:stage],
        node_anchor: node_anchor,
        node_id: node_id,
        source_span: source_span,
        severity: effective_severity,
        policy: policy || spec[:policy] || SEVERITY_POLICY[effective_severity],
        message_ref: message_ref || spec[:rule_id],
        params: params,
        channel: channel,
        citation: citation,
        message: message,
        remediation: remediation,
        context: context,
        causes: Array(causes),
      )
    end

    # Convert a GraphDiagnostic (the runner's existing diagnostic record)
    # into the Lutaml diagnostic model.
    def self.from_graph(graph)
      return graph if graph.is_a?(self)

      severity = case graph.severity.to_s
                 when "error" then 1
                 when "warning" then 2
                 else 3
                 end
      origin = graph.respond_to?(:origin) ? graph.origin : nil
      span = if origin && (origin.path || origin.line)
               SourceSpan.new(file: origin.path, line: origin.line)
             end
      category = DiagnosticTaxonomy.category_for(graph.code, graph.channel)
      new(
        rule_id: graph.code.to_s,
        category: category,
        stage: DiagnosticTaxonomy.stage_for(graph.code, graph.channel),
        node_anchor: origin&.id,
        node_id: origin&.id,
        source_span: span,
        severity: severity,
        policy: SEVERITY_POLICY[severity],
        message_ref: graph.message_ref || graph.code.to_s,
        params: normalize_params(graph.params),
        channel: graph.channel.to_s,
        message: graph.message.to_s,
        remediation: graph.remediation,
        causes: [],
      )
    end

    # Convert a Metanorma::Diagnostic (when the metanorma gem is loaded)
    # into the next-graph diagnostic model. The flavor code stays as the
    # rule id and the taxonomy category maps it to validate.*.
    def self.from_metanorma(meta, category: nil, channel: "mxg")
      return nil if meta.nil?
      return meta if meta.is_a?(self)

      severity = meta.severity || policy_severity(meta.policy)
      span = meta.source_span
      new(
        rule_id: meta.rule_id.to_s,
        category: category || DiagnosticTaxonomy.category_for(meta.rule_id,
                                                             channel),
        stage: meta.stage || DiagnosticTaxonomy.stage_for(meta.rule_id, channel),
        node_anchor: meta.node_anchor,
        node_id: meta.node_id,
        source_span: span && SourceSpan.new(file: span.file, line: span.line,
                                            column: span.column),
        severity: severity,
        policy: meta.policy || SEVERITY_POLICY[severity],
        message_ref: meta.message_ref || meta.rule_id.to_s,
        channel: channel,
        citation: meta.citation,
        message: meta.message.to_s,
        remediation: meta.remediation,
        context: meta.context,
        causes: Array(meta.causes).filter_map do |cause|
          from_metanorma(cause, channel: channel)
        end,
      )
    end

    # Convert an unexpected exception into a typed internal diagnostic.
    # The exception class is the rule id, the message is made UTF-8 safe
    # and the cause chain is preserved; the backtrace goes in context
    # (never printed by the default console summary).
    def self.from_exception(error, stage: "presentation", category: nil)
      rule_id = error.class.ancestors.find { |a| a.is_a?(Class) && a.name }&.name ||
                "internal.unknown"
      causes = []
      cause = error.cause
      while cause
        causes << new(rule_id: cause.class.name || "internal.unknown",
                      category: category || "internal.exception",
                      stage: stage, severity: 0, policy: "error",
                      message_ref: cause.class.name, message: utf8(cause.message))
        cause = cause.cause
      end
      new(
        rule_id: rule_id,
        category: category || "internal.exception",
        stage: stage,
        severity: 0,
        policy: "error",
        message_ref: rule_id,
        message: utf8(error.message),
        context: utf8(Array(error.backtrace).join("\n")),
        causes: causes,
        channel: "mxg",
      )
    end

    def self.policy_severity(policy)
      case policy.to_s
      when "error" then 1
      when "warning" then 2
      else 3
      end
    end

    def self.utf8(value)
      text = value.to_s
      return text.encode(Encoding::UTF_8, invalid: :replace,
                         undef: :replace) unless [
                           Encoding::UTF_8, Encoding::BINARY
                         ].include?(text.encoding)

      text.dup.force_encoding(Encoding::UTF_8).scrub
    end

    def self.normalize_params(value)
      case value
      when nil then nil
      when GraphRecord
        value.each_with_object({}) { |(key, item), map| map[key.to_s] = normalize_params(item) }
      when Hash
        value.each_with_object({}) { |(key, item), map| map[key.to_s] = normalize_params(item) }
      when Array then value.map { |item| normalize_params(item) }
      else value
      end
    end

    def copy(**overrides)
      fields = {
        rule_id: rule_id, category: category, stage: stage,
        node_anchor: node_anchor, node_id: node_id, source_span: source_span,
        severity: severity, policy: policy, message_ref: message_ref,
        params: params, channel: channel, citation: citation,
        message: message, remediation: remediation, context: context,
        causes: causes,
      }.merge(overrides)
      self.class.new(**fields)
    end

    def level
      LEVELS.fetch(severity.to_i, "info")
    end

    def fatal?
      level == "fatal"
    end

    def error?
      policy == "error" || severity.to_i <= 1
    end

    def warning?
      policy == "warning" || severity.to_i == 2
    end

    def info?
      !error? && !warning?
    end

    def suppressed?
      policy == "suppressed"
    end

    def internal?
      category.to_s.start_with?("internal.") ||
        rule_id.to_s.start_with?("internal.")
    end

    def position
      return nil unless source_span

      parts = [source_span.file, source_span.line, source_span.column].compact
      parts.empty? ? nil : parts.join(":")
    end

    def to_s
      where = position ? "#{position}: " : ""
      "#{level}: #{where}#{message}"
    end
  end
end

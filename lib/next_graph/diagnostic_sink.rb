# frozen_string_literal: true

require "json"
require "precono"
require "lutaml/model"

module NextGraph
  # The machine-readable diagnostics report (JSON sink): an envelope with
  # the active profile, exit code, summary and the full Diagnostic records
  # (including suppressed/audited ones). Serialization is the lutaml-model
  # mapping below.
  class DiagnosticReport < Lutaml::Model::Serializable
    attribute :schema_version, :string
    attribute :profile, :string
    attribute :exit_code, :integer
    attribute :summary, :hash
    attribute :diagnostics, Diagnostic, collection: true

    json do
      map "schema_version", to: :schema_version, render_empty: true
      map "profile", to: :profile, render_empty: true
      map "exit_code", to: :exit_code
      map "summary", to: :summary
      map "diagnostics", to: :diagnostics, render_empty: true
    end

    key_value do
      map "schema_version", to: :schema_version
      map "profile", to: :profile
      map "exit_code", to: :exit_code
      map "summary", to: :summary
      map "diagnostics", to: :diagnostics
    end

    def self.from_evaluation(evaluation)
      new(
        schema_version: NextGraph::SCHEMA_VERSION,
        profile: evaluation.profile.name,
        exit_code: evaluation.exit_code,
        summary: evaluation.summary,
        diagnostics: evaluation.diagnostics,
      )
    end
  end

  # The structured and console diagnostic sinks.
  module DiagnosticSink
    module_function

    def json_report(evaluation)
      DiagnosticReport.from_evaluation(evaluation).to_json
    end

    def json_hash(evaluation)
      JSON.parse(DiagnosticReport.from_evaluation(evaluation).to_json)
    end

    # One Precono::Diagnostic per Diagnostic, carrying the full Diagnostic
    # fields both in metadata and as top-level extension fields.
    def precono_diagnostics(evaluation)
      evaluation.diagnostics.map { |diagnostic| precono_diagnostic(diagnostic) }
    end

    def precono_jsonl(evaluation)
      precono_diagnostics(evaluation).map(&:to_json).join("\n") +
        (evaluation.diagnostics.empty? ? "" : "\n")
    end

    def precono_diagnostic(diagnostic)
      fields = {
        "rule_id" => diagnostic.rule_id,
        "category" => diagnostic.category,
        "severity" => diagnostic.severity,
        "level" => diagnostic.level,
        "policy" => diagnostic.policy,
        "stage" => diagnostic.stage,
        "source_span" => span_hash(diagnostic.source_span),
        "node_anchor" => diagnostic.node_anchor,
        "node_id" => diagnostic.node_id,
        "message" => diagnostic.message,
        "message_ref" => diagnostic.message_ref,
        "remediation" => diagnostic.remediation,
        "causes" => diagnostic.causes.map { |cause| precono_fields(cause) },
        "params" => Diagnostic.normalize_params(diagnostic.params),
      }
      Precono::Diagnostic.new(
        code: precono_code(diagnostic),
        severity: precono_severity(diagnostic),
        message: Diagnostic.utf8(diagnostic.message.to_s.empty? ? diagnostic.rule_id : diagnostic.message),
        source: "mxg",
        status: diagnostic.suppressed? ? "suppressed" : nil,
        location: precono_location(diagnostic),
        notes: diagnostic.remediation.to_s.empty? ? nil : [Diagnostic.utf8(diagnostic.remediation)],
        related: precono_related(diagnostic),
        metadata: {
          "mxg.rule_id" => diagnostic.rule_id,
          "mxg.category" => diagnostic.category,
          "mxg.policy" => diagnostic.policy,
          "mxg.stage" => diagnostic.stage,
          "mxg.level" => diagnostic.level,
        }.compact,
        unmapped: fields,
      )
    end

    def precono_fields(diagnostic)
      {
        "rule_id" => diagnostic.rule_id,
        "category" => diagnostic.category,
        "severity" => diagnostic.severity,
        "policy" => diagnostic.policy,
        "stage" => diagnostic.stage,
        "source_span" => span_hash(diagnostic.source_span),
        "node_anchor" => diagnostic.node_anchor,
        "node_id" => diagnostic.node_id,
        "message" => diagnostic.message,
        "remediation" => diagnostic.remediation,
        "causes" => diagnostic.causes.map { |cause| precono_fields(cause) },
      }
    end

    def span_hash(span)
      return nil unless span

      { "file" => span.file, "line" => span.line, "column" => span.column }
    end

    def precono_code(diagnostic)
      code = diagnostic.rule_id.to_s.upcase.gsub(/[^A-Z0-9]+/, "_")
                  .gsub(/\A_+|_+\z/, "")
      code = "UNKNOWN" if code.empty? || code.match?(/\A[0-9]/)
      code.start_with?("MXG_") ? code : "MXG_#{code}"
    end

    def precono_severity(diagnostic)
      return "hint" if diagnostic.suppressed?

      case diagnostic.level
      when "fatal", "error" then "error"
      when "warning" then "warning"
      else "info"
      end
    end

    def precono_location(diagnostic)
      span = diagnostic.source_span
      attrs = {}
      if span&.file
        attrs[:artifact] = Diagnostic.utf8(span.file)
      end
      if span && (span.line || span.column)
        line = span.line if span.line.to_i.positive?
        column = span.column if span.column.to_i.positive?
        point = Precono::Position.new(line: line, column: column)
        attrs[:range] = Precono::Range.new(start: point, end: point)
      end
      node = [diagnostic.node_anchor, diagnostic.node_id]
             .map { |value| value.to_s }
             .find { |value| !value.empty? }
      if node
        attrs[:pointer] = Diagnostic.utf8(node)
        attrs[:pointer_scheme] = "element-id"
      end
      attrs.empty? ? nil : Precono::Location.new(**attrs)
    end

    def precono_related(diagnostic)
      causes = Array(diagnostic.causes)
      return nil if causes.empty?

      causes.map do |cause|
        Precono::RelatedDiagnostic.new(
          code: precono_code(cause),
          message: Diagnostic.utf8(cause.message.to_s),
          location: precono_location(cause),
        )
      end
    end

    # Console rendering: release/preview profiles default to a concise
    # summary grouped by level and rule id; verbose profiles print every
    # diagnostic in full; quiet drops console output.
    def console(evaluation)
      mode = evaluation.profile.console.to_s
      return "" if mode == "quiet"

      lines = []
      if mode == "full"
        evaluation.diagnostics.each { |diagnostic| lines << diagnostic_line(diagnostic) }
      else
        lines.concat(summary_lines(evaluation))
      end
      lines << final_summary_line(evaluation)
      lines.join("\n")
    end

    def diagnostic_line(diagnostic)
      where = diagnostic.position
      location = where ? "#{where}: " : ""
      node = diagnostic.node_anchor || diagnostic.node_id
      node_part = node.to_s.empty? ? "" : " (ID #{node})"
      remediation = diagnostic.remediation.to_s.empty? ? "" : " -- #{diagnostic.remediation}"
      "#{diagnostic.level}: #{location}#{diagnostic.message}#{node_part} " \
        "[#{diagnostic.rule_id}]#{remediation}"
    end

    def summary_lines(evaluation)
      groups = evaluation.diagnostics.group_by do |diagnostic|
        [level_rank(diagnostic.level), diagnostic.rule_id.to_s]
      end
      groups.sort_by { |(rank, rule_id), _| [rank, rule_id] }.map do |(_, rule_id), items|
        sample = items.first
        level = sample.policy == "suppressed" ? "suppressed" : sample.level
        count = items.size
        suffix = count > 1 ? " (x#{count})" : ""
        "#{level}: #{sample.message} [#{rule_id}]#{suffix}"
      end
    end

    def final_summary_line(evaluation)
      counts = evaluation.counts
      "diagnostics: #{counts['error']} error(s), #{counts['warning']} warning(s), " \
        "#{counts['info']} info, #{counts['suppressed']} suppressed " \
        "(profile #{evaluation.profile.name}, exit #{evaluation.exit_code})"
    end

    def level_rank(level)
      %w[fatal error warning info].index(level.to_s) || 9
    end
  end
end

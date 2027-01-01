# frozen_string_literal: true

module NextGraph
  # SVG quality scanning over the eikogram-svg conformance profiles
  # (metanorma/mxg#109, Suma SvgQuality parity): a per-file Report (error
  # count, quality tier/score and severity breakdown) and a BatchReport
  # sorted/filtered by error count or quality, with terminal, JSON and YAML
  # formatters.
  module SvgQuality
    autoload :Report,      "next_graph/svg_quality/report"
    autoload :BatchReport, "next_graph/svg_quality/batch_report"
    autoload :Scanner,     "next_graph/svg_quality/scanner"
    autoload :Formatters,  "next_graph/svg_quality/formatters"

    # Error-count tiers used by the reports and the terminal output.
    module QualityTiers
      CRITICAL = { name: :critical, min_errors: 200 }.freeze
      HIGH = { name: :high, min_errors: 100 }.freeze
      MEDIUM = { name: :medium, min_errors: 50 }.freeze
      LOW = { name: :low, min_errors: 20 }.freeze
      MINOR = { name: :minor, min_errors: 0 }.freeze

      ALL = [CRITICAL, HIGH, MEDIUM, LOW, MINOR].freeze

      def self.for_error_count(count)
        ALL.find { |tier| count >= tier[:min_errors] } || MINOR
      end
    end
  end
end

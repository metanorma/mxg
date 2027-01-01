# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module SvgQuality
    # One SVG file's quality report: the eikogram-svg conformance outcome as
    # a lutaml-model record (valid, error count, score, tier and severity
    # breakdown), with the raw validation errors available for detail
    # printing.
    class Report < Lutaml::Model::Serializable
      attribute :file_path, :string
      attribute :valid, :boolean
      attribute :error_count, :integer
      attribute :quality_score, :integer
      attribute :quality_tier, :string
      attribute :errors_by_severity, :hash

      key_value do
        map "file_path", to: :file_path
        map "valid", to: :valid
        map "error_count", to: :error_count
        map "quality_score", to: :quality_score
        map "quality_tier", to: :quality_tier
        map "errors_by_severity", to: :errors_by_severity
      end

      # The raw validation errors, attached after construction (not part of
      # the serialized record).
      attr_reader :validation_errors

      def self.from_result(file_path, validation_result)
        errors = Array(validation_result&.errors)
        count = validation_result&.error_count || 0
        new(
          file_path: file_path.to_s,
          valid: validation_result&.valid? || false,
          error_count: count,
          quality_score: score_for(count),
          quality_tier: QualityTiers.for_error_count(count)[:name].to_s,
          errors_by_severity: severity_breakdown(errors),
        ).attach_errors(errors)
      end

      def attach_errors(errors)
        @validation_errors = Array(errors)
        self
      end

      def self.score_for(error_count)
        return 100 if error_count.zero?
        return 0 if error_count >= 200

        [100 - (error_count * 0.5), 0].max.round
      end

      def self.severity_breakdown(errors)
        {
          "critical" => errors.count { |e| e.requirement_id.to_s.match?(/critical/i) },
          "high" => errors.count { |e| e.requirement_id.to_s.match?(/high/i) },
          "medium" => errors.count { |e| e.requirement_id.to_s.match?(/medium/i) },
          "low" => errors.count { |e| e.requirement_id.to_s.match?(/low/i) },
        }
      end

      def valid?
        valid == true
      end

      def quality_tier_symbol
        quality_tier.to_sym
      end
    end
  end
end

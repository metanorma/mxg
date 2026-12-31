# frozen_string_literal: true

require "json"

module NextGraph
  module SvgQuality
    # The aggregate of many SVG quality reports: counts, averages, quality
    # distribution, sorting/filtering and serialization in JSON/YAML.
    class BatchReport
      attr_reader :reports

      def initialize(reports)
        @reports = Array(reports)
      end

      def total_files
        @reports.size
      end

      def successful
        @reports.count(&:valid?)
      end

      def failed
        total_files - successful
      end

      def avg_quality_score
        return 0 if @reports.empty?

        @reports.sum(&:quality_score).to_f / total_files
      end

      def total_errors
        @reports.sum(&:error_count)
      end

      def avg_error_count
        return 0 if @reports.empty?

        total_errors.to_f / total_files
      end

      def quality_distribution
        dist = Hash.new(0)
        @reports.each { |r| dist[r.quality_tier.to_s] += 1 }
        dist
      end

      def sort_by_quality
        self.class.new(@reports.sort_by(&:quality_score))
      end

      def sort_by_errors
        self.class.new(@reports.sort_by { |r| -r.error_count })
      end

      def limit(count)
        return self if count.nil?

        self.class.new(@reports.first(count))
      end

      def filter_by_min_errors(min)
        return self if min.nil?

        self.class.new(@reports.select { |r| r.error_count >= min })
      end

      # The report records as plain JSON values, through the Report model's
      # own lutaml serialization.
      def records
        @reports.map { |report| JSON.parse(report.to_json) }
      end
    end
  end
end

# frozen_string_literal: true

module NextGraph
  module SvgQuality
    module Formatters
      # Human-readable output: summary totals, the quality-tier distribution,
      # the per-format (file extension) error census and the per-file rows
      # ordered by error count or quality score.
      class TerminalFormatter
        def initialize(batch_report, output: nil, sort: :errors)
          @batch_report = batch_report
          @output = output
          @sort = sort.to_sym
        end

        def format
          write_output(sections.join("\n"))
        end

        private

        attr_reader :batch_report

        def sections
          [
            "SVG Quality Report",
            "",
            summary_section,
            "",
            distribution_section,
            "",
            format_section,
            "",
            files_section,
          ]
        end

        def summary_section
          [
            "Files: #{batch_report.total_files} " \
            "(valid #{batch_report.successful}, failed #{batch_report.failed})",
            Kernel.format("Total errors: %d (avg %.1f)",
                          batch_report.total_errors, batch_report.avg_error_count),
            Kernel.format("Average quality score: %.1f",
                          batch_report.avg_quality_score),
          ]
        end

        def distribution_section
          dist = batch_report.quality_distribution
          counts = QualityTiers::ALL.reverse.map do |tier|
            "#{tier[:name]}: #{dist[tier[:name].to_s] || 0}"
          end
          ["Quality distribution: #{counts.join(', ')}"]
        end

        def format_section
          by_format = batch_report.reports.group_by do |report|
            File.extname(report.file_path).delete(".").downcase
          end
          lines = ["By format:"]
          by_format.keys.sort.each do |ext|
            reports = by_format[ext]
            errors = reports.sum(&:error_count)
            lines << Kernel.format("  %-5s %d file(s), %d error(s)",
                                   ext.empty? ? "(none)" : ext, reports.size, errors)
          end
          lines
        end

        def files_section
          sorted = @sort == :quality ? batch_report.sort_by_quality : batch_report.sort_by_errors
          lines = ["Files (#{@sort == :quality ? 'lowest quality first' : 'most errors first'}):"]
          sorted.reports.each do |report|
            lines << Kernel.format("  %5d  %-8s %3d  %s",
                                   report.error_count, report.quality_tier,
                                   report.quality_score, report.file_path)
          end
          lines
        end

        def write_output(content)
          if @output
            File.write(@output, content)
            "Results written to #{@output}"
          else
            content
          end
        end
      end
    end
  end
end

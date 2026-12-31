# frozen_string_literal: true

module NextGraph
  module Validation
    # The PR-comment / threshold gate of `documentation-coverage.yml`, a
    # faithful port of `scripts/generate_coverage_comment.rb`: a coverage
    # report below the threshold renders the markdown comment listing the
    # files with undocumented EXPRESS elements (ignored files listed for
    # information only).
    class CoverageComment
      attr_reader :report, :max_files, :comment_style, :coverage_threshold

      def initialize(report, max_files: 20, comment_style: "detailed",
                     coverage_threshold: 100)
        @report = report
        @max_files = max_files
        @comment_style = comment_style
        @coverage_threshold = coverage_threshold.to_f
      end

      def coverage_meets_threshold?
        coverage_percentage >= coverage_threshold
      end

      def coverage_percentage
        report.overall.coverage_percentage.to_f
      end

      def generate_comment
        return nil if coverage_meets_threshold?

        comment = []
        comment << "## Express schema documentation coverage report"
        comment << ""
        comment << generate_overview_section
        comment << ""

        if comment_style != "minimal"
          non_ignored_section = generate_non_ignored_files_section
          if non_ignored_section
            comment << non_ignored_section
            comment << ""
          end

          ignored_section = generate_ignored_files_section
          if ignored_section
            comment << ignored_section
            comment << ""
          end
        end

        comment << "---"
        comment << "*This report shows files with missing documentation. Ignored files are listed for informational purposes only and do not affect the overall coverage score.*"

        comment.join("\n")
      end

      private

      def generate_overview_section
        overall = report.overall
        [
          "### Overview",
          "",
          "**Overall coverage: #{format_percentage(coverage_percentage)}%** " \
          "(#{overall.documented_entities} documented / #{overall.total_entities} total EXPRESS elements)",
          "",
          "❌ **Coverage is not 100%** - #{overall.undocumented_entities} EXPRESS elements need documentation",
        ].join("\n")
      end

      def generate_non_ignored_files_section
        non_ignored_files = files_with_issues.reject { |file| file.ignored == true }
        return nil if non_ignored_files.empty?

        section = []
        section << "### Files with missing documentation"
        section << ""
        section << "The following files contain undocumented EXPRESS elements that require attention:"
        section << ""

        files_to_show = non_ignored_files.sort_by(&:coverage).first(max_files)
        files_to_show.each { |file| section << generate_file_section(file) }

        if non_ignored_files.length > max_files
          remaining = non_ignored_files.length - max_files
          section << "*... and #{remaining} more files with undocumented EXPRESS elements.*"
          section << ""
        end

        section.join("\n")
      end

      def generate_ignored_files_section
        ignored_files = files_with_issues.select { |file| file.ignored == true }
        return nil if ignored_files.empty?

        section = []
        section << "### Ignored files coverage (informational only)"
        section << ""
        section << "**Note: The coverage of these files is not critical and does not affect the overall scoring.**"
        section << ""
        section << "The following ignored files have missing documentation:"
        section << ""

        files_to_show = ignored_files.sort_by(&:coverage).first(max_files)
        files_to_show.each do |file|
          section << generate_file_section(file, ignored: true)
        end

        if ignored_files.length > max_files
          remaining = ignored_files.length - max_files
          section << "*... and #{remaining} more ignored files with undocumented EXPRESS elements.*"
          section << ""
        end

        section.join("\n")
      end

      def generate_file_section(file, ignored: false)
        coverage_pct = format_percentage(file.coverage)
        ignored_suffix = ignored ? " - *ignored*" : ""

        section = []
        section << "#### #{file.file} (#{coverage_pct}% coverage)#{ignored_suffix}"
        section << ""
        section << "**#{file.undocumented.length} undocumented EXPRESS elements:**"
        section << ""

        grouped_elements = file.undocumented.group_by(&:name)
        grouped_elements.each do |name, elements|
          if elements.length > 1
            section << "- **#{elements.first.type}** `#{name}` (appears #{elements.length} times)"
          else
            section << "- **#{elements.first.type}** `#{name}`"
          end
        end

        section << ""
        section.join("\n")
      end

      def files_with_issues
        @files_with_issues ||= Array(report.files).select do |file|
          file.undocumented && file.undocumented.length.positive?
        end
      end

      def format_percentage(percentage)
        "%.2f" % percentage
      end
    end
  end
end

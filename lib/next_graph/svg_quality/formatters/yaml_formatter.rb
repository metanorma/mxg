# frozen_string_literal: true

require "psych"

module NextGraph
  module SvgQuality
    module Formatters
      # YAML output formatter.
      class YamlFormatter
        def initialize(batch_report, output: nil)
          @batch_report = batch_report
          @output = output
        end

        def format
          write_output(Psych.dump(@batch_report.records))
        end

        private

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

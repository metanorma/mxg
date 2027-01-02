# frozen_string_literal: true

module NextGraph
  module TsBindings
    # The outcome of comparing the Ruby and TypeScript contract results: the
    # canonical equality flag, both checksums and the reports for diagnosis.
    class ParityResult
      attr_reader :ruby_result, :typescript_result

      def initialize(ruby_result:, typescript_result:)
        @ruby_result = ruby_result
        @typescript_result = typescript_result
      end

      def ruby_report
        @ruby_result.report
      end

      def typescript_report
        @typescript_result
      end

      def ruby_checksum
        ruby_report["checksum"]
      end

      def typescript_checksum
        typescript_report["checksum"]
      end

      def ruby_serialized_checksum
        ruby_report.dig("serialized", "checksum")
      end

      def typescript_serialized_checksum
        typescript_report.dig("serialized", "checksum")
      end

      def match?
        GraphCanonical.json(ruby_report) ==
          GraphCanonical.json(typescript_report)
      end

      def mismatch_message
        "projection contract mismatch: ruby checksum #{ruby_checksum.inspect}, " \
          "typescript checksum #{typescript_checksum.inspect}"
      end

      def report
        {
          "match" => match?,
          "ruby_checksum" => ruby_checksum,
          "typescript_checksum" => typescript_checksum,
          "ruby_serialized_checksum" => ruby_serialized_checksum,
          "typescript_serialized_checksum" => typescript_serialized_checksum,
          "ruby_diagnostics" => ruby_report["diagnostics"],
          "typescript_diagnostics" => typescript_report["diagnostics"],
        }
      end
    end
  end
end

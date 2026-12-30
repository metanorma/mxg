# frozen_string_literal: true

module NextGraph
  class ProjectionContract
    # The Ruby side of the portable projection contract result: the
    # OutputModel report, its canonical checksum and the diagnostics, shaped
    # identically to the TypeScript runtime's result so the parity harness can
    # compare them byte for byte.
    class Result
      SCHEMA_VERSION = "1"

      attr_reader :output_model, :checksum, :diagnostics, :serialized

      def initialize(output_model:, checksum:, diagnostics: [],
                     serialized: nil)
        @output_model = output_model
        @checksum = checksum
        @diagnostics = Array(diagnostics)
        @serialized = serialized
      end

      def valid?
        @diagnostics.none?(&:error?)
      end

      def diagnostic_entries
        @diagnostics.map do |diagnostic|
          { "code" => diagnostic.code, "severity" => diagnostic.severity }
        end
      end

      def report
        {
          "schema_version" => SCHEMA_VERSION,
          "output_model" => @output_model,
          "checksum" => @checksum,
          "diagnostics" => diagnostic_entries,
          "serialized" => @serialized,
        }.compact
      end

      def canonical_json
        GraphCanonical.json(report)
      end

      def checksum_matches?(other_checksum)
        @checksum.to_s == other_checksum.to_s
      end
    end
  end
end

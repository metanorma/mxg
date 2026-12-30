# frozen_string_literal: true

module NextGraph
  class PackageRegistry
    # The result of verifying a registry package: the expected and observed
    # payload checksums, typed diagnostics and the signed package
    # verification (when a trust policy was supplied).
    class Verification
      attr_reader :entry, :root, :expected_checksum, :actual_checksum,
                  :diagnostics, :signature_verification

      def initialize(entry:, root:, expected_checksum:, actual_checksum:,
                     diagnostics: [], signature_verification: nil)
        @entry = entry
        @root = root
        @expected_checksum = expected_checksum
        @actual_checksum = actual_checksum
        @diagnostics = Array(diagnostics)
        @signature_verification = signature_verification
      end

      def id
        entry.id.to_s
      end

      def version
        entry.version.to_s
      end

      def valid?
        @diagnostics.none?(&:error?)
      end

      def failed?
        !valid?
      end

      def errors
        @diagnostics.select(&:error?)
      end

      def checksum_verified?
        !@actual_checksum.nil? && @actual_checksum.to_s == @expected_checksum.to_s
      end

      def signed?
        entry.signed == true
      end

      def signature_verified?
        @signature_verification&.valid? == true
      end

      def diagnostic_entries
        @diagnostics.map do |diagnostic|
          {
            "code" => diagnostic.code,
            "severity" => diagnostic.severity,
            "message" => diagnostic.message,
          }
        end
      end

      def report
        {
          "id" => id,
          "version" => version,
          "valid" => valid?,
          "expected_checksum" => expected_checksum,
          "actual_checksum" => actual_checksum,
          "checksum_verified" => checksum_verified?,
          "signed" => signed?,
          "signature_verified" => signature_verification.nil? ? nil : signature_verified?,
          "diagnostics" => diagnostic_entries,
        }.compact
      end
    end
  end
end

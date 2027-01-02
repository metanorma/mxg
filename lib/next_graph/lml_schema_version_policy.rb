# frozen_string_literal: true

require "psych"

module NextGraph
  # The schema_version compatibility policy for the generated schemas (#33):
  # every generated document carries its schema_version, supported versions
  # and compatibility policy (exact match), and an incompatible or missing
  # schema_version produces a positioned GraphDiagnostic with the document,
  # the supplied and supported versions, remediation and its origin.
  class LmlSchemaVersionPolicy
    class << self
      def policies
        LmlSchema.version_policies
      end

      def policy_for(document)
        policies.fetch(document.to_s) do
          raise ArgumentError, "unknown schema document #{document.inspect}"
        end
      end

      def supported_versions(document)
        policy_for(document).fetch("supported_versions")
      end

      # The diagnostics for a parsed document (a Hash with string or symbol
      # keys). When the YAML text is supplied, the diagnostic carries the
      # line and origin of the schema_version key; otherwise line 1 of path.
      def diagnostics(document, data, path:, text: nil)
        policy = policy_for(document)
        supported = policy.fetch("supported_versions")
        compatibility = policy.fetch("compatibility")
        migration = policy.fetch("migration")
        version = fetch_version(data)
        line = schema_version_line(text)
        origin = GraphOrigin.new(
          path: path, line: line || 1, section: document.to_s,
          id: fetch_id(data),
        )

        if version.nil?
          return [
            GraphDiagnostic.error(
              "missing required key \"schema_version\" in #{document}",
              origin: origin,
              code: "mxg:schema/missing-version",
              remediation: "add schema_version: #{supported.first.inspect}",
              params: {
                "document" => document.to_s,
                "supported" => supported,
                "compatibility" => compatibility,
                "migration" => migration,
              },
            ),
          ]
        end

        return [] if supported.include?(version.to_s)

        [
          GraphDiagnostic.error(
            "unsupported schema_version #{version.inspect} for #{document} " \
            "(this build supports #{supported.map(&:inspect).join(', ')}; " \
            "compatibility policy: #{compatibility})",
            origin: origin,
            code: "mxg:schema/unsupported-version",
            remediation: "set schema_version to #{supported.first.inspect} or migrate the document",
            params: {
              "document" => document.to_s,
              "schema_version" => version.to_s,
              "supported" => supported,
              "compatibility" => compatibility,
              "migration" => migration,
            },
          ),
        ]
      end

      private

      def fetch_version(data)
        return nil unless data.is_a?(Hash)

        if data.key?("schema_version")
          data["schema_version"]
        elsif data.key?(:schema_version)
          data[:schema_version]
        end
      end

      def fetch_id(data)
        return nil unless data.is_a?(Hash)

        data["id"] || data[:id]
      end

      # The line of the root schema_version key in the YAML text (1-based),
      # or nil when the text has no parseable mapping or no such key.
      def schema_version_line(text)
        return nil if text.nil? || text.to_s.empty?

        root = Psych.parse(text.to_s)&.root
        return nil unless root.is_a?(Psych::Nodes::Mapping)

        root.children.each_slice(2) do |key, _value|
          next unless key.is_a?(Psych::Nodes::Scalar)
          next unless key.value.to_s == "schema_version"

          return key.start_line + 1
        end
        nil
      rescue Psych::SyntaxError
        nil
      end
    end
  end
end

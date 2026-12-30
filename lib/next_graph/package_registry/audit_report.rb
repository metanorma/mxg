# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  class PackageRegistry
    # The registry audit report: every published package version with its
    # verification outcome and lifecycle flags, plus the summary counts.
    class AuditReport < Lutaml::Model::Serializable
      attribute :schema_version, :string, default: PackageRegistry::SCHEMA_VERSION
      attribute :packages, AuditEntry, collection: true, default: -> { [] }

      key_value do
        map "schema_version", to: :schema_version
        map "packages", to: :packages
      end

      def verified?
        failures.empty?
      end

      def failures
        Array(packages).reject(&:verified?)
      end

      def summary
        entries = Array(packages)
        {
          "total" => entries.size,
          "verified" => entries.count(&:verified?),
          "failed" => failures.size,
          "signed" => entries.count { |entry| entry.signed == true },
          "deprecated" => entries.count { |entry| entry.deprecated == true },
          "prerelease" => entries.count { |entry| entry.prerelease == true },
        }
      end

      def report
        {
          "schema_version" => schema_version,
          "summary" => summary,
          "packages" => Array(packages).map(&:report),
        }
      end
    end
  end
end

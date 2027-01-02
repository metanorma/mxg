# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  class PackageRegistry
    # One package row of the registry audit report: its lifecycle flags, the
    # checksum verification outcome, the signature outcome (when a trust
    # policy was supplied) and the issue codes.
    class AuditEntry < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :version, :string
      attribute :kind, :string
      attribute :lifecycle, :string
      attribute :prerelease, :boolean
      attribute :deprecated, :boolean
      attribute :checksum, :string
      attribute :verified, :boolean
      attribute :signed, :boolean
      attribute :signature_verified, :boolean
      attribute :issues, :string, collection: true, default: -> { [] }

      key_value do
        map "id", to: :id
        map "version", to: :version
        map "kind", to: :kind
        map "lifecycle", to: :lifecycle
        map "prerelease", to: :prerelease
        map "deprecated", to: :deprecated
        map "checksum", to: :checksum
        map "verified", to: :verified
        map "signed", to: :signed
        map "signature_verified", to: :signature_verified
        map "issues", to: :issues
      end

      def verified?
        verified == true
      end

      def report
        {
          "id" => id,
          "version" => version,
          "kind" => kind,
          "lifecycle" => lifecycle,
          "prerelease" => prerelease == true,
          "deprecated" => deprecated == true,
          "checksum" => checksum,
          "verified" => verified == true,
          "signed" => signed == true,
          "signature_verified" => signature_verified,
          "issues" => Array(issues),
        }.compact
      end
    end
  end
end

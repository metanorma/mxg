# frozen_string_literal: true

module NextGraph
  class PackageRegistry
    # A resolved package: the registry entry, its local payload root and the
    # parsed package manifest (FlavorPackage) when the package carries one.
    class ResolvedPackage
      attr_reader :entry, :root, :manifest

      def initialize(entry:, root:, manifest: nil)
        @entry = entry
        @root = root
        @manifest = manifest
      end

      def id
        entry.id.to_s
      end

      def version
        entry.version.to_s
      end

      def checksum
        entry.checksum.to_s
      end

      def manifest_checksum
        entry.manifest_checksum
      end

      def kind
        entry.kind.to_s
      end

      def lifecycle
        entry.lifecycle.to_s
      end

      def path
        entry.path.to_s
      end

      def signed?
        entry.signed == true
      end

      def prerelease?
        entry.prerelease?
      end

      def deprecated?
        entry.deprecated?
      end

      def report
        {
          "id" => id,
          "version" => version,
          "kind" => kind,
          "lifecycle" => lifecycle,
          "checksum" => checksum,
          "manifest_checksum" => manifest_checksum,
          "signed" => signed?,
          "path" => path,
          "root" => root,
        }.compact
      end
    end
  end
end

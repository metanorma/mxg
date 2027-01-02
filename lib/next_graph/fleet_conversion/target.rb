# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module FleetConversion
    # One fleet conversion target: a flavor or taste source mapped to its
    # package identity (package id, name, version, authors, license,
    # lifecycle, capabilities, provenance), the mn-samples repositories and
    # MXG config files that exercise it.
    class Target < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :kind, :string
      attribute :package_id, :string
      attribute :gem, :string
      attribute :name, :string
      attribute :version, :string
      attribute :authors, :string, collection: true, default: -> { [] }
      attribute :license, :string
      attribute :lifecycle, :string
      attribute :capabilities, :string, collection: true, default: -> { [] }
      attribute :base_flavor, :string
      attribute :source, :string
      attribute :source_kind, :string
      attribute :legacy_source, :string
      attribute :manifest_present, :boolean
      attribute :manifest_path, :string
      attribute :manifest_error, :string
      attribute :declarations, FlavorDeclarations
      attribute :provenance, FlavorProvenance
      attribute :samples, SampleMapping, collection: true, default: -> { [] }

      key_value do
        map "id", to: :id
        map "kind", to: :kind
        map "package_id", to: :package_id
        map "gem", to: :gem
        map "name", to: :name
        map "version", to: :version
        map "authors", to: :authors
        map "license", to: :license
        map "lifecycle", to: :lifecycle
        map "capabilities", to: :capabilities
        map "base_flavor", to: :base_flavor
        map "source", to: :source
        map "source_kind", to: :source_kind
        map "legacy_source", to: :legacy_source
        map "manifest_present", to: :manifest_present
        map "manifest_path", to: :manifest_path
        map "manifest_error", to: :manifest_error
        map "declarations", to: :declarations
        map "provenance", to: :provenance
        map "samples", to: :samples
      end

      def resolved_package_id
        value = package_id.to_s
        value.empty? ? id.to_s : value
      end

      # whether the source directory already carries a v1 flavor.yaml manifest
      def manifest?
        manifest_present == true
      end

      # the existing manifest's declaration paths (when a manifest is present)
      def declaration_report
        return nil unless declarations.is_a?(FlavorDeclarations)

        report = declarations.declared_paths.to_h
        labels = Array(declarations.labels).map do |label|
          {
            "name" => label.name,
            "path" => label.path,
            "extends" => label.extends,
          }.compact
        end
        report["labels"] = labels unless labels.empty?
        report
      end

      def sample_repo_names
        Array(samples).map(&:repo).map(&:to_s).uniq.sort
      end

      # "repo:path" references for the MXG config files the samples carry
      def config_refs
        Array(samples).flat_map do |sample|
          Array(sample.configs).map { |path| "#{sample.repo}:#{path}" }
        end.uniq.sort
      end

      def provenance_record
        provenance || FlavorProvenance.new(
          source: source_kind,
          gem: gem,
          version: version,
          path: source,
        )
      end

      def report
        {
          "id" => id,
          "kind" => kind,
          "package_id" => resolved_package_id,
          "gem" => gem,
          "name" => name,
          "version" => version,
          "authors" => Array(authors),
          "license" => license,
          "lifecycle" => lifecycle,
          "capabilities" => Array(capabilities),
          "base_flavor" => base_flavor,
          "source" => source,
          "source_kind" => source_kind,
          "legacy_source" => legacy_source,
          "manifest_present" => manifest?,
          "manifest_path" => manifest_path,
          "manifest_error" => manifest_error,
          "declarations" => declaration_report,
          "samples" => Array(samples).map(&:report),
          "configs" => config_refs,
        }.compact
      end
    end
  end
end

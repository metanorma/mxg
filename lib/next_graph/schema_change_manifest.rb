# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # One typed change entry of a schema version comparison: which element
  # changed, how, whether the change is additive/compatible/breaking/
  # editorial, and the engine descriptions of the change.
  class SchemaChangeEntry < Lutaml::Model::Serializable
    attribute :element, :string
    attribute :element_type, :string
    attribute :action, :string
    attribute :classification, :string
    attribute :description, :string, collection: true

    key_value do
      map "element", to: :element
      map "element_type", to: :element_type
      map "action", to: :action
      map "classification", to: :classification
      map "description", to: :description
    end
  end

  # The typed change manifest for one schema edition pair: the
  # machine-readable companion to the `.changes.yaml` change file.
  #
  # Built from the Expressir::Changes::SchemaChange model (the same model
  # the `.changes.yaml` embodies), adding the classification dimension and
  # a rendered markdown changelog.
  class SchemaChangeManifest < Lutaml::Model::Serializable
    attribute :schema, :string
    attribute :version, :integer
    attribute :entries, SchemaChangeEntry, collection: true

    key_value do
      map "schema", to: :schema
      map "version", to: :version
      map "entries", to: :entries
    end

    class << self
      # Build a manifest from a SchemaChange model.
      #
      # @param change [Expressir::Changes::SchemaChange]
      # @param version [Integer, String, nil] version to select
      #   (default: the latest)
      # @return [SchemaChangeManifest]
      def from_schema_change(change, version: nil)
        selected = select_version(Array(change.versions), version)
        return new(schema: change.schema) if selected.nil?

        new(schema: change.schema, version: selected.version,
            entries: entries_for(selected))
      end

      # Build a manifest from a .changes.yaml file.
      def from_file(path, version: nil)
        require "expressir/changes"

        from_schema_change(Expressir::Changes::SchemaChange.from_file(path),
                           version: version)
      end

      private

      def select_version(versions, version)
        return versions.last if version.nil?

        versions.find { |candidate| candidate.version == version.to_i }
      end

      def entries_for(version_change)
        entries = []
        entries.concat(item_entries(version_change.additions, "added"))
        entries.concat(item_entries(version_change.modifications, "modified"))
        entries.concat(item_entries(version_change.deletions, "removed"))
        entries.concat(mapping_entries(version_change.mappings))
        entries.concat(mapping_entries(version_change.changes))
        entries
      end

      def item_entries(items, action)
        Array(items).map do |item|
          SchemaChangeEntry.new(
            element: item.name,
            element_type: item.type,
            action: action,
            classification: SchemaChangeClassification.classify(action: action),
            description: Array(item.description).compact,
          )
        end
      end

      def mapping_entries(mappings)
        Array(mappings).map do |mapping|
          SchemaChangeEntry.new(
            element: mapping.name,
            element_type: "MAPPING",
            action: "mapping",
            classification: SchemaChangeClassification::EDITORIAL,
            description: [mapping.description].compact,
          )
        end
      end
    end

    # Counts per classification.
    def summary
      entries.group_by(&:classification)
        .transform_values(&:size)
        .sort.to_h
    end

    def breaking?
      entries.any? do |entry|
        entry.classification == SchemaChangeClassification::BREAKING
      end
    end

    # Render a markdown changelog section grouped by classification.
    def to_changelog
      lines = ["## Schema `#{schema}` — version #{version}", ""]
      entries.sort_by { |entry| [entry.classification.to_s, entry.element.to_s] }
        .each do |entry|
        lines << "- **#{entry.classification}** — #{entry.element_type} " \
                 "`#{entry.element}` #{entry.action}"
        Array(entry.description).each do |description|
          lines << "  - #{description}"
        end
      end
      lines.join("\n")
    end
  end
end

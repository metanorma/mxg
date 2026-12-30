# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Interop
    # The interop projection mapping definition (#44) — every mapping
    # declared as data: the vocabularies, the node-kind mappings (and their
    # property mappings), the address/alias translation and stem rules, the
    # unit mappings (QUDT/OM), the locale policy and the identifier minting
    # (URN/DOI) and federation hooks. Loaded through lutaml-model; the
    # evaluator is pure and deterministic.
    class Definition < Lutaml::Model::Serializable
      include NextGraph::Config::Originated

      SCHEMA_VERSION = "1"

      attribute :schema_version, :string, default: SCHEMA_VERSION
      attribute :name, :string
      attribute :description, :string
      attribute :source_vocabulary, :string
      attribute :target_vocabulary, :string
      attribute :vocabularies, Vocabulary, collection: true, default: -> { [] }
      attribute :kind_mappings, KindMapping, collection: true, default: -> { [] }
      attribute :address, AddressTranslation
      attribute :stems, StemRule, collection: true, default: -> { [] }
      attribute :units, UnitMapping, collection: true, default: -> { [] }
      attribute :locale, LocalePolicy
      attribute :identifiers, IdentifierMinting, collection: true, default: -> { [] }
      attribute :federations, FederationHook, collection: true, default: -> { [] }

      key_value do
        map "schema_version", to: :schema_version
        map "name", to: :name
        map "description", to: :description
        map "source_vocabulary", to: :source_vocabulary
        map "target_vocabulary", to: :target_vocabulary
        map "vocabularies", to: :vocabularies
        map "kind_mappings", to: :kind_mappings
        map "address", to: :address
        map "stems", to: :stems
        map "units", to: :units
        map "locale", to: :locale
        map "identifiers", to: :identifiers
        map "federations", to: :federations
      end

      def self.load(path)
        case File.extname(path.to_s).downcase
        when ".json" then from_json(File.read(path, encoding: "UTF-8"))
        else from_yaml(File.read(path, encoding: "UTF-8"))
        end
      end

      # accept a Definition, YAML/JSON text, a file path or a hash/record
      def self.coerce(value)
        case value
        when Definition then value
        when String
          File.file?(value) ? load(value) : from_yaml(value)
        when Hash, GraphRecord then from_hash(GraphCanonical.value(value))
        else
          raise ArgumentError, "cannot read an interop definition from #{value.class}"
        end
      end

      # the resolved prefix → namespace map (standard defaults + declared)
      def vocabulary_map
        Vocabularies.namespaces_for(Array(vocabularies))
      end

      def kind_mapping_for(kind)
        Array(kind_mappings).find { |mapping| mapping.matches?(kind) }
      end

      def report
        {
          "schema_version" => schema_version,
          "name" => name,
          "description" => description,
          "source_vocabulary" => source_vocabulary,
          "target_vocabulary" => target_vocabulary,
          "vocabularies" => Array(vocabularies).map(&:report),
          "kind_mappings" => Array(kind_mappings).map(&:report),
          "address" => address&.report,
          "stems" => Array(stems).map(&:report),
          "units" => Array(units).map(&:report),
          "locale" => locale&.report,
          "identifiers" => Array(identifiers).map(&:report),
          "federations" => Array(federations).map(&:report),
        }.compact
      end
    end
  end
end

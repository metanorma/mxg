# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Projection
    # One variant axis of the projection language (#22): its canonical node
    # variant field, accepted parameter/query aliases and meaning. Variant
    # axes are typed projection parameters bound to node variants, never
    # synthetic nodes.
    class VariantAxis < Lutaml::Model::Serializable
      attribute :name, :string
      attribute :aliases, :string, collection: true, default: -> { [] }
      attribute :description, :string

      def canonical_field
        name.to_s
      end

      def report
        {
          "name" => name,
          "aliases" => Array(aliases),
          "description" => description,
        }.compact
      end
    end

    # Typed variant values of a single render variant (edition, locale,
    # script, language, stage, amendment, direction). A Lutaml model with
    # framework mappings; `amendment_state` is accepted as the wire alias of
    # the amendment axis.
    class VariantValues < Lutaml::Model::Serializable
      FIELDS = %w[edition locale script language stage amendment direction].freeze

      attribute :edition, :string
      attribute :locale, :string
      attribute :script, :string
      attribute :language, :string
      attribute :stage, :string
      attribute :amendment, :string
      attribute :direction, :string

      key_value do
        map "edition", to: :edition
        map "locale", to: :locale
        map "script", to: :script
        map "language", to: :language
        map "stage", to: :stage
        map "amendment", to: :amendment
        map "amendment_state", to: :amendment
        map "direction", to: :direction
      end

      def to_filter
        self.class::FIELDS.each_with_object({}) do |field, filter|
          value = public_send(field).to_s
          filter[field] = value unless value.empty?
        end
      end
    end

    # The variant-axis registry (#22): the canonical axes (edition, locale,
    # script, language, stage, amendment, direction), their aliases
    # (amendment_state → amendment) and the helpers that map typed parameter
    # bindings and queries onto node variant filters.
    module VariantAxes
      FIELDS = VariantValues::FIELDS
      ALIASES = {
        "amendment_state" => "amendment",
        "amendment-state" => "amendment",
        "lang" => "language",
      }.freeze

      AXES = {
        "edition" => VariantAxis.new(
          name: "edition",
          description: "Publication edition (e.g. 4.9.0, 4.10.0)",
        ),
        "locale" => VariantAxis.new(
          name: "locale",
          description: "Locale of the variant (e.g. en, fr)",
        ),
        "script" => VariantAxis.new(
          name: "script",
          description: "Writing script (ISO 15924, e.g. Latn, Arab)",
        ),
        "language" => VariantAxis.new(
          name: "language",
          description: "Language of the variant (e.g. en, fr)",
        ),
        "stage" => VariantAxis.new(
          name: "stage",
          description: "Publication stage (e.g. in-force, draft, withdrawn)",
        ),
        "amendment" => VariantAxis.new(
          name: "amendment",
          aliases: ["amendment_state", "amendment-state"],
          description: "Amendment state on the loose-leaf spine (sequence, edition year or state)",
        ),
        "direction" => VariantAxis.new(
          name: "direction",
          description: "Writing direction (ltr or rtl)",
        ),
      }.freeze

      class << self
        def fields
          FIELDS
        end

        def aliases
          ALIASES
        end

        def alias_keys
          ALIASES.keys
        end

        def all
          FIELDS.map { |field| AXES.fetch(field) }
        end

        def axis(name)
          canonical = canonical_field(name)
          canonical ? AXES[canonical] : nil
        end

        def known?(name)
          !canonical_field(name).nil?
        end

        def alias?(name)
          ALIASES.key?(normalize_key(name))
        end

        # the canonical variant field for an axis name or alias, else nil
        def canonical_field(name)
          key = normalize_key(name)
          return key if FIELDS.include?(key)
          return ALIASES[key] if ALIASES.key?(key)

          nil
        end

        alias canonical canonical_field

        def normalize_key(name)
          name.to_s.strip.downcase
        end

        # the typed VariantValues for a hash (framework deserialization)
        def values_for(source)
          return VariantValues.new if source.nil?
          return source if source.is_a?(VariantValues)
          return VariantValues.from_hash(stringify_keys(source)) if source.is_a?(Hash)

          VariantValues.new
        end

        # canonical node variant filter from declared parameter bindings or
        # any variant hash: aliases resolve to their canonical field
        def filter_from_bindings(bindings)
          return {} unless bindings.is_a?(Hash)

          bindings.each_with_object({}) do |(key, value), filter|
            field = canonical_field(key)
            next unless field

            text = value.to_s
            next if text.empty?

            filter[field] = text
          end
        end

        # all declared parameter/query names for an axis (canonical first,
        # then aliases), e.g. amendment → amendment, amendment_state
        def names_for(field)
          canonical = canonical_field(field)
          return [] unless canonical

          [canonical] + ALIASES.select { |_, target| target == canonical }.keys
        end

        # the value for an axis from a binding/variant hash, accepting either
        # the canonical field or any alias
        def value_for(source, field)
          return nil unless source.is_a?(Hash)

          canonical = canonical_field(field)
          return nil unless canonical

          names_for(canonical).each do |name|
            value = source[name] || source[name.to_sym]
            text = value.to_s
            return text unless text.empty?
          end
          nil
        end

        private

        def stringify_keys(hash)
          hash.each_with_object({}) do |(key, value), map|
            map[key.to_s] = value
          end
        end
      end
    end
  end
end

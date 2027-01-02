# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Interop
    # Kind selector matching shared by the mapping declarations: an exact
    # kind ("concept" or "glossarist:concept@3"), a wildcard ("*") or a
    # prefix wildcard ("glossarist:*").
    module KindPattern
      module_function

      def match?(pattern, kind)
        selector = pattern.to_s
        value = kind.to_s
        return false if selector.empty?
        return true if selector == "*"
        return true if selector == value
        return value.start_with?(selector.delete_suffix("*")) if selector.end_with?("*")

        false
      end
    end

    # One vocabulary declaration of an interop mapping: the prefix, its
    # namespace IRI and the standard it belongs to (skos, qudt, om, odrl,
    # cito, specif, …). A mapping may also declare external vocabularies for
    # federation.
    class Vocabulary < Lutaml::Model::Serializable
      attribute :prefix, :string
      attribute :namespace, :string
      attribute :standard, :string
      attribute :description, :string

      key_value do
        map "prefix", to: :prefix
        map "namespace", to: :namespace
        map "standard", to: :standard
        map "description", to: :description
      end

      def valid?
        !prefix.to_s.strip.empty? && !namespace.to_s.strip.empty?
      end

      def report
        {
          "prefix" => prefix,
          "namespace" => namespace,
          "standard" => standard,
          "description" => description,
        }.compact
      end
    end

    # One property mapping of a kind mapping: a source attribute path on
    # the projection entry (or $id / $title / $address / $content_hash) and
    # the target predicate it renders to. `unit` names the attribute (or
    # dotted path) holding a unit symbol; the engine then converts the
    # value through the unit mappings and emits the unit resource link.
    class PropertyMapping < Lutaml::Model::Serializable
      attribute :source, :string
      attribute :predicate, :string
      attribute :datatype, :string
      attribute :language_tagged, :boolean, default: false
      attribute :unit, :string
      attribute :unit_predicate, :string
      attribute :required, :boolean, default: false
      attribute :as_iri, :boolean, default: false

      key_value do
        map "source", to: :source
        map "predicate", to: :predicate
        map "datatype", to: :datatype
        map "language_tagged", to: :language_tagged
        map "unit", to: :unit
        map "unit_predicate", to: :unit_predicate
        map "required", to: :required
        map "as_iri", to: :as_iri
      end

      def language_tagged?
        language_tagged == true
      end

      def required?
        required == true
      end

      def as_iri?
        as_iri == true
      end

      def report
        {
          "source" => source,
          "predicate" => predicate,
          "datatype" => datatype,
          "language_tagged" => language_tagged?,
          "unit" => unit,
          "unit_predicate" => unit_predicate,
          "required" => required?,
          "as_iri" => as_iri?,
        }.compact
      end
    end

    # One node-kind mapping: a source node kind (or wildcard) rendered as
    # one or more target RDF types (e.g. concept → skos:Concept; unit →
    # qudt:Unit + om:Unit; requirement → cito + specif), with the property
    # mappings applied to its entries.
    class KindMapping < Lutaml::Model::Serializable
      attribute :source, :string
      attribute :target, :string
      attribute :targets, :string, collection: true, default: -> { [] }
      attribute :vocabulary, :string
      attribute :source_vocabulary, :string
      attribute :label_predicate, :string, default: "rdfs:label"
      attribute :alias_predicate, :string
      attribute :address_template, :string
      attribute :properties, PropertyMapping, collection: true, default: -> { [] }

      key_value do
        map "source", to: :source
        map "target", to: :target
        map "targets", to: :targets
        map "vocabulary", to: :vocabulary
        map "source_vocabulary", to: :source_vocabulary
        map "label_predicate", to: :label_predicate
        map "alias_predicate", to: :alias_predicate
        map "address_template", to: :address_template
        map "properties", to: :properties
      end

      # the target RDF type CURIEs in declaration order, deduplicated
      def rdf_types
        ([target] + Array(targets)).map(&:to_s).reject(&:empty?).uniq
      end

      def matches?(kind)
        value = kind.to_s
        return true if KindPattern.match?(source, value)

        selector = source.to_s
        return false if selector.empty? || selector.include?("*")
        return false unless value.include?(":")

        namespace, rest = value.split(":", 2)
        type = rest.to_s.split("@", 2).first
        vocabulary = source_vocabulary.to_s
        if vocabulary.empty?
          return !selector.include?(":") && selector == type
        end

        return false unless namespace == vocabulary

        selector == type || selector == rest || selector == value
      end

      def report
        {
          "source" => source,
          "target" => target,
          "targets" => Array(targets),
          "vocabulary" => vocabulary,
          "source_vocabulary" => source_vocabulary,
          "label_predicate" => label_predicate,
          "alias_predicate" => alias_predicate,
          "address_template" => address_template,
          "properties" => Array(properties).map(&:report),
        }.compact
      end
    end

    # Address and alias translation: how a projection entry's stable
    # address becomes a target IRI (template with {base}, {kind}, {id},
    # {stem}, {address}, {slug}, {namespace}, {locale}, {edition}, {unit})
    # and how its aliases are rendered (language-tagged literals or
    # translated IRIs).
    class AddressTranslation < Lutaml::Model::Serializable
      SCHEMES = %w[iri urn doi].freeze
      ALIAS_MODES = %w[literal iri].freeze
      PLACEHOLDERS = %w[
        base address kind id stem slug title_slug namespace locale edition unit
      ].freeze
      ALIAS_PLACEHOLDERS = %w[
        base alias kind id stem namespace locale edition
      ].freeze

      attribute :base, :string
      attribute :template, :string
      attribute :scheme, :string, default: "iri"
      attribute :alias_predicate, :string
      attribute :alias_mode, :string, default: "literal"
      attribute :alias_template, :string
      attribute :unit_attribute, :string, default: "symbol"

      key_value do
        map "base", to: :base
        map "template", to: :template
        map "scheme", to: :scheme
        map "alias_predicate", to: :alias_predicate
        map "alias_mode", to: :alias_mode
        map "alias_template", to: :alias_template
        map "unit_attribute", to: :unit_attribute
      end

      def scheme_value
        scheme.to_s.empty? ? "iri" : scheme.to_s
      end

      def alias_mode_value
        alias_mode.to_s.empty? ? "literal" : alias_mode.to_s
      end

      def report
        {
          "base" => base,
          "template" => template,
          "scheme" => scheme_value,
          "alias_predicate" => alias_predicate,
          "alias_mode" => alias_mode_value,
          "alias_template" => alias_template,
          "unit_attribute" => unit_attribute,
        }.compact
      end
    end

    # A stem rule: derives the stable identifier stem used in address and
    # identifier templates from the entry's address (or id, or a variant
    # field): optional literal prefix strip, regex replacement (default
    # slugification), case folding and optional prefix/suffix.
    class StemRule < Lutaml::Model::Serializable
      attribute :kind, :string
      attribute :source, :string, default: "address"
      attribute :strip, :string
      attribute :pattern, :string
      attribute :replacement, :string, default: "-"
      attribute :lowercase, :boolean, default: true
      attribute :prefix, :string
      attribute :suffix, :string

      key_value do
        map "kind", to: :kind
        map "source", to: :source
        map "strip", to: :strip
        map "pattern", to: :pattern
        map "replacement", to: :replacement
        map "lowercase", to: :lowercase
        map "prefix", to: :prefix
        map "suffix", to: :suffix
      end

      def matches?(entry_kind)
        kind.to_s.empty? || KindPattern.match?(kind, entry_kind)
      end

      def apply(entry)
        raw = raw_value(entry)
        text = raw.to_s
        strip_value = strip.to_s
        text = text.delete_prefix(strip_value) unless strip_value.empty?
        replacement_value = replacement.to_s.empty? ? "-" : replacement.to_s
        regex = pattern.to_s.empty? ? /[^A-Za-z0-9]+/ : Regexp.new(pattern.to_s)
        text = text.gsub(regex, replacement_value)
        text = text.downcase if lowercase != false
        text = text.gsub(/\A#{Regexp.escape(replacement_value)}+|#{Regexp.escape(replacement_value)}+\z/, "")
        "#{prefix}#{text}#{suffix}"
      end

      def report
        {
          "kind" => kind,
          "source" => source,
          "strip" => strip,
          "pattern" => pattern,
          "replacement" => replacement,
          "lowercase" => lowercase,
          "prefix" => prefix,
          "suffix" => suffix,
        }.compact
      end

      private

      def raw_value(entry)
        key = source.to_s.empty? ? "address" : source.to_s
        case key
        when "id" then entry.id
        when "address" then entry.address
        when /\Avariant\.(.+)\z/ then entry.variant_value(Regexp.last_match(1))
        when /\Aattributes\.(.+)\z/
          value = entry.attributes.is_a?(Hash) ? entry.attributes[Regexp.last_match(1)] : nil
          value.nil? ? entry.id : value
        else
          entry.address
        end
      end
    end

    # A unit mapping: a source unit symbol/name/alias → target unit IRI in
    # QUDT or OM, with optional linear conversion (factor/offset) for
    # quantity values and an optional unit predicate.
    class UnitMapping < Lutaml::Model::Serializable
      attribute :source, :string
      attribute :target, :string
      attribute :vocabulary, :string, default: "qudt"
      attribute :symbol, :string
      attribute :name, :string
      attribute :factor, :float
      attribute :offset, :float
      attribute :predicate, :string
      attribute :dimension, :string
      attribute :aliases, :string, collection: true, default: -> { [] }

      key_value do
        map "source", to: :source
        map "target", to: :target
        map "vocabulary", to: :vocabulary
        map "symbol", to: :symbol
        map "name", to: :name
        map "factor", to: :factor
        map "offset", to: :offset
        map "predicate", to: :predicate
        map "dimension", to: :dimension
        map "aliases", to: :aliases
      end

      def matches?(symbol)
        return false if source.to_s.empty? && symbol.to_s.empty?

        source.to_s == symbol.to_s || Array(aliases).map(&:to_s).include?(symbol.to_s)
      end

      def conversion?
        !factor.nil? || (!offset.nil? && offset.to_f != 0.0)
      end

      def report
        {
          "source" => source,
          "target" => target,
          "vocabulary" => vocabulary,
          "symbol" => symbol,
          "name" => name,
          "factor" => factor,
          "offset" => offset,
          "predicate" => predicate,
          "dimension" => dimension,
          "aliases" => Array(aliases),
        }.compact
      end
    end

    # One locale tag mapping (source locale/language → BCP 47 tag).
    class LocaleMapping < Lutaml::Model::Serializable
      attribute :source, :string
      attribute :target, :string

      key_value do
        map "source", to: :source
        map "target", to: :target
      end

      def report
        { "source" => source, "target" => target }.compact
      end
    end

    # Locale handling policy: the tag mapping table, the fallback default
    # and whether literals carry @language tags.
    class LocalePolicy < Lutaml::Model::Serializable
      attribute :default, :string
      attribute :tagged_literals, :boolean, default: true
      attribute :tags, LocaleMapping, collection: true, default: -> { [] }

      key_value do
        map "default", to: :default
        map "tagged_literals", to: :tagged_literals
        map "tags", to: :tags
      end

      def tagged_literals?
        tagged_literals != false
      end

      def mapped?(source)
        return true if Array(tags).empty?

        Array(tags).any? { |tag| tag.source.to_s == source.to_s }
      end

      def tag_for(source)
        raw = source.to_s
        return nil if raw.empty?

        mapped = Array(tags).find { |tag| tag.source.to_s == raw }
        return mapped.target.to_s unless mapped.nil? || mapped.target.to_s.empty?

        raw
      end

      def report
        {
          "default" => default,
          "tagged_literals" => tagged_literals?,
          "tags" => Array(tags).map(&:report),
        }.compact
      end
    end

    # Identifier minting rule (identifiers → URN/DOI): for entries of the
    # selected kind, mint an identifier from the source value (address, id
    # or attribute) through the template and emit it on the predicate
    # (default dcterms:identifier).
    class IdentifierMinting < Lutaml::Model::Serializable
      SCHEMES = %w[urn doi iri].freeze
      PLACEHOLDERS = %w[
        base address kind id stem slug title_slug namespace locale edition value
      ].freeze

      attribute :kind, :string
      attribute :scheme, :string, default: "urn"
      attribute :source, :string, default: "address"
      attribute :template, :string
      attribute :predicate, :string, default: "dcterms:identifier"

      key_value do
        map "kind", to: :kind
        map "scheme", to: :scheme
        map "source", to: :source
        map "template", to: :template
        map "predicate", to: :predicate
      end

      def matches?(entry_kind)
        kind.to_s.empty? || KindPattern.match?(kind, entry_kind)
      end

      def scheme_value
        scheme.to_s.empty? ? "urn" : scheme.to_s
      end

      def report
        {
          "kind" => kind,
          "scheme" => scheme_value,
          "source" => source,
          "template" => template,
          "predicate" => predicate,
        }.compact
      end
    end

    # Vocabulary federation hook: maps an external identifier of a node
    # (an attribute holding a hash of vocabulary → identifier(s), or a
    # single identifier) to an external IRI and links it with a predicate
    # (skos:exactMatch, skos:closeMatch, owl:sameAs, …).
    class FederationHook < Lutaml::Model::Serializable
      PLACEHOLDERS = %w[value vocabulary namespace base kind id stem].freeze

      attribute :kind, :string
      attribute :source, :string, default: "identifiers"
      attribute :vocabulary, :string
      attribute :namespace, :string
      attribute :template, :string
      attribute :predicate, :string, default: "skos:exactMatch"

      key_value do
        map "kind", to: :kind
        map "source", to: :source
        map "vocabulary", to: :vocabulary
        map "namespace", to: :namespace
        map "template", to: :template
        map "predicate", to: :predicate
      end

      def matches?(entry_kind)
        kind.to_s.empty? || KindPattern.match?(kind, entry_kind)
      end

      def report
        {
          "kind" => kind,
          "source" => source,
          "vocabulary" => vocabulary,
          "namespace" => namespace,
          "template" => template,
          "predicate" => predicate,
        }.compact
      end
    end
  end
end

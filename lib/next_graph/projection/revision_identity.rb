# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Projection
    # The typed revision-pin identities for formula and vocabulary subjects
    # (#43), the revix revision record a pin maps to/from, and the pinned
    # reference (anchor + revision pin) that wires a pin to a node identity.
    #
    # A formula pin identity names the formula (address, source node, target
    # symbol and the domain vocabulary/version its contract evaluates
    # against). A vocabulary pin identity names the vocabulary, its version,
    # the symbol and Glossarist concept inside that vocabulary. Both are
    # serializable (lutaml-model) and loadable from the config/JSON shapes
    # the projection pipeline and the agent protocol use.

    # A formula revision-pin identity: the formula address, the source node
    # anchor it belongs to, its target symbol and the domain vocabulary
    # (name + version) of its evaluation contract.
    class FormulaPinIdentity < Lutaml::Model::Serializable
      attribute :address, :string
      attribute :source_node, :string
      attribute :target, :string
      attribute :vocabulary, :string
      attribute :vocabulary_version, :string

      key_value do
        map "address", to: :address
        map "source_node", to: :source_node
        map "target", to: :target
        map "vocabulary", to: :vocabulary
        map "version", to: :vocabulary_version
      end

      def self.from_formula(formula)
        domain = Array(formula.contract&.tiers).find do |tier|
          tier.tier.to_s == "domain"
        end
        domain ||= Array(formula.contract&.tiers).find do |tier|
          !tier.vocabulary.to_s.empty?
        end
        new(
          address: formula.address.to_s.empty? ? formula.id.to_s : formula.address.to_s,
          source_node: formula.source_node.to_s,
          target: formula.target.to_s,
          vocabulary: domain&.vocabulary.to_s,
          vocabulary_version: domain&.version.to_s,
        )
      end

      def empty?
        [address, source_node, target, vocabulary, vocabulary_version]
          .all? { |value| value.to_s.strip.empty? }
      end

      def to_report
        {
          "address" => address,
          "source_node" => source_node,
          "target" => target,
          "vocabulary" => vocabulary,
          "version" => vocabulary_version,
        }.compact
      end
    end

    # A vocabulary revision-pin identity: the vocabulary name, its version,
    # the symbol inside it, the Glossarist concept that symbol binds and the
    # vocabulary source.
    class VocabularyPinIdentity < Lutaml::Model::Serializable
      attribute :vocabulary, :string
      attribute :version, :string
      attribute :symbol, :string
      attribute :concept, :string
      attribute :source, :string

      key_value do
        map "vocabulary", to: :vocabulary
        map "version", to: :version
        map "symbol", to: :symbol
        map "concept", to: :concept
        map "source", to: :source
      end

      def self.from_tier(tier, symbol: nil, concept: nil, source: nil)
        declaration = find_declaration(tier, symbol)
        new(
          vocabulary: tier.vocabulary.to_s,
          version: tier.version.to_s,
          symbol: symbol.to_s.empty? ? declaration&.symbol.to_s : symbol.to_s,
          concept: concept.to_s.empty? ? declaration&.concept.to_s : concept.to_s,
          source: source.to_s.empty? ? tier.source.to_s : source.to_s,
        )
      end

      def self.find_declaration(tier, symbol)
        name = symbol.to_s
        return nil if tier.nil? || name.empty?

        Array(tier.symbols).find { |item| item.symbol.to_s == name }
      end

      def empty?
        [vocabulary, version, symbol, concept, source]
          .all? { |value| value.to_s.strip.empty? }
      end

      # the natural address of a vocabulary identity (vocabulary@version)
      def identity_address
        name = vocabulary.to_s
        return "" if name.empty?

        ver = version.to_s
        ver.empty? ? "vocabulary:#{name}" : "vocabulary:#{name}@#{ver}"
      end

      def to_report
        {
          "vocabulary" => vocabulary,
          "version" => version,
          "symbol" => symbol,
          "concept" => concept,
          "source" => source,
        }.compact
      end
    end

    # One date of a revix revision record (DateInfo).
    class RevisionDate < Lutaml::Model::Serializable
      attribute :type, :string
      attribute :value, :string

      key_value do
        map "type", to: :type
        map "value", to: :value
      end
    end

    # One classification of a revix amendment record.
    class RevisionClassification < Lutaml::Model::Serializable
      attribute :tag, :string
      attribute :value, :string

      key_value do
        map "tag", to: :tag
        map "value", to: :value
      end
    end

    # One amendment of a revix revision record (Amendment).
    class RevisionAmendment < Lutaml::Model::Serializable
      attribute :description, :string
      attribute :change, :string
      attribute :classifications, RevisionClassification, collection: true,
                                                          default: -> { [] }

      key_value do
        map "description", to: :description
        map "change", to: :change
        map "classification", to: :classifications
      end
    end

    # A revix revision record: the revision identity of an edition — its
    # edition name, date(s), amendments, relation and revision label. The
    # typed shape mirrors the revix Revision model and converts to/from a
    # RevisionPin so a pin round-trips through revix edition metadata.
    class RevixRevision < Lutaml::Model::Serializable
      attribute :edition, :string
      attribute :revision, :string
      attribute :dates, RevisionDate, collection: true, default: -> { [] }
      attribute :amendments, RevisionAmendment, collection: true,
                                                 default: -> { [] }
      attribute :relation, :string

      key_value do
        map "edition", to: :edition
        map "revision", to: :revision
        map "date", to: :dates
        map "amend", to: :amendments
        map "relation", to: :relation
      end

      def self.from_pin(pin)
        unless pin.is_a?(RevisionPin)
          raise ArgumentError,
                "expected a Projection::RevisionPin, got #{pin.class}"
        end

        dates =
          if pin.as_of.to_s.empty?
            []
          else
            [RevisionDate.new(type: pin.date_type, value: pin.as_of)]
          end
        amendments =
          if pin.amendment.to_s.empty?
            []
          else
            [RevisionAmendment.new(description: pin.amendment)]
          end
        new(
          edition: pin.edition, revision: pin.revision,
          dates: dates, amendments: amendments, relation: pin.relation,
        )
      end

      def date_type
        primary_date&.type
      end

      def as_of
        primary_date&.value
      end

      def amendment
        Array(amendments).first&.description
      end

      # the revision-pin attributes named by this revision record
      def pin_attributes
        {
          "edition" => present(edition),
          "revision" => present(revision),
          "as_of" => present(as_of),
          "date_type" => present(date_type),
          "amendment" => present(amendment),
          "relation" => present(relation),
        }.compact
      end

      # build a revision pin from this revix revision (with optional extra
      # pin attributes such as address, content_hash or a typed identity)
      def to_pin(**attributes)
        data = pin_attributes
        attributes.each do |key, value|
          next if value.nil?

          data[key.to_s] = value.is_a?(Lutaml::Model::Serializable) ? value.to_hash : value
        end
        RevisionPin.from_hash(data)
      end

      def to_report
        {
          "edition" => edition,
          "revision" => revision,
          "dates" => Array(dates).map(&:to_hash),
          "amendments" => Array(amendments).map(&:to_hash),
          "relation" => relation,
        }.compact
      end

      private

      def primary_date
        Array(dates).find { |item| !item.value.to_s.empty? } || Array(dates).first
      end

      def present(value)
        text = value.to_s
        text.empty? ? nil : text
      end
    end

    # The revix pin model wired to a node identity: an anchor (the node's
    # address/anchor) together with the RevisionPin that verifies the
    # statement against an edition as of a date. The pin's address defaults
    # to the anchor when unset.
    class PinnedReference < Lutaml::Model::Serializable
      attribute :anchor, :string
      attribute :pin, RevisionPin

      key_value do
        map "anchor", to: :anchor
        map "pin", to: :pin
      end

      def empty?
        anchor.to_s.strip.empty? && (pin.nil? || pin.empty?)
      end

      # the revision pin bound to the anchor: the pin's own address wins,
      # else the anchor is used as the address
      def to_pin
        base = pin || RevisionPin.new
        target = anchor.to_s
        return base if target.empty?
        return base unless base.address.to_s.empty?
        return base if base.address.to_s == target

        data = base.to_hash
        data["address"] = target
        RevisionPin.from_hash(data)
      end

      # resolve this pinned reference against nodes (and optional typed
      # formula/vocabulary targets) through the shared RevisionPinResolver
      def resolve(nodes: [], formulas: [], vocabularies: [])
        RevisionPinResolver.new(
          nodes: nodes, formulas: formulas, vocabularies: vocabularies,
        ).resolve(to_pin)
      end

      def to_report
        {
          "anchor" => anchor,
          "pin" => pin&.to_hash,
        }.compact
      end
    end
  end
end

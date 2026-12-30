# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Projection
    # A revision pin (#43): the address of a node together with the edition
    # (and optionally the revision/as-of date and content hash) a statement
    # was verified against. The pin is a serializable value (lutaml-model)
    # so it round-trips through projections, lock files and archived model
    # lineage without hand-written serialization.
    #
    # For formula and vocabulary subjects the pin additionally carries the
    # typed identities (`formula` FormulaPinIdentity, `vocabulary`
    # VocabularyPinIdentity) and the revix revision fields (amendment,
    # date_type, relation); `for_formula`/`for_vocabulary` build those pins
    # from the real Formula models and `revix_revision`/`with_revix` map the
    # pin to/from a RevixRevision record.
    class RevisionPin < Lutaml::Model::Serializable
      attribute :address, :string
      attribute :edition, :string
      attribute :revision, :string
      attribute :as_of, :string
      attribute :content_hash, :string
      attribute :kind, :string
      attribute :formula, FormulaPinIdentity
      attribute :vocabulary, VocabularyPinIdentity
      attribute :amendment, :string
      attribute :date_type, :string
      attribute :relation, :string

      key_value do
        map "address", to: :address
        map "edition", to: :edition
        map "revision", to: :revision
        map "as_of", to: :as_of
        map "content_hash", to: :content_hash
        map "kind", to: :kind
        map "formula", to: :formula
        map "vocabulary", to: :vocabulary
        map "amendment", to: :amendment
        map "date_type", to: :date_type
        map "relation", to: :relation
      end

      def empty?
        address.to_s.strip.empty? && formula.nil? && vocabulary.nil?
      end

      def formula?
        !formula.nil? || kind.to_s == "formula"
      end

      def vocabulary?
        !vocabulary.nil? || kind.to_s == "vocabulary"
      end

      # the revix revision record of this pin (edition, date/as_of, amend,
      # relation and revision label)
      def revix_revision
        RevixRevision.from_pin(self)
      end

      # a new pin with the revix revision identity fields updated from the
      # revision record, preserving the typed identity and content hash
      def with_revix(revision)
        unless revision.is_a?(RevixRevision)
          raise ArgumentError,
                "expected a Projection::RevixRevision, got #{revision.class}"
        end

        data = to_hash
        revision.pin_attributes.each { |key, value| data[key] = value }
        self.class.from_hash(data)
      end

      # build a pin from a revix revision record with optional extra pin
      # attributes (address, content_hash, typed identity, …)
      def self.from_revix(revision, **attributes)
        unless revision.is_a?(RevixRevision)
          raise ArgumentError,
                "expected a Projection::RevixRevision, got #{revision.class}"
        end

        revision.to_pin(**attributes)
      end

      # build a formula revision pin from a typed FormulaNode: its typed
      # formula identity, named edition and the canonical formula content
      # hash (unless overridden)
      def self.for_formula(formula, address: nil, edition: nil, revision: nil,
                           as_of: nil, date_type: nil, amendment: nil,
                           relation: nil, content_hash: nil, target: nil,
                           source_node: nil, vocabulary: nil, version: nil)
        unless formula.is_a?(Formula::FormulaNode)
          raise ArgumentError,
                "expected a Projection::Formula::FormulaNode, got #{formula.class}"
        end

        identity = FormulaPinIdentity.from_formula(formula)
        identity.target = target.to_s unless target.to_s.empty?
        identity.source_node = source_node.to_s unless source_node.to_s.empty?
        identity.vocabulary = vocabulary.to_s unless vocabulary.to_s.empty?
        identity.vocabulary_version = version.to_s unless version.to_s.empty?
        resolved_address = address.to_s
        resolved_address = identity.address.to_s if resolved_address.empty?
        resolved_address = formula.id.to_s if resolved_address.empty?
        resolved_hash =
          if content_hash.nil? || content_hash.to_s.empty?
            GraphCanonical.digest(formula.to_hash)
          else
            content_hash.to_s
          end
        data = {
          "kind" => "formula",
          "address" => resolved_address.empty? ? nil : resolved_address,
          "edition" => edition,
          "revision" => revision,
          "as_of" => as_of,
          "date_type" => date_type,
          "amendment" => amendment,
          "relation" => relation,
          "content_hash" => resolved_hash,
          "formula" => compact_hash(identity.to_hash),
        }.compact
        from_hash(data)
      end

      # build a vocabulary revision pin from a typed VocabularyTier (and
      # optionally one of its SymbolDeclaration symbols): its typed
      # vocabulary identity, named version and the canonical digest of the
      # symbol declaration (or tier when no symbol is named)
      def self.for_vocabulary(tier, symbol: nil, address: nil, edition: nil,
                              revision: nil, as_of: nil, date_type: nil,
                              amendment: nil, relation: nil, content_hash: nil,
                              concept: nil, source: nil, vocabulary: nil,
                              version: nil)
        unless tier.is_a?(Formula::VocabularyTier)
          raise ArgumentError,
                "expected a Projection::Formula::VocabularyTier, got #{tier.class}"
        end

        identity = VocabularyPinIdentity.from_tier(
          tier, symbol: symbol, concept: concept, source: source,
        )
        identity.vocabulary = vocabulary.to_s unless vocabulary.to_s.empty?
        identity.version = version.to_s unless version.to_s.empty?
        declaration = VocabularyPinIdentity.find_declaration(
          tier, identity.symbol,
        )
        hash_target = declaration || tier
        resolved_address = address.to_s
        resolved_address = identity.identity_address if resolved_address.empty?
        resolved_hash =
          if content_hash.nil? || content_hash.to_s.empty?
            GraphCanonical.digest(hash_target.to_hash)
          else
            content_hash.to_s
          end
        data = {
          "kind" => "vocabulary",
          "address" => resolved_address.empty? ? nil : resolved_address,
          "edition" => edition,
          "revision" => revision,
          "as_of" => as_of,
          "date_type" => date_type,
          "amendment" => amendment,
          "relation" => relation,
          "content_hash" => resolved_hash,
          "vocabulary" => compact_hash(identity.to_hash),
        }.compact
        from_hash(data)
      end

      def self.compact_hash(hash)
        hash.each_with_object({}) do |(key, value), map|
          next if value.nil? || (value.is_a?(String) && value.empty?)

          map[key.to_s] = value
        end
      end
      private_class_method :compact_hash
    end

    # The result of resolving one RevisionPin against a node list: the
    # pinned node when resolved, otherwise the typed diagnostic explaining
    # whether the address is unknown, the edition does not match, the
    # typed identity does not match, or the node content changed since the
    # pin.
    class RevisionPinResolution
      STATUSES = %i[
        resolved unresolved edition-mismatch stale identity-mismatch
      ].freeze

      attr_reader :pin, :node, :status, :diagnostic

      def initialize(pin:, node:, status:, diagnostic: nil)
        unless STATUSES.include?(status)
          raise ArgumentError, "unknown revision pin status #{status.inspect}"
        end

        @pin = pin
        @node = node
        @status = status
        @diagnostic = diagnostic
      end

      def resolved?
        status == :resolved
      end

      def identity_mismatch?
        status == :"identity-mismatch"
      end

      def to_report
        {
          "status" => status.to_s,
          "pin" => pin&.to_hash,
          "node" => node&.address,
          "diagnostic" => diagnostic&.code,
        }.compact
      end
    end

    # Resolves revision pins against node contracts (and typed formula /
    # vocabulary targets) by stable address (or node id, or the typed
    # identity for formula/vocabulary pins) and reports edition, identity
    # and content mismatches as GraphDiagnostic instances.
    class RevisionPinResolver
      UNRESOLVED_CODE = "mxg:revision/pin-unresolved"
      EDITION_CODE = "mxg:revision/pin-edition-mismatch"
      STALE_CODE = "mxg:revision/pin-stale"
      IDENTITY_CODE = "mxg:revision/pin-identity-mismatch"

      FORMULA_FIELDS = %w[
        id address source_node target presentation semantic type dimension
        unit numeric_semantics symbols contract
      ].freeze

      SYMBOL_FIELDS = %w[
        symbol kind concept type dimension unit value description
      ].freeze

      # A formula revision target: the typed FormulaNode plus the optional
      # wrapper node (NodeContract / Projection::Node) that carries its
      # edition/content context in a graph.
      class FormulaTarget
        attr_reader :formula, :node

        def initialize(formula:, node: nil)
          @formula = formula
          @node = node
        end

        def identity
          @identity ||= FormulaPinIdentity.from_formula(formula)
        end

        def address
          formula.address.to_s.empty? ? formula.id.to_s : formula.address.to_s
        end

        def addresses
          values = [formula.address, formula.id, identity.address]
          values.concat([node.address, node.id] + Array(node.aliases)) if node
          values.map(&:to_s).reject(&:empty?).uniq
        end

        def edition
          node ? node.variant("edition").to_s : nil
        end

        def content_hash
          GraphCanonical.digest(formula.to_hash)
        end

        def report_node
          node || formula
        end
      end

      # A vocabulary revision target: the typed VocabularyTier plus the
      # optional wrapper node.
      class VocabularyTarget
        attr_reader :tier, :node

        def initialize(tier:, node: nil)
          @tier = tier
          @node = node
        end

        def vocabulary
          tier.vocabulary.to_s
        end

        def version
          tier.version.to_s
        end

        def source
          tier.source.to_s
        end

        def identity_address
          VocabularyPinIdentity.new(
            vocabulary: vocabulary, version: version,
          ).identity_address
        end

        def addresses
          values = [identity_address, vocabulary]
          values << "#{vocabulary}@#{version}" unless version.empty?
          values.concat([node.address, node.id] + Array(node.aliases)) if node
          values.map(&:to_s).reject(&:empty?).uniq
        end

        def edition
          node ? node.variant("edition").to_s : nil
        end

        def declaration_for(symbol)
          VocabularyPinIdentity.find_declaration(tier, symbol)
        end

        def content_hash_for(declaration)
          GraphCanonical.digest((declaration || tier).to_hash)
        end

        def report_node
          node || tier
        end
      end

      attr_reader :nodes

      def initialize(nodes: [], formulas: [], vocabularies: [])
        @nodes = Array(nodes)
        @formulas = Array(formulas).flatten
        @vocabularies = Array(vocabularies).flatten
      end

      def resolve(pin)
        pin = pin.to_pin if pin.is_a?(PinnedReference)
        return unresolved(pin, "revision pin has no address") if pin.nil? || pin.empty?
        unless pin.is_a?(RevisionPin)
          raise ArgumentError,
                "expected a Projection::RevisionPin, got #{pin.class}"
        end

        if pin.formula
          resolve_formula(pin)
        elsif pin.vocabulary
          resolve_vocabulary(pin)
        else
          resolve_node_pin(pin)
        end
      end

      def resolve_all(pins)
        Array(pins).map { |pin| resolve(pin) }
      end

      def diagnostics(pins)
        resolve_all(pins).filter_map(&:diagnostic)
      end

      private

      # --- ordinary node pins -----------------------------------------------

      def resolve_node_pin(pin)
        node = find_node(pin)
        unless node
          return unresolved(pin,
                            "revision pin #{pin.address.inspect} does not match any node")
        end
        return edition_mismatch(pin, node) unless edition_matches?(pin, node)
        return stale(pin, node) unless content_matches?(pin, node)

        RevisionPinResolution.new(pin: pin, node: node, status: :resolved)
      end

      def find_node(pin)
        address = pin.address.to_s
        @nodes.find do |node|
          node.address.to_s == address || node.id.to_s == address
        end
      end

      def edition_matches?(pin, node)
        pinned = pin.edition.to_s
        return true if pinned.empty?

        node.variant("edition").to_s == pinned
      end

      def content_matches?(pin, node)
        pinned = pin.content_hash.to_s
        return true if pinned.empty?

        node.content_hash.to_s == pinned
      end

      # --- formula pins ------------------------------------------------------

      def resolve_formula(pin)
        candidates = formula_candidates(pin)
        if candidates.empty?
          return unresolved(
            pin,
            "revision pin #{pin.address.inspect} does not match any formula node",
          )
        end

        filtered = filter_by_edition(candidates, pin.edition)
        if filtered.empty?
          candidate = candidates.first
          return formula_edition_mismatch(
            pin, candidate, "edition", pin.edition.to_s, candidate.edition.to_s,
          )
        end
        candidates = filtered

        identity = pin.formula
        candidate = candidates.first
        unless identity.vocabulary_version.to_s.empty?
          actual_version = candidate.identity.vocabulary_version.to_s
          if actual_version != identity.vocabulary_version.to_s
            return formula_edition_mismatch(
              pin, candidate, "vocabulary_version",
              identity.vocabulary_version.to_s, actual_version,
            )
          end
        end
        field = formula_identity_mismatch(identity, candidate.identity)
        if field
          expected = identity.public_send(field).to_s
          actual = candidate.identity.public_send(field).to_s
          return identity_mismatch(
            pin, candidate.report_node, kind: "formula", field: field,
            expected: expected, actual: actual,
          )
        end
        if !pin.content_hash.to_s.empty? &&
            candidate.content_hash != pin.content_hash.to_s
          return stale_target(pin, candidate, kind: "formula")
        end

        RevisionPinResolution.new(pin: pin, node: candidate.report_node,
                                  status: :resolved)
      end

      def formula_candidates(pin)
        all = formula_targets
        address = pin.address.to_s
        address = pin.formula.address.to_s if address.empty?
        unless address.empty?
          matched = all.select { |target| target.addresses.include?(address) }
          return matched unless matched.empty?
        end
        return [] if pin.formula.empty?

        all.select { |target| formula_identity_overlap?(pin.formula, target.identity) }
      end

      def formula_identity_overlap?(pinned, actual)
        %i[source_node target vocabulary].any? do |field|
          value = pinned.public_send(field).to_s
          !value.empty? && actual.public_send(field).to_s == value
        end
      end

      def formula_identity_mismatch(pinned, actual)
        %i[source_node target vocabulary].each do |field|
          expected = pinned.public_send(field).to_s
          next if expected.empty?
          return field if actual.public_send(field).to_s != expected
        end
        nil
      end

      def formula_edition_mismatch(pin, target, field, expected, actual)
        diagnostic = GraphDiagnostic.error(
          "revision pin #{pin.address.inspect} formula expects #{field} " \
          "#{expected.inspect}, target is #{actual.inspect}",
          code: EDITION_CODE,
          params: { "kind" => "formula", "field" => field,
                    "expected" => expected, "actual" => actual },
          remediation: "verify the pinned formula against the named edition",
        )
        RevisionPinResolution.new(pin: pin, node: target.report_node,
                                  status: :"edition-mismatch",
                                  diagnostic: diagnostic)
      end

      def formula_targets
        @formula_targets ||= begin
          targets = []
          @formulas.each do |item|
            formula = coerce_formula(item)
            targets << FormulaTarget.new(formula: formula) if formula
          end
          @nodes.each do |node|
            if node.is_a?(Formula::FormulaNode)
              targets << FormulaTarget.new(formula: node)
              next
            end
            formula = formula_from_node(node)
            targets << FormulaTarget.new(formula: formula, node: node) if formula
          end
          targets
        end
      end

      def coerce_formula(item)
        case item
        when Formula::FormulaNode then item
        when Hash then Formula::FormulaNode.from_hash(graph_hash(item))
        end
      rescue Lutaml::Model::Error, ArgumentError
        nil
      end

      def formula_from_node(node)
        return nil unless node.is_a?(Node) || node.is_a?(NodeContract)

        attrs = attributes_of(node)
        candidate = attrs["formula"]
        if candidate.is_a?(Formula::FormulaNode)
          return candidate
        elsif candidate.is_a?(Hash)
          formula = coerce_formula(candidate)
          return formula if formula
        end
        return nil unless formula_attributes?(node, attrs)

        data = attrs.each_with_object({}) do |(key, value), map|
          map[key.to_s] = value if FORMULA_FIELDS.include?(key.to_s)
        end
        data["id"] = node.id.to_s if data["id"].to_s.empty?
        if data["address"].to_s.empty? && !node.address.to_s.empty?
          data["address"] = node.address.to_s
        end
        Formula::FormulaNode.from_hash(data)
      rescue Lutaml::Model::Error, ArgumentError
        nil
      end

      def formula_attributes?(node, attrs)
        return true if node.kind.to_s.match?(/formula/i)

        attrs.key?("presentation") || attrs.key?("semantic") ||
          (attrs.key?("contract") && (attrs.key?("symbols") || attrs.key?("source_node")))
      end

      # --- vocabulary pins ---------------------------------------------------

      def resolve_vocabulary(pin)
        candidates = vocabulary_candidates(pin)
        if candidates.empty?
          return unresolved(
            pin,
            "revision pin #{pin.address.inspect} does not match any vocabulary node",
          )
        end

        identity = pin.vocabulary
        unless identity.vocabulary.to_s.empty?
          matched = candidates.select { |c| c.vocabulary == identity.vocabulary.to_s }
          if matched.empty?
            return identity_mismatch(
              pin, candidates.first.report_node, kind: "vocabulary",
              field: "vocabulary", expected: identity.vocabulary.to_s,
              actual: candidates.first.vocabulary,
            )
          end
          candidates = matched
        end

        filtered = filter_by_edition(candidates, pin.edition)
        if filtered.empty?
          candidate = candidates.first
          return vocabulary_edition_mismatch(
            pin, candidate, "edition", pin.edition.to_s,
            candidate.edition.to_s,
          )
        end
        candidates = filtered

        unless identity.version.to_s.empty?
          matched = candidates.select { |c| c.version == identity.version.to_s }
          if matched.empty?
            candidate = candidates.first
            return vocabulary_edition_mismatch(
              pin, candidate, "version", identity.version.to_s,
              candidate.version,
            )
          end
          candidates = matched
        end

        unless identity.source.to_s.empty?
          matched = candidates.select { |c| c.source == identity.source.to_s }
          if matched.empty?
            candidate = candidates.first
            return identity_mismatch(
              pin, candidate.report_node, kind: "vocabulary", field: "source",
              expected: identity.source.to_s, actual: candidate.source,
            )
          end
          candidates = matched
        end

        target = candidates.sort_by do |candidate|
          [candidate.vocabulary, candidate.version, candidate.addresses.first.to_s]
        end.first
        declaration = nil
        unless identity.symbol.to_s.empty?
          target_with_symbol = candidates.find do |candidate|
            candidate.declaration_for(identity.symbol)
          end
          if target_with_symbol.nil?
            return identity_mismatch(
              pin, target.report_node, kind: "vocabulary", field: "symbol",
              expected: identity.symbol.to_s, actual: nil,
            )
          end
          target = target_with_symbol
          declaration = target.declaration_for(identity.symbol)
          unless identity.concept.to_s.empty?
            if declaration.concept.to_s != identity.concept.to_s
              return identity_mismatch(
                pin, target.report_node, kind: "vocabulary", field: "concept",
                expected: identity.concept.to_s,
                actual: declaration.concept.to_s,
              )
            end
          end
        end

        if !pin.content_hash.to_s.empty? &&
            target.content_hash_for(declaration) != pin.content_hash.to_s
          return stale_target(pin, target, kind: "vocabulary")
        end

        RevisionPinResolution.new(pin: pin, node: target.report_node,
                                  status: :resolved)
      end

      def vocabulary_candidates(pin)
        all = vocabulary_targets
        address = pin.address.to_s
        unless address.empty?
          matched = all.select { |target| target.addresses.include?(address) }
          return matched unless matched.empty?
        end
        identity = pin.vocabulary
        unless identity.empty?
          name = identity.vocabulary.to_s
          version = identity.version.to_s
          symbol = identity.symbol.to_s
          by_identity = all.select do |target|
            next false unless name.empty? || target.vocabulary == name
            next false unless version.empty? || target.version == version
            next true if symbol.empty?

            !target.declaration_for(symbol).nil?
          end
          return by_identity unless by_identity.empty?

          by_name = all.select do |target|
            name.empty? || target.vocabulary == name
          end
          return by_name unless by_name.empty?
        end
        []
      end

      def vocabulary_targets
        @vocabulary_targets ||= begin
          targets = []
          @vocabularies.each do |item|
            tier = coerce_tier(item)
            targets << VocabularyTarget.new(tier: tier) if tier
          end
          @nodes.each do |node|
            if node.is_a?(Formula::VocabularyTier)
              targets << VocabularyTarget.new(tier: node)
              next
            end
            tiers_from_node(node).each do |tier|
              targets << VocabularyTarget.new(tier: tier, node: node)
            end
          end
          targets
        end
      end

      def coerce_tier(item)
        case item
        when Formula::VocabularyTier then item
        when Hash then tier_from_hash(item)
        end
      end

      def tier_from_hash(data)
        hash = graph_hash(data)
        return nil if hash.empty?

        hash = hash.dup
        hash["tier"] = "domain" if hash["tier"].to_s.empty?
        if hash.key?("symbols")
          hash["symbols"] = Array(hash["symbols"]).map do |symbol|
            symbol.is_a?(Hash) ? graph_hash(symbol) : symbol
          end
        end
        Formula::VocabularyTier.from_hash(hash)
      rescue Lutaml::Model::Error, ArgumentError
        nil
      end

      def tiers_from_node(node)
        return [] unless node.is_a?(Node) || node.is_a?(NodeContract)

        attrs = attributes_of(node)
        tiers = []
        raw = attrs["vocabulary"]
        if raw.is_a?(Formula::VocabularyTier)
          tiers << raw
        elsif raw.is_a?(Hash)
          tier = tier_from_hash(raw)
          tiers << tier if tier
        end
        if attrs["vocabularies"].is_a?(Array)
          attrs["vocabularies"].each do |item|
            tier =
              case item
              when Formula::VocabularyTier then item
              when Hash then tier_from_hash(item)
              end
            tiers << tier if tier
          end
        end
        if tiers.empty? && vocabulary_attributes?(node, attrs)
          tier = tier_from_node_attributes(attrs, node)
          tiers << tier if tier
        end
        tiers.compact
      end

      def vocabulary_attributes?(node, attrs)
        return true if node.kind.to_s.match?(/vocab/i)
        return true if attrs.key?("symbols") && attrs.key?("vocabulary")

        attrs.key?("symbol") && attrs.key?("vocabulary") &&
          attrs.key?("version")
      end

      def tier_from_node_attributes(attrs, node)
        symbols = []
        if !attrs["symbol"].to_s.empty? || attrs.key?("concept")
          symbol_data = attrs.each_with_object({}) do |(key, value), map|
            map[key.to_s] = value if SYMBOL_FIELDS.include?(key.to_s)
          end
          symbols << Formula::SymbolDeclaration.from_hash(symbol_data)
        end
        if attrs["symbols"].is_a?(Array)
          attrs["symbols"].each do |item|
            declaration =
              case item
              when Formula::SymbolDeclaration then item
              when Hash then Formula::SymbolDeclaration.from_hash(graph_hash(item))
              end
            symbols << declaration if declaration
          end
        end
        vocabulary = attrs["vocabulary"].to_s
        vocabulary = node.id.to_s if vocabulary.empty?
        data = {
          "tier" => "domain",
          "vocabulary" => vocabulary,
          "version" => attrs["version"].to_s,
          "source" => attrs["source"].to_s,
          "symbols" => symbols.map(&:to_hash),
        }
        data = data.reject do |_key, value|
          value.is_a?(String) && value.empty?
        end
        data["symbols"] = [] if data["symbols"].nil?
        Formula::VocabularyTier.from_hash(data)
      rescue Lutaml::Model::Error, ArgumentError
        nil
      end

      # --- shared helpers ----------------------------------------------------

      def filter_by_edition(candidates, edition)
        pinned = edition.to_s
        return candidates if pinned.empty?

        exact = candidates.select { |candidate| candidate.edition == pinned }
        return exact unless exact.empty?

        unknown = candidates.select { |candidate| candidate.edition.nil? }
        unknown.empty? ? [] : unknown
      end

      def vocabulary_edition_mismatch(pin, target, field, expected, actual)
        diagnostic = GraphDiagnostic.error(
          "revision pin #{pin.address.inspect} vocabulary expects #{field} " \
          "#{expected.inspect}, target is #{actual.inspect}",
          code: EDITION_CODE,
          params: { "kind" => "vocabulary", "field" => field,
                    "expected" => expected, "actual" => actual },
          remediation: "verify the pinned vocabulary against the named revision",
        )
        RevisionPinResolution.new(pin: pin, node: target.report_node,
                                  status: :"edition-mismatch",
                                  diagnostic: diagnostic)
      end

      def identity_mismatch(pin, node, kind:, field:, expected:, actual:)
        diagnostic = GraphDiagnostic.error(
          "revision pin #{pin.address.inspect} #{kind} identity mismatch: " \
          "#{field} expects #{expected.inspect}, target is #{actual.inspect}",
          code: IDENTITY_CODE,
          params: { "kind" => kind, "field" => field,
                    "expected" => expected, "actual" => actual }.compact,
          remediation: "verify the pinned #{kind} against the named revision",
        )
        RevisionPinResolution.new(pin: pin, node: node,
                                  status: :"identity-mismatch",
                                  diagnostic: diagnostic)
      end

      def stale_target(pin, target, kind:)
        diagnostic = GraphDiagnostic.warning(
          "revision pin #{pin.address.inspect} #{kind} content hash no longer " \
          "matches the #{kind} (#{pin.edition.inspect})",
          code: STALE_CODE,
          params: { "kind" => kind, "address" => pin.address.to_s },
          remediation: "re-review the pinned statement against the changed node",
        )
        RevisionPinResolution.new(pin: pin, node: target.report_node,
                                  status: :stale, diagnostic: diagnostic)
      end

      def attributes_of(node)
        raw =
          if node.is_a?(Node) || node.is_a?(NodeContract)
            node.attributes
          end
        value = GraphCanonical.value(raw)
        value.is_a?(Hash) ? value : {}
      end

      def graph_hash(value)
        converted = GraphCanonical.value(value)
        converted.is_a?(Hash) ? converted : {}
      end

      def unresolved(pin, message)
        diagnostic = GraphDiagnostic.error(
          message,
          code: UNRESOLVED_CODE,
          remediation: "check the pinned node address or rebuild the graph",
        )
        RevisionPinResolution.new(pin: pin, node: nil, status: :unresolved,
                                  diagnostic: diagnostic)
      end

      def edition_mismatch(pin, node)
        diagnostic = GraphDiagnostic.error(
          "revision pin #{pin.address.inspect} expects edition " \
          "#{pin.edition.inspect}, node is #{node.variant('edition').inspect}",
          code: EDITION_CODE,
          remediation: "verify the citation against the named edition",
        )
        RevisionPinResolution.new(pin: pin, node: node,
                                  status: :"edition-mismatch",
                                  diagnostic: diagnostic)
      end

      def stale(pin, node)
        diagnostic = GraphDiagnostic.warning(
          "revision pin #{pin.address.inspect} content hash no longer matches " \
          "the node (#{pin.edition.inspect})",
          code: STALE_CODE,
          remediation: "re-review the pinned statement against the changed node",
        )
        RevisionPinResolution.new(pin: pin, node: node, status: :stale,
                                  diagnostic: diagnostic)
      end
    end
  end
end

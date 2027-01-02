# frozen_string_literal: true

require "lutaml/model"
require "date"

module NextGraph
  module Projection
    # Amendment-state fold and Records of Updates (#39): update/amendment
    # records as typed Lutaml models (sequence, effective date, circular-
    # letter citation, change units), a pure fold that reconstructs the
    # edition state at amendment N from the base edition plus records, a
    # change package (diff between states), and the Records of Updates
    # artifact with pagination routes derived from node identity.
    module AmendmentFold
      CHANNEL = "amendment"
      SCHEMA_VERSION = "1"
      ACTIONS = %w[insert replace remove].freeze
      RECORD_KINDS = %w[amendment correction update].freeze
      ISO_DATE = /\A\d{4}-\d{2}-\d{2}\z/.freeze
      DEFAULT_ROUTE_PREFIX = "records-of-updates"
      DEFAULT_PER_PAGE = 25

      module_function

      def valid_iso_date?(value)
        return false unless value.to_s.match?(ISO_DATE)

        Date.iso8601(value.to_s)
        true
      rescue ArgumentError
        false
      end

      def slug_segment(text)
        value = text.to_s.downcase.gsub(/[^a-z0-9]+/, "-")
        value.gsub(/\A-+|-+\z/, "")
      end

      def slug(text)
        value = slug_segment(text)
        value.empty? ? "document" : value
      end

      def canonical_value(value)
        GraphCanonical.sorted(GraphCanonical.value(value))
      end

      # The circular-letter citation of an update record (e.g. an IHO
      # circular letter): its identifier, title, date, url and citation.
      class CircularLetterCitation < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :identifier, :string
        attribute :title, :string
        attribute :date, :string
        attribute :url, :string
        attribute :citation, :string

        key_value do
          map "identifier", to: :identifier
          map "title", to: :title
          map "date", to: :date
          map "url", to: :url
          map "citation", to: :citation
        end

        def label
          identifier.to_s.empty? ? citation.to_s : identifier.to_s
        end

        def validation_errors
          errors = []
          if identifier.to_s.strip.empty? &&
              title.to_s.strip.empty? &&
              citation.to_s.strip.empty?
            errors << "circular letter citation requires an identifier, title or citation"
          end
          if !date.to_s.strip.empty? &&
              !AmendmentFold.valid_iso_date?(date)
            errors << "circular letter date #{date.inspect} is not an ISO date (YYYY-MM-DD)"
          end
          errors
        end
      end

      # One change unit of an update record: the target node address and the
      # insert/replace/remove operation with its content fields.
      class UpdateChange < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :address, :string
        attribute :action, :string, default: "replace"
        attribute :id, :string
        attribute :kind, :string
        attribute :title, :string
        attribute :content_hash, :string
        attribute :attributes, :hash, default: -> { {} }
        attribute :variant, :hash, default: -> { {} }

        key_value do
          map "address", to: :address
          map "action", to: :action
          map "id", to: :id
          map "kind", to: :kind
          map "title", to: :title
          map "content_hash", to: :content_hash
          map "attributes", to: :attributes
          map "variant", to: :variant
        end

        def validation_errors
          errors = []
          if address.to_s.strip.empty?
            errors << "update change requires a target address"
          end
          unless ACTIONS.include?(action.to_s)
            errors << "update change action must be one of #{ACTIONS.join(', ')}, " \
              "got #{action.inspect}"
          end
          errors
        end
      end

      # An update/amendment record: its sequence, effective date, circular-
      # letter citation and change units.
      class UpdateRecord < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :id, :string
        attribute :address, :string
        attribute :title, :string
        attribute :sequence, :integer
        attribute :effective_date, :string
        attribute :circular_letter, CircularLetterCitation
        attribute :kind, :string, default: "amendment"
        attribute :amends, :string, collection: true, default: -> { [] }
        attribute :changes, UpdateChange, collection: true, default: -> { [] }
        attribute :edition, :string
        attribute :status, :string
        attribute :source_node, :string

        key_value do
          map "id", to: :id
          map "address", to: :address
          map "title", to: :title
          map "sequence", to: :sequence
          map "effective_date", to: :effective_date
          map "circular_letter", to: :circular_letter
          map "kind", to: :kind
          map "amends", to: :amends
          map "changes", to: :changes
          map "edition", to: :edition
          map "status", to: :status
          map "source_node", to: :source_node
        end

        def targets
          (Array(changes).map { |change| change.address.to_s } +
            Array(amends).map(&:to_s)).reject(&:empty?).uniq
        end

        def label
          text = title.to_s.strip
          return text unless text.empty?

          "Amendment #{sequence}"
        end

        def validation_errors
          errors = []
          if id.to_s.strip.empty?
            errors << "update record requires an id"
          end
          unless sequence.is_a?(Integer) && sequence.positive?
            errors << "update record #{id.inspect} sequence must be a positive " \
              "integer, got #{sequence.inspect}"
          end
          if effective_date.to_s.strip.empty?
            errors << "update record #{id.inspect} requires an effective_date"
          elsif !AmendmentFold.valid_iso_date?(effective_date)
            errors << "update record #{id.inspect} effective_date " \
              "#{effective_date.inspect} is not an ISO date (YYYY-MM-DD)"
          end
          unless RECORD_KINDS.include?(kind.to_s)
            errors << "update record #{id.inspect} kind must be one of " \
              "#{RECORD_KINDS.join(', ')}, got #{kind.inspect}"
          end
          if Array(changes).empty? && Array(amends).empty?
            errors << "update record #{id.inspect} affects no node " \
              "(declare changes or amends)"
          end
          if circular_letter
            circular_letter.validation_errors.each do |message|
              errors << "update record #{id.inspect}: #{message}"
            end
          end
          Array(changes).each do |change|
            change.validation_errors.each do |message|
              errors << "update record #{id.inspect}: #{message}"
            end
          end
          errors
        end
      end

      # One amendment applied to a node during the fold.
      class AppliedAmendment < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :sequence, :integer
        attribute :record_id, :string
        attribute :record_address, :string
        attribute :title, :string
        attribute :effective_date, :string
        attribute :circular_letter, CircularLetterCitation

        key_value do
          map "sequence", to: :sequence
          map "record_id", to: :record_id
          map "record_address", to: :record_address
          map "title", to: :title
          map "effective_date", to: :effective_date
          map "circular_letter", to: :circular_letter
        end
      end

      # One node of an edition state: its identity/content fields and the
      # amendment records applied to it.
      class StateNode < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :address, :string
        attribute :id, :string
        attribute :kind, :string
        attribute :title, :string
        attribute :content_hash, :string
        attribute :attributes, :hash, default: -> { {} }
        attribute :variant, :hash, default: -> { {} }
        attribute :applied, AppliedAmendment, collection: true,
                                             default: -> { [] }

        key_value do
          map "address", to: :address
          map "id", to: :id
          map "kind", to: :kind
          map "title", to: :title
          map "content_hash", to: :content_hash
          map "attributes", to: :attributes
          map "variant", to: :variant
          map "applied", to: :applied
        end

        def validation_errors
          errors = []
          if address.to_s.strip.empty?
            errors << "state node requires an address"
          end
          errors
        end

        # the node content without its applied-records provenance
        def state_signature
          {
            "address" => address.to_s,
            "id" => id.to_s,
            "kind" => kind.to_s,
            "title" => title.to_s,
            "content_hash" => content_hash.to_s,
            "attributes" => AmendmentFold.canonical_value(attributes || {}),
            "variant" => AmendmentFold.canonical_value(variant || {}),
          }
        end

        def applied_sequences
          Array(applied).map(&:sequence).compact.uniq.sort
        end
      end

      # The reconstructed edition state at an amendment sequence: the folded
      # nodes and the applied update records.
      class AmendmentState < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :schema_version, :string, default: "1"
        attribute :edition, :string
        attribute :through, :integer
        attribute :nodes, StateNode, collection: true, default: -> { [] }
        attribute :applied_records, UpdateRecord, collection: true,
                                                  default: -> { [] }

        key_value do
          map "schema_version", to: :schema_version
          map "edition", to: :edition
          map "through", to: :through
          map "nodes", to: :nodes
          map "applied_records", to: :applied_records
        end

        def node(address_or_id)
          key = address_or_id.to_s
          Array(nodes).find do |item|
            item.address.to_s == key || item.id.to_s == key
          end
        end

        def addresses
          Array(nodes).map { |item| item.address.to_s }.sort
        end

        def state_signatures
          Array(nodes)
            .map(&:state_signature)
            .sort_by { |signature| signature["address"] }
        end

        def state_digest
          GraphCanonical.digest(state_signatures)
        end

        # whether two states carry the same node content (applied-record
        # provenance is ignored)
        def matches?(other)
          other.is_a?(AmendmentState) &&
            state_digest == other.state_digest
        end
      end

      # One change of a change package: a node added, removed or modified
      # between two states.
      class NodeDiff < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :address, :string
        attribute :change, :string
        attribute :changed_fields, :string, collection: true,
                                             default: -> { [] }
        attribute :before, StateNode
        attribute :after, StateNode

        key_value do
          map "address", to: :address
          map "change", to: :change
          map "changed_fields", to: :changed_fields
          map "before", to: :before
          map "after", to: :after
        end
      end

      # The change package between two amendment states (a derived artifact).
      class ChangePackage < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :schema_version, :string, default: "1"
        attribute :edition, :string
        attribute :from_amendment, :integer
        attribute :to_amendment, :integer
        attribute :changes, NodeDiff, collection: true, default: -> { [] }

        key_value do
          map "schema_version", to: :schema_version
          map "edition", to: :edition
          map "from_amendment", to: :from_amendment
          map "to_amendment", to: :to_amendment
          map "changes", to: :changes
        end

        def summary
          counts = %w[added removed modified].each_with_object({}) do |change, map|
            map[change] = Array(changes).count { |item| item.change.to_s == change }
          end
          counts["total"] = Array(changes).size
          counts
        end
      end

      # One page of the Records of Updates artifact; its route is derived
      # from the edition identity and page number.
      class RouPage < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :number, :integer
        attribute :path, :string
        attribute :previous_path, :string
        attribute :next_path, :string
        attribute :entries, UpdateRecord, collection: true, default: -> { [] }

        key_value do
          map "number", to: :number
          map "path", to: :path
          map "previous_path", to: :previous_path
          map "next_path", to: :next_path
          map "entries", to: :entries
        end
      end

      # The pagination plan of the Records of Updates artifact.
      class RouPagination < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :identity, :string
        attribute :per_page, :integer
        attribute :page_count, :integer
        attribute :paths, :string, collection: true, default: -> { [] }

        key_value do
          map "identity", to: :identity
          map "per_page", to: :per_page
          map "page_count", to: :page_count
          map "paths", to: :paths
        end
      end

      # The Records of Updates derived artifact: the applied update records
      # in sequence order and their identity-derived pagination.
      class RecordsOfUpdates < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :schema_version, :string, default: "1"
        attribute :edition, :string
        attribute :title, :string, default: "Records of updates"
        attribute :identity, :string
        attribute :through, :integer
        attribute :records, UpdateRecord, collection: true, default: -> { [] }
        attribute :pages, RouPage, collection: true, default: -> { [] }
        attribute :pagination, RouPagination

        key_value do
          map "schema_version", to: :schema_version
          map "edition", to: :edition
          map "title", to: :title
          map "identity", to: :identity
          map "through", to: :through
          map "records", to: :records
          map "pages", to: :pages
          map "pagination", to: :pagination
        end

        def page(number)
          Array(pages).find { |page| page.number == number }
        end

        def record(sequence)
          Array(records).find { |record| record.sequence == sequence }
        end
      end

      # Extracts typed base nodes and update records from node contracts
      # (NodeContract / Projection::Node). Update-record nodes carry their
      # sequence/effective date/circular letter/changes in attributes.
      class Extractor
        Extraction = Struct.new(:base_nodes, :records, :edition,
                                keyword_init: true)

        UPDATE_RECORD_ATTRS = %w[sequence effective_date circular_letter
                                 changes amends record_kind].freeze

        def self.from_nodes(nodes)
          contracts = Array(nodes).map { |node| contract_for(node) }
          base_nodes = []
          records = []
          contracts.sort_by { |contract| [contract.address.to_s, contract.id.to_s] }.each do |contract|
            attrs = attributes_of(contract)
            if update_record_contract?(contract, attrs)
              records << record_from_contract(contract, attrs)
            else
              base_nodes << state_node_from_contract(contract)
            end
          end
          edition = base_nodes.map { |node| (node.variant || {})["edition"].to_s }
                              .find { |value| !value.empty? } ||
            records.map { |record| record.edition.to_s }.find { |value| !value.empty? }
          Extraction.new(base_nodes: base_nodes, records: records,
                         edition: edition)
        end

        def self.contract_for(node)
          case node
          when NextGraph::NodeContract then node
          when NextGraph::Projection::Node then node.contract
          else
            raise ArgumentError,
                  "amendment nodes must be NodeContract or " \
                  "Projection::Node instances, got #{node.class}"
          end
        end

        def self.attributes_of(contract)
          normalize(contract.attributes || {})
        end

        def self.normalize(value)
          case value
          when GraphRecord
            value.each_with_object({}) do |(key, item), map|
              map[key.to_s] = normalize(item)
            end
          when Hash
            value.each_with_object({}) do |(key, item), map|
              map[key.to_s] = normalize(item)
            end
          when Array
            value.map { |item| normalize(item) }
          else
            value
          end
        end

        def self.update_record_contract?(contract, attrs)
          return true if contract.kind.to_s == "update-record"
          return false unless attrs.key?("sequence")

          %w[effective_date circular_letter changes amends].any? do |key|
            attrs.key?(key)
          end
        end

        def self.state_node_from_contract(contract)
          attrs = attributes_of(contract)
          StateNode.new(
            address: address_of(contract),
            id: contract.id.to_s,
            kind: contract.kind.to_s,
            title: contract.title.to_s,
            content_hash: contract.content_hash,
            attributes: attrs,
            variant: normalize(contract.variants || {}),
            applied: [],
          )
        end

        def self.state_node_from_entry(entry)
          StateNode.new(
            address: entry.address.to_s.empty? ? entry.id.to_s : entry.address.to_s,
            id: entry.id.to_s,
            kind: entry.kind.to_s,
            title: entry.title.to_s,
            content_hash: entry.content_hash,
            attributes: normalize(entry.attributes || {}),
            variant: normalize(entry.variant || {}),
            applied: [],
          )
        end

        def self.state_node_from_parts(address:, id:, kind:, title:,
                                       content_hash: nil, attributes: {},
                                       variant: {})
          StateNode.new(
            address: address.to_s,
            id: id.to_s,
            kind: kind.to_s,
            title: title.to_s,
            content_hash: content_hash,
            attributes: normalize(attributes || {}),
            variant: normalize(variant || {}),
            applied: [],
          )
        end

        def self.record_from_contract(contract, attrs = nil)
          attrs ||= attributes_of(contract)
          relations = contract.relations.map do |relation|
            { "type" => relation.type.to_s, "target" => relation.target_id.to_s }
          end
          record_from_parts(
            attrs: attrs,
            id: contract.id.to_s,
            address: address_of(contract),
            title: contract.title.to_s,
            variant: normalize(contract.variants || {}),
            edition: contract.variant("edition").to_s,
            relations: relations,
            source_node: contract.address.to_s,
          )
        end

        def self.record_from_entry(entry)
          attrs = normalize(entry.attributes || {})
          return nil unless update_record_entry?(entry, attrs)

          record_from_parts(
            attrs: attrs,
            id: entry.id.to_s,
            address: entry.address.to_s.empty? ? entry.id.to_s : entry.address.to_s,
            title: entry.title.to_s,
            variant: normalize(entry.variant || {}),
            edition: (entry.variant || {})["edition"].to_s,
            relations: Array(entry.relations),
            source_node: entry.address.to_s,
          )
        end

        def self.update_record_entry?(entry, attrs)
          return true if entry.kind.to_s == "update-record"
          return false unless attrs.key?("sequence")

          %w[effective_date circular_letter changes amends].any? do |key|
            attrs.key?(key)
          end
        end

        def self.record_from_parts(attrs:, id:, address:, title:, variant:,
                                   edition:, relations: [], source_node: nil)
          sequence = integer_value(attrs["sequence"])
          changes = Array(attrs["changes"]).filter_map do |item|
            case item
            when UpdateChange then item
            when Hash then UpdateChange.from_hash(normalize(item))
            end
          end
          amends = Array(attrs["amends"]).map(&:to_s).reject(&:empty?)
          if amends.empty?
            amends = Array(relations).filter_map do |relation|
              relation_hash = normalize(relation)
              next unless relation_hash["type"].to_s == "derived-from"

              relation_hash["target"].to_s
            end.reject(&:empty?)
          end
          UpdateRecord.new(
            id: attrs["record_id"].to_s.empty? ? id : attrs["record_id"].to_s,
            address: address.to_s.empty? ? id : address.to_s,
            title: attrs["title"].to_s.empty? ? title : attrs["title"].to_s,
            sequence: sequence,
            effective_date: attrs["effective_date"].to_s.empty? ? attrs["date"] : attrs["effective_date"],
            circular_letter: citation_from(attrs["circular_letter"] || attrs["citation"]),
            kind: attrs["record_kind"].to_s.empty? ? "amendment" : attrs["record_kind"].to_s,
            amends: amends,
            changes: changes,
            edition: attrs["edition"].to_s.empty? ? edition : attrs["edition"].to_s,
            status: attrs["status"],
            source_node: attrs["source_node"].to_s.empty? ? source_node : attrs["source_node"].to_s,
          )
        end

        def self.citation_from(raw)
          case raw
          when nil then nil
          when CircularLetterCitation then raw
          when Hash then CircularLetterCitation.from_hash(normalize(raw))
          when String
            raw.strip.empty? ? nil : CircularLetterCitation.new(identifier: raw)
          end
        end

        def self.integer_value(value)
          return value if value.is_a?(Integer)
          return nil if value.nil? || value.to_s.strip.empty?

          Integer(value.to_s, 10)
        rescue ArgumentError
          nil
        end

        def self.address_of(contract)
          address = contract.address.to_s
          address.strip.empty? ? contract.id.to_s : address
        end
      end

      # The result of an amendment-state fold.
      class AmendmentFoldResult
        attr_reader :state, :base_state, :records, :diagnostics

        def initialize(state:, base_state:, records:, diagnostics:)
          @state = state
          @base_state = base_state
          @records = Array(records)
          @diagnostics = Array(diagnostics)
        end

        def valid?
          @diagnostics.none?(&:error?)
        end

        def to_report
          {
            "schema_version" => SCHEMA_VERSION,
            "state" => state.to_hash,
            "base_state" => base_state.to_hash,
            "records" => records.map(&:to_hash),
            "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
          }
        end
      end

      # The amendment-state fold operation: reconstruct the edition state at
      # amendment N from the base edition nodes and the update records.
      class Evaluate
        def self.call(base: nil, records: nil, nodes: nil, through: nil,
                      edition: nil)
          new(base: base, records: records, nodes: nodes, through: through,
              edition: edition).call
        end

        def initialize(base: nil, records: nil, nodes: nil, through: nil,
                       edition: nil)
          extracted = nodes ? Extractor.from_nodes(nodes) : nil
          @base_nodes = normalize_base(base || extracted&.base_nodes || [])
          @records = normalize_records(records || extracted&.records || [])
          @edition = edition || extracted&.edition
          @through_invalid = false
          @through = normalize_through(through)
        end

        def call
          diagnostics = []
          validate_base(diagnostics)
          validate_records(diagnostics)
          validate_through(diagnostics)
          base_state = base_state_for
          if diagnostics.any?(&:error?)
            return AmendmentFoldResult.new(
              state: base_state, base_state: base_state, records: [],
              diagnostics: diagnostics,
            )
          end

          state, applied = fold(diagnostics)
          AmendmentFoldResult.new(
            state: state,
            base_state: base_state,
            records: applied,
            diagnostics: diagnostics,
          )
        end

        private

        def error(message, code:, params: nil, remediation: nil)
          GraphDiagnostic.error(
            message, code: code, params: params, remediation: remediation,
            channel: AmendmentFold::CHANNEL,
          )
        end

        def warning(message, code:, params: nil, remediation: nil)
          GraphDiagnostic.warning(
            message, code: code, params: params, remediation: remediation,
            channel: AmendmentFold::CHANNEL,
          )
        end

        def normalize_base(items)
          Array(items).map do |item|
            case item
            when StateNode then copy_node(item)
            when NextGraph::NodeContract
              Extractor.state_node_from_contract(item)
            when NextGraph::Projection::Node
              Extractor.state_node_from_contract(item.contract)
            when Hash
              StateNode.from_hash(stringify(item))
            else
              raise ArgumentError,
                    "base nodes must be AmendmentFold::StateNode, " \
                    "NodeContract, Projection::Node or Hash, got #{item.class}"
            end
          end
        end

        def normalize_records(items)
          Array(items).map do |item|
            case item
            when UpdateRecord then item
            when NextGraph::NodeContract
              Extractor.record_from_contract(item)
            when NextGraph::Projection::Node
              Extractor.record_from_contract(item.contract)
            when Hash
              UpdateRecord.from_hash(stringify(item))
            else
              raise ArgumentError,
                    "update records must be AmendmentFold::UpdateRecord, " \
                    "NodeContract, Projection::Node or Hash, got #{item.class}"
            end
          end
        end

        def stringify(value)
          case value
          when Hash
            value.each_with_object({}) do |(key, item), map|
              map[key.to_s] = stringify(item)
            end
          when Array
            value.map { |item| stringify(item) }
          else
            value
          end
        end

        def normalize_through(value)
          return nil if value.nil? || value.to_s.strip.empty?
          return value if value.is_a?(Integer)

          Integer(value.to_s, 10)
        rescue ArgumentError
          @through_invalid = true
          nil
        end

        def base_state_for
          nodes = @base_nodes
                  .sort_by { |node| node.address.to_s }
                  .map { |node| copy_node(node) }
          AmendmentState.new(
            schema_version: SCHEMA_VERSION,
            edition: resolved_edition,
            through: nil,
            nodes: nodes,
            applied_records: [],
          )
        end

        def resolved_edition
          @edition ||
            @base_nodes.map { |node| (node.variant || {})["edition"].to_s }
                       .find { |value| !value.empty? } ||
            @records.map { |record| record.edition.to_s }
                    .find { |value| !value.empty? }
        end

        def validate_base(diagnostics)
          seen = {}
          @base_nodes.each do |node|
            node.validation_errors.each do |message|
              diagnostics << error(
                message, code: "mxg:amendment/invalid-node",
                params: { "node" => node.address.to_s },
              )
            end
            address = node.address.to_s
            next if address.empty?

            if seen.key?(address)
              diagnostics << error(
                "base edition declares node address #{address.inspect} more than once",
                code: "mxg:amendment/duplicate-node",
                params: { "address" => address },
              )
            else
              seen[address] = node
            end
          end
        end

        def validate_records(diagnostics)
          sequences = {}
          @records.each do |record|
            record.validation_errors.each do |message|
              diagnostics << error(
                message, code: "mxg:amendment/invalid-record",
                params: { "record" => record.id.to_s },
              )
            end
            if record.circular_letter.nil?
              diagnostics << warning(
                "update record #{record.id.inspect} has no circular-letter citation",
                code: "mxg:amendment/circular-letter-missing",
                params: { "record" => record.id.to_s,
                          "sequence" => record.sequence },
              )
            end
            sequence = record.sequence
            next unless sequence.is_a?(Integer) && sequence.positive?

            if sequences.key?(sequence)
              diagnostics << error(
                "update records #{sequences[sequence].inspect} and " \
                "#{record.id.inspect} share sequence #{sequence}",
                code: "mxg:amendment/duplicate-sequence",
                params: { "sequence" => sequence,
                          "records" => [sequences[sequence].to_s, record.id.to_s] },
              )
            else
              sequences[sequence] = record.id
            end
          end
        end

        def validate_through(diagnostics)
          if @through_invalid
            diagnostics << error(
              "amendment through sequence is not an integer",
              code: "mxg:amendment/invalid-through",
              params: { "through" => @through.inspect },
            )
            return
          end
          return if @through.nil?
          return if @records.any? { |record| record.sequence == @through }

          diagnostics << error(
            "no update record has sequence #{@through}",
            code: "mxg:amendment/unknown-amendment",
            params: { "through" => @through,
                      "sequences" => @records.map(&:sequence).compact.sort },
          )
        end

        def copy_node(node)
          StateNode.new(
            address: node.address.to_s,
            id: node.id.to_s,
            kind: node.kind.to_s,
            title: node.title.to_s,
            content_hash: node.content_hash,
            attributes: (node.attributes || {}).dup,
            variant: (node.variant || {}).dup,
            applied: Array(node.applied).dup,
          )
        end

        def fold(diagnostics)
          @nodes = {}
          @aliases = {}
          @base_nodes.each { |node| store_node(copy_node(node)) }
          applied_records = []

          @records
            .select do |record|
              record.sequence.is_a?(Integer) &&
                (@through.nil? || record.sequence <= @through)
            end
            .sort_by(&:sequence)
            .each do |record|
              applied = AppliedAmendment.new(
                sequence: record.sequence,
                record_id: record.id.to_s,
                record_address: record.address.to_s,
                title: record.title.to_s,
                effective_date: record.effective_date.to_s,
                circular_letter: record.circular_letter,
              )
              Array(record.changes).each do |change|
                apply_change(change, applied, diagnostics)
              end
              Array(record.amends).each do |reference|
                target = find_node(reference)
                if target.nil?
                  diagnostics << error(
                    "update record #{record.id.inspect} amends unknown node " \
                    "#{reference.inspect}",
                    code: "mxg:amendment/target-missing",
                    params: { "record" => record.id.to_s,
                              "sequence" => record.sequence,
                              "target" => reference.to_s },
                  )
                else
                  store_node(append_applied(target, applied))
                end
              end
              applied_records << record
            end

          state = AmendmentState.new(
            schema_version: SCHEMA_VERSION,
            edition: resolved_edition,
            through: @through || applied_records.map(&:sequence).compact.max,
            nodes: @nodes.values.sort_by { |node| node.address.to_s },
            applied_records: applied_records.sort_by(&:sequence),
          )
          [state, applied_records.sort_by(&:sequence)]
        end

        def apply_change(change, applied, diagnostics)
          action = change.action.to_s
          target = find_node(change.address)
          case action
          when "insert"
            if target
              diagnostics << error(
                "update change inserts #{change.address.inspect} but the node " \
                "already exists",
                code: "mxg:amendment/conflict",
                params: { "target" => change.address.to_s,
                          "sequence" => applied.sequence },
              )
            else
              store_node(
                StateNode.new(
                  address: change.address.to_s,
                  id: change.id.to_s.empty? ? change.address.to_s : change.id.to_s,
                  kind: change.kind.to_s,
                  title: change.title.to_s,
                  content_hash: change.content_hash,
                  attributes: normalized_hash(change.attributes),
                  variant: normalized_hash(change.variant),
                  applied: [applied],
                ),
              )
            end
          when "replace"
            if target.nil?
              diagnostics << error(
                "update change replaces unknown node #{change.address.inspect}",
                code: "mxg:amendment/target-missing",
                params: { "target" => change.address.to_s,
                          "sequence" => applied.sequence },
              )
              return
            end
            updated = StateNode.new(
              address: target.address.to_s,
              id: change.id.to_s.empty? ? target.id.to_s : change.id.to_s,
              kind: change.kind.to_s.empty? ? target.kind.to_s : change.kind.to_s,
              title: change.title.nil? ? target.title.to_s : change.title.to_s,
              content_hash: change.content_hash.nil? ? target.content_hash : change.content_hash,
              attributes: (target.attributes || {}).merge(normalized_hash(change.attributes)),
              variant: (target.variant || {}).merge(normalized_hash(change.variant)),
              applied: append_applied_list(target, applied),
            )
            if updated.id.to_s != target.id.to_s
              @aliases.delete(target.id.to_s)
            end
            store_node(updated)
          when "remove"
            if target.nil?
              diagnostics << error(
                "update change removes unknown node #{change.address.inspect}",
                code: "mxg:amendment/target-missing",
                params: { "target" => change.address.to_s,
                          "sequence" => applied.sequence },
              )
            else
              remove_node(target.address.to_s)
            end
          end
        end

        def normalized_hash(value)
          Extractor.normalize(value.is_a?(Hash) ? value : {})
        end

        def append_applied(target, applied)
          StateNode.new(
            address: target.address.to_s,
            id: target.id.to_s,
            kind: target.kind.to_s,
            title: target.title.to_s,
            content_hash: target.content_hash,
            attributes: (target.attributes || {}).dup,
            variant: (target.variant || {}).dup,
            applied: append_applied_list(target, applied),
          )
        end

        def append_applied_list(target, applied)
          list = Array(target.applied).dup
          duplicate = list.any? do |item|
            item.sequence == applied.sequence &&
              item.record_id.to_s == applied.record_id.to_s
          end
          list << applied unless duplicate
          list
        end

        def store_node(node)
          address = node.address.to_s
          @nodes[address] = node
          @aliases[address] = address
          id = node.id.to_s
          @aliases[id] = address unless id.strip.empty?
        end

        def remove_node(address)
          @nodes.delete(address)
          @aliases.delete_if { |_, target| target == address }
        end

        def find_node(reference)
          key = reference.to_s
          return nil if key.strip.empty?

          address = @aliases[key] || key
          @nodes[address]
        end
      end

      # The change package result.
      class ChangePackageResult
        attr_reader :package, :diagnostics

        def initialize(package:, diagnostics:)
          @package = package
          @diagnostics = Array(diagnostics)
        end

        def valid?
          @diagnostics.none?(&:error?)
        end

        def to_report
          {
            "schema_version" => SCHEMA_VERSION,
            "package" => package.to_hash,
            "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
          }
        end
      end

      # Computes the change package (diff) between two amendment states.
      class ChangePackageDiff
        FIELDS = %w[id kind title content_hash attributes variant].freeze

        def self.call(from:, to:)
          new(from: from, to: to).call
        end

        def initialize(from:, to:)
          unless from.is_a?(AmendmentState) && to.is_a?(AmendmentState)
            raise ArgumentError,
                  "change package diff requires two AmendmentState instances"
          end

          @from = from
          @to = to
        end

        def call
          diagnostics = []
          before_nodes = valid_state_nodes(@from, "from", diagnostics)
          after_nodes = valid_state_nodes(@to, "to", diagnostics)
          addresses = (before_nodes.keys + after_nodes.keys).uniq.sort
          changes = addresses.filter_map do |address|
            before_node = before_nodes[address]
            after_node = after_nodes[address]
            diff_for(address, before_node, after_node)
          end
          package = ChangePackage.new(
            schema_version: SCHEMA_VERSION,
            edition: @to.edition.to_s.empty? ? @from.edition : @to.edition,
            from_amendment: @from.through,
            to_amendment: @to.through,
            changes: changes,
          )
          ChangePackageResult.new(package: package, diagnostics: diagnostics)
        end

        private

        def valid_state_nodes(state, label, diagnostics)
          nodes = {}
          Array(state.nodes).each do |node|
            address = node.address.to_s
            if address.strip.empty?
              diagnostics << GraphDiagnostic.error(
                "#{label} state has a node without an address",
                code: "mxg:amendment/invalid-state",
                params: { "state" => label },
                channel: AmendmentFold::CHANNEL,
              )
              next
            end
            if nodes.key?(address)
              diagnostics << GraphDiagnostic.error(
                "#{label} state declares node address #{address.inspect} more than once",
                code: "mxg:amendment/duplicate-node",
                params: { "state" => label, "address" => address },
                channel: AmendmentFold::CHANNEL,
              )
            else
              nodes[address] = node
            end
          end
          nodes
        end

        def diff_for(address, before_node, after_node)
          if before_node.nil?
            return NodeDiff.new(address: address, change: "added",
                                after: after_node)
          end
          if after_node.nil?
            return NodeDiff.new(address: address, change: "removed",
                                before: before_node)
          end

          changed = FIELDS.select do |field|
            field_changed?(before_node, after_node, field)
          end
          return nil if changed.empty?

          NodeDiff.new(
            address: address, change: "modified", changed_fields: changed,
            before: before_node, after: after_node,
          )
        end

        def field_changed?(before_node, after_node, field)
          before_value = field_value(before_node, field)
          after_value = field_value(after_node, field)
          if %w[attributes variant].include?(field)
            AmendmentFold.canonical_value(before_value || {}) !=
              AmendmentFold.canonical_value(after_value || {})
          else
            before_value.to_s != after_value.to_s
          end
        end

        def field_value(node, field)
          node.public_send(field)
        end
      end

      # The Records of Updates artifact result.
      class RouArtifactResult
        attr_reader :artifact, :diagnostics

        def initialize(artifact:, diagnostics:)
          @artifact = artifact
          @diagnostics = Array(diagnostics)
        end

        def valid?
          @diagnostics.none?(&:error?)
        end

        def to_report
          {
            "schema_version" => SCHEMA_VERSION,
            "artifact" => artifact.to_hash,
            "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
          }
        end
      end

      # Builds the Records of Updates artifact with identity-derived routes
      # and pagination.
      class RecordsOfUpdatesBuilder
        def self.call(records:, edition: nil, identity: nil, through: nil,
                      per_page: DEFAULT_PER_PAGE,
                      route_prefix: DEFAULT_ROUTE_PREFIX)
          new(records: records, edition: edition, identity: identity,
              through: through, per_page: per_page,
              route_prefix: route_prefix).call
        end

        def initialize(records:, edition: nil, identity: nil, through: nil,
                       per_page: DEFAULT_PER_PAGE,
                       route_prefix: DEFAULT_ROUTE_PREFIX)
          @records = Array(records)
          @edition = edition
          @identity = identity
          @through = normalize_integer(through)
          @through_invalid = @through.nil? && !through.nil? &&
            !through.to_s.strip.empty?
          @per_page = normalize_integer(per_page)
          @route_prefix = route_prefix.to_s.strip.sub(%r{/+\z}, "")
        end

        def call
          diagnostics = []
          validate(diagnostics)
          selected = select_records
          identity = resolved_identity(selected)
          pagination, pages = build_pagination(selected, identity, diagnostics)
          artifact = RecordsOfUpdates.new(
            schema_version: SCHEMA_VERSION,
            edition: @edition.to_s.empty? ? selected.map { |record| record.edition.to_s }.find { |value| !value.empty? } : @edition.to_s,
            title: "Records of updates",
            identity: identity,
            through: @through || selected.map(&:sequence).compact.max,
            records: selected,
            pages: pages,
            pagination: pagination,
          )
          RouArtifactResult.new(artifact: artifact, diagnostics: diagnostics)
        end

        private

        def normalize_integer(value)
          return nil if value.nil? || value.to_s.strip.empty?
          return value if value.is_a?(Integer)

          Integer(value.to_s, 10)
        rescue ArgumentError
          nil
        end

        def validate(diagnostics)
          if @through_invalid
            diagnostics << error(
              "records-of-updates through must be an integer sequence",
              code: "mxg:amendment/invalid-pagination",
              params: { "through" => @through.inspect },
            )
          end
          if @per_page.nil? || @per_page <= 0
            diagnostics << error(
              "records-of-updates per_page must be a positive integer",
              code: "mxg:amendment/invalid-pagination",
              params: { "per_page" => @per_page.inspect },
            )
          end
          if @route_prefix.empty?
            diagnostics << error(
              "records-of-updates route_prefix must not be empty",
              code: "mxg:amendment/invalid-pagination",
              params: { "route_prefix" => @route_prefix },
            )
          end
          sequences = {}
          @records.each do |record|
            record.validation_errors.each do |message|
              diagnostics << error(
                message, code: "mxg:amendment/invalid-record",
                params: { "record" => record.id.to_s },
              )
            end
            sequence = record.sequence
            next unless sequence.is_a?(Integer) && sequence.positive?

            if sequences.key?(sequence)
              diagnostics << error(
                "update records #{sequences[sequence].inspect} and " \
                "#{record.id.inspect} share sequence #{sequence}",
                code: "mxg:amendment/duplicate-sequence",
                params: { "sequence" => sequence },
              )
            else
              sequences[sequence] = record.id
            end
          end
        end

        def select_records
          selected = @records.select do |record|
            record.sequence.is_a?(Integer) &&
              (@through.nil? || record.sequence <= @through)
          end
          selected.sort_by { |record| record.sequence || 0 }
        end

        def resolved_identity(selected)
          candidate = @identity.to_s.strip
          candidate = @edition.to_s.strip if candidate.empty?
          if candidate.empty?
            candidate = selected.map { |record| record.edition.to_s }
                                .find { |value| !value.empty? }
          end
          if candidate.nil? || candidate.empty?
            candidate = selected.first&.address.to_s
          end
          candidate = candidate.to_s
          candidate = AmendmentFold::DEFAULT_ROUTE_PREFIX if candidate.strip.empty?
          candidate
        end

        def build_pagination(selected, identity, diagnostics)
          if @per_page.nil? || @per_page <= 0 || @route_prefix.empty?
            return [RouPagination.new(
              identity: identity, per_page: @per_page || 0,
              page_count: 0, paths: [],
            ), []]
          end

          page_count = selected.empty? ? 0 : (selected.size.to_f / @per_page).ceil
          identity_slug = AmendmentFold.slug(identity)
          paths = (1..page_count).map do |number|
            if page_count == 1
              "#{@route_prefix}/#{identity_slug}.html"
            else
              "#{@route_prefix}/#{identity_slug}/#{number}.html"
            end
          end
          pages = paths.each_with_index.map do |path, index|
            number = index + 1
            RouPage.new(
              number: number,
              path: path,
              previous_path: index.positive? ? paths[index - 1] : nil,
              next_path: index + 1 < paths.size ? paths[index + 1] : nil,
              entries: selected.slice(index * @per_page, @per_page) || [],
            )
          end
          if pages.any? { |page| !page.path.to_s.empty? } && paths.uniq.size != paths.size
            diagnostics << error(
              "records-of-updates pagination produced duplicate routes",
              code: "mxg:amendment/duplicate-route",
              params: { "paths" => paths },
            )
          end
          [
            RouPagination.new(
              identity: identity, per_page: @per_page,
              page_count: page_count, paths: paths,
            ),
            pages,
          ]
        end

        def error(message, code:, params: nil, remediation: nil)
          GraphDiagnostic.error(
            message, code: code, params: params, remediation: remediation,
            channel: AmendmentFold::CHANNEL,
          )
        end
      end

      # The combined amendment artifact result: folded state, Records of
      # Updates artifact and change package.
      class AmendmentArtifactsResult
        attr_reader :state, :records_of_updates, :change_package, :diagnostics

        def initialize(state:, records_of_updates:, change_package:,
                       diagnostics:)
          @state = state
          @records_of_updates = records_of_updates
          @change_package = change_package
          @diagnostics = Array(diagnostics)
        end

        def valid?
          @diagnostics.none?(&:error?)
        end

        def to_report
          {
            "schema_version" => SCHEMA_VERSION,
            "state" => state.to_hash,
            "records_of_updates" => records_of_updates.to_hash,
            "change_package" => change_package.to_hash,
            "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
          }
        end
      end

      # Builds all amendment-derived artifacts for one fold: the folded state,
      # the Records of Updates artifact and the change package.
      class Artifacts
        def self.call(base: nil, records: nil, nodes: nil, through: nil,
                      edition: nil, identity: nil,
                      per_page: DEFAULT_PER_PAGE,
                      route_prefix: DEFAULT_ROUTE_PREFIX)
          fold = Evaluate.call(
            base: base, records: records, nodes: nodes,
            through: through, edition: edition,
          )
          diagnostics = fold.diagnostics.dup
          diff = ChangePackageDiff.call(from: fold.base_state, to: fold.state)
          diagnostics.concat(diff.diagnostics)
          identity = [identity, edition, fold.state.edition,
                      fold.base_state.nodes.first&.id]
                     .map { |value| value.to_s.strip }
                     .find { |value| !value.empty? } ||
            AmendmentFold::DEFAULT_ROUTE_PREFIX
          rou = RecordsOfUpdatesBuilder.call(
            records: fold.records,
            edition: edition || fold.state.edition,
            identity: identity,
            through: fold.state.through,
            per_page: per_page,
            route_prefix: route_prefix,
          )
          diagnostics.concat(rou.diagnostics)
          AmendmentArtifactsResult.new(
            state: fold.state,
            records_of_updates: rou.artifact,
            change_package: diff.package,
            diagnostics: diagnostics,
          )
        end
      end

      # The derive-stage transform: reconstructs the amendment state of the
      # selected entries at amendment N, drops update-record entries and
      # contributes the OutputModel-level amendments derived view (folded
      # state, Records of Updates and change package).
      class Transform
        include DerivedViewTransform

        NAME = "fold-amendment-state"
        PARAMETERS = %w[through attribute drop_records per_page identity
                        route_prefix].freeze

        def initialize(parameters: {})
          @through = parse_through(parameters["through"] || parameters[:through])
          @attribute = (parameters["attribute"] || parameters[:attribute] ||
                        "amendment_state").to_s
          @drop_records = parse_bool(
            parameters.key?("drop_records") ? parameters["drop_records"] : parameters[:drop_records],
            default: true,
          )
          @per_page = parse_per_page(
            parameters.key?("per_page") ? parameters["per_page"] : parameters[:per_page],
          )
          @identity = (parameters["identity"] || parameters[:identity]).to_s
          route_prefix = parameters["route_prefix"] || parameters[:route_prefix]
          @route_prefix = route_prefix.to_s.empty? ? DEFAULT_ROUTE_PREFIX : route_prefix.to_s
        end

        def apply(entries, _context)
          base_nodes, base_entries, records, record_entries =
            partition_entries(entries)
          @applied = true
          @last_base_nodes = base_nodes
          @last_records = records
          result = Evaluate.call(
            base: base_nodes, records: records, through: @through,
          )
          by_reference = {}
          result.state.nodes.each do |node|
            by_reference[node.address.to_s] = node
            by_reference[node.id.to_s] = node unless node.id.to_s.empty?
          end

          used = {}
          folded = []
          base_entries.each do |entry|
            node = by_reference[entry.address.to_s] || by_reference[entry.id.to_s]
            next if node.nil?

            used[node.address.to_s] = true
            folded << entry_from_state(node, entry)
          end
          result.state.nodes.each do |node|
            next if used[node.address.to_s]

            folded << entry_from_state(node, nil)
          end
          folded.concat(record_entries) unless @drop_records
          folded
        end

        # The OutputModel-level amendments view: the folded state, the
        # identity-derived Records of Updates artifact and the change package.
        # The fold is scoped to the entries the projection selected (so
        # variant bindings, kind filters and compose scope the derived state
        # the same way they scope the entries); a standalone
        # DerivedViews.build falls back to its entries or nodes.
        def derived_view(entries, context)
          base_nodes, records = extracted_scope(entries, context)
          artifacts = Artifacts.call(
            base: base_nodes, records: records, through: @through,
            per_page: @per_page, identity: @identity,
            route_prefix: @route_prefix,
          )
          DerivedViewResult.new(
            kind: "amendments",
            report: {
              "state" => artifacts.state.to_hash,
              "records_of_updates" => artifacts.records_of_updates.to_hash,
              "change_package" => artifacts.change_package.to_hash,
              "valid" => artifacts.valid?,
            },
            diagnostics: artifacts.diagnostics,
          )
        end

        private

        # splits the entries into the state-node entries and the update-record
        # entries, returning [base_nodes, base_entries, records,
        # record_entries]
        def partition_entries(entries)
          records = []
          record_entries = []
          base_entries = []
          Array(entries).each do |entry|
            record = Extractor.record_from_entry(entry)
            if record
              records << record
              record_entries << entry
            else
              base_entries << entry
            end
          end
          base_nodes = base_entries.map do |entry|
            Extractor.state_node_from_entry(entry)
          end
          [base_nodes, base_entries, records, record_entries]
        end

        # the base nodes and update records the derived view folds: the
        # projection scope captured by apply, else the supplied entries, else
        # the supplied graph nodes
        def extracted_scope(entries, context)
          if @applied
            return [@last_base_nodes || [], @last_records || []]
          end

          [Array(entries), Array(context&.entries)].each do |list|
            next if list.empty?

            base_nodes, _base_entries, records, = partition_entries(list)
            return [base_nodes, records]
          end
          nodes = Array(context&.nodes)
          return [[], []] if nodes.empty?

          extracted = Extractor.from_nodes(nodes)
          [extracted.base_nodes, extracted.records]
        end

        def parse_per_page(value)
          return AmendmentFold::DEFAULT_PER_PAGE if value.nil? || value.to_s.strip.empty?

          number = value.is_a?(Integer) ? value : Integer(value.to_s, 10)
          unless number.positive?
            raise ArgumentError, "per_page must be a positive integer"
          end

          number
        rescue ArgumentError
          raise ArgumentError, "per_page must be a positive integer"
        end

        def parse_through(value)
          return nil if value.nil? || value.to_s.strip.empty?
          return value if value.is_a?(Integer)

          number = Integer(value.to_s, 10)
          raise ArgumentError, "through must be a positive amendment sequence" unless number.positive?

          number
        rescue ArgumentError
          raise ArgumentError, "through must be a positive amendment sequence"
        end

        def parse_bool(value, default:)
          return default if value.nil? || value.to_s.strip.empty?

          %w[true yes 1].include?(value.to_s.strip.downcase)
        end

        def entry_from_state(node, original)
          entry = NextGraph::Projection::Entry.new(
            id: node.id.to_s,
            kind: node.kind.to_s,
            family: original ? original.family : "",
            address: node.address.to_s,
            title: node.title.to_s,
            variant: node.variant || {},
            aliases: original ? original.aliases : [],
            content_hash: node.content_hash,
            attributes: node.attributes || {},
            ancestors: original ? original.ancestors : [],
            relations: original ? original.relations : [],
          )
          entry.set_derived(@attribute, node.to_hash)
          entry
        end
      end
    end
  end
end

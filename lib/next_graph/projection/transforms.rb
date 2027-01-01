# frozen_string_literal: true

module NextGraph
  module Projection
    # The derive-stage transform context: all wrapped nodes of the source
    # graph and the entries selected so far.
    TransformContext = Struct.new(:nodes, :entries, keyword_init: true)

    # The registered derive transforms (#13/#22): named transforms with
    # typed parameters. Adding a transform is registration.
    class Transforms
      class << self
        def registry
          @registry ||= {
            FoldAmendments::NAME => FoldAmendments,
            IndexByKind::NAME => IndexByKind,
            AmendmentFold::Transform::NAME => AmendmentFold::Transform,
            LocaleVariants::Transform::NAME => LocaleVariants::Transform,
            Formula::Transform::NAME => Formula::Transform,
          }
        end

        def register(name, klass)
          registry[name.to_s] = klass
        end

        def lookup(name)
          registry[name.to_s]
        end

        def names
          registry.keys.sort
        end
      end

      # The amendment-state fold (#22): reconstruct the amendment state of
      # a base node from the amendment records that amend it (relations of
      # type `relation`, default "amends") and drop the amendment records
      # from the selected entries — amendment state expressed as a derive
      # transform.
      class FoldAmendments
        NAME = "fold-amendments"
        PARAMETERS = %w[relation attribute].freeze

        def initialize(parameters: {})
          @relation = (parameters["relation"] || "amends").to_s
          @attribute = (parameters["attribute"] || "amendment_state").to_s
        end

        def apply(entries, context)
          selected = entries.each_with_object({}) do |entry, map|
            map[entry.id] = entry
            map[entry.address] = entry
          end
          amended_ids = {}
          context.nodes.each do |node|
            node.relations.each do |relation|
              next unless relation.type.to_s == @relation

              base = selected[relation.target.to_s]
              next unless base

              amended_ids[node.id] = true
              base.append_derived(@attribute, amendment_record(node, relation))
            end
          end
          entries.reject { |entry| amended_ids[entry.id] }
        end

        private

        def amendment_record(node, relation)
          {
            "id" => node.id,
            "kind" => node.kind,
            "address" => node.address,
            "variant" => node.variants,
            "attributes" => node.attributes,
            "relation" => relation.type.to_s,
            "role" => relation.role,
          }.compact
        end
      end

      # An index derived listing: attaches a kind → entry ids index to every
      # entry under the configured attribute name.
      class IndexByKind
        NAME = "index-by-kind"
        PARAMETERS = %w[attribute].freeze

        def initialize(parameters: {})
          @attribute = (parameters["attribute"] || "kind_index").to_s
        end

        def apply(entries, context)
          index = context.nodes.each_with_object({}) do |node, map|
            (map[node.kind] ||= []) << node.id
          end
          entries.each { |entry| entry.set_derived(@attribute, index) }
          entries
        end
      end
    end
  end
end

# frozen_string_literal: true

require "liquid"

module NextGraph
  module Plugins
    class Datastruct
      module Liquid
        # `{% keyiterator collection, name %} ... {% endkeyiterator %}`:
        # renders the block body once per item of +collection+ (the keys of
        # a Hash, else the enumerable itself), binding +name+ to the item
        # and `index` to its position.
        class KeyIterator < ::Liquid::Block
          def initialize(tag_name, markup, tokens)
            super
            @context_name, @var_name = markup.split(",").map(&:strip)
          end

          def render(context)
            collection = context[@context_name]
            items = enumerable_items(collection)
            result = +""
            items.each.with_index do |item, index|
              context["index"] = index
              context[@var_name] = item
              result << super
            end
            result
          end

          private

          def enumerable_items(collection)
            case collection
            when Hash then collection.keys
            else collection
            end
          end
        end
      end
    end
  end
end

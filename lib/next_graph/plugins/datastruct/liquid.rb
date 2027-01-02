# frozen_string_literal: true

module NextGraph
  module Plugins
    class Datastruct
      # The plugin's custom Liquid tags and filters. They are self-contained
      # (Liquid and the Ruby standard library only) and namespaced on the
      # family so they never collide with Liquid's own registries or with
      # the legacy metanorma-plugin-datastruct gem.
      module Liquid
        autoload :KeyIterator,
                 "next_graph/plugins/datastruct/liquid/key_iterator"
        autoload :NestedContextBlock,
                 "next_graph/plugins/datastruct/liquid/nested_context_block"
        autoload :WithYamlNestedContext,
                 "next_graph/plugins/datastruct/liquid/with_yaml_nested_context"
        autoload :WithJsonNestedContext,
                 "next_graph/plugins/datastruct/liquid/with_json_nested_context"
        autoload :Filters,
                 "next_graph/plugins/datastruct/liquid/filters"
      end
    end
  end
end

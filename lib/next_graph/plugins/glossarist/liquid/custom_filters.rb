# frozen_string_literal: true

module NextGraph
  module Plugins
    class Glossarist < Plugin
      module Liquid
        module CustomFilters
          autoload :Filters,
                   "next_graph/plugins/glossarist/liquid/custom_filters/filters"
        end
      end
    end
  end
end

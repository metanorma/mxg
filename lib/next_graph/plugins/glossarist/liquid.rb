# frozen_string_literal: true

require "liquid"

module NextGraph
  module Plugins
    class Glossarist < Plugin
      module Liquid
        autoload :LocalFileSystem,
                 "next_graph/plugins/glossarist/liquid/multiply_local_file_system"
        autoload :ManagedConceptDataDrop,
                 "next_graph/plugins/glossarist/liquid/drops/managed_concept_data_drop"
        autoload :ManagedConceptDrop,
                 "next_graph/plugins/glossarist/liquid/drops/managed_concept_drop"
        autoload :LocalizationCollectionDrop,
                 "next_graph/plugins/glossarist/liquid/drops/localization_collection_drop"
        autoload :PolyfillIndexedAccess,
                 "next_graph/plugins/glossarist/liquid/drop_bracket_access"
        autoload :WithGlossaristContext,
                 "next_graph/plugins/glossarist/liquid/custom_blocks/with_glossarist_context"
        autoload :CustomFilters,
                 "next_graph/plugins/glossarist/liquid/custom_filters"
        autoload :PluginEnvironment,
                 "next_graph/plugins/glossarist/liquid/plugin_environment"
      end
    end
  end
end

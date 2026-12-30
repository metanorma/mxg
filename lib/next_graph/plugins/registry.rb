# frozen_string_literal: true

module NextGraph
  module Plugins
    # The registry of plugin families. Families are instantiated on first
    # access from the autoloaded family class named in FAMILY_CLASSES;
    # there is no separate registration step or load-time side effect.
    class Registry
      def initialize
        @plugins = {}
      end

      def names
        Plugins::FAMILIES
      end

      def plugin(name)
        key = name.to_s
        return @plugins[key] if @plugins.key?(key)
        return nil unless names.include?(key)

        klass = Plugins.family_class(key)
        @plugins[key] = klass.new
      end

      def plugins
        names.filter_map.with_index do |name, index|
          plugin = plugin(name)
          [plugin, index] if plugin
        end.sort_by { |plugin, index| [plugin.priority, index] }
          .map(&:first)
      end

      def for_processor(processor_name)
        plugins.find { |plugin| plugin.provides_processor?(processor_name) }
      end

      def preprocess_source(text, context)
        plugins.reduce(text) do |current, plugin|
          plugin.preprocess_source(current, context)
        end
      end

      def postprocess_core(core, context)
        plugins.reduce(core) do |current, plugin|
          plugin.postprocess_core(current, context)
        end
      end
    end
  end
end

# frozen_string_literal: true

require "set"

module NextGraph
  module Plugins
    class Glossarist < Plugin
      module Liquid
        # The plugin's Liquid environment in the Ractor that renders.
        #
        # Liquid's process-global registration surface is closed in non-main
        # Ractors, and the host may hand a worker a bare default environment.
        # The plugin therefore renders through its own per-Ractor environment:
        # the context tag and filter set are registered on an environment the
        # plugin owns, over a strainer template built at load time in the main
        # Ractor, so nothing in Liquid's default environment is mutated and
        # rendering works in every Ractor.
        #
        # @see https://github.com/metanorma/metanorma-plugin-glossarist/issues/128
        module PluginEnvironment
          # Per-Ractor storage key of the plugin's environment.
          KEY = :next_graph_glossarist_liquid_environment

          # Everything the plugin's templates may call as a filter.
          FILTERS = [
            ::Liquid::StandardFilters,
            NextGraph::Plugins::Glossarist::Liquid::CustomFilters::Filters,
          ].freeze

          # The invokable filter method names of {FILTERS}, computed at load
          # time because a worker can neither read the class ivar Liquid would
          # build nor add a filter to it.
          FILTER_METHOD_NAMES = FILTERS.each_with_object(::Set.new) do |filter, acc|
            acc.merge(filter.public_instance_methods.map(&:to_s))
          end.freeze

          # Builds the strainer template every environment renders through.
          # Its filter set is complete before any worker spawns.
          def self.build_strainer_template
            klass = Class.new(::Liquid::StrainerTemplate)
            FILTERS.each { |filter| klass.include(filter) }
            names = Ractor.make_shareable(FILTER_METHOD_NAMES)
            filter_methods = Ractor.make_shareable(proc { names })
            klass.define_singleton_method(:filter_methods, &filter_methods)
            klass
          end
          private_class_method :build_strainer_template

          # The strainer template of the plugin's environment.
          STRAINER_TEMPLATE = build_strainer_template

          class << self
            # The environment the current Ractor renders through.
            def current
              Ractor.current[KEY] ||= build
            end

            # The plugin's environment for this Ractor: the context tag
            # registered on the Ractor's own environment, over the shared
            # strainer template.
            def build
              environment = ::Liquid::Environment.new
              environment.register_tag(WithGlossaristContext::TAG_NAME,
                                       WithGlossaristContext)
              environment.strainer_template = STRAINER_TEMPLATE
              environment
            end
          end
        end
      end
    end
  end
end

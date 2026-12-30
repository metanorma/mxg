# frozen_string_literal: true

module NextGraph
  module Projection
    # One projection definition together with the configuration context it
    # was declared in (#13/#15): its parameter bindings (resolved from the
    # configuration's variants and parameter defaults), the profiles its
    # label / present / emit references resolve against, and its source.
    class Declaration
      SOURCE_CONFIG = "config"
      SOURCE_RENDERING = "rendering-configuration"

      attr_reader :definition, :source, :bindings, :profiles, :origin

      def initialize(definition:, source:, bindings: {}, profiles: {},
                     origin: nil)
        @definition = definition
        @source = source.to_s
        @bindings = (bindings || {}).transform_keys(&:to_s)
        @profiles = profiles || {}
        @origin = origin ||
          (definition.respond_to?(:origin) ? definition.origin : nil)
      end

      def name
        definition.name.to_s
      end

      def report
        {
          "name" => name,
          "source" => source,
          "origin" => origin&.position,
          "definition" => definition.report,
        }.compact
      end
    end
  end
end

# frozen_string_literal: true

module NextGraph
  module Plugins
    # Base class for a plugin family. A family declares its plugin name
    # and the graph processors whose models it provides, then overrides
    # whichever document hooks it needs.
    #
    # `preprocess_source(text, context)` receives the AsciiDoc source text
    # before ceradoc parses it; `postprocess_core(core, context)` receives
    # the parsed CoreModel after the whole document (includes resolved) is
    # assembled. Both return their argument unchanged by default.
    class Plugin
      class << self
        def plugin_name(value = nil)
          @plugin_name = value.to_s if value
          @plugin_name
        end

        def processor_names(*names)
          @processor_names = names.map(&:to_s) unless names.empty?
          @processor_names || [plugin_name].compact
        end

        # Hook run order: lower priority runs earlier (the Ceradoc hook
        # priority convention). Families at the same priority keep the
        # FAMILIES declaration order.
        def priority(value = nil)
          @priority = value if value
          @priority || 100
        end
      end

      def name
        self.class.plugin_name
      end

      def processor_names
        self.class.processor_names
      end

      def priority
        self.class.priority
      end

      def provides_processor?(processor_name)
        processor_names.include?(processor_name.to_s)
      end

      def preprocess_source(text, _context)
        text
      end

      def postprocess_core(core, _context)
        core
      end
    end
  end
end

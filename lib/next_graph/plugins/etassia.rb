# frozen_string_literal: true

require_relative "plugin"

module NextGraph
  module Plugins
    # The etassia plugin family: the `[plantuml]`, `[sirena]` and
    # `plantuml_image::file.puml[]` diagram directives expanded into AsciiDoc
    # image blocks before ceradoc parses the source, rendered with Etassia
    # (SVG, pure Ruby). When the etassia engine gem is not loadable the
    # family still loads and preprocesses: diagram blocks fall back to
    # `[source,plantuml]` listings and `[sirena]` to a pass block carrying
    # the diagnostic.
    #
    # Public API for the `etassia.render` action:
    #
    #   plugin = NextGraph::Plugins.plugin("etassia")
    #   plugin.available?  # => true when the etassia gem loads
    #   plugin.expand_includes(source, includedirs: [...])
    #                      # => PlantUML source with !include expanded
    #   plugin.render(source, format: "svg")  # => SVG bytes
    #
    # `render` renders a diagram source (PlantUML or Mermaid) to SVG; it
    # raises NextGraph::Plugins::Etassia::RenderError when the format is not
    # svg, the engine is unavailable, or rendering fails.
    class Etassia < Plugin
      plugin_name "etassia"
      processor_names "etassia"

      def preprocess_source(text, context)
        return text unless source_directive?(text)

        Source.new(document_for(context)).process(text)
      end

      # Whether the etassia engine loads in this bundle.
      def available?
        Engine.available?
      end

      # Expand PlantUML `!include` / `!includesub` directives in +source+
      # from +includedirs+ (absolute directories searched in order).
      def expand_includes(source, includedirs: [])
        PlantumlPreprocessor.new(Array(includedirs)).expand(source)
      end

      # Render a diagram source to SVG bytes through Etassia.
      def render(source, format: "svg")
        Engine.render(source, format: format)
      end

      private

      # Fast path: a source with no diagram directive and no attribute
      # entry is left untouched.
      def source_directive?(text)
        text.include?("[plantuml") || text.include?("[sirena") ||
          text.include?("plantuml_image::") ||
          text.match?(/^:[!A-Za-z0-9_]/)
      end

      # One document context per source parse, shared by the document and
      # its includes through the plugin state.
      def document_for(context)
        context.state("etassia")[:document] ||= Document.new(context)
      end
    end
  end
end

require_relative "etassia/errors"
require_relative "etassia/directive_parser"
require_relative "etassia/document"
require_relative "etassia/engine"
require_relative "etassia/plantuml_preprocessor"
require_relative "etassia/plantuml_renderer"
require_relative "etassia/sirena_renderer"
require_relative "etassia/source"

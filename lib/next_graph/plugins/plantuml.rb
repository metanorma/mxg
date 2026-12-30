# frozen_string_literal: true

require_relative "plugin"

module NextGraph
  module Plugins
    # The plantuml plugin family: the `[plantuml]` literal block and the
    # `plantuml_image::file.puml[]` block macro expanded into AsciiDoc image
    # blocks (or `[source,plantuml]` listings on failure) before ceradoc
    # parses the source, rendering diagrams with the PlantUML backend.
    #
    # Public API for the `plantuml.diagram` action:
    #
    #   plugin = NextGraph::Plugins.plugin("plantuml")
    #   plugin.available?  # => true when Java and the bundled jar load
    #   plugin.diagram(source, format: "svg")  # => rendered image bytes
    #
    # `diagram` validates the diagram source, renders it in the requested
    # format (png, svg, pdf, txt, eps; default svg), and returns the image
    # bytes. Pass `output_file:` to also write them there, and `includedirs:`
    # / `layout:` for PlantUML's own options. Rendering failures raise
    # NextGraph::Plugins::Plantuml::RenderError.
    class Plantuml < Plugin
      plugin_name "plantuml"
      processor_names "plantuml"

      def preprocess_source(text, context)
        return text unless source_directive?(text)

        Source.new(document_for(context)).process(text)
      end

      # Render a PlantUML diagram source to bytes in +format+ (default svg).
      def diagram(source, format: "svg", output_file: nil, includedirs: [],
                  layout: nil)
        Renderer.render(source, format: format, output_file: output_file,
                                includedirs: includedirs, layout: layout)
      end

      alias render_diagram diagram

      # Whether the PlantUML renderer (Java and the bundled plantuml.jar)
      # is available in this bundle.
      def available?
        Renderer.available?
      end

      private

      # Fast path: a source with no plantuml directive and no attribute
      # entry is left untouched.
      def source_directive?(text)
        text.include?("[plantuml") || text.include?("plantuml_image::") ||
          text.match?(/^:[!A-Za-z0-9_]/)
      end

      # One document context per source parse, shared by the document and
      # its includes through the plugin state.
      def document_for(context)
        context.state("plantuml")[:document] ||= Document.new(context)
      end
    end
  end
end

require_relative "plantuml/errors"
require_relative "plantuml/directive_parser"
require_relative "plantuml/document"
require_relative "plantuml/directive_options"
require_relative "plantuml/renderer"
require_relative "plantuml/source"

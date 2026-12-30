# frozen_string_literal: true

require "json"
require "liquid"
require_relative "../graph_record"
require_relative "../graph_drop"

module NextGraph
  module Plugins
    # The datastruct plugin family: the structured-text directives
    # (`[data2text,...]`, `[yaml2text,...]`, `[json2text,...]`) expanded
    # into AsciiDoc source before ceradoc parses the document, and the
    # Liquid data renderer behind the `datastruct.data2text` action.
    #
    # The directive engine is pure line-oriented processing: it reads the
    # document through the small interface the legacy Asciidoctor document
    # object and the model front end's {Document} both provide
    # (attributes, path_resolver, logger), so the ceradoc before_parse
    # hook runs it without loading Asciidoctor.
    class Datastruct < Plugin
      plugin_name "datastruct"
      processor_names "datastruct"

      autoload :Content, "next_graph/plugins/datastruct/content"
      autoload :Document, "next_graph/plugins/datastruct/document"
      autoload :Liquid, "next_graph/plugins/datastruct/liquid"
      autoload :LiquidEnvironment,
               "next_graph/plugins/datastruct/liquid_environment"
      autoload :PathResolver, "next_graph/plugins/datastruct/path_resolver"
      autoload :Source, "next_graph/plugins/datastruct/source"
      autoload :SourceExtractor, "next_graph/plugins/datastruct/source_extractor"
      autoload :StructuredText, "next_graph/plugins/datastruct/structured_text"

      # Expand the structured-text directives in +text+ before ceradoc
      # parses it. The document state (the anchored source blocks) is kept
      # on the context's plugin state, so the document and its includes
      # share one Document and one anchor registry.
      def preprocess_source(text, context)
        Source.new(document_for(context)).process(text)
      end

      # Render parsed +data+ to text through the plugin's Liquid
      # environment — the public API for the `datastruct.data2text`
      # action.
      #
      # +data+     a Hash / Array / NextGraph::GraphRecord /
      #            Lutaml::Model::Serializable. A Hash, record or model is
      #            the Liquid root context; an Array (or scalar) is exposed
      #            under the `data` variable.
      # +template+ the Liquid template source String. When nil (or empty)
      #            the data is rendered as a source literal: pretty JSON.
      # +format+   the output text format the caller writes the rendered
      #            text as ("adoc" default, "md"); the rendered text is the
      #            same for every format.
      # +base_dir+ the directory relative file references in the template
      #            (`load_file`, `{% include %}`) resolve against; defaults
      #            to the active plugin context's document directory, else
      #            the working directory.
      #
      # Returns the rendered String.
      def render_data(data:, template: nil, format: "adoc", base_dir: nil)
        text = template.to_s
        return render_literal(data) if text.empty?

        render_template(render_document(base_dir), text, data)
      end

      # Render a Liquid +template+ source String over +data+ with the
      # plugin's Liquid environment (the plugin's custom tags and filters),
      # resolving relative file references against +document+ (a
      # Datastruct::Document or a Plugins::Context). Templates render in
      # the plugin's strict variable mode: an undefined variable is
      # reported through the document logger and renders as empty text.
      # Returns the rendered String.
      def render_template(document, template, data)
        document = render_document(document.base_dir, document.docfile) if
          document.is_a?(Context)
        rendered, errors = StructuredText.render_liquid_string(
          template_string: template,
          contexts: render_contexts(data),
          file_system_root: render_root(document),
        )
        errors.each do |error_obj|
          document.logger.warn("Liquid render error: #{error_obj.message}")
        end
        rendered
      end

      # Render +data+ without a template as pretty JSON: the literal form
      # the `datastruct.data2text` action writes when no template is given.
      def render_literal(data)
        JSON.pretty_generate(data)
      end

      private

      # The Liquid render context of +data+: a record or model stays the
      # root, while an array or scalar is exposed under `data`.
      def render_contexts(data)
        wrapped = GraphDrop.wrap(data)
        return wrapped if wrapped.is_a?(Hash) || wrapped.is_a?(::Liquid::Drop)

        { "data" => wrapped }
      end

      def render_root(document)
        document.attributes["docdir"] || document.base_dir || Dir.pwd
      end

      def render_document(base_dir, docfile = nil)
        return Document.new(base_dir: base_dir, docfile: docfile) if
          base_dir || docfile

        context = Context.current
        return Document.new(base_dir: context.base_dir,
                            docfile: context.docfile) if context

        Document.new(base_dir: Dir.pwd)
      end

      # One document context per source parse, shared by the document and
      # its includes through the context's plugin state.
      def document_for(context)
        context.state(name)["document"] ||= Document.new(
          base_dir: context.base_dir, docfile: context.docfile,
        )
      end
    end
  end
end

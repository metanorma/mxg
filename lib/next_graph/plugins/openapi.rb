# frozen_string_literal: true

module NextGraph
  module Plugins
    # The OpenAPI plugin family: the `[openapi,path=...]` document macro
    # and the OpenAPI document model loader. Its document integration
    # expands the directive into normative AsciiDoc sections before
    # ceradoc parses the source; the loader is the entry point for model
    # actions over the same lutaml-openapi document model.
    class Openapi < Plugin
      plugin_name "openapi"
      processor_names "openapi"

      DIRECTIVE = "[openapi"

      autoload :Document, "next_graph/plugins/openapi/document"
      autoload :Source, "next_graph/plugins/openapi/source"
      autoload :Splicer, "next_graph/plugins/openapi/splicer"
      autoload :Renderer, "next_graph/plugins/openapi/renderer"

      def preprocess_source(text, context)
        return text unless text.include?(DIRECTIVE)

        Source.new(context).process(text)
      end

      # Load and parse the OpenAPI document at +path+ into the
      # Lutaml::Openapi::Document model. Relative paths resolve against
      # +base_dir+ when given, else the working directory.
      def parse_document(path, base_dir: nil)
        Document.load(path, base_dir: base_dir)
      end

      alias load_document parse_document

      # Whether lutaml-openapi is loadable in this bundle.
      def available?
        Document.available?
      end
    end
  end
end

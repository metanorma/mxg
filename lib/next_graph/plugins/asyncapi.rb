# frozen_string_literal: true

module NextGraph
  module Plugins
    # The AsyncAPI plugin family: the `[asyncapi,path=...]` document macro
    # and the AsyncAPI document model loader. Its document integration
    # expands the directive into normative AsciiDoc sections before
    # ceradoc parses the source; the loader is the entry point for model
    # actions over the same lutaml-asyncapi document model.
    class Asyncapi < Plugin
      plugin_name "asyncapi"
      processor_names "asyncapi"

      DIRECTIVE = "[asyncapi"

      autoload :Document, "next_graph/plugins/asyncapi/document"
      autoload :Source, "next_graph/plugins/asyncapi/source"
      autoload :Splicer, "next_graph/plugins/asyncapi/splicer"
      autoload :Renderer, "next_graph/plugins/asyncapi/renderer"

      def preprocess_source(text, context)
        return text unless text.include?(DIRECTIVE)

        Source.new(context).process(text)
      end

      # Load and parse the AsyncAPI document at +path+ into the
      # Lutaml::Asyncapi::Document model. Relative paths resolve against
      # +base_dir+ when given, else the working directory.
      def parse_document(path, base_dir: nil)
        Document.load(path, base_dir: base_dir)
      end

      alias load_document parse_document

      # Whether lutaml-asyncapi is loadable in this bundle.
      def available?
        Document.available?
      end
    end
  end
end

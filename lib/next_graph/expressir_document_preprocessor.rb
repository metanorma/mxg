# frozen_string_literal: true

module NextGraph
  # The graph-bound LutaML/EXPRESS preprocessor: the same macro/Liquid
  # processing as Metanorma's plugin, but with an Expressir collection
  # supplied by the graph instead of re-reading a global manifest.
  #
  # The legacy class subclassed the plugin's Asciidoctor preprocessor; in
  # the mxg model front end the processing runs through the plugin
  # pipeline (NextGraph::Plugins::Lutaml::ExpressPreprocessor), and this
  # class keeps the collection API plus a pure process_source entry point.
  class ExpressirDocumentPreprocessor
    class << self
      attr_accessor :collection
    end

    # Process +text+ through the graph-bound express preprocessor. The
    # document shim carries the context attributes; when no collection
    # attribute is set on the document, the class-level collection is
    # used.
    def self.process_source(text, document:, collection: nil)
      previous = self.collection
      self.collection = collection if collection
      require "next_graph/plugins"
      NextGraph::Plugins::Lutaml::ExpressPreprocessor.new(document)
        .process(text)
    ensure
      self.collection = previous if collection
    end
  end
end

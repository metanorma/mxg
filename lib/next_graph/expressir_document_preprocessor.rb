# frozen_string_literal: true

require "metanorma-plugin-lutaml"

module NextGraph
  # The graph-bound LutaML/EXPRESS preprocessor: the same macro/Liquid
  # processing as Metanorma's plugin, but with an Expressir collection
  # supplied by the graph instead of re-reading a global manifest.
  class ExpressirDocumentPreprocessor < Metanorma::Plugin::Lutaml::LutamlPreprocessor
    class << self
      attr_accessor :collection
    end

    def process(document, reader)
      reader_class = Metanorma::Plugin::Lutaml::Asciidoctor::PreprocessorNoIfdefsReader
      lines = reader_class.new(document, reader.lines).readlines
      Metanorma::Plugin::Lutaml::ExpressRemarkFigures.scan_source_imagesdir(document, lines)
      input_lines = lines.to_enum
      express_indexes = {}
      express_indexes.default_proc = lambda do |hash, _key|
        hash[_key] = { model: self.class.collection }
      end
      result_content = process_input_lines(
        document: document,
        input_lines: input_lines,
        express_indexes: express_indexes
      )
      reader_class.new(document, result_content)
    end
  end
end

# frozen_string_literal: true

module NextGraph
  # Shared preprocessor for Metanorma document actions: loads the real
  # LutaML/EXPRESS preprocessors, binds the graph's Expressir collection,
  # and runs Asciidoctor in an isolated extension registry.
  class MetanormaDocumentPreprocessor
    def self.load!
      return if defined?(Metanorma::Plugin::Lutaml)

      require "metanorma-plugin-lutaml"
      require "asciidoctor"
    end

    def initialize(collection:)
      @collection = collection or
        raise GraphActionError, "metanorma.preprocess: collection has no content"
    end

    def preprocess(path, out_path: nil, base_dir: nil)
      self.class.load!
      raise GraphActionError, "metanorma.preprocess: document has no file" unless path

      previous_collection = ExpressirDocumentPreprocessor.collection
      ExpressirDocumentPreprocessor.collection = @collection
      extensions = Asciidoctor::Extensions.create do
        preprocessor ExpressirDocumentPreprocessor
        preprocessor Metanorma::Plugin::Lutaml::Data2TextPreprocessor
      end
      base_dir ||= File.dirname(path)
      parsed = with_isolated_extensions do
        Asciidoctor.load_file(path, safe: :unsafe, parse: true,
                              base_dir: base_dir,
                              attributes: { "docfile" => path },
                              extension_registry: extensions)
      end
      text = parsed.source_lines.join("\n")
      text = self.class.rebase_file_references(text, File.dirname(path),
                                               out_path && File.dirname(out_path))
      if out_path
        require "fileutils"
        FileUtils.mkdir_p(File.dirname(out_path))
        File.write(out_path, text)
      end
      text
    ensure
      ExpressirDocumentPreprocessor.collection = previous_collection
    end

    # Header file references (the imagesdir, the lutaml express index) name
    # paths relative to the document's own directory. The document written
    # under the step directory is not at that directory, so relative paths
    # are rebased to absolute paths against the origin directory.
    def self.rebase_file_references(text, origin_dir, out_dir)
      return text if out_dir.nil? ||
        File.expand_path(out_dir) == File.expand_path(origin_dir)

      text.gsub(/^:lutaml-express-index: (.+?);\s*(.+?);?(\s*cache=.+)?$/) do
        name = Regexp.last_match(1).strip
        path = Regexp.last_match(2).strip
        cache = Regexp.last_match(3).to_s
        ":lutaml-express-index: #{name}; #{origin_path(path, origin_dir)};#{cache}"
      end.gsub(/^:imagesdir: (.+)$/) do
        ":imagesdir: #{origin_path(Regexp.last_match(1).strip, origin_dir)}"
      end
    end

    # The path as the document's origin directory resolves it; an absolute
    # path (or none) stays as it is.
    def self.origin_path(path, origin_dir)
      if path.empty? || path.start_with?("/")
        path
      else
        File.expand_path(path, origin_dir)
      end
    end

    private

    def with_isolated_extensions
      groups = Asciidoctor::Extensions.groups.dup
      Asciidoctor::Extensions.unregister_all
      yield
    ensure
      Asciidoctor::Extensions.unregister_all
      groups.each do |name, group|
        Asciidoctor::Extensions.register(name, group)
      end
    end
  end
end

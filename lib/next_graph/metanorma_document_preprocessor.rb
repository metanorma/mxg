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
      text = self.class.rebase_file_references(
        text, File.dirname(path),
        out_path && File.dirname(out_path),
        attributes: parsed.attributes,
      )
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
    # are rebased to absolute paths against the origin directory. The header
    # attribute values are read from the parsed Asciidoctor document's
    # attributes (falling back to the header line when no document is
    # supplied, e.g. a serialized document).
    def self.rebase_file_references(text, origin_dir, out_dir, attributes: nil)
      return text if out_dir.nil? ||
        File.expand_path(out_dir) == File.expand_path(origin_dir)

      counts = Hash.new(0)
      text.each_line do |line|
        entry = header_attribute_entry(line)
        counts[entry[0]] += 1 if entry
      end
      text.each_line.map do |line|
        rebase_file_reference_line(line, origin_dir, attributes, counts)
      end.join
    end

    def self.header_attribute_entry(line)
      return nil unless line.start_with?(":")

      name, value = line.chomp.delete_prefix(":").split(":", 2)
      return nil if name.nil? || value.nil?

      [name.strip, value.strip]
    end

    def self.rebase_file_reference_line(line, origin_dir, attributes, counts)
      entry = header_attribute_entry(line)
      return line unless entry

      name, value = entry
      value = attributes[name].to_s if attributes && attributes.key?(name) &&
                                       counts[name] == 1
      case name
      when "imagesdir"
        return line if value.empty?

        ":imagesdir: #{origin_path(value, origin_dir)}#{line_ending(line)}"
      when "lutaml-express-index"
        rebase_express_index_line(value, origin_dir, line)
      else
        line
      end
    end

    def self.rebase_express_index_line(value, origin_dir, line)
      name, path, cache = value.split(";", 3)
      name = name.to_s.strip
      path = path.to_s.strip
      return line if name.empty? || path.empty?

      cache = cache.to_s.strip
      suffix = cache.empty? ? ";" : "; #{cache}"
      ":lutaml-express-index: #{name}; " \
        "#{origin_path(path, origin_dir)}#{suffix}#{line_ending(line)}"
    end

    def self.line_ending(line)
      line.end_with?("\n") ? "\n" : ""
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

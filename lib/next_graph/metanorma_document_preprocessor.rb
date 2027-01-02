# frozen_string_literal: true

module NextGraph
  # Shared preprocessor for Metanorma document actions: runs the mxg plugin
  # pipeline (LutaML plus the structured-text families) over the document
  # source with the graph's Expressir collection bound to the source
  # context, resolves the document's includes and header file references,
  # and writes the concrete AsciiDoc document. No Asciidoctor is loaded.
  class MetanormaDocumentPreprocessor
    INCLUDE_DIRECTIVE = /\Ainclude::([^\[\s][^\[]*)\[(.*)\]\s*\z/

    def self.load!
      require "next_graph/plugins"
      NextGraph::Plugins.install!
    end

    def initialize(collection:)
      @collection = collection or
        raise GraphActionError, "metanorma.preprocess: collection has no content"
    end

    def preprocess(path, out_path: nil, base_dir: nil)
      self.class.load!
      raise GraphActionError, "metanorma.preprocess: document has no file" unless path

      origin_dir = File.dirname(File.expand_path(path))
      base_dir ||= origin_dir

      assigned = false
      previous_collection = nil
      if defined?(::NextGraph::ExpressirDocumentPreprocessor)
        previous_collection = ExpressirDocumentPreprocessor.collection
        ExpressirDocumentPreprocessor.collection = @collection
        assigned = true
      end

      document_path = File.expand_path(path)
      text = expand_includes(
        File.read(document_path, encoding: "UTF-8"), document_path
      )
      attributes = { "docfile" => document_path }
      processed = NextGraph::Plugins.with_context(
        base_dir: base_dir, docfile: document_path,
        attributes: attributes,
      ) do |context|
        context.attributes[
          NextGraph::Plugins::Lutaml::EXPRESSIR_COLLECTION_ATTRIBUTE
        ] = @collection
        NextGraph::Plugins.preprocess_source(text, :asciidoc)
      end
      text = self.class.rebase_file_references(
        processed, origin_dir,
        out_path && File.dirname(out_path),
        attributes: attributes,
      )
      if out_path
        require "fileutils"
        FileUtils.mkdir_p(File.dirname(out_path))
        File.write(out_path, text)
      end
      text
    ensure
      if assigned && defined?(::NextGraph::ExpressirDocumentPreprocessor)
        ExpressirDocumentPreprocessor.collection = previous_collection
      end
    end

    # Header file references (the imagesdir, the lutaml express index) name
    # paths relative to the document's own directory. The document written
    # under the step directory is not at that directory, so relative paths
    # are rebased to absolute paths against the origin directory. The header
    # attribute values are read from the scanned document attributes
    # (falling back to the header line when no attribute map is supplied,
    # e.g. a serialized document).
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

    # Asciidoctor's preprocessor reader expands include:: directives
    # (relative to the including file) before the plugin preprocessors see
    # the combined document; the model front end does the same here.
    def expand_includes(text, document_path)
      expand_text(
        text, File.dirname(document_path),
        [File.expand_path(document_path)],
      )
    end

    def expand_text(text, current_dir, stack)
      text.each_line.map do |line|
        match = INCLUDE_DIRECTIVE.match(line.chomp)
        next line unless match

        target = match[1].strip
        options = include_options(match[2])
        resolved = File.expand_path(target, current_dir)
        unless File.file?(resolved)
          next optional_include?(options) ? "\n" : line
        end

        content = File.read(resolved, encoding: "UTF-8")
        content = select_include_lines(content, options)
        expanded = expand_text(content, File.dirname(resolved), stack + [resolved])
        # The included file's last line terminates the include directive's
        # line: without a trailing newline the newline that ended the
        # directive is lost, collapsing a following blank line and gluing
        # the next parent line (e.g. a section heading) to the included
        # content (AsciiDoc needs the blank line: a heading directly after
        # a list item is list text, not a section title).
        expanded = "#{expanded}\n" unless expanded.empty? || expanded.end_with?("\n")
        expanded
      end.join
    end

    def include_options(text)
      options = {}
      NextGraph::Plugins::Lutaml::Directive.split_tokens(text)
        .each do |token|
        match = /\A([^=]+)=(.*)\z/.match(token)
        options[match[1].strip] = NextGraph::Plugins::Lutaml::Directive
          .unquote(match[2].strip) if match
      end
      options
    end

    def optional_include?(options)
      options["opts"].to_s.split(",").map(&:strip).include?("optional")
    end

    def select_include_lines(content, options)
      lines = options["lines"]
      return content if lines.nil? || lines.empty?

      source = content.lines
      ranges = lines.split(";").map(&:strip).reject(&:empty?)
      selected = ranges.flat_map do |range|
        if range.include?("..")
          first, last = range.split("..", 2)
          first = first.to_i
          last = last.to_i
          last = source.length if last.negative?
          source[(first - 1)..(last - 1)] || []
        else
          index = range.to_i
          source[index - 1] ? [source[index - 1]] : []
        end
      end
      selected.join
    end
  end
end

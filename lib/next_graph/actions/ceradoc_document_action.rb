# frozen_string_literal: true

require "json"
require_relative "../ceradoc_anchor_ids"

module NextGraph
  # The shared behaviour of the ceradoc document actions (parse,
  # incorporate): the document model's needs and provides read out of the
  # ceradoc content, the content element counts, and the document report.
  class CeradocDocumentAction < GraphProcessAction
    private

    # one source file parsed with the step's ceradoc arguments: the
    # document model (include:: directives resolved), its needs/provides,
    # the file a compile of the model reads (the parsed file itself) and
    # the document the parsed file was derived from (the directory its
    # relative assets resolve against)
    def parse_source_document(source)
      require "ceradoc"

      path = source.path or raise GraphActionError, "ceradoc: source model has no file"
      format = source_document_format(source, path)
      resolved = NextGraph::Plugins.with_context(
        base_dir: File.dirname(path), docfile: path,
        defer_postprocess: true,
      ) do
        doc = parse_ceradoc_file(path, format: format)
        resolved = if process.args.fetch("resolve_includes")
                     Ceradoc.resolve_includes(doc,
                                              base_dir: File.dirname(path),
                                              source_path: path,
                                              missing_include: process.args.fetch("missing_include").to_sym,
                                              max_depth: process.args.fetch("max_depth"),
                                              allow_unsafe: process.args.fetch("allow_unsafe"))
                   else
                     doc
                   end
        NextGraph::Plugins.postprocess_core(resolved, format, final: true)
      end
      needs, provides = document_needs_provides(resolved)
      provides = (provides + document_alias_provides(resolved, source.aliases))
        .uniq { |provide| [provide.reference.class, provide.reference.id] }
      [resolved, needs, provides, path, source.source_path || path]
    end

    # the document header's own attributes (the ceradoc CoreModel Metadata)
    def document_header_attributes(document)
      attrs = document.attributes
      return {} unless attrs

      Array(attrs.entries).each_with_object({}) do |entry, map|
        key = entry.key.to_s
        next if key.empty?

        map[key] = entry.value.nil? ? "" : entry.value.to_s
      end
    end

    # a document's declared citation aliases and header identifiers as
    # bibliography-entry provides on the document's node
    def document_alias_provides(document, aliases = [])
      header = document_header_attributes(document)
      names = (Array(aliases) + [header["docidentifier"],
                                  header["docidentifierx"]])
              .map { |name| name.to_s.strip }.reject(&:empty?).uniq
      names.map do |name|
        InformationNodeProvide.new(
          reference: MetanormaProcessor::BibEntry.new(id: name),
        )
      end
    end

    # the data source's target id: its source_id when it came through an
    # earlier step, else its own target id
    def source_target_id(source)
      value = source.attributes["source_id"].to_s
      value.empty? ? source.id.to_s : value
    end

    # the node's needs and provides, read out of the parsed content: the
    # ceradoc needs/provides view gives every node's anchor references
    # (MetanormaProcessor::Anchor, in the need role), bibliography
    # references (MetanormaProcessor::BibEntry, in the need role) and
    # clause anchors (MetanormaProcessor::Anchor, in the provide role);
    # the CoreModel supplies the inline `[[anchor]]` elements and the
    # authored node ids — deduplicated typed instances over the same
    # reference classes, never strings
    def document_needs_provides(document)
      require "ceradoc"

      anchors = []
      bib = []
      clauses = []
      view = Ceradoc::Reference::NeedsProvides.from_document(document)
      view.each do |entry|
        if (needs = entry.needs)
          anchors.concat(Array(needs.anchors))
          Array(needs.bib).each { |need| bib << [need.id, need.clause] }
        end
        Array(entry.provides&.clause).each { |c| clauses << [c.id, c.clause] }
      end

      needs = anchors.flat_map do |target|
        MetanormaProcessor::XrefTargets.new(target).to_a.map do |id|
          InformationNodeNeed.new(reference: MetanormaProcessor::Anchor.new(id: id))
        end
      end.uniq do |need|
        [need.reference.class, need.reference.id]
      end + bib.uniq.map do |id, clause|
        InformationNodeNeed.new(reference: MetanormaProcessor::BibEntry.new(id: id), clause: clause)
      end
      anchor_provides = clauses.uniq.map do |id, clause|
        InformationNodeProvide.new(reference: MetanormaProcessor::Anchor.new(id: id), clause: clause)
      end
      inline_provides = CeradocAnchorIds.from_document(document).map do |id|
        InformationNodeProvide.new(reference: MetanormaProcessor::Anchor.new(id: id))
      end
      bib_provides = bibliography_entries(document).uniq(&:anchor_name).flat_map do |entry|
        id = entry.anchor_name
        next [] if id.nil? || id.empty?

        [
          InformationNodeProvide.new(reference: MetanormaProcessor::Anchor.new(id: id)),
          InformationNodeProvide.new(reference: MetanormaProcessor::BibEntry.new(id: id))
        ]
      end
      provides = (anchor_provides + inline_provides + bib_provides).uniq do |provide|
        [provide.reference.class, provide.reference.id]
      end
      [needs, provides]
    end

    # The source syntax is declared on the data source kind; a source that
    # declares a Selagraph kind is read by the Selagraph spoke, every other
    # document source by the AsciiDoc spoke.
    def source_document_format(source, path)
      kind = source.kind.to_s
      return :selagraph if kind.include?("metanorma+selagraph")
      return :selagraph if File.extname(path.to_s).downcase == ".sel"

      :asciidoc
    end

    def parse_ceradoc_file(path, format: :asciidoc)
      require "ceradoc"

      Ceradoc.parse_file(path, format: format)
    rescue Lutaml::Model::InvalidFormatError
      raise unless format == :asciidoc

      Ceradoc.parse_file(commentless_parse_source(path), format: format)
    end

    # Ceradoc's rich-model materializer currently emits a scalar child for
    # an empty AsciiDoc line comment inside a section. The raw AsciiDoc
    # parse still identifies those comment nodes, so the parse copy omits
    # the source lines they occupy; the original source stays the compile
    # input.
    def commentless_parse_source(path)
      require "ceradoc"

      text = File.read(path)
      comment_lines = ceradoc_comment_lines(text)
      filtered = text.lines.each_with_index.reject do |_, index|
        comment_lines.include?(index + 1)
      end.map(&:first).join
      out = File.join(step_dir, "parse-#{File.basename(path)}")
      File.write(out, filtered)
      out
    end

    def ceradoc_comment_lines(text)
      engine = Ceradoc::Native::Engine.shared(
        Ceradoc::AsciiDoc::Parser::GrammarBackend::ARTIFACT_PATH
      )
      raw = JSON.parse(engine.parse_shape("document", text))
      lines = []
      collect_comment_lines = lambda do |node|
        case node
        when Hash
          node.each do |key, value|
            if key.to_s == "comment_line"
              line = ceradoc_comment_line(value)
              lines << line if line
            else
              collect_comment_lines.call(value)
            end
          end
        when Array
          node.each { |child| collect_comment_lines.call(child) }
        end
      end
      collect_comment_lines.call(raw)
      lines
    end

    def ceradoc_comment_line(node)
      return nil unless node.is_a?(Hash)
      return node["line"] if node["line"]

      text = node["comment_text"]
      text.is_a?(Hash) ? text["line"] : nil
    end

    def bibliography_entries(document)
      entries = []
      walk = lambda do |node|
        return unless node.is_a?(Ceradoc::CoreModel::Base)
        return if node.is_a?(Ceradoc::CoreModel::BibliographyEntry)

        node.class.attributes.each do |name, _|
          next if %i[type id title source_line metadata_entries edges].include?(name)

          Array(node.public_send(name)).each do |child|
            entries << child if child.is_a?(Ceradoc::CoreModel::BibliographyEntry)
            walk.call(child)
          end
        end
      end
      walk.call(document)
      entries
    end

    def element_counts(document)
      counts = []
      walk = lambda do |node|
        return unless node.is_a?(Ceradoc::CoreModel::Base)

        key = Ceradoc::CoreModel.demodulized_name(node.class)
        pair = counts.find { |k, _| k == key }
        pair ? pair[1] += 1 : counts << [key, 1]
        node.class.attributes.each do |name, _|
          next if %i[type id title source_line metadata_entries edges].include?(name)

          Array(node.public_send(name)).each { |c| walk.call(c) }
        end
      end
      walk.call(document)
      GraphRecord.new(counts.sort_by { |_, v| -v })
    end

    # how many needs/provides per kind (a GraphRecord of kind → count)
    def kind_counts(items)
      counts = []
      items.each do |item|
        pair = counts.find { |k, _| k == item.kind }
        pair ? pair[1] += 1 : counts << [item.kind, 1]
      end
      GraphRecord.new(counts)
    end

    def write_report(dir, report)
      File.write(File.join(dir, "document.json"), JSON.pretty_generate(report))
    end
  end
end

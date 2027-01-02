# frozen_string_literal: true

require "ceradoc"
require "fileutils"
require "json"
require_relative "ceradoc_anchor_ids"

module NextGraph
  # The per-document ceradoc parse shared by the document actions and the
  # Ractor parse worker: parse the source in the plugin context, resolve
  # the include tree, postprocess the whole document model, and read its
  # needs/provides. Every input arrives as plain data so the same code
  # runs on the caller Ractor and inside a worker Ractor; the result is
  # the document model and its typed needs/provides.
  module CeradocSourceParser
    module_function

    # Parse one source file. +path+ is the document; +aliases+ the
    # source's declared aliases; the four include options mirror the
    # action's arguments; +parse_copy_path+ names the comment-stripped
    # copy written by the InvalidFormatError fallback.
    # Returns [resolved, needs, provides].
    def parse_document(path:, aliases: [], resolve_includes:,
                       missing_include:, max_depth:, allow_unsafe:,
                       parse_copy_path: nil, format: :asciidoc)
      resolved = NextGraph::Plugins.with_context(
        base_dir: File.dirname(path), docfile: path,
        defer_postprocess: true,
      ) do
        doc = parse_file(path, parse_copy_path, format: format)
        resolved_doc = if resolve_includes
                         Ceradoc.resolve_includes(
                           doc,
                           base_dir: File.dirname(path),
                           source_path: path,
                           missing_include: missing_include.to_sym,
                           max_depth: max_depth,
                           allow_unsafe: allow_unsafe,
                         )
                       else
                         doc
                       end
        NextGraph::Plugins.postprocess_core(resolved_doc, format,
                                            final: true)
      end
      needs, provides = document_needs_provides(resolved)
      provides = (provides + document_alias_provides(resolved, aliases))
                 .uniq { |provide| [provide.reference.class, provide.reference.id] }
      [resolved, needs, provides]
    end

    # The source syntax is declared on the data source kind; a source that
    # declares a Selagraph kind is read by the Selagraph spoke, every other
    # document source by the AsciiDoc spoke.
    def source_document_format(kind:, path:)
      kind = kind.to_s
      return :selagraph if kind.include?("metanorma+selagraph")
      return :selagraph if File.extname(path.to_s).downcase == ".sel"

      :asciidoc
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

    # the node's needs and provides, read out of the parsed content: the
    # ceradoc needs/provides view gives every node's anchor references
    # (MetanormaProcessor::Anchor, in the need role), bibliography
    # references (MetanormaProcessor::BibEntry, in the need role) and
    # clause anchors (MetanormaProcessor::Anchor, in the provide role);
    # the CoreModel supplies the inline `[[anchor]]` elements and the
    # authored node ids — deduplicated typed instances over the same
    # reference classes, never strings
    def document_needs_provides(document)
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

    def parse_file(path, parse_copy_path, format: :asciidoc)
      Ceradoc.parse_file(path, format: format)
    rescue Lutaml::Model::InvalidFormatError
      raise unless format == :asciidoc

      Ceradoc.parse_file(commentless_parse_source(path, parse_copy_path),
                         format: format)
    end

    # Ceradoc's rich-model materializer currently emits a scalar child for
    # an empty AsciiDoc line comment inside a section. The raw AsciiDoc
    # parse still identifies those comment nodes, so the parse copy omits
    # the source lines they occupy; the original source stays the compile
    # input.
    def commentless_parse_source(path, out)
      text = File.read(path)
      comment_lines = ceradoc_comment_lines(text)
      filtered = text.lines.each_with_index.reject do |_, index|
        comment_lines.include?(index + 1)
      end.map(&:first).join
      FileUtils.mkdir_p(File.dirname(out))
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
  end

  # The worker side of ceradoc.parse-documents: parse one source from a
  # shareable payload ([resolved, needs, provides] returns through the
  # pool's copy). prepare! resolves the constants the parser reaches in
  # the main Ractor before workers start (workers do not autoload), and
  # publishes the plugin registry shareable.
  module CeradocParseWorker
    module_function

    def call(payload)
      CeradocSourceParser.parse_document(**payload)
    end

    def prepare!
      require "ceradoc"
      Ceradoc::RactorSupport.preload_workers! if defined?(Ceradoc::RactorSupport)
      NextGraph::Plugins.install!
      NextGraph::Plugins.prepare_ractors!
      preload_constants!
      seal_shared_tables!
      true
    end

    # Ceradoc's visitor dispatch table is built once when the visitor
    # loads and is read-only afterwards; a worker Ractor cannot read an
    # unfrozen Hash constant. The CoreModel types register their visitor
    # methods at load time (visitor.rb), before the seal.
    def seal_shared_tables!
      table = Ceradoc::Visitor::DISPATCH_TABLE
      Ractor.make_shareable(table) unless Ractor.shareable?(table)
      true
    rescue StandardError
      false
    end

    def preload_constants!
      [
        NextGraph::MetanormaProcessor::Anchor,
        NextGraph::MetanormaProcessor::BibEntry,
        NextGraph::MetanormaProcessor::XrefTargets,
        NextGraph::CeradocAnchorIds,
        NextGraph::InformationNodeNeed,
        NextGraph::InformationNodeProvide,
        Ceradoc::Reference::NeedsProvides,
        Ceradoc::CoreModel::Base,
        Ceradoc::CoreModel::DocumentElement,
        Ceradoc::CoreModel::BibliographyEntry,
      ]
      true
    end
  end
end

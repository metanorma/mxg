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
      resolved, needs, provides = CeradocSourceParser.parse_document(
        path: path,
        aliases: source.aliases,
        format: CeradocSourceParser.source_document_format(kind: source.kind, path: path),
        resolve_includes: process.args.fetch("resolve_includes"),
        missing_include: process.args.fetch("missing_include"),
        max_depth: process.args.fetch("max_depth"),
        allow_unsafe: process.args.fetch("allow_unsafe"),
        parse_copy_path: File.join(step_dir, "parse-#{File.basename(path)}"),
      )
      [resolved, needs, provides, path, source.source_path || path]
    end

    # the document header's own attributes (the ceradoc CoreModel Metadata)
    def document_header_attributes(document)
      CeradocSourceParser.document_header_attributes(document)
    end

    # a document's declared citation aliases and header identifiers as
    # bibliography-entry provides on the document's node
    def document_alias_provides(document, aliases = [])
      CeradocSourceParser.document_alias_provides(document, aliases)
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
      CeradocSourceParser.document_needs_provides(document)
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

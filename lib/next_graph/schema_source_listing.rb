# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # The structured listing of an Expressir schema model: the schema's own
  # source lines, with every resolved EXPRESS reference represented as a
  # link segment. The Liquid template composes the document from these
  # model objects instead of receiving preformatted markup.
  class SchemaSourceListing < Lutaml::Model::Serializable
    attribute :lines, SchemaSourceLine, collection: true

    XREF_PATTERN = /<<([^,>]+)(?:,([^>]*))?>>/
    ANCHOR_PATTERN = /\[\[([^\[\]\s,|]+)(?:[|,][^\]]*)?\]\]/

    # +anchor_ids+ are the document anchor ids the template emits (defaults
    # to the schema's emitted anchors): raw remark xrefs in the listing
    # text are normalized against them so the rendered document's xrefs
    # resolve.
    def self.build(schema, link_resolver:, anchor_ids: nil)
      source = source_bytes(schema).force_encoding(Encoding::UTF_8)
      ids = ((anchor_ids || anchor_ids_for(schema)) +
             source.scan(ANCHOR_PATTERN).flatten).uniq
      spans = reference_spans(schema, link_resolver)
      lines = build_lines(source, spans).map do |line|
        normalize_line(line, schema, ids)
      end
      new(lines: lines)
    end

    def self.anchor_ids_for(schema, text = nil)
      ids = ExpressirSchemaAnchors.new(schema).emitted_anchor_names +
            [schema.id, "#{schema.id}_funds"]
      ids + text.to_s.scan(ANCHOR_PATTERN).flatten
    end

    # Raw remark cross-references in the source listing are not Expressir
    # model references (the listing passes their text through verbatim):
    # normalize them to the forms the document resolves — a same-schema
    # `express:S.L` xref to the emitted anchor, a cross-schema one to the
    # sibling schema document, and any other unresolved target to its
    # visible link text (the bracket form metanorma renders).
    def self.normalize_xrefs(text, schema, ids)
      text.gsub(XREF_PATTERN) do |match|
        target = Regexp.last_match(1).to_s.strip
        label = Regexp.last_match(2)
        if target.include?("/") || target.include?("#") || ids.include?(target)
          match
        else
          resolve_xref(target, label, schema, ids)
        end
      end
    end

    def self.resolve_xref(target, label, schema, ids)
      unless target.start_with?("express:")
        return label.to_s.empty? ? "[#{target}]" : label
      end

      reference = target.delete_prefix("express:")
      namespace, local = reference.split(".", 2)
      text = label.to_s.empty? ? (local || reference) : label
      if namespace == schema.id
        ids.include?(reference) ? "<<#{reference},#{text}>>" : text
      elsif !namespace.to_s.empty?
        "link:../#{namespace}/doc_#{namespace}.html##{reference}[#{text}]"
      else
        label.to_s.empty? ? "[#{target}]" : label
      end
    end

    def self.normalize_line(line, schema, ids)
      segments = line.segments.map do |segment|
        next segment unless segment.link.nil?

        text = normalize_xrefs(segment.text.to_s, schema, ids)
        next segment if text == segment.text

        SchemaSourceSegment.new(text: text)
      end
      SchemaSourceLine.new(segments: segments)
    end

    def self.source_bytes(schema)
      raw = File.binread(schema.file)
      raw.byteslice(schema.source_offset.to_i, schema.source_length.to_i).to_s
    end

    def self.reference_spans(schema, link_resolver)
      offset = schema.source_offset.to_i
      length = schema.source_length.to_i
      spans = []
      Expressir::Express::ModelTraversal.each_node(schema, "schema[0]") do |node|
        next unless node.is_a?(Expressir::Model::References::SimpleReference)

        add_reference_span(spans, node, offset, length, link_resolver)
      end
      spans.sort_by(&:start)
    end

    def self.add_reference_span(spans, node, schema_offset, schema_length, link_resolver)
      start_offset = node.source_offset
      span_length = node.source_length
      return unless start_offset && span_length && span_length.positive?

      start = start_offset - schema_offset
      finish = start + span_length
      return if start.negative? || finish > schema_length

      name = SchemaAnchorName.from_reference(node)
      link = name && link_resolver&.link_for(name)
      spans << SchemaSourceSpan.new(start: start, length: span_length, link: link)
    end

    def self.build_lines(source, spans)
      lines = []
      line_start = 0
      source.each_line do |line|
        line_end = line_start + line.bytesize
        content_end = line_end
        content_end -= 1 if line.end_with?("\n")
        lines << build_line(source, line_start, content_end, spans)
        line_start = line_end
      end
      lines
    end

    def self.build_line(source, line_start, line_end, spans)
      segments = []
      position = line_start
      spans.each do |span|
        span_start = span.start
        span_end = span.finish
        next if span_end <= line_start || span_start >= line_end
        next if span_start < position

        if span_start > position
          segments << text_segment(source, position, span_start)
        end
        segment_start = [span_start, line_start].max
        segment_end = [span_end, line_end].min
        if segment_end > segment_start
          segments << SchemaSourceSegment.new(
            text: source.byteslice(segment_start, segment_end - segment_start),
            link: span.link
          )
        end
        position = segment_end
      end
      if position < line_end
        segments << text_segment(source, position, line_end)
      end
      SchemaSourceLine.new(segments: segments)
    end

    def self.text_segment(source, start, finish)
      SchemaSourceSegment.new(text: source.byteslice(start, finish - start))
    end
  end
end

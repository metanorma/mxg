# frozen_string_literal: true

require "pathname"

module NextGraph
  # ceradoc.parse-documents — every adoc source in the port parsed into its
  # ceradoc document model, collected into one metanorma:document-set@1.
  # Each child keeps its needs and provides; the set is rooted at the
  # sources' common directory so relative_path places each document.
  class CeradocParseDocuments < CeradocDocumentAction
    method_name "parse-documents"

    def call
      sources = Array(inputs.fetch("sources"))
      raise GraphActionError, "ceradoc.parse-documents: no source documents" if sources.empty?

      root = common_directory(sources.map(&:path))
      children = sources.map { |source| parse_child(source, root) }
      provides = children.flat_map(&:provides).uniq do |provide|
        [provide.reference.class, provide.reference.namespace, provide.reference.id]
      end
      GraphModel.new(id: result_id, kind: process.method.output_kind,
                     root: root, content: children, children: children,
                     provides: provides, provenance: provenance)
    end

    private

    def parse_child(source, root)
      resolved, needs, provides, compile_path, source_path = parse_source_document(source)
      relative = Pathname.new(compile_path)
                         .relative_path_from(Pathname.new(root)).to_s
      attributes = source.attributes.merge(
        GraphRecord.new([["source_id", source_target_id(source)],
                         ["relative_path", relative]]),
      )
      GraphModel.new(id: "#{result_id}/#{source.id}", kind: "ceradoc:document@1",
                     content: resolved, path: compile_path,
                     source_path: source_path,
                     attributes: attributes, aliases: source.aliases,
                     needs: needs, provides: provides, provenance: provenance)
    end

    def common_directory(paths)
      dirs = paths.map do |path|
        File.dirname(File.expand_path(path)).split(File::SEPARATOR)
      end
      common = dirs.reduce do |first, other|
        first.zip(other).take_while { |a, b| a == b }.map(&:first)
      end
      common.empty? ? File::SEPARATOR : common.join(File::SEPARATOR)
    end
  end
end

# frozen_string_literal: true

module NextGraph
  # ceradoc.incorporate — the root document (its include:: sites) + the
  # include documents, in include order → the bipm document model.
  class CeradocIncorporate < CeradocDocumentAction
    method_name "incorporate"

    def call
      require "ceradoc"

      document = inputs.fetch("document")
      includes = inputs.fetch("includes")
      root = document.content or raise GraphActionError, "ceradoc.incorporate: no root document"
      targets = include_targets(root)
      if targets.size != includes.size
        raise GraphActionError, "ceradoc.incorporate: #{targets.size} include:: sites, " \
              "#{includes.size} include documents"
      end
      texts = []
      targets.zip(includes).each do |target, inc|
        texts << [target, Ceradoc.serialize(inc.content, to: :asciidoc)]
      end
      resolve = lambda do |target:, base_dir:, options:, context:|
        pair = texts.find { |t, _| t == target }
        raise Ceradoc::IncludeNotFoundError, target unless pair

        pair[1]
      end
      resolved = Ceradoc.resolve_includes(
        root,
        base_dir: File.dirname(document.source_path),
        resolver: resolve,
        source_path: document.source_path
      )
      # the composed model, serialized to AsciiDoc — what the compile
      # step consumes (the model, not the on-disk source)
      adoc = File.join(step_dir, File.basename(document.source_path))
      File.write(adoc, Ceradoc.serialize(resolved, to: :asciidoc))
      needs, provides = document_needs_provides(resolved, source_path: adoc)
      provides = (provides + document_alias_provides(resolved, document.aliases))
        .uniq { |provide| [provide.reference.class, provide.reference.id] }
      model = GraphModel.new(id: result_id, kind: process.method.output_kind,
                             content: resolved, source_path: document.source_path,
                             path: adoc, needs: needs, provides: provides,
                             attributes: document.attributes,
                             aliases: document.aliases,
                             children: includes, provenance: provenance)
      report = GraphRecord.new([
                                 ["kind", model.kind],
                                 ["elements", element_counts(resolved)],
                                 ["needs", kind_counts(needs)],
                                 ["provides", kind_counts(provides)]
                               ])
      write_report(step_dir, report)
      model
    end

    private

    def include_targets(document)
      targets = []
      walk = lambda do |node|
        return unless node.is_a?(Ceradoc::CoreModel::Base)

        targets << node.target if node.is_a?(Ceradoc::CoreModel::Include)
        next unless node.is_a?(Ceradoc::CoreModel::HasChildren)

        Array(node.children).each { |c| walk.call(c) }
      end
      walk.call(document)
      targets
    end
  end
end

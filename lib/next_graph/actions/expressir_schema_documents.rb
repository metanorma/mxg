# frozen_string_literal: true

require "pathname"

module NextGraph
  # expressir.schema-documents — render one Metanorma AsciiDoc schema
  # document per Expressir schema through a real Liquid template, producing
  # a metanorma:document-set@1 rooted at <step_dir>/schema_docs.
  class ExpressirSchemaDocuments < GraphProcessAction
    method_name "schema-documents"

    def call
      require "expressir"
      require "liquid"
      require "fileutils"

      collection = inputs.fetch("collection")
      repository = collection.content or
        raise GraphActionError, "expressir.schema-documents: collection has no content"
      template = inputs.fetch("template")
      template_path = template.path or
        raise GraphActionError, "expressir.schema-documents: template has no file"
      parsed = Liquid::Template.parse(File.read(template_path))
      root = File.join(step_dir, "schema_docs")
      anchors = repository.schemas.to_h do |schema|
        [schema.id, ExpressirSchemaAnchors.new(schema)]
      end
      resolvers = link_resolvers(anchors)

      children = repository.schemas.map do |schema|
        render_document(parsed, schema, root, resolvers[schema.id], anchors[schema.id])
      end
      provides = children.flat_map(&:provides).uniq do |provide|
        [provide.reference.class, provide.reference.namespace, provide.reference.id]
      end

      GraphModel.new(id: result_id, kind: process.method.output_kind,
                     root: root, content: children, children: children,
                     provides: provides,
                     attributes: GraphRecord.new([
                                                   ["attachment_root", "schema_docs"],
                                                   ["template", template_path]
                                                 ]),
                     provenance: provenance)
    end

    private

    def link_resolvers(anchors)
      children = anchors.map do |schema_id, schema_anchors|
        schema = schema_anchors.schema
        GraphModel.new(id: "schema-doc/#{schema_id}",
                       kind: "file:metanorma+adoc",
                       attributes: GraphRecord.new([
                                                     ["schema_id", schema_id],
                                                     ["relative_path", relative_path(schema)]
                                                   ]),
                       needs: schema_anchors.needs, provides: schema_anchors.provides)
      end
      provider_html_paths = children.to_h do |child|
        relative = child.attributes["relative_path"]
        [child.attributes["schema_id"],
         Pathname.new(relative).sub_ext(".html").to_s]
      end
      targets = SchemaDocumentLinkResolver.resolve_targets(children)
      children.to_h do |child|
        schema_id = child.attributes["schema_id"]
        [schema_id, SchemaDocumentLinkResolver.new(
          current_schema_id: schema_id,
          current_html_path: provider_html_paths[schema_id],
          provider_html_paths: provider_html_paths,
          target_schema_by_reference: targets
        )]
      end
    end

    def render_document(parsed, schema, root, resolver, anchors)
      relative = relative_path(schema)
      out = File.join(root, relative)
      FileUtils.mkdir_p(File.dirname(out))
      text = parsed.render(liquid_context(schema, resolver, anchors))
      File.write(out, text)
      GraphModel.new(id: "#{result_id}/#{schema.id}",
                     kind: "file:metanorma+adoc", path: out, content: text,
                     attributes: GraphRecord.new([
                                                   ["schema_id", schema.id],
                                                   ["relative_path", relative]
                                                 ]),
                     needs: anchors.needs, provides: anchors.provides,
                     provenance: provenance)
    end

    def relative_path(schema)
      File.join(schema.id, "doc_#{schema.id}.adoc").delete_prefix("/")
    end

    def liquid_context(schema, resolver, anchors)
      {
        "schema_id" => schema.id,
        "anchors" => anchors.emitted_anchor_names,
        "listing" => SchemaSourceListing.build(schema, link_resolver: resolver).to_liquid,
        "schema" => schema.to_liquid
      }
    end
  end
end

# frozen_string_literal: true

require "pathname"

module NextGraph
  # expressir.schema-documents — render one Metanorma AsciiDoc schema
  # document per Expressir schema, producing a metanorma:document-set@1
  # rooted at <step_dir>/schema_docs.
  #
  # A bound `template` input renders through that Liquid template (the
  # hyperlinked source listing is exposed as `listing`, the anchor block
  # as `anchors`). With no template bound, the built-in schema templates
  # render the document: `plain` (HTML + XML, top-level schemas) or
  # `document` (XML only, schemas-only entries). Each document directory
  # carries the schema manifest config (schema_<schema>.yaml) beside the
  # adoc source; compiling it yields doc_<schema>.html (and
  # doc_<schema>.err.html when Metanorma reports diagnostics).
  #
  # Every rendered document is checked by the anchor gate: each xref it
  # carries must resolve against the anchors its anchor block emits.
  class ExpressirSchemaDocuments < GraphProcessAction
    method_name "schema-documents"

    def call
      require "expressir"
      require "liquid"
      require "fileutils"

      collection = inputs.fetch("collection")
      repository = ExpressirCollection.rehydrate(collection) or
        raise GraphActionError, "expressir.schema-documents: collection has no content"
      parsed = parse_template
      profile = SchemaProfile.fetch(process.args["profile"])
      template_type = process.args["template_type"] || "plain"
      root = File.join(step_dir, "schema_docs")
      anchors = repository.schemas.to_h do |schema|
        [schema.id, ExpressirSchemaAnchors.new(schema)]
      end
      resolvers = link_resolvers(anchors)

      children = repository.schemas.map do |schema|
        render_document(schema, root, resolvers[schema.id], anchors[schema.id],
                        parsed, template_type, profile)
      end
      provides = children.flat_map(&:provides).uniq do |provide|
        [provide.reference.class, provide.reference.namespace, provide.reference.id]
      end

      GraphModel.new(id: result_id, kind: result_kind,
                     root: root, content: children, children: children,
                     provides: provides,
                     attributes: GraphRecord.new([
                                                   ["attachment_root", "schema_docs"],
                                                   ["template", template_model_path],
                                                   ["profile", profile.id]
                                                 ]),
                     provenance: provenance)
    end

    private

    def template_model
      @template_model ||= inputs["template"]
    end

    def template_model_path
      template_model&.path
    end

    def parse_template
      template = template_model
      return nil unless template

      template_path = template.path or
        raise GraphActionError, "expressir.schema-documents: template has no file"
      Liquid::Template.parse(File.read(template_path))
    end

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

    def render_document(schema, root, resolver, anchors, parsed, template_type,
                        profile)
      relative = relative_path(schema)
      out = File.join(root, relative)
      FileUtils.mkdir_p(File.dirname(out))
      required = workspace.incremental_rebuild?(schema.id)
      template = if parsed
                   nil
                 else
                   SchemaTemplate.for(template_type).new(schema.id)
                 end
      if !required && File.file?(out)
        text = File.read(out, encoding: "UTF-8")
      else
        text = render_text(schema, template, resolver, anchors, parsed, profile)
        validate_anchors!(text, schema)
        File.write(out, text) unless File.file?(out) && File.read(out) == text
        write_schema_config(schema, out)
      end
      attributes = document_attributes(schema, relative, template, template_type, profile)
      attributes += [["schema_source", schema.file.to_s],
                     ["render_required", required]]
      GraphModel.new(id: "#{result_id}/#{schema.id}",
                     kind: "file:metanorma+adoc", path: out, content: text,
                     attributes: GraphRecord.new(attributes),
                     needs: anchors.needs, provides: anchors.provides,
                     provenance: provenance)
    end

    def render_text(schema, template, resolver, anchors, parsed, profile)
      if template
        template.render(
          listing: SchemaDocumentSourceFormatter.plain_source(
            schema, link_resolver: resolver,
          ),
          anchors: anchors.emitted_anchor_names,
          remarks: Array(schema.remarks).map(&:to_s),
        )
      else
        parsed.render(liquid_context(schema, resolver, anchors, profile))
      end
    end

    def document_attributes(schema, relative, template, template_type, profile)
      category = SchemaCategory.for_schema(id: schema.id, path: schema.file,
                                           profile: profile)
      attrs = [
        ["schema_id", schema.id],
        ["relative_path", relative],
        ["template", template ? template_type.to_s : "liquid"],
        ["category", category.id],
        ["display_name", SchemaNaming.display_name(schema.id, profile: profile)],
        ["prefixed_name", SchemaNaming.prefixed_name(schema.id, path: schema.file,
                                                     profile: profile)]
      ]
      attrs << ["extensions", template.extensions] if template
      attrs
    end

    # the schema manifest config beside the adoc: the schema_<schema>.yaml
    # document-set entry the compiled schema-doc output carries
    def write_schema_config(schema, out)
      require "expressir"

      config_path = File.join(File.dirname(out), "schema_#{schema.id}.yaml")
      manifest = Expressir::SchemaManifest.new
      manifest.schemas << Expressir::SchemaManifestEntry.new(
        id: schema.id, path: schema.file || schema.path,
      )
      manifest.output_path = File.dirname(config_path)
      manifest.to_file(config_path)
    end

    # Raw remark cross-references in the source listing are not Expressir
    # model references: SchemaSourceListing normalizes them against the
    # emitted anchors (and SchemaDocumentSourceFormatter for the built-in
    # template path), so every xref resolves in the document.
    def validate_anchors!(text, schema)
      violations = SchemaAnchorValidator.validate_adoc(text)
      return if violations.empty?

      raise GraphActionError,
            "expressir.schema-documents: #{schema.id}: the schema document " \
            "has dead anchors: #{violations.map(&:to_s).join('; ')}"
    end

    def relative_path(schema)
      File.join(schema.id, "doc_#{schema.id}.adoc").delete_prefix("/")
    end

    def liquid_context(schema, resolver, anchors, profile)
      {
        "schema_id" => schema.id,
        "anchors" => anchors.emitted_anchor_names,
        "listing" => SchemaSourceListing.build(
          schema, link_resolver: resolver,
          anchor_ids: anchors.emitted_anchor_names + [schema.id, "#{schema.id}_funds"],
        ).to_liquid,
        "schema" => schema.to_liquid,
        "category" => SchemaCategory.for_schema(id: schema.id, path: schema.file,
                                                profile: profile).id,
        "display_name" => SchemaNaming.display_name(schema.id, profile: profile),
        "prefixed_name" => SchemaNaming.prefixed_name(schema.id, path: schema.file,
                                                      profile: profile),
        "profile" => profile.id
      }
    end
  end
end

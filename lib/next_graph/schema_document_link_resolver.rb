# frozen_string_literal: true

require "pathname"

module NextGraph
  # Resolves namespaced schema anchor references to the provider schema
  # document. The target map is the needs × provides resolution over the
  # schema document models (GraphLinker); provider paths are the compiled
  # HTML locations relative to the schema document set root.
  class SchemaDocumentLinkResolver
    attr_reader :current_schema_id

    def initialize(current_schema_id:, current_html_path:, provider_html_paths:,
                   target_schema_by_reference:)
      @current_schema_id = current_schema_id
      @current_html_path = current_html_path
      @provider_html_paths = provider_html_paths
      @target_schema_by_reference = target_schema_by_reference
    end

    # Build one resolver per schema document child, resolving each child's
    # needs against the children's provides via the graph linker.
    def self.for_documents(children:, documents:)
      schema_children = children.select { |child| child.attributes["schema_id"] }
      return {} if schema_children.empty?

      provider_html_paths = schema_children.to_h do |child|
        relative = relative_path(child, documents)
        html_relative = Pathname.new(relative).sub_ext(".html").to_s
        [child.attributes["schema_id"], html_relative]
      end
      target_schema_by_reference = resolve_targets(schema_children)

      schema_children.to_h do |child|
        schema_id = child.attributes["schema_id"]
        resolver = new(current_schema_id: schema_id,
                       current_html_path: provider_html_paths[schema_id],
                       provider_html_paths: provider_html_paths,
                       target_schema_by_reference: target_schema_by_reference)
        [schema_id, resolver]
      end
    end

    def self.resolve_targets(children)
      graph = GraphModelGraph.new(children)
      resolution = GraphLinker.new(graph).resolve
      resolution.resolved.each_with_object({}) do |resolved, memo|
        provider = children.find { |child| child.id == resolved.target_id }
        next unless provider

        memo[resolved.need.reference] = provider.attributes["schema_id"]
      end
    end

    def self.relative_path(child, documents)
      if documents.root && child.path
        Pathname.new(child.path).relative_path_from(Pathname.new(documents.root)).to_s
      else
        child.attributes["relative_path"] ||
          "#{child.attributes["schema_id"]}/#{File.basename(child.path)}"
      end
    end

    def link_for(name)
      target_schema_id = @target_schema_by_reference[name.to_anchor]
      return nil unless target_schema_id

      anchor = name.emitted_anchor
      if target_schema_id == @current_schema_id
        SchemaDocumentLink.new(anchor: anchor, href: nil,
                               target_schema_id: target_schema_id,
                               same_document: true)
      else
        href = external_href(target_schema_id, anchor)
        return nil unless href

        SchemaDocumentLink.new(anchor: anchor, href: href,
                               target_schema_id: target_schema_id,
                               same_document: false)
      end
    end

    def link_for_reference_node(node)
      name = SchemaAnchorName.from_path(node.base_path)
      name && link_for(name)
    end

    private

    def external_href(target_schema_id, anchor)
      target_path = @provider_html_paths[target_schema_id]
      return nil unless target_path

      from_dir = Pathname.new(File.dirname(@current_html_path))
      relative = Pathname.new(target_path).relative_path_from(from_dir).to_s
      "#{relative}##{anchor}"
    end
  end
end

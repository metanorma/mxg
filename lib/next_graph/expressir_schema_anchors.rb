# frozen_string_literal: true

module NextGraph
  # Derives the namespaced anchor declarations and references of one
  # Expressir schema model through Expressir's own model API: declarations
  # come from `Schema#safe_children` and each declaration's `children`,
  # inherited entity members from `Entity#supertype_closure`, and
  # references from Expressir's structural model traversal.
  class ExpressirSchemaAnchors
    GROUP_ANCHORS = %w[constants types entities subtype_constraints functions
                       procedures rules].freeze

    attr_reader :schema

    def initialize(schema)
      @schema = schema
    end

    def name
      @name ||= SchemaAnchorName.new(namespace: schema.id, local_name: schema.id)
    end

    def provides
      names = [name]
      GROUP_ANCHORS.each { |group| names << local_name(group) }
      schema.safe_children.each { |child| add_declaration(names, child) }
      names.uniq(&:to_anchor).map do |anchor_name|
        InformationNodeProvide.new(reference: anchor_name.to_anchor)
      end
    end

    def needs
      anchor_names = []
      Expressir::Express::ModelTraversal.each_node(schema, "schema[0]") do |node|
        next unless node.is_a?(Expressir::Model::References::SimpleReference)

        anchor_name = SchemaAnchorName.from_reference(node)
        anchor_names << anchor_name if anchor_name
      end
      anchor_names.uniq(&:to_anchor).map do |anchor_name|
        InformationNodeNeed.new(reference: anchor_name.to_anchor)
      end
    end

    # the schema's declared anchors as emitted HTML anchor ids, excluding
    # the schema anchor itself, for templates that render anchors
    def emitted_anchor_names
      provides.filter_map do |provide|
        reference = provide.reference
        next if reference.namespace.nil?

        name = SchemaAnchorName.new(namespace: reference.namespace,
                                    local_name: reference.id)
        next if name.emitted_anchor == schema.id

        name.emitted_anchor
      end.uniq
    end

    private

    def local_name(local)
      SchemaAnchorName.new(namespace: schema.id, local_name: local)
    end

    def add_declaration(names, node)
      return if node.is_a?(Expressir::Model::Declarations::RemarkItem)
      return if node.is_a?(Expressir::Model::DataTypes::EnumerationItem)

      anchor_name = SchemaAnchorName.from_path(node.path)
      return unless anchor_name
      return unless anchor_name.namespace == schema.id

      names << anchor_name
      add_enumeration_items(names, node)
      add_inherited_entity_members(names, node)

      node.children.each { |member| add_declaration(names, member) }
    end

    def add_enumeration_items(names, node)
      return unless node.is_a?(Expressir::Model::Declarations::Type)

      node.enumeration_items.each do |item|
        item_name = SchemaAnchorName.from_path(item.path)
        next unless item_name

        names << item_name
        names << SchemaAnchorName.new(
          namespace: item_name.namespace,
          local_name: items_alias(item_name.local_name, item.id)
        )
      end
    end

    # the legacy `schema.type.items.item` spelling of an enumeration item
    # anchor, beside the model-path spelling `schema.type.item`
    def items_alias(local_name, item_id)
      parts = local_name.split(".")
      (parts[0...-1] + ["items", item_id]).join(".")
    end

    def add_inherited_entity_members(names, entity)
      return unless entity.is_a?(Expressir::Model::Declarations::Entity)

      entity_name = SchemaAnchorName.from_path(entity.path)&.local_name
      return unless entity_name

      entity.supertype_closure.each do |supertype|
        names << local_name("#{entity_name}.#{supertype.id}")
        supertype.children.each do |member|
          member_id = member.id
          next if member_id.nil? || member_id.empty?
          next if member.is_a?(Expressir::Model::Declarations::RemarkItem)

          names << local_name("#{entity_name}.#{member_id}")
        end
      end
    end
  end
end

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

    # the schema's declared anchors as emitted document anchor ids (the
    # schema anchor itself excluded), for templates that render the anchor
    # block. Expressir's hyperlinked source emits two xref forms from the
    # last two segments of the resolved base path: schema-qualified ids
    # (`schema.entity`) for top-level declarations and bare
    # `entity.attribute` pairs for nested ones. Both forms are returned so
    # every xref resolves in the rendered document.
    def emitted_anchor_names
      provides.flat_map do |provide|
        reference = provide.reference
        next [] if reference.namespace.nil?

        name = SchemaAnchorName.new(namespace: reference.namespace,
                                    local_name: reference.id)
        emitted = name.emitted_anchor
        next [] if emitted == schema.id

        anchor_forms(emitted)
      end.uniq
    end

    # the two xref forms of a qualified anchor: the schema-qualified id and
    # the bare last-two-segment id Expressir emits for nested declarations
    def anchor_forms(emitted)
      parts = emitted.split(".")
      forms = [emitted]
      forms << parts.last(2).join(".") if parts.size > 2
      forms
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

      type_local = SchemaAnchorName.from_path(node.path)&.local_name
      names << local_name("#{type_local}.items") if type_local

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

# frozen_string_literal: true

module NextGraph
  # Builds the Metanorma clause representation of an Expressir schema model:
  # the tagged schema remark as the clause body, plus the anchor set for the
  # schema and its declared EXPRESS objects.
  class ExpressirSchemaClause
    attr_reader :schema, :text, :provides

    def initialize(schema)
      @schema = schema
      @text = build_text
      @provides = build_provides
    end

    private

    def build_text
      lines = ["[[#{schema.id}]]", '[%unnumbered,type=express]', "== #{schema.id}"]
      remarks = Array(schema.remarks).map(&:to_s).reject(&:empty?)
      lines.concat(["", remarks.join("\n\n")]) unless remarks.empty?
      lines.concat(["", '[source%unnumbered,subs="+macros"]', "--",
                    schema.formatted_hyperlinked_adoc.to_s, "--"])
      lines.join("\n")
    end

    def build_provides
      ids = []
      model_bases.each { |base| add_reference_ids(ids, base) }
      schema.safe_children.each do |child|
        child_id = child.id
        next if child_id.nil? || child_id.empty?
        next if child.is_a?(Expressir::Model::DataTypes::EnumerationItem)

        model_bases.each do |base|
          qualified = "#{base}.#{child_id}"
          add_reference_ids(ids, qualified)
          if child.is_a?(Expressir::Model::Declarations::Type)
            child.enumeration_items.each do |item|
              item_id = item.id
              next if item_id.nil? || item_id.empty?

              add_reference_ids(ids, "#{qualified}.#{item_id}")
            end
          end
          %i[attributes parameters variables].each do |attr_name|
            next unless child.class.attributes.key?(attr_name)

            Array(child.public_send(attr_name)).each do |member|
              member_id = member.id
              next if member_id.nil? || member_id.empty?

              add_reference_ids(ids, "#{qualified}.#{member_id}")
              ids << "#{child_id}.#{member_id}"
            end
          end
        end
      end
      ids.uniq.map do |id|
        InformationNodeProvide.new(reference: MetanormaProcessor::Anchor.new(id: id))
      end
    end

    def model_bases
      [schema.id, schema.path].compact.uniq
    end

    def add_reference_ids(ids, id)
      ids << "express:#{id}" << id
    end
  end
end

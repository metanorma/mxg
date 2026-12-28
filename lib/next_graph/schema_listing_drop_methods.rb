# frozen_string_literal: true

module NextGraph
  # Liquid drop methods for schema documents: exposes the graph-resolved
  # Expressir source and the name-spaced anchor declarations to the Liquid
  # template, which controls the document layout itself.
  module SchemaListingDropMethods
    class << self
      attr_accessor :link_resolver

      def apply
        schema = schema_class
        return unless schema

        schema.ensure_liquid_registered!
        drop_class = schema.base_drop_class
        return unless drop_class
        return if drop_class.ancestors.include?(self)

        drop_class.prepend(self)
      end

      private

      def schema_class
        return unless defined?(Expressir::Model::Declarations::Schema)

        Expressir::Model::Declarations::Schema
      end
    end

    def formatted_hyperlinked_adoc
      resolver = self.class.link_resolver
      return @object.formatted_hyperlinked_adoc.to_s unless resolver

      SchemaDocumentSourceFormatter.plain_source(@object, link_resolver: resolver)
    end

    def qualified_anchor_ids
      ExpressirSchemaAnchors.new(@object).provides.filter_map do |provide|
        reference = provide.reference
        next if reference.namespace.nil?

        name = SchemaAnchorName.new(namespace: reference.namespace,
                                    local_name: reference.id)
        next if name.emitted_anchor == @object.id

        name.emitted_anchor
      end.uniq
    end
  end
end

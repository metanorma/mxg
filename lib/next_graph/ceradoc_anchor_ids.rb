# frozen_string_literal: true

require "ceradoc"

module NextGraph
  # The anchor ids a ceradoc CoreModel document declares: the authored id
  # of every anchored node (sections, blocks, list items, table cells,
  # bibliography entries, …) plus the target of every inline `[[anchor]]`
  # element (a CoreModel::InlineElement whose format_type is "anchor").
  #
  # The document is read through the CoreModel's public Visitor traversal
  # — no Asciidoctor parse and no class.attributes reflection walk. The
  # generated document-title id is not an authored anchor and is skipped.
  class CeradocAnchorIds
    INLINE_ANCHOR_FORMAT = "anchor"
    private_constant :INLINE_ANCHOR_FORMAT

    class << self
      # @param document [Ceradoc::CoreModel::DocumentElement]
      # @return [Array<String>] the anchor ids in document order
      def from_document(document)
        visitor = AnchorVisitor.new
        visitor.visit(document)
        visitor.ids
      end
    end

    # Collects the anchor ids encountered while visiting a CoreModel tree.
    #
    # Ceradoc::Visitor::Base dispatches on the exact node class; CoreModel
    # typed inline nodes (BoldElement, LinkElement, …) are subclasses of
    # the registered InlineElement, so {#visit_unknown} falls back to the
    # nearest registered ancestor. The visit_* overrides descend into the
    # child collections the base traversal leaves out: inline children,
    # section/header title children, nested lists, table-cell children and
    # definition-item children.
    class AnchorVisitor < Ceradoc::Visitor::Base
      attr_reader :ids

      def initialize
        @ids = []
        @seen = {}
      end

      # Record the node's own anchor id, then let the visitor descend.
      def visit(element)
        collect(element) if element.is_a?(Ceradoc::CoreModel::Base)
        super
      end

      # CoreModel mixed inline content lives in children (the native parse
      # shape); nested_elements carries the legacy inline nesting.
      def visit_inline_element(element)
        visit_children(element.children)
        visit_children(element.nested_elements)
      end

      def visit_structural_element(element)
        visit_children(element.children)
        visit_children(title_children(element))
      end

      def visit_list_item(item)
        visit_children(item.children)
        visit(item.nested_list)
      end

      def visit_table_cell(cell)
        visit_children(cell.children)
      end

      def visit_definition_item(item)
        visit_children(item.attached_children)
        visit(item.nested)
        visit_children(item.term_children)
        visit_children(item.definition_children)
      end

      def visit_bibliography_entry(entry)
        return unless entry.is_a?(Ceradoc::CoreModel::HasChildren)

        visit_children(entry.children)
      end

      # Fallback for CoreModel node classes not registered in the visitor
      # dispatch table (typed inline subclasses) and any future
      # children-bearing node.
      def visit_unknown(element)
        return unless element.is_a?(Ceradoc::CoreModel::Base)

        type = Ceradoc::Visitor::DISPATCH_TABLE.each_key.find do |klass|
          element.is_a?(klass)
        end
        if type
          public_send(Ceradoc::Visitor::DISPATCH_TABLE.fetch(type), element)
        elsif element.is_a?(Ceradoc::CoreModel::HasChildren)
          visit_children(element.children)
        end
      end

      private

      def collect(element)
        unless element.is_a?(Ceradoc::CoreModel::HeaderElement)
          add(element.id)
        end
        return unless element.is_a?(Ceradoc::CoreModel::InlineElement) &&
                      element.format_type == INLINE_ANCHOR_FORMAT

        add(element.target)
      end

      def add(id)
        value = id.to_s
        return if value.empty? || @seen[value]

        @seen[value] = true
        @ids << value
      end

      # Section and header titles carry typed inline children when the
      # CoreModel declares title_children (newer ceradoc); earlier
      # CoreModel versions keep the title as plain text.
      def title_children(element)
        element.respond_to?(:title_children) ? Array(element.title_children) : []
      end
    end
  end
end

# frozen_string_literal: true

require "expressir"

module NextGraph
  # Expressir's AsciiDoc source formatter with graph-resolved xref
  # targets: same-document references become native anchors, references
  # to another schema document become explicit relative links.
  class SchemaDocumentSourceFormatter < Expressir::Express::AdocSourceFormatter
    attr_accessor :link_resolver

    def self.plain_source(schema, link_resolver:)
      formatter = new
      formatter.link_resolver = link_resolver
      text = formatter.format(schema)
      mod = Expressir::Express::AdocHyperlinkFormatter
      text = mod.keep_opening_parentheses(mod.keep_plus_signs(mod.neutralise_stem_macros(text)))
      ids = SchemaSourceListing.anchor_ids_for(schema, text)
      SchemaSourceListing.normalize_xrefs(text, schema, ids)
    end

    def format_references_simple_reference(node)
      link = @link_resolver&.link_for_reference_node(node)
      return super unless link

      if link.same_document
        "<<#{link.anchor},#{node.id}>>"
      else
        "link:#{link.href}[#{node.id}]"
      end
    end
  end
end

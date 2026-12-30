# frozen_string_literal: true

module NextGraph
  # The metanorma processor — the Metanorma toolchain: compile a document
  # model into the Metanorma output the user asks for, and compose documents
  # into a collection (Metanorma::Document::Collection) rendered as a site or
  # a publication PDF. The Metanorma referenceable entities (Anchor,
  # BibEntry, …) — the same class objects used by both InformationNodeNeed
  # and InformationNodeProvide — are defined here.
  class MetanormaProcessor < Processor
    autoload :Anchor,      "next_graph/processors/metanorma/anchor"
    autoload :BibEntry,    "next_graph/processors/metanorma/bib_entry"
    autoload :CollectionGraph, "next_graph/processors/metanorma/collection_graph"
    autoload :DocumentPdf, "next_graph/processors/metanorma/document_pdf"
    autoload :EditionEnvelope, "next_graph/processors/metanorma/edition_envelope"
    autoload :PdfRender, "next_graph/processors/metanorma/pdf_render"
    autoload :SiteNavigation, "next_graph/processors/metanorma/site_navigation"
    autoload :XrefTargets, "next_graph/processors/metanorma/xref_targets"

    processor_name "metanorma"
    actions MetanormaHtml, MetanormaPreprocess, MetanormaPreprocessDocuments,
            MetanormaCompileDocuments, MetanormaCollectionGraph,
            MetanormaCollectionSite, MetanormaCollectionPdf
  end
end

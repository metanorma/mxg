# frozen_string_literal: true

module NextGraph
  # The ceradoc processor — the ceradoc document model: parse AsciiDoc into
  # the document graph and resolve its include:: directives.
  class CeradocProcessor < Processor
    processor_name "ceradoc"
    actions CeradocParse, CeradocParseDocuments, CeradocIncorporate, CeradocAttach
  end
end

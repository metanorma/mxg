# frozen_string_literal: true

module NextGraph
  # The EXPRESS corpus surface (#76/#77): the schema manifest and its
  # parsed schemas (Corpus), the declared-element and interface graph
  # (CorpusGraph), the semantic projections (OWL/Turtle and JSON Schema
  # 2020-12), the corpus query surface with its URN resolver, and the
  # MCP stdio server over the corpus and URN artifacts.
  module ExpressCorpus
    # Base error of the EXPRESS corpus surface.
    class Error < GraphError
      DEFAULT_CODE = "mxg:express-corpus/error"
    end

    require_relative "express_corpus/canonical_json"
    require_relative "express_corpus/urn"
    require_relative "express_corpus/schema_profile"
    require_relative "express_corpus/corpus"
    require_relative "express_corpus/corpus_graph"
    require_relative "express_corpus/query"
    require_relative "express_corpus/owl_projection"
    require_relative "express_corpus/json_schema_projection"
    require_relative "express_corpus/export"
    require_relative "express_corpus/urn_resolver"
    require_relative "express_corpus/mcp_server"
  end
end

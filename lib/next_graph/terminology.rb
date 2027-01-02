# frozen_string_literal: true

module NextGraph
  # Terminology — the ISO 10303-2 concept dataset pipeline and its
  # distribution surface (SUMA-REPLACEMENT.md #78/#79):
  #
  #   SchemaManifestGenerator   site manifest → EXPRESS schema manifest
  #                             (`generate-schemas`, with path exclusions)
  #   SchemaProfile / SchemaCategory / SchemaNaming
  #                             schema classification, categories and
  #                             display names (iso10303 / generic / ifc)
  #   TermClassification        schema type → concept domain/entity terms
  #   NoteProcessor             EXPRESS remarks → cleaned concept notes
  #   TermExtractor             schema manifest → Glossarist v3 concept
  #                             documents (`extract-terms`)
  #   RegisterManifestGenerator schema manifest → register.yaml
  #                             (`generate-register`)
  #   TranslationIngester       localized-concept overlay
  #                             (`ingest-translations`)
  #   UrnResolver               URN → canonical JSON + static HTML
  #                             artifacts (`resolve`)
  #   ArtifactServer            dependency-free TCP server over the artifact
  #                             tree with Accept negotiation (`serve`)
  #   GcrPackage                Glossarist Concept Repository archive
  #                             (`package-gcr`)
  #   DatasetGate               derived dataset never committed
  #   TermReferenceGate         STANDOC_27 term-reference integrity
  #                             (baseline 1, gate > 100)
  #
  # The Glossarist and Expressir runtimes load lazily on first use so the
  # runner's own YAML/JSON paths stay untouched when terminology is unused.
  module Terminology
    class Error < GraphError
      DEFAULT_CODE = "mxg:terminology/error"
    end

    READY_LOCK = Mutex.new

    class << self
      def ensure_ready!
        return if @ready

        READY_LOCK.synchronize do
          return if @ready

          require "expressir"
          require "glossarist"
          require "pathname"
          @ready = true
        end
      rescue LoadError => e
        raise Error, "terminology runtime is not available (#{e.message})"
      end
    end

    autoload :ArtifactServer, "next_graph/terminology/artifact_server"
    autoload :CanonicalJson, "next_graph/terminology/canonical_json"
    autoload :DatasetGate, "next_graph/terminology/dataset_gate"
    autoload :GcrDefinition, "next_graph/terminology/gcr_models"
    autoload :GcrLanguageBlock, "next_graph/terminology/gcr_models"
    autoload :GcrMetadata, "next_graph/terminology/gcr_models"
    autoload :GcrOrigin, "next_graph/terminology/gcr_models"
    autoload :GcrPackage, "next_graph/terminology/gcr_package"
    autoload :GcrRef, "next_graph/terminology/gcr_models"
    autoload :GcrSource, "next_graph/terminology/gcr_models"
    autoload :GcrStatistics, "next_graph/terminology/gcr_models"
    autoload :GcrTerm, "next_graph/terminology/gcr_models"
    autoload :GateReport, "next_graph/terminology/gate_report"
    autoload :NoteProcessor, "next_graph/terminology/note_processor"
    autoload :RegisterManifestGenerator, "next_graph/terminology/register_manifest_generator"
    autoload :TermClassification, "next_graph/terminology/term_classification"
    autoload :TermExtractor, "next_graph/terminology/term_extractor"
    autoload :TermReferenceGate, "next_graph/terminology/term_reference_gate"
    autoload :TranslationIngester, "next_graph/terminology/translation_ingester"
    autoload :Urn, "next_graph/terminology/urn"
    autoload :UrnResolver, "next_graph/terminology/urn_resolver"
    autoload :UrnArtifacts, "next_graph/terminology/urn_artifacts"
  end
end

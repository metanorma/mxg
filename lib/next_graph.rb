# frozen_string_literal: true

# next-graph — the next-generation Metanorma collection configuration and
# its reference runner.
#
# The config file declarations are Config classes (lib/next_graph/config/),
# each a lutaml-model serializable with typed attributes and key_value
# mappings; GraphConfigLoader turns them into the graph classes below.
# GraphRecord is the runtime record for dynamic values (process args,
# port bindings, Liquid data, reports) — a class; every graph value is a
# class, no hashes:
#
#   GraphObject          the graph object interface (id, kind, content,
#                        attributes, children, attach_to, needs, provides,
#                        provenance); needs/provides are typed instances of
#                        InformationNodeNeed / InformationNodeProvide (the same reference
#                        classes — MetanormaProcessor::Anchor, ::BibEntry —
#                        are used on both sides, defined by the processor);
#                        provenance is a GraphProvenance
#   GraphModel           an in-flight model node: content, path, root,
#                        source_path
#   GraphInput           a data-source model declaration (input.yml)
#   GraphTarget          a model node in the workflow graph (name + kind)
#   GraphProcess         a workflow step (its own id, processor method,
#                        input, args, the target its `output` names)
#   Processor       a tool in the processor catalogue (processors.yml),
#                        including the output engines (`files.write`); the
#                        processor classes (MetanormaProcessor,
#                        CeradocProcessor, …) list their action classes
#   ProcessorMethod       its typed method — ProcessorInput ports (the kinds
#                        they ingest), one ProcessorOutput port (the kind it
#                        produces), ProcessorMethodArgument args
#   GraphProcessAction   one class per processor method — the executable
#                        action (`CeradocParse`, `CeradocIncorporate`,
#                        `LiquidRender`, `MetanormaHtml`, `FilesWrite`, …)
#   GraphOutput          an artifact definition (output.yml): a process
#                        instance over a processor method
#   GraphResolver        owns the graph, resolves targets to a GraphDag
#   GraphValidator       type-checks the graph before anything runs
#   GraphDag             the resolved DAG of targets, in dependency order;
#                        GraphDagNode — one node (target, process, requires)
#   GraphWorkspace       the build paths (sample, source root, out root,
#                        work dir)
#   GraphStore           the target store — every built model, keyed by
#                        target id
#   GraphExecutor        runs the DAG through the action classes, stores
#                        each built target in the store, writes the artifacts
#   GraphKind/GraphKinds the information-unit definitions (models.yml) — the
#                        kind registry validate checks every kind against
#   GraphModelGraph      the built models seen as one graph (the semantic
#                        layer)
#   GraphLinker          the needs × provides join over the model graph:
#                        ResolvedNeed (an InformationNodeNeed satisfied by an
#                        InformationNodeProvide), GraphUnresolvedNeed (a diagnostic),
#                        GraphResolution (the result)
#   Build                validates, resolves the DAG, runs the executor,
#                        links needs × provides and writes the artifacts
#
# Infrastructural value classes: GraphRecord (runtime records), GraphCollection
# (named collections), GraphPortValues (resolved port bindings),
# GraphProvenance.
module NextGraph
  ROOT = File.expand_path("..", __dir__)
  autoload :VERSION,             "next_graph/version"
  autoload :SCHEMA_VERSION,      "next_graph/version"

  autoload :ArtifactKind,        "next_graph/artifact_kind"
  autoload :ArtifactKinds,       "next_graph/artifact_kind"
  autoload :OutputModelDefinition, "next_graph/output_models"
  autoload :OutputModels,        "next_graph/output_models"
  autoload :AsyncapiDocument,    "next_graph/actions/asyncapi_document"
  autoload :AsyncapiProcessor,   "next_graph/processors/asyncapi_processor"
  autoload :Config,              "next_graph/config"
  autoload :Build,               "next_graph/build"
  autoload :CLI,                 "next_graph/cli"
  autoload :CorpusGraph,         "next_graph/corpus_graph"
  autoload :Eengine,             "next_graph/eengine"
  autoload :EengineConverter,    "next_graph/eengine_converter"
  autoload :NativeSchemaDiffer,  "next_graph/native_schema_differ"
  autoload :SchemaChangeClassification, "next_graph/schema_change_classification"
  autoload :SchemaChangeEntry,   "next_graph/schema_change_manifest"
  autoload :SchemaChangeImpact,  "next_graph/schema_change_impact"
  autoload :SchemaChangeImpactReport, "next_graph/schema_change_impact"
  autoload :SchemaChangeManifest, "next_graph/schema_change_manifest"
  autoload :SchemaDiff,          "next_graph/schema_diff"
  autoload :Delivery,            "next_graph/delivery"
  autoload :DeliveryCommand,     "next_graph/cli/delivery_command"
  autoload :DeliveryVerify,      "next_graph/actions/delivery_verify"
  autoload :DeliveryProcessor,   "next_graph/processors/delivery_processor"
  autoload :Terminology,         "next_graph/terminology"
  autoload :TerminologyProcessor, "next_graph/processors/terminology_processor"
  autoload :TerminologyAction,   "next_graph/actions/terminology_action"
  autoload :TerminologyGenerateSchemas, "next_graph/actions/terminology_generate_schemas"
  autoload :TerminologyExtractTerms, "next_graph/actions/terminology_extract_terms"
  autoload :TerminologyGenerateRegister, "next_graph/actions/terminology_generate_register"
  autoload :TerminologyIngestTranslations, "next_graph/actions/terminology_ingest_translations"
  autoload :TerminologyResolve,  "next_graph/actions/terminology_resolve"
  autoload :TerminologyPackageGcr, "next_graph/actions/terminology_package_gcr"
  autoload :TerminologyDatasetGate, "next_graph/actions/terminology_dataset_gate"
  autoload :TerminologyTermReferenceGate, "next_graph/actions/terminology_term_reference_gate"
  autoload :RegistryCommand,     "next_graph/cli/registry_command"
  autoload :ConformanceCommand,  "next_graph/cli/conformance_command"
  autoload :FleetCommand,        "next_graph/cli/fleet_command"
  autoload :StandardCommand,     "next_graph/cli/standard_command"
  autoload :ProvenanceCommand,   "next_graph/cli/provenance_command"
  autoload :ConformanceDaemon,   "next_graph/conformance_daemon"
  autoload :CeradocAttach,       "next_graph/actions/ceradoc_attach"
  autoload :CeradocDocumentAction, "next_graph/actions/ceradoc_document_action"
  autoload :CeradocIncorporate,  "next_graph/actions/ceradoc_incorporate"
  autoload :CeradocParse,        "next_graph/actions/ceradoc_parse"
  autoload :CeradocParseDocuments, "next_graph/actions/ceradoc_parse_documents"
  autoload :CeradocSourceParser, "next_graph/ceradoc_source_parser"
  autoload :CeradocParseWorker,  "next_graph/ceradoc_source_parser"
  autoload :CeradocProcessor,    "next_graph/processors/ceradoc_processor"
  autoload :DatastructData2text, "next_graph/actions/datastruct_data2text"
  autoload :DatastructProcessor, "next_graph/processors/datastruct_processor"
  autoload :EtassiaProcessor,    "next_graph/processors/etassia_processor"
  autoload :EtassiaRender,       "next_graph/actions/etassia_render"
  autoload :EdoxenModelProvider, "next_graph/model_provider/edoxen_model_provider"
  autoload :ExpressCorpus,       "next_graph/express_corpus"
  autoload :CorpusCommand,       "next_graph/cli/corpus_command"
  autoload :Validation,          "next_graph/validation"
  autoload :ValidationActionSupport, "next_graph/validation/action_support"
  autoload :ValidateCommand,     "next_graph/cli/validate_command"
  autoload :ExpressirClause,     "next_graph/actions/expressir_clause"
  autoload :ExpressirClauses,    "next_graph/actions/expressir_clauses"
  autoload :ExpressirCollection, "next_graph/actions/expressir_collection"
  autoload :ExpressirCoverage,   "next_graph/actions/expressir_coverage"
  autoload :ExpressirExport,     "next_graph/actions/expressir_export"
  autoload :ExpressirValidateAnchors, "next_graph/actions/expressir_validate_anchors"
  autoload :ExpressirValidateClosure, "next_graph/actions/expressir_validate_closure"
  autoload :ExpressirValidateLinks, "next_graph/actions/expressir_validate_links"
  autoload :ExpressirValidateLoad, "next_graph/actions/expressir_validate_load"
  autoload :ExpressirValidateMappings, "next_graph/actions/expressir_validate_mappings"
  autoload :ExpressirValidateSvgmap, "next_graph/actions/expressir_validate_svgmap"
  autoload :ExpressirDocumentPreprocessor, "next_graph/expressir_document_preprocessor"
  autoload :ExpressirSchemaAnchors, "next_graph/expressir_schema_anchors"
  autoload :ExpressirOwl,        "next_graph/actions/expressir_owl"
  autoload :ExpressirJsonschema, "next_graph/actions/expressir_jsonschema"
  autoload :ExpressirParse,      "next_graph/actions/expressir_parse"
  autoload :ExpressirProcessor,  "next_graph/processors/expressir_processor"
  autoload :ExpressirSchema,     "next_graph/actions/expressir_schema"
  autoload :ExpressirSchemaDocuments, "next_graph/actions/expressir_schema_documents"
  autoload :ExpressirSchemaClause, "next_graph/expressir_schema_clause"
  autoload :FilesProcessor,      "next_graph/processors/files_processor"
  autoload :FilesWrite,          "next_graph/actions/files_write"
  autoload :GlossaristConcepts,  "next_graph/actions/glossarist_concepts"
  autoload :GlossaristModelProvider, "next_graph/model_provider/glossarist_model_provider"
  autoload :GlossaristProcessor, "next_graph/processors/glossarist_processor"
  autoload :ProcessorMethodArgument, "next_graph/processor_method_argument"
  autoload :GraphActionError,    "next_graph/graph_error"
  autoload :GraphCollection,     "next_graph/graph_collection"
  autoload :GraphConfigError,    "next_graph/graph_error"
  autoload :GraphConfigDocument, "next_graph/graph_config_document"
  autoload :GraphConfigLoader,   "next_graph/graph_config_loader"
  autoload :GraphConfigPositions, "next_graph/graph_config_positions"
  autoload :GraphConfigReport,   "next_graph/graph_config_report"
  autoload :GraphArtifact,       "next_graph/graph_artifact"
  autoload :GraphBuildReport,    "next_graph/graph_build_report"
  autoload :GraphBudget,         "next_graph/graph_budget"
  autoload :GraphBudgetEvaluation, "next_graph/graph_budget"
  autoload :GraphBudgetHarness,  "next_graph/graph_budget"
  autoload :GraphBudgetResult,   "next_graph/graph_budget"
  autoload :GraphBudgetTarget,   "next_graph/graph_budget"
  autoload :GraphBudgetTargetMeasurement, "next_graph/graph_budget"
  autoload :GraphBudgetViolation, "next_graph/graph_budget"
  autoload :GraphCorpusBenchmark, "next_graph/graph_corpus_benchmark"
  autoload :GraphCorpusBenchmarkResult, "next_graph/graph_corpus_benchmark"
  autoload :PdfaCompileBenchmark, "next_graph/pdfa_compile_benchmark"
  autoload :PdfaCompileResult, "next_graph/pdfa_compile_benchmark"
  autoload :PilotParity, "next_graph/pilot_parity"
  autoload :GraphPilotParityResult, "next_graph/pilot_parity"
  autoload :AliasRedirects, "next_graph/alias_redirects"
  autoload :GraphCache,          "next_graph/graph_cache"
  autoload :GraphSelection,      "next_graph/graph_selection"
  autoload :GraphSelectionNode,  "next_graph/graph_selection"
  autoload :GraphSelectionOutput, "next_graph/graph_selection"
  autoload :GraphPreview,        "next_graph/preview"
  autoload :GraphPreviewChange,  "next_graph/preview"
  autoload :GraphPreviewOptions, "next_graph/preview"
  autoload :GraphPreviewResult,  "next_graph/preview"
  autoload :GraphPreviewState,   "next_graph/preview"
  autoload :GraphSourceDigest,   "next_graph/graph_source_digest"
  autoload :GraphRegistryGC,     "next_graph/graph_registry_gc"
  autoload :GraphCanonical,      "next_graph/graph_canonical"
  autoload :GraphConfigSchema,   "next_graph/graph_config_schema"
  autoload :GraphDiagnosticReport, "next_graph/graph_diagnostic_report"
  autoload :GraphLineage,        "next_graph/graph_lineage"
  autoload :GraphLock,           "next_graph/graph_lock"
  autoload :GraphMetrics,        "next_graph/graph_metrics"
  autoload :GraphParity,         "next_graph/graph_parity"
  autoload :GraphStep,           "next_graph/graph_step"
  autoload :StagedBuild,         "next_graph/staged_build"
  autoload :StagedFigures,       "next_graph/staged_figures"
  autoload :GraphSchemaGenerator, "next_graph/graph_schema_generator"
  autoload :Agent,              "next_graph/agent"
  autoload :AgentError,         "next_graph/agent"
  autoload :Projection,         "next_graph/projection"
  autoload :ProjectionContract, "next_graph/projection_contract"
  autoload :NodeContract,       "next_graph/node_contract"
  autoload :NodeFamily,         "next_graph/node_family"
  autoload :NodeFamilies,       "next_graph/node_family"
  autoload :NodeRelation,       "next_graph/node_contract"
  autoload :NodeAdapters,       "next_graph/node_adapters"
  autoload :NodeTree,           "next_graph/node_tree"
  autoload :GraphDiagnostic,     "next_graph/graph_diagnostic"
  autoload :Diagnostic,          "next_graph/diagnostic"
  autoload :DiagnosticTaxonomy,  "next_graph/diagnostic_taxonomy"
  autoload :ExecutionProfile,    "next_graph/execution_profile"
  autoload :DiagnosticPolicy,    "next_graph/diagnostic_policy"
  autoload :DiagnosticSuppression, "next_graph/diagnostic_suppression"
  autoload :DiagnosticSink,      "next_graph/diagnostic_sink"
  autoload :DiagnosticReport,    "next_graph/diagnostic_sink"
  autoload :DiagnosticPreflight, "next_graph/diagnostic_preflight"
  autoload :GraphExpander,       "next_graph/graph_expander"
  autoload :GraphDag,            "next_graph/graph_dag"
  autoload :GraphDagNode,        "next_graph/graph_dag_node"
  autoload :GraphDrop,           "next_graph/graph_drop"
  autoload :GraphError,          "next_graph/graph_error"
  autoload :GraphExecutionError, "next_graph/graph_error"
  autoload :GraphActionRunner,   "next_graph/graph_action_runner"
  autoload :GraphExecutor,       "next_graph/graph_executor"
  autoload :GraphInput,          "next_graph/graph_input"
  autoload :GraphKind,           "next_graph/graph_kind"
  autoload :GraphKinds,          "next_graph/graph_kinds"
  autoload :GraphLinker,         "next_graph/graph_linker"
  autoload :GraphModel,          "next_graph/graph_model"
  autoload :GraphModelGraph,     "next_graph/graph_model_graph"
  autoload :GraphModelHistory,   "next_graph/graph_model_history"
  autoload :InformationNodeNeed,   "next_graph/information_node_need"
  autoload :GraphObject,         "next_graph/graph_object"
  autoload :GraphOutput,         "next_graph/graph_output"
  autoload :GraphOrigin,         "next_graph/graph_origin"
  autoload :GraphPlan,           "next_graph/graph_plan"
  autoload :ConfigScaffold,      "next_graph/config_scaffold"
  autoload :ProcessorInput,      "next_graph/processor_input"
  autoload :ProcessorOutput,     "next_graph/processor_output"
  autoload :GraphPortValues,     "next_graph/graph_port_values"
  autoload :GraphProcess,        "next_graph/graph_process"
  autoload :GraphProcessAction,  "next_graph/graph_process_action"
  autoload :Processor,           "next_graph/processor"
  autoload :ProcessorMethod,     "next_graph/processor_method"
  autoload :GraphProvenance,     "next_graph/graph_provenance"
  autoload :InformationNodeProvide, "next_graph/information_node_provide"
  autoload :GraphRecord,         "next_graph/graph_record"
  autoload :GraphReference,      "next_graph/graph_reference"
  autoload :GraphAmbiguousNeed,  "next_graph/graph_resolution"
  autoload :GraphResolution,     "next_graph/graph_resolution"
  autoload :GraphResolutionError, "next_graph/graph_error"
  autoload :GraphResolver,       "next_graph/graph_resolver"
  autoload :GraphStore,          "next_graph/graph_store"
  autoload :GraphTarget,         "next_graph/graph_target"
  autoload :GraphUnresolvedNeed, "next_graph/graph_unresolved_need"
  autoload :GraphValidationError, "next_graph/graph_error"
  autoload :GraphValidator,      "next_graph/graph_validator"
  autoload :ResolvedNeed,        "next_graph/graph_resolved_need"
  autoload :SchemaAnchorName,    "next_graph/schema_anchor_name"
  autoload :SchemaAnchorValidator, "next_graph/schema_anchor_validator"
  autoload :SchemaCategory,      "next_graph/schema_category"
  autoload :SchemaDocumentLink,  "next_graph/schema_document_link"
  autoload :SchemaDocumentLinkResolver, "next_graph/schema_document_link_resolver"
  autoload :SchemaDocumentSourceFormatter, "next_graph/schema_document_source_formatter"
  autoload :SchemaListingDropMethods, "next_graph/schema_listing_drop_methods"
  autoload :SchemaNaming,        "next_graph/schema_naming"
  autoload :SchemaProfile,       "next_graph/schema_profile"
  autoload :SchemaTemplate,      "next_graph/schema_template"
  autoload :SchemaSourceLine,    "next_graph/schema_source_line"
  autoload :SchemaSourceListing, "next_graph/schema_source_listing"
  autoload :SchemaSourceSegment, "next_graph/schema_source_segment"
  autoload :SchemaSourceSpan,    "next_graph/schema_source_span"
  autoload :GraphWorkspace,      "next_graph/graph_workspace"
  autoload :ProcessIsolation,    "next_graph/process_isolation"
  autoload :LiquidProcessor,     "next_graph/processors/liquid_processor"
  autoload :LiquidRender,        "next_graph/actions/liquid_render"
  autoload :LutamlData,          "next_graph/actions/lutaml_data"
  autoload :LutamlDiagram,       "next_graph/actions/lutaml_diagram"
  autoload :LutamlEaUml,         "next_graph/actions/lutaml_ea_uml"
  autoload :LutamlEaXmi,         "next_graph/actions/lutaml_ea_xmi"
  autoload :LutamlExpress,       "next_graph/actions/lutaml_express"
  autoload :LutamlGmlDictionary, "next_graph/actions/lutaml_gml_dictionary"
  autoload :LutamlJsonschema,    "next_graph/actions/lutaml_jsonschema"
  autoload :LutamlProcessor,     "next_graph/processors/lutaml_processor"
  autoload :LutamlXsd,           "next_graph/actions/lutaml_xsd"
  autoload :MathCache,           "next_graph/math_cache"
  autoload :MetanormaCompileDocuments, "next_graph/actions/metanorma_compile_documents"
  autoload :MetanormaHtml,       "next_graph/actions/metanorma_html"
  autoload :MetanormaDocumentPreprocessor, "next_graph/metanorma_document_preprocessor"
  autoload :MetanormaFlavors,    "next_graph/metanorma_flavors"
  autoload :CleanPinAudit,       "next_graph/clean_pin_audit"
  autoload :CollectionAction,    "next_graph/collection_action"
  autoload :CollectionLocaleVariants, "next_graph/collection_locale_variants"
  autoload :SchemaAttachments,   "next_graph/schema_attachments"
  autoload :MetanormaCollectionGraph, "next_graph/actions/metanorma_collection_graph"
  autoload :MetanormaCollectionSite, "next_graph/actions/metanorma_collection_site"
  autoload :MetanormaCollectionPdf, "next_graph/actions/metanorma_collection_pdf"
  autoload :MetanormaPreprocess, "next_graph/actions/metanorma_preprocess"
  autoload :MetanormaPreprocessDocuments, "next_graph/actions/metanorma_preprocess_documents"
  autoload :MetanormaProcessor,  "next_graph/processors/metanorma_processor"
  autoload :ModelProvider,       "next_graph/model_provider"
  autoload :OpenapiDocument,     "next_graph/actions/openapi_document"
  autoload :OpenapiProcessor,    "next_graph/processors/openapi_processor"
  autoload :PlantumlDiagram,     "next_graph/actions/plantuml_diagram"
  autoload :PlantumlProcessor,   "next_graph/processors/plantuml_processor"
  autoload :FlavorPackage,       "next_graph/flavor_package"
  autoload :FlavorManifest,      "next_graph/flavor_package"
  autoload :FlavorDeclarations,  "next_graph/flavor_package"
  autoload :FlavorLabelProfile,  "next_graph/flavor_package"
  autoload :FlavorProvenance,    "next_graph/flavor_package"
  autoload :FlavorBranding,      "next_graph/flavor_package"
  autoload :FlavorLocaleEntry,   "next_graph/flavor_locale_index"
  autoload :FlavorLocaleIndex,   "next_graph/flavor_locale_index"
  autoload :FlavorLabelSelection, "next_graph/flavor_label_selection"
  autoload :FlavorLabelSelectionMatch, "next_graph/flavor_label_selection"
  autoload :FlavorLabelSelectionRule, "next_graph/flavor_label_selection"
  autoload :FlavorRoster,        "next_graph/flavor_roster"
  autoload :FlavorRosterEntry,   "next_graph/flavor_roster"
  autoload :FlavorPackageLoader, "next_graph/flavor_package_loader"
  autoload :FlavorPrecedence,    "next_graph/flavor_precedence"
  autoload :FlavorLayer,         "next_graph/flavor_precedence"
  autoload :FlavorResolution,    "next_graph/flavor_precedence"
  autoload :FlavorPackageError,  "next_graph/graph_error"
  autoload :Plugins,             "next_graph/plugins"
  autoload :Interop,             "next_graph/interop"
  autoload :AdhocLml,            "next_graph/adhoc_lml"
  autoload :RelatonModelProvider, "next_graph/model_provider/relaton_model_provider"
  autoload :SignedPackage,       "next_graph/signed_package"
  autoload :ChangeStream,        "next_graph/change_stream"
  autoload :ConformanceRunner,   "next_graph/conformance_runner"
  autoload :VerificationWave,    "next_graph/verification_wave"
  autoload :Federation,          "next_graph/federation"
  autoload :Archive,             "next_graph/archive"
  autoload :PackageRegistry,     "next_graph/package_registry"
  autoload :FleetConversion,     "next_graph/fleet_conversion"
  autoload :RuntimePath,         "next_graph/runtime_path"
  autoload :LivingStandard,      "next_graph/living_standard"
  autoload :TsBindings,          "next_graph/ts_bindings"
  autoload :LmlSchema,           "next_graph/lml_schema"
  autoload :LmlSchemaGenerator,  "next_graph/lml_schema_generator"
  autoload :LmlSchemaBindingGenerator, "next_graph/lml_schema_binding_generator"
  autoload :LmlSchemaVersionPolicy, "next_graph/lml_schema_version_policy"
  autoload :LmlSchemaValidator,  "next_graph/lml_schema_validator"
  autoload :AgentInterface,      "next_graph/agent_interface"

  # Build engine (metanorma/mxg#107, #108) and schema export / corpus
  # utilities (metanorma/mxg#109).
  autoload :BuildOptions,        "next_graph/build_options"
  autoload :BuildPlan,           "next_graph/build_plan"
  autoload :ExpressReformatter,  "next_graph/express_reformatter"
  autoload :ExpressSchema,       "next_graph/express_schema"
  autoload :Jsdai,               "next_graph/jsdai"
  autoload :NullSchemaCache,     "next_graph/schema_cache"
  autoload :OutputCanonicalizer, "next_graph/output_canonicalizer"
  autoload :Provenance,          "next_graph/provenance"
  autoload :Publication,         "next_graph/publication"
  autoload :SchemaBatchLoader,   "next_graph/schema_batch_loader"
  autoload :SchemaCache,         "next_graph/schema_cache"
  autoload :SchemaExporter,      "next_graph/schema_exporter"
  autoload :SchemaManifestGenerator, "next_graph/schema_manifest_generator"
  autoload :RactorCompat,        "next_graph/ractor_compat"
  autoload :RactorPool,          "next_graph/ractor_pool"
  autoload :SchemaRenderKey,     "next_graph/schema_render_key"
  autoload :SiteBuild,           "next_graph/site_build"
  autoload :SvgQuality,          "next_graph/svg_quality"
  autoload :WorkerPool,          "next_graph/worker_pool"
end

# The content-extensible projection extensions register their output models,
# artifact kinds and derive transforms on load (interop-map, interop-* and
# adhoc-*). Load them with the library so projection definitions can declare
# those emit kinds and derives without an explicit require.
NextGraph::Interop
NextGraph::AdhocLml


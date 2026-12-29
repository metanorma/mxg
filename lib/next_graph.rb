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
  autoload :CeradocAttach,       "next_graph/actions/ceradoc_attach"
  autoload :CeradocDocumentAction, "next_graph/actions/ceradoc_document_action"
  autoload :CeradocIncorporate,  "next_graph/actions/ceradoc_incorporate"
  autoload :CeradocParse,        "next_graph/actions/ceradoc_parse"
  autoload :CeradocParseDocuments, "next_graph/actions/ceradoc_parse_documents"
  autoload :CeradocProcessor,    "next_graph/processors/ceradoc_processor"
  autoload :DatastructData2text, "next_graph/actions/datastruct_data2text"
  autoload :DatastructProcessor, "next_graph/processors/datastruct_processor"
  autoload :EtassiaProcessor,    "next_graph/processors/etassia_processor"
  autoload :EtassiaRender,       "next_graph/actions/etassia_render"
  autoload :EdoxenModelProvider, "next_graph/model_provider/edoxen_model_provider"
  autoload :ExpressirClause,     "next_graph/actions/expressir_clause"
  autoload :ExpressirClauses,    "next_graph/actions/expressir_clauses"
  autoload :ExpressirCollection, "next_graph/actions/expressir_collection"
  autoload :ExpressirExport,     "next_graph/actions/expressir_export"
  autoload :ExpressirDocumentPreprocessor, "next_graph/expressir_document_preprocessor"
  autoload :ExpressirSchemaAnchors, "next_graph/expressir_schema_anchors"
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
  autoload :GraphCache,          "next_graph/graph_cache"
  autoload :GraphCanonical,      "next_graph/graph_canonical"
  autoload :GraphConfigSchema,   "next_graph/graph_config_schema"
  autoload :GraphDiagnosticReport, "next_graph/graph_diagnostic_report"
  autoload :GraphLineage,        "next_graph/graph_lineage"
  autoload :GraphLock,           "next_graph/graph_lock"
  autoload :GraphMetrics,        "next_graph/graph_metrics"
  autoload :GraphParity,         "next_graph/graph_parity"
  autoload :GraphStep,           "next_graph/graph_step"
  autoload :GraphSchemaGenerator, "next_graph/graph_schema_generator"
  autoload :Projection,         "next_graph/projection"
  autoload :NodeContract,       "next_graph/node_contract"
  autoload :NodeFamily,         "next_graph/node_family"
  autoload :NodeFamilies,       "next_graph/node_family"
  autoload :NodeRelation,       "next_graph/node_contract"
  autoload :GraphDiagnostic,     "next_graph/graph_diagnostic"
  autoload :GraphExpander,       "next_graph/graph_expander"
  autoload :GraphDag,            "next_graph/graph_dag"
  autoload :GraphDagNode,        "next_graph/graph_dag_node"
  autoload :GraphDrop,           "next_graph/graph_drop"
  autoload :GraphError,          "next_graph/graph_error"
  autoload :GraphExecutionError, "next_graph/graph_error"
  autoload :GraphExecutor,       "next_graph/graph_executor"
  autoload :GraphInput,          "next_graph/graph_input"
  autoload :GraphKind,           "next_graph/graph_kind"
  autoload :GraphKinds,          "next_graph/graph_kinds"
  autoload :GraphLinker,         "next_graph/graph_linker"
  autoload :GraphModel,          "next_graph/graph_model"
  autoload :GraphModelGraph,     "next_graph/graph_model_graph"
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
  autoload :SchemaDocumentLink,  "next_graph/schema_document_link"
  autoload :SchemaDocumentLinkResolver, "next_graph/schema_document_link_resolver"
  autoload :SchemaSourceLine,    "next_graph/schema_source_line"
  autoload :SchemaSourceListing, "next_graph/schema_source_listing"
  autoload :SchemaSourceSegment, "next_graph/schema_source_segment"
  autoload :SchemaSourceSpan,    "next_graph/schema_source_span"
  autoload :GraphWorkspace,      "next_graph/graph_workspace"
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
  autoload :MetanormaCompileDocuments, "next_graph/actions/metanorma_compile_documents"
  autoload :MetanormaHtml,       "next_graph/actions/metanorma_html"
  autoload :MetanormaDocumentPreprocessor, "next_graph/metanorma_document_preprocessor"
  autoload :MetanormaFlavors,    "next_graph/metanorma_flavors"
  autoload :CollectionAction,    "next_graph/collection_action"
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
  autoload :RelatonModelProvider, "next_graph/model_provider/relaton_model_provider"
end

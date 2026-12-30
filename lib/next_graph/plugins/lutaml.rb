# frozen_string_literal: true

module NextGraph
  module Plugins
    # The LutaML plugin family: EXPRESS/UML/XSD/JSON Schema/GML/EA-XMI
    # document macros and model sources. Its document integration runs
    # the LutaML line preprocessors before ceradoc parses the source and
    # expands the generated model references in the parsed CoreModel.
    class Lutaml < Plugin
      plugin_name "lutaml"
      processor_names "lutaml"

      CONTEXT_ATTRIBUTE = "lutaml_model_document"
      ENTITY_ID_ATTRIBUTE = "lutaml_entity_id"
      FIGURE_ID_ATTRIBUTE = "lutaml_figure_id"

      # The graph supplies the Expressir collection through the source
      # context attributes instead of a document manifest; the express
      # preprocessor binds every express index name to it.
      EXPRESSIR_COLLECTION_ATTRIBUTE = "expressir_collection"

      # Directive tokens that make the LutaML source preprocessors
      # applicable. The fast path skips the pipeline when none is present.
      SOURCE_TOKENS = [
        "[lutaml",
        ":lutaml-",
        "lutaml_xsd::",
        "lutaml_jsonschema::",
        "lutaml_klass_table::",
        "lutaml_enum_table::",
        "lutaml_diagram::",
        "lutaml_ea_diagram::",
        "lutaml_figure::",
        "lutaml_gml_dictionary::",
      ].freeze

      autoload :Directive, "next_graph/plugins/lutaml/directive"
      autoload :Document, "next_graph/plugins/lutaml/document"
      autoload :Engine, "next_graph/plugins/lutaml/engine"
      autoload :Source, "next_graph/plugins/lutaml/source"
      autoload :EntityReference, "next_graph/plugins/lutaml/entity_reference"
      autoload :XmiPartialLoadRegistry,
               "next_graph/plugins/lutaml/partial_load"
      autoload :Logging, "next_graph/plugins/lutaml/logging"
      autoload :Content, "next_graph/plugins/lutaml/content"
      autoload :StructuredTextPreprocessor,
               "next_graph/plugins/lutaml/structured_text"
      autoload :ExpressPreprocessor,
               "next_graph/plugins/lutaml/express_preprocessor"
      autoload :LutamlDataPreprocessor,
               "next_graph/plugins/lutaml/lutaml_data_preprocessor"
      autoload :XsdPreprocessor, "next_graph/plugins/lutaml/xsd_preprocessor"
      autoload :JsonschemaPreprocessor,
               "next_graph/plugins/lutaml/jsonschema_preprocessor"
      autoload :XmiPartialLoadPreparation,
               "next_graph/plugins/lutaml/macros"
      autoload :LutamlKlassTableBlockMacro,
               "next_graph/plugins/lutaml/macros"
      autoload :LutamlEnumTableBlockMacro,
               "next_graph/plugins/lutaml/macros"
      autoload :LutamlEaDiagramBlockMacro,
               "next_graph/plugins/lutaml/macros"
      autoload :LutamlDiagramBlockMacro,
               "next_graph/plugins/lutaml/macros"
      autoload :LutamlDiagramBlock,
               "next_graph/plugins/lutaml/macros"
      autoload :LutamlGmlDictionaryBlockMacro,
               "next_graph/plugins/lutaml/macros"
      autoload :LutamlGmlDictionaryBlock,
               "next_graph/plugins/lutaml/macros"

      def preprocess_source(text, context)
        return text unless document_directive?(text)

        Source.new(document_for(context)).process(text)
      end

      def postprocess_core(core, context)
        return core unless model_references?(context)

        EntityReference.new(document_for(context)).expand(core)
      end

      private

      # Fast path: a source with no LutaML directive (attribute entry or
      # block) is left untouched without loading the engine.
      def document_directive?(text)
        SOURCE_TOKENS.any? { |token| text.include?(token) }
      end

      def model_references?(context)
        ids = context.attributes[ENTITY_ID_ATTRIBUTE]
        figure_ids = context.attributes[FIGURE_ID_ATTRIBUTE]
        (!ids.nil? && !ids.empty?) || (!figure_ids.nil? && !figure_ids.empty?)
      end

      # One document context per source parse, shared by the document and
      # its includes through the source context's attributes.
      def document_for(context)
        context.attributes[CONTEXT_ATTRIBUTE] ||= Document.new(context)
      end
    end
  end
end

require_relative "lutaml/model_api"

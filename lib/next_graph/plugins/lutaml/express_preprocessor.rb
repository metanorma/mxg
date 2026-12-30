# frozen_string_literal: true

module NextGraph
  module Plugins
    class Lutaml < Plugin
      # The `[lutaml,...]`, `[lutaml_express,...]` and
      # `[lutaml_express_liquid,...]` preprocessor: renders an EXPRESS
      # schema (or LutaML LML document) through the block's Liquid template.
      #
      # The graph supplies the Expressir collection through the source
      # context's `expressir_collection` attribute; when present every
      # express index name resolves to it (the legacy graph-bound
      # ExpressirDocumentPreprocessor behavior). Without a collection the
      # document's `:lutaml-express-index:` header entries resolve through
      # the plugin's manifest loader, as in LutaML.
      class ExpressPreprocessor < StructuredTextPreprocessor
        EXPRESS_PREPROCESSOR_REGEX = %r{
          ^                            # Start of line
          \[                           # Opening bracket
          (?:\blutaml\b|               # Match lutaml or
            \blutaml_express\b|        # lutaml_express or
            \blutaml_express_liquid\b) # lutaml_express_liquid
          ,                            # Comma separator
          (?<index_names>[^,]+)?       # Optional index names
          ,?                           # Optional comma
          (?<context_name>[^,]+)?      # Optional context name
          (?<options>,.*)?             # Optional options
          \]                           # Closing bracket
        }x

        protected

        def applicable?(lines)
          lines.any? { |line| line.match?(EXPRESS_PREPROCESSOR_REGEX) }
        end

        def lutaml_liquid?(line)
          line.match(EXPRESS_PREPROCESSOR_REGEX)
        end

        def load_lutaml_file(document, file_path, _options)
          full_path =
            ::Metanorma::Plugin::Lutaml::Utils.relative_file_path(
              document, file_path
            )

          if full_path.end_with?(".exp")
            cache = ::Metanorma::Plugin::Lutaml::ExpressRepositoryCache
            cache.fetch_or_store(cache.source_key([full_path])) do
              ::Expressir::Express::Parser.from_file(full_path)
            end
          else
            require "lutaml/lml"
            file = File.new(full_path, encoding: "UTF-8")
            ::Lutaml::Lml.parse(file)
          end
        end

        def index_type_name
          "EXPRESS"
        end

        def index_missing_message(path)
          "Unable to load EXPRESS index for `#{path}`, " \
            "please define it at `:lutaml-express-index:` or specify " \
            "the full path."
        end

        def update_repo(options, repo)
          adapter = ::Metanorma::Plugin::Lutaml::ExpressRemarkAdapter.for(repo)
          unwrapped = adapter.unwrap
          return unwrapped unless unwrapped

          ::Metanorma::Plugin::Lutaml::ExpressSchemaListing.apply
          ::Metanorma::Plugin::Lutaml::ExpressRemarkFigures.apply
          adapter.decorate_remarks(options)
          unwrapped
        end

        def template(lines)
          ::Liquid::Template.parse(
            lines.join("\n"),
            environment: create_liquid_environment,
          )
        end

        def reorder_schemas(repo_liquid, options)
          return repo_liquid.schemas unless options["selected_schemas"]

          options["selected_schemas"].filter_map do |schema_name|
            repo_liquid.schemas.find do |schema|
              schema.id == schema_name || schema.file_basename == schema_name
            end
          end
        end

        def express_indexes_for(document, input_lines)
          collection = expressir_collection(document)
          if collection
            indexes = {}
            indexes.default_proc = lambda do |hash, key|
              hash[key] = { model: collection }
            end
            return indexes
          end

          ::Metanorma::Plugin::Lutaml::Utils
            .parse_document_express_indexes(document, input_lines)
        end

        private

        def expressir_collection(document)
          collection =
            document.attributes[Lutaml::EXPRESSIR_COLLECTION_ATTRIBUTE]
          return collection if collection

          if defined?(::NextGraph::ExpressirDocumentPreprocessor)
            ::NextGraph::ExpressirDocumentPreprocessor.collection
          end
        end
      end
    end
  end
end

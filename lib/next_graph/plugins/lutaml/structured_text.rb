# frozen_string_literal: true

module NextGraph
  module Plugins
    class Lutaml < Plugin
      # Pure source-text base for the structured-text LutaML preprocessors
      # (express, lutaml_data, xsd, jsonschema). The legacy plugin's
      # BasePreprocessor subclasses Asciidoctor::Extensions::Preprocessor;
      # the mxg model front end reads the same directive grammar over a
      # plain lines enumerator and the Document shim, with no Asciidoctor.
      class StructuredTextPreprocessor
        include Engine
        include Logging
        include Content

        FILE_SYSTEM_PATTERNS = ["%s.liquid", "_%s.liquid", "_%s.adoc"].freeze

        def initialize(document)
          @document = document
        end

        def process(text)
          lines = text.lines(chomp: true)
          return text unless applicable?(lines)

          result = process_lines(lines)
          join_lines(result, text)
        end

        protected

        def applicable?(lines)
          true
        end

        def load_lutaml_file(_document, _file_path, _options)
          raise NotImplementedError,
                "#{self.class}#load_lutaml_file must be implemented"
        end

        def lutaml_liquid?(_line)
          raise NotImplementedError,
                "#{self.class}#lutaml_liquid? must be implemented"
        end

        def index_type_name
          raise NotImplementedError,
                "#{self.class}#index_type_name must be implemented"
        end

        def update_repo(_options, repo)
          repo
        end

        def template(lines)
          ::Liquid::Template.parse(lines.join("\n"))
        end

        def reorder_schemas(repo_liquid, _options)
          repo_liquid
        end

        def index_missing_message(path)
          "Unable to load #{index_type_name} file for `#{path}`, " \
            "please specify the full path."
        end

        def build_file_system(document, options)
          include_paths = [
            ::Metanorma::Plugin::Lutaml::Utils.relative_file_path(document, ""),
          ]
          options["include_path"]&.split(",")&.each do |path|
            include_paths.push(
              ::Metanorma::Plugin::Lutaml::Utils.relative_file_path(
                document, path
              )
            )
          end
          ::Metanorma::Plugin::Lutaml::Liquid::LocalFileSystem
            .new(include_paths, FILE_SYSTEM_PATTERNS)
        end

        # Header express indexes are only consumed by the express
        # preprocessor; the other structured preprocessors never resolve
        # them (a graph preprocessed document still carries its header
        # index entry, which must not trigger a manifest load at parse).
        def express_indexes_for(_document, _input_lines)
          {}
        end

        private

        def process_lines(lines)
          ::Metanorma::Plugin::Lutaml::ExpressRemarkFigures
            .scan_source_imagesdir(@document, lines)

          input_lines = lines.to_enum
          express_indexes = express_indexes_for(@document, input_lines)
          content = process_input_lines(
            document: @document,
            input_lines: input_lines,
            express_indexes: express_indexes,
          )
          content.flat_map do |line|
            line.include?("\n") ? line.split("\n", -1) : line
          end
        end

        def join_lines(result, text)
          out = result.join("\n")
          out += "\n" if !out.empty? && text.end_with?("\n") &&
            !out.end_with?("\n")
          out
        end

        def process_input_lines(document:, input_lines:, express_indexes:)
          result = []
          loop do
            result.push(
              *process_text_blocks(document, input_lines, express_indexes),
            )
          end
          result
        end

        def process_text_blocks(document, input_lines, express_indexes)
          line = input_lines.next
          block_header_match = lutaml_liquid?(line)
          return [line] unless block_header_match

          index_names = block_header_match[:index_names].to_s
            .split(";").map(&:strip)
          context_name = block_header_match[:context_name].to_s.strip
          options = (block_header_match[:options] &&
            parse_options(block_header_match[:options].to_s.strip)) || {}

          end_mark = input_lines.next

          render_liquid_template(
            document: document,
            lines: extract_block_lines(input_lines, end_mark),
            index_names: index_names,
            context_name: context_name,
            options: options,
            indexes: express_indexes,
          )
        end

        def extract_block_lines(input_lines, end_mark)
          block = []
          while (block_line = input_lines.next) != end_mark
            block.push(block_line)
          end
          block
        end

        def gather_context_liquid_items(index_names:, document:,
                                        indexes:, options: {})
          index_names.map do |path|
            if indexes[path] && indexes[path][:model]
              repo = indexes[path][:model]
              repo = update_repo(options, repo)
              indexes[path][:liquid_drop] ||= repo.to_liquid
            else
              full_path =
                ::Metanorma::Plugin::Lutaml::Utils.relative_file_path(
                  document, path
                )
              unless File.file?(full_path)
                raise StandardError, index_missing_message(path)
              end

              repo = load_lutaml_file(document, path, options)
              repo = update_repo(options, repo)
              indexes[path] = { liquid_drop: repo.to_liquid }
            end

            indexes[path]
          end
        end

        def render_liquid_template(document:, lines:, context_name:, # rubocop:disable Metrics/AbcSize,Metrics/MethodLength,Metrics/ParameterLists
                                   index_names:, options:, indexes:)
          options = process_options(document, options)

          all_items = gather_context_liquid_items(
            index_names: index_names, document: document, indexes: indexes,
            options: options.merge("document" => document)
          )

          file_system = build_file_system(document, options)
          parsed_template =
            ::Metanorma::Plugin::Lutaml::LiquidTemplateCache.fetch_or_store(
              lines.join("\n"), owner: self.class.name
            ) { template(lines) }

          all_items.map do |item|
            ::Metanorma::Plugin::Lutaml::LiquidTemplateCache
              .prepare_for_render(parsed_template, file_system: file_system)
            parsed_template.assigns[context_name] = item[:liquid_drop]
            parsed_template.assigns["ordered_schemas"] = reorder_schemas(
              item[:liquid_drop], options
            )
            parsed_template.assigns["schemas_order"] =
              options["selected_schemas"]
            parsed_template.render
          end.flatten
        rescue StandardError => e
          log_message(
            "[#{self.class.name}] Failed to parse LutaML block: #{e.message}",
          )
          raise e
        end

        def process_options(document, options)
          if (config_yaml_path = options.delete("config_yaml"))
            config = read_config_yaml_file(document, config_yaml_path)
            if config["selected_schemas"]
              options["selected_schemas"] =
                config["selected_schemas"]
            end
          end
          options
        end

        def read_config_yaml_file(document, file_path)
          return {} unless file_path

          relative_file_path =
            ::Metanorma::Plugin::Lutaml::Utils.relative_file_path(
              document, file_path
            )
          config_yaml = YAML.safe_load(
            File.read(relative_file_path, encoding: "UTF-8"),
          )

          return {} unless config_yaml["schemas"]

          unless config_yaml["schemas"].is_a?(Hash)
            raise StandardError,
                  "[lutaml_express_liquid] attribute `config_yaml` must " \
                  "point to a YAML file with the `schemas` key as a hash."
          end

          { "selected_schemas" => config_yaml["schemas"].keys }
        end

        def parse_options(options_string)
          options_string
            .to_s
            .scan(/,\s*([^=]+?)=(\s*[^,]+)/)
            .to_h { |elem| elem.map(&:strip) }
        end
      end
    end
  end
end

# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Plugins
    class Lutaml < Plugin
      # Preprocessor for XSD (XML Schema Definition) files. Parses XSD via
      # lutaml-model's XSD parser and exposes the schema object to Liquid
      # templates.
      #
      # Two syntaxes are supported:
      #   Block:  [lutaml_xsd, path, context, options] .... ----
      #   Direct: lutaml_xsd::path[context, template, options]
      class XsdPreprocessor < StructuredTextPreprocessor
        DEFAULT_TEMPLATES_DIR = File.expand_path(
          File.join(
            Gem::Specification.find_by_name("metanorma-plugin-lutaml").gem_dir,
            "lib", "metanorma", "plugin", "lutaml", "liquid_templates", "xsd",
          )
        ).freeze
        DEFAULT_TEMPLATE = "xsd_schema"
        XSD_PREPROCESSOR_REGEX = %r{
          ^                            # Start of line
          \[                           # Opening bracket
          (?:\blutaml_xsd\b)           # lutaml_xsd
          ,                            # Comma separator
          (?<index_names>[^,]+)?       # Optional index names
          ,?                           # Optional comma
          (?<context_name>[^,]+)?      # Optional context name
          (?<options>,.*)?             # Optional options
          \]                           # Closing bracket
        }x

        XSD_DIRECT_REGEX = %r{
          ^\s*                         # Start of line
          lutaml_xsd::                 # Macro prefix
          (?<file_path>[^\[]+?)        # XSD file path
          \[                           # Opening bracket
          (?<context_name>[^,\]]+)     # Context name
          (?:,\s*                      # Comma separator
          (?<template>[^,\]=]+?))?     # Optional template file path
          \s*                          # Optional whitespace
          (?<options>,[^\]]+)?         # Optional options
          \]                           # Closing bracket
          \s*$                         # End of line
        }x

        # The parsed-XSD store is per Ractor: a parsed schema set is
        # unshareable, so a worker keeps its own.
        class << self
          def cache
            ::Metanorma::Plugin::Lutaml::RactorStore
              .fetch(:lutaml_plugin_xsd_cache) do
                ::Metanorma::Plugin::Lutaml::CacheStore.new
              end
          end
        end

        protected

        def applicable?(lines)
          lines.any? do |line|
            line.match?(XSD_PREPROCESSOR_REGEX) ||
              line.match?(XSD_DIRECT_REGEX)
          end
        end

        def lutaml_liquid?(line)
          line.match(XSD_PREPROCESSOR_REGEX)
        end

        def load_lutaml_file(document, file_path, options)
          full_path =
            ::Metanorma::Plugin::Lutaml::Utils.relative_file_path(
              document, file_path
            )
          location = xsd_location(full_path, options)
          cache_key = [full_path, location]

          self.class.cache.fetch_or_store(cache_key) do
            parse_xsd_file(full_path, location)
          end
        end

        def build_file_system(document, options)
          file_system = super
          file_system.roots.push(DEFAULT_TEMPLATES_DIR)
          file_system
        end

        def index_type_name
          "XSD"
        end

        def index_missing_message(path)
          "Unable to load XSD file for `#{path}`, please specify the full path."
        end

        def template(lines)
          ::Liquid::Template.parse(
            lines.join("\n\n"),
            environment: create_liquid_environment,
          )
        end

        private

        def process_text_blocks(document, input_lines, express_indexes)
          match = xsd_direct?(input_lines.peek)
          return handle_direct_block(document, input_lines, match) if match

          super
        end

        def xsd_direct?(line)
          line.match(XSD_DIRECT_REGEX)
        end

        def handle_direct_block(document, input_lines, match)
          input_lines.next # consume the matched line

          file_path = match[:file_path].strip
          context_name = match[:context_name].strip
          options = match[:options] ? parse_options(match[:options].strip) : {}

          schema = load_lutaml_file(document, file_path, options)
          template_source = direct_template_source(document, match[:template],
                                                   context_name)
          tmpl = prepared_direct_template(document, template_source, options)
          tmpl.assigns[context_name] = update_repo(options, schema).to_liquid
          tmpl.assigns["diagrams"] = options["diagrams"] != "false"

          tmpl.render.split("\n", -1)
        rescue StandardError => e
          log_message(
            "[#{self.class.name}] Failed to parse LutaML block: #{e.message}",
          )
          raise e
        end

        def prepared_direct_template(document, template_source, options)
          file_system = build_file_system(document, options)
          tmpl =
            ::Metanorma::Plugin::Lutaml::LiquidTemplateCache.fetch_or_store(
              template_source, owner: self.class.name
            ) { template([template_source]) }
          ::Metanorma::Plugin::Lutaml::LiquidTemplateCache
            .prepare_for_render(tmpl, file_system: file_system)
        end

        def direct_template_source(document, template_path, context_name)
          if template_path.nil? || template_path.strip.empty?
            return "{% render \"#{DEFAULT_TEMPLATE}\", " \
                   "schema: #{context_name}, diagrams: diagrams %}"
          end

          File.read(
            ::Metanorma::Plugin::Lutaml::Utils.relative_file_path(
              document, template_path.strip
            ),
            encoding: "UTF-8",
          )
        end

        def parse_xsd_file(full_path, location)
          content = File.read(full_path, encoding: "UTF-8")
          ::Lutaml::Xml::Schema::Xsd.parse(content, location: location)
        end

        def xsd_location(full_path, options)
          options["location"] || File.dirname(full_path)
        end
      end
    end
  end
end

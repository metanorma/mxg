# frozen_string_literal: true

require "metanorma-plugin-lutaml"
require "moxml"

module NextGraph
  module Plugins
    class Lutaml < Plugin
      # The pure (no Asciidoctor) LutaML engine shared by the LutaML
      # document preprocessors: the plugin-lutaml rendering and XMI
      # modules plus the model-front-end overrides that keep the
      # generated references as data on the document context and render
      # table bodies as source text for ceradoc.
      #
      # The included plugin-lutaml modules are loaded lazily by their
      # own autoloads; only the pure modules are included — the legacy
      # Asciidoctor modules (`LutamlEaXmiBase`, the macros, the
      # preprocessors) are never loaded.
      module Engine
        include Logging
        include ::Metanorma::Plugin::Lutaml::Utils
        include ::Metanorma::Plugin::Lutaml::XmiCache
        include ::Metanorma::Plugin::Lutaml::XmiConfig
        include ::Metanorma::Plugin::Lutaml::XmiPackageFilter
        include ::Metanorma::Plugin::Lutaml::XmiContextBuilder
        include ::Metanorma::Plugin::Lutaml::XmiRenderer

        Utils = ::Metanorma::Plugin::Lutaml::Utils
        Config = ::Metanorma::Plugin::Lutaml::Config
        TemplateI18n = ::Metanorma::Plugin::Lutaml::TemplateI18n
        LiquidTemplateCache = ::Metanorma::Plugin::Lutaml::LiquidTemplateCache
        GcBudget = ::Metanorma::Plugin::Lutaml::GcBudget

        LANGUAGE_ATTR_REGEXP = /\A:language:(.*)\z/
        SEEN_LIQUID_ERRORS_KEY = :next_graph_lutaml_seen_liquid_errors

        # The gem's Utils.notify_render_errors logs through Metanorma::Util
        # unconditionally; the pure mxg front end has no Metanorma logger,
        # so render errors go through the plugin's own Logging sink.
        def notify_render_errors(_document, errors)
          return if errors.empty?

          seen = ::Metanorma::Plugin::Lutaml::RactorStore.fetch(
            SEEN_LIQUID_ERRORS_KEY
          ) { {} }
          errors.group_by { |e| render_error_signature(e) }
            .each do |signature, errs|
            next if seen[signature]

            seen[signature] = true
            log_message(render_error_message(errs))
          end
        end
        XMI_INDEX_REGEXP = %r{
          ^:lutaml-xmi-index:
          (?<index_name>.+?)
          ;
          (?<index_path>.+?)
          ;?
          (?<config_group>
            \s*config=
            (?<config_path>.+)
          )?
          $
        }x

        # Render the model into AsciiDoc source lines, recording the model
        # reference inventory on the document attributes the CoreModel
        # postprocessor reads.
        def model_representation(lutaml_doc, document, add_context, options)
          fill_in_entities_refs_attributes(document, lutaml_doc, options)
          contexts = create_context_object(lutaml_doc, add_context, options,
                                           "context")
          contexts["labels"] = ::Metanorma::Plugin::Lutaml::TemplateI18n
            .labels_for(
              document: document,
              language: options.language,
              i18n_file: options.i18n_file,
            )
          render_result, errors = ::Metanorma::Plugin::Lutaml::Utils
            .render_liquid_string(
              template_string: template(options.section_depth || 2,
                                        options.render_style,
                                        options.include_root),
              contexts: contexts,
              document: document,
              include_path: template_path(document, options.template_path),
            )
          notify_render_errors(document, errors)
          additional_context = contexts.fetch("context")
            .fetch("additional_context", {})
          register_document_model_anchors(document, additional_context)
          render_result.split("\n")
        end

        # Record the model reference inventory on the document attributes;
        # the CoreModel postprocessor expands the emitted references and
        # filters unknown/non-entity targets without an inline macro.
        def register_document_model_anchors(document, additional_context)
          document.attributes["lutaml_model_anchors"] =
            additional_context["model_anchors"] || {}
          document.attributes["lutaml_model_anchorable"] =
            additional_context["model_anchorable"] || []
        end

        # Render a klass/enum table macro body to AsciiDoc text: shared by
        # the block-macro expansion that hands the rendered table to
        # ceradoc.
        def render_table_content(document, context, context_name, attrs)
          table_tmpl = ::Metanorma::Plugin::Lutaml::LiquidTemplateCache
            .prepare_for_render(get_template(document, attrs))
          table_tmpl.assigns[context_name] = context
          table_tmpl.assigns["labels"] =
            ::Metanorma::Plugin::Lutaml::TemplateI18n.labels_for(
              document: document,
              language: attrs["language"],
              i18n_file: attrs["i18n_file"],
            )

          if attrs["external_data"]
            attrs["external_data"].split(";").each do |data_item|
              external_name, external_data_path = data_item.split(":")
              table_tmpl.assigns[external_name.strip] =
                content_from_file(document, external_data_path.strip)
            end
          end

          rendered_table = table_tmpl.render
          ::Metanorma::Plugin::Lutaml::GcBudget.gc_when_bloated!
          rendered_table
        end

        # Render a GML dictionary template body text: shared by the block
        # macro and block expansions, which hand the rendered AsciiDoc to
        # ceradoc.
        def render_gml_dictionary_text(tmpl, document, attrs, orig_gml_path)
          ::Metanorma::Plugin::Lutaml::GcBudget.gc_when_bloated!
          dict = get_gml_dictionary_for(document, orig_gml_path)
          ::Metanorma::Plugin::Lutaml::LiquidTemplateCache
            .prepare_for_render(tmpl)
          tmpl.assigns[attrs["context"]] = ::GmlDictionaryDrop.new(dict)
          tmpl.render
        end

        # A document-scale compile resolves the same dictionary files many
        # times; re-reading and re-parsing per macro was duplicate work.
        def get_gml_dictionary_for(document, orig_gml_path)
          gml_path = Utils.relative_file_path(document, orig_gml_path)
          gml_dictionary_cache.fetch_or_store(gml_path) do
            require "ogc/gml"
            ::Ogc::Gml::Dictionary.from_xml(xml_content(gml_path))
          end
        end

        def get_gml_dictionary(document, orig_gml_path)
          get_gml_dictionary_for(document, orig_gml_path)
        end

        def gml_dictionary_cache
          ::Metanorma::Plugin::Lutaml::RactorStore
            .fetch(:lutaml_plugin_gml_dictionary_cache) do
              ::Metanorma::Plugin::Lutaml::CacheStore.new(max_size: 512)
            end
        end

        def gml_dictionary_template(document, template_path)
          if template_path.nil?
            log_error("[lutaml_gml_dictionary] Error: Template not found!")
          end

          rel_tmpl_path = Utils.relative_file_path(document, template_path)
          ::Metanorma::Plugin::Lutaml::LiquidTemplateCache
            .fetch_or_store_file(
              rel_tmpl_path,
              owner: "#{self.class.name}#gml_dictionary_template",
            ) { ::Liquid::Template.parse(File.read(rel_tmpl_path)) }
        end

        def xml_content(filepath)
          File.read(filepath).gsub(
            'xmlns:gml="http://www.opengis.net/gml"',
            'xmlns:gml="http://www.opengis.net/gml/3.2"',
          )
        end

        private

        def render_error_signature(err)
          original = render_error_original(err)
          base = "#{err.class}: #{err.message}"
          original ? "#{base} (#{original.class}: #{original.message})" : base
        end

        def render_error_original(err)
          return unless err.is_a?(
            ::Metanorma::Plugin::Lutaml::Utils::LiquidErrorCapturer::WithOriginal
          )

          err.original_error
        end

        def render_error_message(errs)
          err = errs.first
          count_label = errs.size > 1 ? " (#{errs.size}x)" : ""
          parts = [
            "[metanorma-plugin-lutaml] Liquid render error#{count_label}:",
            "  #{err.class}: #{err.message}",
          ]
          original = render_error_original(err)
          if original
            parts << "  Caused by: #{original.class}: #{original.message}"
          end
          backtrace = err.backtrace&.first(3)&.join("\n").to_s
          parts << backtrace unless backtrace.empty?
          parts.join("\n")
        end

        def lutaml_document_from_file_or_cache(document, file_path, yaml_config, yaml_config_path = nil) # rubocop:disable Metrics/AbcSize,Metrics/MethodLength,Metrics/CyclomaticComplexity,Layout/LineLength,Metrics/PerceivedComplexity
          full_path = Utils.relative_file_path(document, file_path)
          if document.attributes["lutaml_xmi_cache"] &&
              document.attributes["lutaml_xmi_cache"][full_path]
            return document.attributes["lutaml_xmi_cache"][full_path]
          end

          guidance = get_guidance(document, yaml_config.guidance)
          result_document = parse_result_document(full_path, guidance)

          # load EA extensions for Xmi::EaRoot
          yaml_config.ea_extension&.each do |ea_extension_path|
            ea_extension_full_path = File.expand_path(
              ea_extension_path, File.dirname(yaml_config_path)
            )

            # unload the extension if it is already loaded — the module
            # name mirrors Xmi::EaRoot#get_module_name_from_definition,
            # read through moxml so nothing parses with Nokogiri
            xmi_doc = Moxml.parse(File.read(ea_extension_full_path))
            profile_node = xmi_doc.at_xpath("//UMLProfile/Documentation")
            extension_id = profile_node.attributes
              .find { |attr| attr.name == "name" }.value.capitalize
            if Xmi::EaRoot.extension_loaded?(extension_id)
              Xmi::EaRoot.unload_extension(extension_id)
            end

            Xmi::EaRoot.load_extension(ea_extension_full_path)
          end

          # store in document.attributes as cache
          document.attributes["lutaml_xmi_cache"] ||= {}
          document.attributes["lutaml_xmi_cache"][full_path] = result_document

          result_document
        end

        def get_guidance(document, guidance_config)
          return unless guidance_config

          guidance_yaml = Utils.relative_file_path(document, guidance_config)
          guidance = ::Metanorma::Plugin::Lutaml::Config::Guidance.from_yaml(
            File.read(guidance_yaml, encoding: "UTF-8"),
          )
          guidance.to_yaml_hash
        end

        def parse_yaml_config_file(document, file_path)
          return ::Metanorma::Plugin::Lutaml::Config::Root.new if file_path.nil?

          relative_file_path = Utils.relative_file_path(document, file_path)

          ::Metanorma::Plugin::Lutaml::Config::Root.from_yaml(
            File.read(relative_file_path, encoding: "UTF-8"),
          )
        end

        def get_xmi_path(parent, target, attrs)
          return get_path_from_index(parent, attrs["index"]) if attrs["index"]

          Utils.relative_file_path(parent.document, target)
        end

        def get_path_from_index(parent, index_name)
          lutaml_xmi_index = parent.document
            .attributes["lutaml_xmi_index"][index_name]

          if lutaml_xmi_index.nil? || lutaml_xmi_index[:path].nil?
            log_error(
              "[metanorma-plugin-lutaml] lutaml_xmi_index error: " \
              "XMI index #{index_name} path not found!",
            )
            return nil
          end

          lutaml_xmi_index[:path]
        end

        def get_macro_regexp
          self.class.const_get(:MACRO_REGEXP)
        end

        def process_xmi_index_lines(document, line)
          block_match = line.match(XMI_INDEX_REGEXP)
          return if block_match.nil?

          name = block_match[:index_name]&.strip
          path = block_match[:index_path]&.strip
          config = block_match[:config_path]&.strip

          document.attributes["lutaml_xmi_index"] ||= {}
          document.attributes["lutaml_xmi_index"][name] = {
            path: path,
            config: config,
          }
        end

        def capture_document_language(document, line)
          match = line.match(LANGUAGE_ATTR_REGEXP)
          return unless match

          language = match[1].strip
          document.attributes["lutaml_document_language"] = language
        end

        def process_text_blocks(document, input_lines)
          line = input_lines.next
          capture_document_language(document, line)
          process_xmi_index_lines(document, line)
          block_match = line.match(get_macro_regexp)

          return [line] if block_match.nil?

          config_yaml_path = block_match[2]&.strip
          xmi_or_index = block_match[1]&.strip

          lutaml_document, yaml_config = load_lutaml_doc_and_config(
            document,
            xmi_or_index,
            config_yaml_path,
          )

          fill_in_diagrams_attributes(document, lutaml_document, yaml_config)
          model_representation(
            lutaml_document, document,
            collect_additional_context(document, input_lines, input_lines.next),
            yaml_config
          )
        end

        def load_lutaml_doc_and_config(document, filepath_or_index, config_yaml_path)
          index = filepath_or_index.match(/index=(.*)/)

          if index
            index_name = index[1]

            if document.attributes["lutaml_xmi_index"][index_name].nil? ||
                document.attributes["lutaml_xmi_index"][index_name][:path].nil?
              log_error(
                "[metanorma-plugin-lutaml] lutaml_xmi_index error: " \
                "XMI index #{index_name} path not found!",
              )
            end

            filepath_or_index = document
              .attributes["lutaml_xmi_index"][index_name][:path]
            config_yaml_path = document
              .attributes["lutaml_xmi_index"][index_name][:config]
          end

          yaml_config = parse_yaml_config_file(document, config_yaml_path)
          lutaml_document = lutaml_document_from_file_or_cache(
            document,
            filepath_or_index,
            yaml_config,
            Utils.relative_file_path(document, config_yaml_path),
          )
          [lutaml_document, yaml_config]
        end

        def collect_block_lines(input_lines, end_mark)
          block_lines = []

          while (block_line = input_lines.next) != end_mark
            block_lines.push(block_line)
          end

          block_lines
        end

        def log_error(message)
          log_message(message)
        end
      end
    end
  end
end

::NextGraph::Plugins::Lutaml::XmiPartialLoadRegistry.install!

# frozen_string_literal: true

module NextGraph
  module Plugins
    class Lutaml < Plugin
      # Line-oriented source preprocessing for the model front end.
      #
      # The preprocessors rewrite source lines before ceradoc parses them.
      # They run through the plugin's before_parse hook, with a Document
      # context standing in for the Asciidoctor document the legacy
      # preprocessors read.
      class LinePreprocessor
        def initialize(document)
          @document = document
        end

        def process(text)
          process_source(text)
        end

        private

        def process_source(text)
          lines = text.lines(chomp: true)
          result = process_lines(lines)
          out = result.join("\n")
          out += "\n" if !out.empty? && text.end_with?("\n") &&
            !out.end_with?("\n")
          out
        end

        def process_lines(lines)
          processed_lines(@document, lines.to_enum)
        end
      end

      # The Enterprise Architect / XMI preprocessors share the pure
      # LutaML engine and extract their nested directive blocks without
      # an Asciidoctor parse tree.
      class EaXmiBase < LinePreprocessor
        include Engine

        SUPPORTED_NESTED_MACRO = %w[
          before diagram_include_block after include_block package_text
        ].freeze

        # The nested block directives in a preprocessor's template body:
        # `[.role, name="value", ...]` followed by a fenced block. They
        # are the plugin's own directive grammar (consumed before the
        # generated AsciiDoc is parsed), not document content.
        ATTRLIST_LINE = /\A\[(.+)\]\z/
        FENCE_LINE = /\A(?:\.{3,}|-{3,}|={3,}|\*{3,}|_{3,})\z/

        # The engine's legacy entry point takes (document, reader); the
        # model front end takes source text.
        def process(text)
          process_source(text)
        end

        private

        def collect_additional_context(document, input_lines, end_mark)
          additional_context = Hash.new { |hash, key| hash[key] = [] }
          additional_context["all_macros"] = []
          block_lines = collect_block_lines(input_lines, end_mark)
          processed = process_lines(block_lines)
          nested_directive_blocks(processed).each do |block|
            name = block[:role]
            next unless SUPPORTED_NESTED_MACRO.include?(name)

            package = block[:package]
            macro_keyword = [name, package].compact.join(";")
            attrs = block[:attrs]
            text = block[:text]
            additional_context[macro_keyword]
              .push({ "text" => text }.merge(attrs))
            additional_context["all_macros"]
              .push({ "text" => text, "type" => name,
                      "package" => package }.merge(attrs))
          end
          additional_context
        end

        def nested_directive_blocks(lines)
          blocks = []
          index = 0
          while index < lines.length
            attr_match = ATTRLIST_LINE.match(lines[index].to_s.strip)
            fence = lines[index + 1]
            unless attr_match && fence && FENCE_LINE.match?(fence.strip)
              index += 1
              next
            end

            closing = find_closing_fence(lines, index + 2, fence.strip)
            unless closing
              index += 1
              next
            end

            role, attrs = parse_directive_attrlist(attr_match[1])
            package = attrs.delete("package")
            blocks << {
              role: role,
              package: package,
              attrs: attrs,
              text: (lines[(index + 2)...closing] || []).join("\n"),
            }
            index = closing + 1
          end
          blocks
        end

        def find_closing_fence(lines, start, fence)
          (start...lines.length).find do |position|
            lines[position].to_s.strip == fence
          end
        end

        def parse_directive_attrlist(text)
          role = nil
          attrs = {}
          split_attrlist_tokens(text).each do |token|
            token = token.strip
            next if token.empty?

            match = /\A([^=]+)=(.*)\z/.match(token)
            unless match
              role ||= token.delete_prefix(".")
              next
            end

            name = match[1].strip
            value = unquote(match[2].strip)
            if name == "role"
              role = value
            else
              attrs[name] = value
            end
          end
          [role, attrs]
        end

        def split_attrlist_tokens(text)
          tokens = []
          current = +""
          quote = nil
          text.each_char do |char|
            if quote
              current << char
              quote = nil if char == quote
            elsif char == '"' || char == "'"
              quote = char
              current << char
            elsif char == ","
              tokens << current
              current = +""
            else
              current << char
            end
          end
          tokens << current
          tokens
        end

        def unquote(value)
          return value[1...-1] if value.length >= 2 &&
            ((value.start_with?('"') && value.end_with?('"')) ||
             (value.start_with?("'") && value.end_with?("'")))

          value
        end
      end

      # `[lutaml_uml_datamodel_description,<model>,<config>]` with a
      # template body.
      class UmlDatamodelDescription < EaXmiBase
        MACRO_REGEXP =
          /\A\[lutaml_uml_datamodel_description,([^,]+),?(.+)?\]/

        private

        def parse_result_document(full_path, guidance)
          ::Metanorma::Plugin::Lutaml::EaSourceDocument
            .liquid_drops(full_path, guidance)
        end
      end

      # `[lutaml_ea_xmi,<model>,<config>]` with a template body.
      class EaXmi < EaXmiBase
        MACRO_REGEXP = /\A\[lutaml_ea_xmi,([^,]+),?(.+)?\]/

        private

        def parse_result_document(full_path, guidance)
          ::Metanorma::Plugin::Lutaml::EaSourceDocument
            .liquid_drops(full_path, guidance)
        end
      end

      # `[lutaml_ea_uml,<model>,<config>]` with a Liquid template body
      # over the LutaML-UML document.
      class EaUml < EaXmiBase
        MACRO_REGEXP = /\A\[lutaml_ea_uml,([^,]+),?(.+)?\]/

        private

        def parse_result_document(full_path, _guidance)
          case File.extname(full_path).downcase
          when ".xmi" then ::Ea::Xmi::Parser.parse(full_path)
          when ".qea" then ::Ea.to_uml(full_path)
          when ".lur"
            repo = ::Lutaml::UmlRepository::Repository.from_file(full_path)
            repo.document
          end
        end

        def process_text_blocks(document, input_lines)
          line = input_lines.next
          process_xmi_index_lines(document, line)
          block_match = line.match(get_macro_regexp)
          return [line] if block_match.nil?

          config_yaml_path = block_match[2]&.strip
          filepath_or_index = block_match[1]&.strip
          lutaml_document, yaml_config = load_lutaml_doc_and_config(
            document, filepath_or_index, config_yaml_path,
          )
          block_lines = collect_block_lines(input_lines, input_lines.next)
          render_result, errors = ::Metanorma::Plugin::Lutaml::Utils.render_liquid_string(
            template_string: block_lines.join("\n"),
            contexts: create_default_context_object(
              lutaml_document, yaml_config
            ),
            document: document,
            include_path: template_path(document, yaml_config.template_path),
          )
          notify_render_errors(document, errors)
          render_result.split("\n")
        end

        def create_default_context_object(uml_document, options)
          context_name = options.context_name || "context"
          { context_name => uml_document.to_liquid }
        end
      end

      # `[lutaml_xmi_uml,<model>,<config>]` with a Liquid template body
      # over the Sparx XMI liquid drops.
      class XmiUml < EaXmiBase
        MACRO_REGEXP = /\A\[lutaml_xmi_uml,([^,]+),?(.+)?\]/

        private

        def parse_result_document(full_path, guidance)
          ::Ea::Xmi::Parser.serialize_to_liquid(full_path, guidance)
        end

        def process_text_blocks(document, input_lines)
          line = input_lines.next
          process_xmi_index_lines(document, line)
          block_match = line.match(get_macro_regexp)
          return [line] if block_match.nil?

          config_yaml_path = block_match[2]&.strip
          xmi_or_index = block_match[1]&.strip
          lutaml_document, yaml_config = load_lutaml_doc_and_config(
            document, xmi_or_index, config_yaml_path,
          )
          block_lines = collect_block_lines(input_lines, input_lines.next)
          render_result, errors = ::Metanorma::Plugin::Lutaml::Utils.render_liquid_string(
            template_string: block_lines.join("\n"),
            contexts: create_default_context_object(
              lutaml_document, yaml_config
            ),
            document: document,
            include_path: template_path(document, yaml_config.template_path),
          )
          notify_render_errors(document, errors)
          render_result.split("\n")
        end

        def create_default_context_object(uml_document, options)
          context_name = options.context_name || "context"
          { context_name => uml_document.to_liquid }
        end
      end

      # Source-text preprocessing: the LutaML line preprocessors applied in
      # their legacy registration order, followed by the macro/directive
      # expansions (block macros and blocks). Each processor is a no-op on
      # files without its directive.
      class Source
        PROCESSORS = [
          LutamlDataPreprocessor,
          XsdPreprocessor,
          JsonschemaPreprocessor,
          ExpressPreprocessor,
          UmlDatamodelDescription,
          EaXmi,
          EaUml,
          XmiPartialLoadPreparation,
          LutamlDiagramBlockMacro,
          LutamlEaDiagramBlockMacro,
          LutamlDiagramBlock,
          LutamlGmlDictionaryBlockMacro,
          LutamlGmlDictionaryBlock,
          LutamlKlassTableBlockMacro,
          LutamlEnumTableBlockMacro,
          XmiUml,
        ].freeze

        def initialize(document)
          @document = document
        end

        def process(text)
          @document.scan_attribute_entries(text.lines(chomp: true))
          PROCESSORS.reduce(text) do |current, processor|
            processor.new(@document).process(current)
          end
        end
      end
    end
  end
end

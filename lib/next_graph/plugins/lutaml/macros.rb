# frozen_string_literal: true

module NextGraph
  module Plugins
    class Lutaml < Plugin
      # Stand-in for the Asciidoctor parent (the enclosing block) that the
      # plugin's XMI helpers read the document from.
      Parent = Struct.new(:document)

      # Shared base for the line-oriented macro expansions: expand the
      # plugin's own directives into AsciiDoc source before ceradoc parses
      # it.
      class LineDirectiveProcessor
        include Engine
        include Logging
        include Content

        def initialize(document)
          @document = document
        end

        def process(text)
          lines = text.lines(chomp: true)
          return text unless applicable?(lines)

          result = process_lines(lines)
          out = result.join("\n")
          out += "\n" if !out.empty? && text.end_with?("\n") &&
            !out.end_with?("\n")
          out
        end

        protected

        def applicable?(_lines)
          true
        end

        def process_lines(lines)
          lines
        end

        def image_block_lines(attrs)
          parts = []
          alt = attrs["alt"]
          parts << "alt=#{attribute_value(alt)}" if present?(alt)
          %w[align float role width height].each do |key|
            value = attrs[key]
            parts << "#{key}=#{attribute_value(value)}" if present?(value)
          end
          lines = []
          lines << "[[#{attrs['id']}]]" if present?(attrs["id"])
          lines << ".#{attrs['title']}" if present?(attrs["title"])
          lines << "image::#{attrs['target']}[#{parts.join(',')}]"
          lines
        end

        def generate_attrs(attrs)
          %w[id align float title role width height alt]
            .reduce({}) do |memo, key|
              memo[key] = attrs[key] if attrs.key?(key)
              memo
            end
        end

        def listing_block_lines(source, attrs)
          fence = listing_fence(source)
          lines = []
          lines << "[[#{attrs['id']}]]" if present?(attrs["id"])
          lines << ".#{attrs['title']}" if present?(attrs["title"])
          lines << "[source,lutaml]"
          lines << fence
          lines.concat(source.to_s.split("\n", -1))
          lines << fence
          lines
        end

        def listing_fence(text)
          longest = text.to_s.lines.map do |line|
            line.strip[/\A-+/].to_s.length
          end.max || 0
          "-" * [4, longest + 1].max
        end

        def present?(value)
          !value.nil? && !value.to_s.empty?
        end

        def attribute_value(value)
          text = value.to_s
          if text.match?(/[,<>\[\]"]/) || text != text.strip
            "\"#{text.gsub('"', '\"')}\""
          else
            text
          end
        end
      end

      # `[lutaml_klass_table::path[package="X", name="Y"]]` block macro:
      # renders the class/datatype table through the bundled template.
      class LutamlKlassTableBlockMacro < LineDirectiveProcessor
        BLOCK_MACRO_NAME = "lutaml_klass_table"
        CONTEXT_NAME = "klass"
        DEFAULT_TEMPLATE = File.join(
          ::Metanorma::Plugin::Lutaml::XmiRenderer::LIQUID_INCLUDE_PATH,
          "_klass_table.liquid",
        ).freeze

        protected

        def applicable?(lines)
          lines.any? { |line| line.include?("#{BLOCK_MACRO_NAME}::") }
        end

        def process_lines(lines)
          lines.flat_map do |line|
            macro = Directive.block_macro(line, [BLOCK_MACRO_NAME])
            next [line] unless macro

            _, target, attrs = macro
            expand(target, attrs)
          end
        end

        def expand(target, attrs)
          xmi_path = get_xmi_path(Parent.new(@document), target, attrs)
          path = get_name_path(attrs)
          guidance = if attrs["guidance"]
                       get_guidance(@document, attrs["guidance"])
                     end
          klass = serialize_klass_or_datatype_drop_by_name(
            xmi_path, path, @document, guidance
          )
          render_table_content(@document, klass, CONTEXT_NAME, attrs)
            .split("\n", -1)
        end

        def get_default_template
          DEFAULT_TEMPLATE
        end
      end

      # `[lutaml_enum_table::path[...]]` block macro.
      class LutamlEnumTableBlockMacro < LineDirectiveProcessor
        BLOCK_MACRO_NAME = "lutaml_enum_table"
        CONTEXT_NAME = "enum"
        DEFAULT_TEMPLATE = File.join(
          ::Metanorma::Plugin::Lutaml::XmiRenderer::LIQUID_INCLUDE_PATH,
          "_enum_table.liquid",
        ).freeze

        protected

        def applicable?(lines)
          lines.any? { |line| line.include?("#{BLOCK_MACRO_NAME}::") }
        end

        def process_lines(lines)
          lines.flat_map do |line|
            macro = Directive.block_macro(line, [BLOCK_MACRO_NAME])
            next [line] unless macro

            _, target, attrs = macro
            expand(target, attrs)
          end
        end

        def expand(target, attrs)
          xmi_path = get_xmi_path(Parent.new(@document), target, attrs)
          path = get_name_path(attrs)
          enum = serialize_enum_drop_by_name(xmi_path, path, @document)
          render_table_content(@document, enum, CONTEXT_NAME, attrs)
            .split("\n", -1)
        end

        def get_default_template
          DEFAULT_TEMPLATE
        end
      end

      # `lutaml_ea_diagram::[name="...", base_path="...", format="png"]`
      # block macro: an image block for a diagram in the EA model.
      class LutamlEaDiagramBlockMacro < LineDirectiveProcessor
        BLOCK_MACRO_NAME = "lutaml_ea_diagram"

        protected

        def applicable?(lines)
          lines.any? { |line| line.include?("#{BLOCK_MACRO_NAME}::") }
        end

        def process_lines(lines)
          lines.flat_map do |line|
            macro = Directive.block_macro(line, [BLOCK_MACRO_NAME])
            next [line] unless macro

            expand(macro[2])
          end
        end

        def expand(attrs)
          orig_doc = get_original_document(attrs["index"])
          diagram = fetch_diagram_by_name(orig_doc, attrs)
          return [] if diagram.nil?

          through_attrs = generate_attrs(attrs)
          through_attrs["target"] = img_src_path(attrs, diagram)
          through_attrs["title"] = diagram.name
          image_block_lines(through_attrs)
        end

        def parse_result_document(full_path, guidance = nil)
          ::Ea::Xmi::Parser.serialize_to_liquid(full_path, guidance)
        end

        def get_original_document(index = nil)
          path = get_path_from_index(Parent.new(@document), index) if index
          if index && path
            return lutaml_document_from_file_or_cache(
              @document, path, ::Metanorma::Plugin::Lutaml::Config::Root.new
            )
          end

          first_path = @document.attributes["lutaml_xmi_cache"]&.keys&.first
          if first_path
            return lutaml_document_from_file_or_cache(
              @document, first_path,
              ::Metanorma::Plugin::Lutaml::Config::Root.new
            )
          end

          first_index = @document.attributes["lutaml_xmi_index"]&.keys&.first
          return unless first_index

          path_from_index = get_path_from_index(
            Parent.new(@document), first_index
          )
          return unless path_from_index

          lutaml_document_from_file_or_cache(
            @document, path_from_index,
            ::Metanorma::Plugin::Lutaml::Config::Root.new
          )
        end

        def img_src_path(attrs, diagram)
          base_path = attrs["base_path"]
          format = attrs["format"] || "png"
          img_path =
            ::Metanorma::Plugin::Lutaml::Utils.relative_file_path(
              @document, base_path
            )
          "#{img_path}/#{diagram.xmi_id}.#{format}"
        end

        def fetch_diagram_by_name(orig_doc, attrs)
          name = attrs["name"]
          package_name = attrs["package"]
          found_diagrams = []
          loop_sub_packages(
            orig_doc.packages.first, name, found_diagrams, package_name
          )
          found_diagrams.first
        end

        def loop_sub_packages(package, name, found_diagrams, package_name)
          found_diagram = package.diagrams.find { |diag| diag.name == name }

          if found_diagram && package_name &&
              found_diagram.package_name != package_name
            found_diagram = nil
          end

          found_diagrams << found_diagram if found_diagram

          package.packages.each do |sub_package|
            loop_sub_packages(sub_package, name, found_diagrams, package_name)
          end
        end
      end

      # `lutaml_diagram::file.lutaml[]` block macro: generates the diagram
      # image with the LutaML Graphviz formatter and expands to an image
      # block.
      class LutamlDiagramBlockMacro < LineDirectiveProcessor
        BLOCK_MACRO_NAME = "lutaml_diagram"
        DIAGRAM_LANGUAGE = "lutaml"

        protected

        def applicable?(lines)
          lines.any? { |line| line.include?("#{BLOCK_MACRO_NAME}::") }
        end

        def process_lines(lines)
          lines.flat_map do |line|
            macro = Directive.block_macro(line, [BLOCK_MACRO_NAME])
            next [line] unless macro

            _, target, attrs = macro
            expand(target, attrs)
          end
        end

        def expand(target, attrs)
          full_path =
            ::Metanorma::Plugin::Lutaml::Utils.relative_file_path(
              @document, target
            )
          uml_document = ::Lutaml::Lml.parse(File.new(full_path, encoding: "UTF-8"))
          filename = generate_file(uml_document)
          through_attrs = generate_attrs(attrs)
          through_attrs["target"] = filename
          through_attrs["title"] = uml_document.caption
          image_block_lines(through_attrs)
        rescue StandardError => e
          warn(e.message)
          attrs["language"] = DIAGRAM_LANGUAGE
          listing_block_lines(target, attrs)
        end

        # If no :imagesdir: leave the image file in the lutaml folder.
        def generate_file(uml_document)
          require "lutaml/graphviz"
          require "pathname"
          require "tempfile"
          require "fileutils"

          formatter = ::Lutaml::Formatter::Graphviz.new
          formatter.type = :png

          path_lutaml = "lutaml"
          imagesdir = if @document.attr("imagesdir")
                        File.join(@document.attr("imagesdir"), path_lutaml)
                      else
                        path_lutaml
                      end
          result_path = ::Metanorma::Plugin::Lutaml::Utils.relative_file_path(
            @document, imagesdir
          )
          result_pathname = Pathname.new(result_path)
          result_pathname.mkpath
          File.writable?(result_pathname) ||
            raise("Destination path #{result_path} not writable for Lutaml!")

          outfile = Tempfile.new(["lutaml", ".png"])
          outfile.binmode
          outfile.puts(formatter.format(uml_document))
          outfile.close

          filename = File.basename(outfile.path)
          FileUtils.cp(outfile, result_pathname) && outfile.unlink

          File.join(path_lutaml, filename)
        end
      end

      # `[lutaml_diagram]` + literal fenced block: the inline LutaML
      # diagram source expanded to an image block.
      class LutamlDiagramBlock < LutamlDiagramBlockMacro
        STYLE = "lutaml_diagram"
        FENCE = /\A\.{4,}\z/

        protected

        def applicable?(lines)
          lines.any? { |line| line.strip == "[#{STYLE}]" }
        end

        def process_lines(lines)
          result = []
          index = 0
          while index < lines.length
            parsed = Directive.attrlist_line(lines[index])
            fence_line = lines[index + 1]
            unless parsed && parsed[0] == STYLE && fence_line &&
                FENCE.match?(fence_line.strip)
              result << lines[index]
              index += 1
              next
            end

            _style, _positionals, attrs = parsed
            fence = fence_line.strip
            closing = find_closing_fence(lines, index + 2, fence)
            unless closing
              result << lines[index]
              index += 1
              next
            end

            source = lines[(index + 2)...closing].join("\n")
            result.concat(expand_source(source, attrs))
            index = closing + 1
          end
          result
        end

        def expand_source(source, attrs)
          uml_document = ::Lutaml::Lml.parse(source)
          filename = generate_file(uml_document)
          through_attrs = generate_attrs(attrs)
          through_attrs["target"] = filename
          through_attrs["title"] = uml_document.caption
          image_block_lines(through_attrs)
        rescue StandardError => e
          warn(e.message)
          attrs["language"] = DIAGRAM_LANGUAGE
          listing_block_lines(source, attrs)
        end

        def find_closing_fence(lines, start, fence)
          (start...lines.length).find do |position|
            lines[position].to_s.strip == fence
          end
        end
      end

      # `lutaml_gml_dictionary::path[template="...", context=dict]` block
      # macro: renders the dictionary through the given Liquid template.
      class LutamlGmlDictionaryBlockMacro < LineDirectiveProcessor
        BLOCK_MACRO_NAME = "lutaml_gml_dictionary"

        protected

        def applicable?(lines)
          lines.any? { |line| line.include?("#{BLOCK_MACRO_NAME}::") }
        end

        def process_lines(lines)
          lines.flat_map do |line|
            macro = Directive.block_macro(line, [BLOCK_MACRO_NAME])
            next [line] unless macro

            _, target, attrs = macro
            tmpl = gml_dictionary_template(@document, attrs["template"])
            render_gml_dictionary_text(tmpl, @document, attrs, target)
              .split("\n", -1)
          end
        end
      end

      # `[lutaml_gml_dictionary,"path",context=dict]` open block: renders
      # the block body as the Liquid template over the dictionary.
      class LutamlGmlDictionaryBlock < LineDirectiveProcessor
        STYLE = "lutaml_gml_dictionary"
        FENCE = "--"

        protected

        def applicable?(lines)
          lines.any? { |line| line.start_with?("[#{STYLE},") }
        end

        def process_lines(lines)
          result = []
          index = 0
          while index < lines.length
            parsed = Directive.attrlist_line(lines[index])
            fence_line = lines[index + 1]
            unless parsed && parsed[0] == STYLE && fence_line &&
                fence_line.strip == FENCE
              result << lines[index]
              index += 1
              next
            end

            _style, positionals, attrs = parsed
            gml_path = positionals.first
            closing = find_closing_fence(lines, index + 2)
            unless closing
              result << lines[index]
              index += 1
              next
            end

            source = lines[(index + 2)...closing].join("\n")
            tmpl =
              ::Metanorma::Plugin::Lutaml::LiquidTemplateCache.fetch_or_store(
                source, owner: self.class.name
              ) { ::Liquid::Template.parse(source) }
            result.concat(
              render_gml_dictionary_text(tmpl, @document, attrs, gml_path)
                .split("\n", -1)
            )
            index = closing + 1
          end
          result
        end

        def find_closing_fence(lines, start)
          (start...lines.length).find do |position|
            lines[position].to_s.strip == FENCE
          end
        end
      end

      # Scans the fully expanded document source once, before the table
      # macros expand, and prepares the partial-load seeds for every table
      # macro. The lines pass through unchanged.
      class XmiPartialLoadPreparation < LineDirectiveProcessor
        def process(text)
          lines = text.lines(chomp: true)
          XmiPartialLoadRegistry.prepare(@document, lines)
          text
        end
      end
    end
  end
end

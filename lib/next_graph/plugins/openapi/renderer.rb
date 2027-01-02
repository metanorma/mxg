# frozen_string_literal: true

module NextGraph
  module Plugins
    class Openapi < Plugin
      # CommonMark description conversion through the ceradoc hub when it
      # is available in the bundle (markdown parsing into the AsciiDoc
      # writer over the CoreModel pipeline). Without it, descriptions pass
      # through with only the link bridge.
      begin
        require "ceradoc"
        require "ceradoc/markdown"
        require "ceradoc/asciidoc"
        MONOREPO = true
      rescue LoadError, NameError
        MONOREPO = false
      end

      # Renders an OpenAPI document as normative AsciiDoc sections.
      # Descriptions are CommonMark (per the OpenAPI spec) and convert
      # to AsciiDoc through the ceradoc tree: OpenAPI(Markdown) →
      # Ceradoc → Metanorma.
      class Renderer
        def initialize(document)
          @document = document
        end

        def render
          [preface, schemas_section, paths_section].compact.join("\n\n")
        end

        private

        # The preface is a section: spliced content must stay at `==`
        # level (a level-0 line mid-document degrades to a paragraph)
        def preface
          info = @document.info || {}
          lines = ["== #{info['title'] || 'OpenAPI document'}", ""]
          lines << "API version: #{@document.openapi}" if @document.openapi
          if (desc = info["description"])
            lines << to_asciidoc(desc) << ""
          end
          lines.join("\n")
        end

        def schemas_section
          schemas = @document.schemas
          return nil if schemas.empty?

          lines = ["== Schemas", ""]
          schemas.each do |name, schema|
            lines.concat(schema_lines(schema, name))
          end
          lines.join("\n")
        end

        def schema_lines(schema, name)
          lines = ["=== #{name}", ""]
          if (desc = schema.description) && !desc.empty?
            lines << to_asciidoc(desc) << ""
          end
          lines << "Type: `#{schema.type}`" << "" if schema.type
          lines.concat(property_table(schema, name))
        end

        def property_table(schema, name)
          entries = schema.property_entries
          return [] if entries.nil? || entries.empty?

          rows = entries.sort_by(&:name).map { |entry| property_row(entry) }
          [".Properties of #{name}",
           "[cols=\"2,1,7\",options=\"header\"]",
           "|===",
           "|Name |Type |Description",
           *rows,
           "|===",
           ""]
        end

        def property_row(entry)
          schema = entry.schema
          "|#{entry.name} |`#{schema&.type}` |#{cell(schema&.description)}"
        end

        # table cells take plain text: escape the cell delimiter and
        # flatten the (CommonMark) description to one line
        def cell(text)
          (text || "").gsub("|", "\\|").gsub(/\s+/, " ").strip
        end

        def paths_section
          paths = @document.paths
          return nil if paths.nil? || paths.empty?

          lines = ["== Paths", ""]
          paths.sort.each do |path, item|
            lines.concat(operation_lines(path, item))
          end
          lines.join("\n")
        end

        def operation_lines(path, item)
          entries = (item["operations"] || item).select do |_, op|
            op.is_a?(Hash)
          end
          entries.flat_map do |method, operation|
            ["=== #{method.to_s.upcase} #{path}", "",
             *operation_text(operation)]
          end
        end

        # most real corpora carry summary (the one-liner), not
        # description; the tiles bundled OAS has summary on all 39
        def operation_text(operation)
          %w[summary description].filter_map do |key|
            if (text = operation[key])
              to_asciidoc(text) << ""
            end
          end
        end

        def to_asciidoc(markdown)
          adoc = convert_markdown(markdown)
          # Ceradoc's Markdown converter does not convert CommonMark links
          # yet (they pass through raw); bridge the dominant inline form to
          # AsciiDoc's https://url[text]. Remove once ceradoc grows
          # native link support.
          adoc.gsub(/\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)/) do
            "#{Regexp.last_match(2)}[#{Regexp.last_match(1)}]"
          end
        end

        def convert_markdown(markdown)
          return markdown unless MONOREPO

          Ceradoc.convert(markdown, from: :markdown, to: :asciidoc)
        rescue LoadError, NameError
          markdown
        end
      end
    end
  end
end

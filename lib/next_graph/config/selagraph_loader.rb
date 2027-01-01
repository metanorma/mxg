# frozen_string_literal: true

require "ceradoc"

module NextGraph
  module Config
    # Reads a Selagraph configuration document into the typed Config::File
    # declaration. The syntax is one `mxg.config` typed block whose body
    # carries one typed block per declaration, grouped by config section
    # (`mxg.data-source`, `mxg.model`, `mxg.process`, ...). Entries fill the
    # config fields; nested brace entries fill map-valued fields; nested
    # typed blocks fill collection fields (`mxg.model` children, component
    # models/processes, site redirects, projection stages).
    #
    # The syntax layer only produces the hash shape the lutaml-model
    # key_value mappings declare; Config::File.from_hash does the typed
    # construction, so the config models remain the single source of truth.
    class SelagraphLoader
      ROOT_TYPES = %w[mxg.config mxg.config-file].freeze

      ROOT_SECTIONS = {
        "mxg.data-source" => "data_sources",
        "mxg.component" => "components",
        "mxg.expansion" => "expansions",
        "mxg.model" => "models",
        "mxg.process" => "processes",
        "mxg.output" => "outputs",
        "mxg.view" => "views",
        "mxg.layout" => "layouts",
        "mxg.profile" => "profiles",
        "mxg.parameter" => "parameters",
        "mxg.transform" => "transforms",
        "mxg.projection" => "projections",
        "mxg.site" => "site",
        "mxg.variants" => "variants",
      }.freeze

      CHILD_SECTIONS = {
        "mxg.component" => {
          "mxg.model" => "models",
          "mxg.process" => "processes",
        },
        "mxg.model" => {
          "mxg.model" => "children",
        },
        "mxg.site" => {
          "mxg.redirect" => "redirects",
        },
        "mxg.projection" => {
          "mxg.parameter" => "parameters",
          "mxg.derive" => "derive",
          "mxg.present" => "present",
          "mxg.emit" => "emit",
        },
      }.freeze

      SECTIONS = %i[
        data_sources components expansions models processes outputs views
        layouts profiles parameters transforms projections
      ].freeze

      class << self
        def parse(text, path: nil)
          document = ::Ceradoc::Selagraph.parse(text)
          blocks = Array(document.blocks)
          include_model = defined?(::Ceradoc::Selagraph::Model::Include) &&
            ::Ceradoc::Selagraph::Model::Include
          includes = blocks.filter_map do |block|
            next unless include_model && block.is_a?(include_model)

            block.target.to_s
          end
          root = blocks.find do |block|
            block.is_a?(::Ceradoc::Selagraph::Model::TypedBlock) &&
              ROOT_TYPES.include?(block.type_name.to_s)
          end
          unless root
            raise GraphConfigError.new(
              "invalid Selagraph config: expected a top-level " \
              "`{ type: mxg.config ... }` block",
              origin: GraphOrigin.new(path: path)
            )
          end
          data = typed_block_data(root)
          data["include"] = includes unless includes.empty?
          File.from_hash(data)
        rescue ::Ceradoc::Error, Lutaml::Model::Error => e
          raise GraphConfigError.new(
            "invalid Selagraph config: #{e.message}",
            origin: GraphOrigin.new(path: path)
          )
        end

        # Assigns declaration origins by locating each declaration's id/name
        # line in the Selagraph source; line numbers are best-effort.
        def assign_origins(declaration, path, text)
          lines = text.lines
          declaration.origin = GraphOrigin.new(path: path, line: 1)
          SECTIONS.each do |section|
            Array(declaration.public_send(section)).each do |item|
              assign_item_origin(item, path, lines, section.to_s)
            end
          end
          declaration
        end

        private

        def assign_item_origin(item, path, lines, section)
          line = line_for(lines, item)
          if item.is_a?(Config::Originated)
            item.origin = GraphOrigin.new(path: path, line: line, section: section,
                                          id: declaration_id(item))
          end
          %i[models processes children redirects].each do |collection|
            next unless item.class.attributes.key?(collection)

            Array(item.public_send(collection)).each do |child|
              assign_item_origin(child, path, lines, section)
            end
          end
        end

        def declaration_id(item)
          attributes = item.class.attributes
          return item.id if attributes.key?(:id) && item.id
          return item.name if attributes.key?(:name) && item.name

          nil
        end

        def line_for(lines, item)
          id = declaration_id(item)
          return nil if id.nil?

          pattern = /^\s*(id|name):\s*["']?#{Regexp.escape(id.to_s)}["']?\s*$/
          index = lines.index { |line| line.match?(pattern) }
          index && index + 1
        end

        def typed_block_data(block)
          data = {}
          Array(block.entries).each do |entry|
            assign(data, entry.key.to_s, entry_value(entry))
          end
          Array(block.body).grep(::Ceradoc::Selagraph::Model::TypedBlock)
                         .each do |child|
            section = child_section(block.type_name.to_s, child.type_name.to_s)
            raise GraphConfigError, "unknown Selagraph config type #{child.type_name.inspect}" unless section

            assign(data, section, typed_block_data(child))
          end
          data
        end

        def child_section(parent_type, child_type)
          if ROOT_TYPES.include?(parent_type) && ROOT_SECTIONS.key?(child_type)
            return ROOT_SECTIONS[child_type]
          end

          CHILD_SECTIONS.dig(parent_type, child_type)
        end

        def entry_value(entry)
          if entry.map_value || Array(entry.entries).any?
            entries_data(Array(entry.entries))
          else
            parse_scalar(entry.value)
          end
        end

        def entries_data(entries)
          entries.each_with_object({}) do |entry, data|
            assign(data, entry.key.to_s, entry_value(entry))
          end
        end

        def assign(data, key, value)
          if value.is_a?(Array) && data[key].is_a?(Array)
            data[key] = data[key] + value
          elsif data.key?(key)
            existing = data[key]
            data[key] = (existing.is_a?(Array) ? existing : [existing]) + [value]
          else
            data[key] = value
          end
        end

        def parse_scalar(raw)
          text = raw.to_s.strip
          return nil if text.empty? || %w[null nil].include?(text)
          return true if text == "true"
          return false if text == "false"

          if (text.start_with?('"') && text.end_with?('"')) ||
              (text.start_with?("'") && text.end_with?("'"))
            return unquote(text)
          end
          if text.start_with?("[") && text.end_with?("]")
            begin
              return JSON.parse(text)
            rescue JSON::ParserError
              return text[1...-1].split(",").map { |item| unquote(item.strip) }
            end
          end
          if text.start_with?("{") && text.end_with?("}")
            begin
              return JSON.parse(text)
            rescue JSON::ParserError
              return text
            end
          end
          return text.to_i if text.match?(/\A[-+]?\d+\z/)
          return text.to_f if text.match?(/\A[-+]?\d*\.\d+\z/)

          text
        end

        def unquote(text)
          value = text.to_s
          return value if value.length < 2

          if value.start_with?('"') && value.end_with?('"')
            begin
              return JSON.parse(value)
            rescue JSON::ParserError
              return value[1...-1]
            end
          end
          value.start_with?("'") && value.end_with?("'") ? value[1...-1] : value
        end
      end
    end
  end
end

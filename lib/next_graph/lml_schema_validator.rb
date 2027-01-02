# frozen_string_literal: true

require "json_schemer"
require "psych"

module NextGraph
  # Validates a parsed configuration against the generated JSON Schemas
  # (NextGraph::LmlSchemaGenerator.schemas) and the LML schema_version
  # compatibility policy (NextGraph::LmlSchemaVersionPolicy), translating
  # JSON Schema errors into positioned GraphDiagnostic instances.
  #
  # GraphConfigSchema calls this additively: the legacy structural checks keep
  # emitting mxg:config/* diagnostics; the generated schema adds
  # mxg:schema/* diagnostics and the version policy adds
  # mxg:schema/unsupported-version / mxg:schema/missing-version, all carrying
  # the YAML origin line.
  class LmlSchemaValidator
    # JSON Schema type keywords (a mismatch reports the expected type as the
    # error's type field).
    JSON_TYPES = %w[array boolean integer number object string null].freeze

    ERROR_CODES = {
      "required" => "mxg:schema/missing-key",
      "const" => "mxg:schema/const",
      "pattern" => "mxg:schema/pattern",
      "minLength" => "mxg:schema/min-length",
      "maxLength" => "mxg:schema/max-length",
      "minItems" => "mxg:schema/min-items",
      "maxItems" => "mxg:schema/max-items",
      "oneOf" => "mxg:schema/one-of",
      "anyOf" => "mxg:schema/any-of",
      "enum" => "mxg:schema/enum",
    }.freeze

    class << self
      def schema_for(kind)
        schemas = (@schemas ||= {})
        schemas[kind.to_s] ||= JSONSchemer.schema(
          LmlSchemaGenerator.schemas.fetch(kind.to_s)
        )
      end

      # The config document kind a parsed config most closely declares:
      # data-source (only data_sources), processes (workflow sections only),
      # output (only outputs), config otherwise. (This names the shape of an
      # MXG config file; the Metanorma flavor document profile is a different
      # concept, belonging to the Selagraph/Ceradoc layer.)
      def config_kind_for(data)
        return "config" unless data.is_a?(Hash)

        keys = data.keys.map(&:to_s)
        source = keys.include?("data_sources")
        workflow = %w[models processes components expansions].any? { |name| keys.include?(name) }
        output = keys.include?("outputs")
        if source && !workflow && !output
          "data-source"
        elsif workflow && !source && !output
          "processes"
        elsif output && !source && !workflow
          "output"
        else
          "config"
        end
      end

      # Version-policy diagnostics for a parsed config file of the given
      # config document kind.
      def version_diagnostics(data, path:, text: nil, config_kind: nil)
        return [] unless data.is_a?(Hash)

        LmlSchemaVersionPolicy.diagnostics(
          config_kind || config_kind_for(data), data, path: path, text: text,
        )
      end

      # Structural diagnostics from the generated JSON Schema. schema_version
      # is left to the version policy and the legacy GraphConfigSchema check.
      def structural_diagnostics(data, path:, text: nil, config_kind: nil)
        return [] unless data.is_a?(Hash)

        kind = config_kind || config_kind_for(data)
        lines = yaml_pointer_lines(text)
        id = data["id"] || data[:id]
        seen = {}
        schema_for(kind).validate(data).filter_map do |error|
          pointer = error["data_pointer"].to_s
          next if pointer == "/schema_version"
          next if version_required_error?(error)

          line = lines[pointer] || lines[""] || 1
          code = code_for(error)
          key = [line, code]
          next if seen[key]

          seen[key] = true
          diagnostic(error, code: code, path: path, line: line, section: kind,
                              id: id, pointer: pointer)
        end
      end

      def diagnostics(data, path:, text: nil, config_kind: nil)
        version_diagnostics(data, path: path, text: text, config_kind: config_kind) +
          structural_diagnostics(data, path: path, text: text, config_kind: config_kind)
      end

      private

      def diagnostic(error, code:, path:, line:, section:, id:, pointer:)
        GraphDiagnostic.error(
          "generated schema: #{error['error']}",
          origin: GraphOrigin.new(path: path, line: line, section: section, id: id),
          code: code,
          params: {
            "type" => error["type"].to_s,
            "data_pointer" => pointer,
            "schema_pointer" => error["schema_pointer"].to_s,
          },
        )
      end

      def code_for(error)
        type = error["type"].to_s
        schema_pointer = error["schema_pointer"].to_s
        return "mxg:schema/unknown-key" if schema_pointer.end_with?("/additionalProperties")
        return "mxg:schema/invalid-type" if JSON_TYPES.include?(type)

        ERROR_CODES.fetch(type, "mxg:schema/invalid")
      end

      # The version policy reports the missing schema_version; keep a root
      # required error only when other required root keys are missing too.
      def version_required_error?(error)
        return false unless error["type"].to_s == "required"
        return false unless error["data_pointer"].to_s.empty?

        missing = error["error"].to_s.split(":").last.to_s.split(",").map(&:strip)
        missing == ["schema_version"]
      end

      # JSON pointer => 1-based YAML line map for a config document.
      def yaml_pointer_lines(text)
        return {} if text.nil? || text.to_s.empty?

        root = Psych.parse(text.to_s)&.root
        return {} unless root

        lines = {}
        walk_yaml(root, "", lines)
        lines
      rescue Psych::SyntaxError
        {}
      end

      def walk_yaml(node, pointer, lines)
        lines[pointer] ||= node.start_line + 1
        case node
        when Psych::Nodes::Mapping
          node.children.each_slice(2) do |key, value|
            next unless key.is_a?(Psych::Nodes::Scalar)

            child = "#{pointer}/#{escape_pointer(key.value.to_s)}"
            lines[child] = key.start_line + 1
            walk_yaml(value, child, lines) if value
          end
        when Psych::Nodes::Sequence
          node.children.each_with_index do |child, index|
            child_pointer = "#{pointer}/#{index}"
            lines[child_pointer] = child.start_line + 1
            walk_yaml(child, child_pointer, lines)
          end
        end
      end

      def escape_pointer(token)
        token.to_s.gsub("~", "~0").gsub("/", "~1")
      end
    end
  end
end

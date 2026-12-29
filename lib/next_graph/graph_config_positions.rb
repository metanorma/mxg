# frozen_string_literal: true

require "psych"

module NextGraph
  # Reads the YAML source of one config file and pairs each parsed Config
  # declaration with the line it was declared on, assigning its GraphOrigin.
  # The declarations are paired with the YAML sequence entries by position
  # (the loader and lutaml-model keep the declaration order).
  class GraphConfigPositions
    SECTIONS = {
      data_sources: "data_sources",
      components: "components",
      expansions: "expansions",
      models: "models",
      processes: "processes",
      outputs: "outputs",
      views: "views",
      layouts: "layouts",
      profiles: "profiles",
      parameters: "parameters",
      transforms: "transforms",
      projections: "projections",
    }.freeze

    def initialize(path, text)
      @path = path
      @root = Psych.parse(text)&.root
      @key_lines = top_level_key_lines
    end

    def line_of_key(key)
      @key_lines[key.to_s]
    end

    def assign(document)
      declaration = document.declaration
      declaration.origin = GraphOrigin.new(path: @path)
      pairs = mapping_pairs(@root)
      SECTIONS.each do |attribute, section|
        assign_section(declaration, attribute, pairs[section], section)
      end
      if declaration.site
        declaration.site.origin = GraphOrigin.new(
          path: @path, line: line_of_key("site"), section: "site"
        )
      end
      document
    end

    private

    def assign_section(owner, attribute, node, section)
      declarations = Array(owner.public_send(attribute))
      entries = sequence_entries(node)
      declarations.each_with_index do |declaration, index|
        entry = entries[index]
        next unless entry

        declaration.origin = GraphOrigin.new(
          path: @path, line: entry[:line], section: section,
          id: declaration_id(declaration)
        )
        assign_nested(declaration, entry[:node])
      end
    end

    def declaration_id(declaration)
      attributes = declaration.class.attributes
      if attributes.key?(:id)
        declaration.id
      elsif attributes.key?(:name)
        declaration.name
      end
    end

    def assign_nested(declaration, node)
      if declaration.is_a?(Config::Model)
        pairs = mapping_pairs(node)
        assign_section(declaration, :children, pairs["children"], "models")
      elsif declaration.is_a?(Config::Component)
        pairs = mapping_pairs(node)
        assign_section(declaration, :models, pairs["models"], "models")
        assign_section(declaration, :processes, pairs["processes"], "processes")
      end
    end

    def sequence_entries(node)
      return [] unless node.is_a?(Psych::Nodes::Sequence)

      node.children.map do |child|
        { line: child.start_line + 1, node: child }
      end
    end

    def mapping_pairs(node)
      return {} unless node.is_a?(Psych::Nodes::Mapping)

      node.children.each_slice(2).each_with_object({}) do |(key, value), pairs|
        pairs[key.value.to_s] = value if key.is_a?(Psych::Nodes::Scalar)
      end
    end

    def top_level_key_lines
      return {} unless @root.is_a?(Psych::Nodes::Mapping)

      @root.children.each_slice(2).each_with_object({}) do |(key, _value), lines|
        lines[key.value.to_s] = key.start_line + 1 if key.is_a?(Psych::Nodes::Scalar)
      end
    end
  end
end

# frozen_string_literal: true

require "expressir"
require "lutaml/model"

module NextGraph
  module Validation
    # One unresolved documentation EXPRESS link: where it was found, what
    # it pointed at, and why it does not resolve.
    class LinkIssue < Lutaml::Model::Serializable
      attribute :file, :string
      attribute :line, :integer
      attribute :link, :string
      attribute :reason, :string

      key_value do
        map "file", to: :file
        map "line", to: :line
        map "link", to: :link
        map "reason", to: :reason
      end

      def report_line
        "#{file}:#{line} - <<express:#{link}>> - #{reason}"
      end
    end

    # The documentation-link gate report.
    class LinkReport < Lutaml::Model::Serializable
      include PrettyJson

      attribute :adoc_count, :integer
      attribute :exp_count, :integer
      attribute :total_links, :integer
      attribute :issues, LinkIssue, collection: true

      key_value do
        map "adoc_count", to: :adoc_count
        map "exp_count", to: :exp_count
        map "total_links", to: :total_links
        map "issues", to: :issues, value_map: EMPTY
      end
    end

    # Resolves the `<<express:schema[.element[.path]]>>` links of documents
    # and schema remarks against the interface-scoped {SchemaIndex}.
    #
    # A citation resolves through the citing schema's interfaces only: the
    # schema named in the link must declare the element or make it visible
    # through its USE/REFERENCE interfaces; a manifest-wide sibling scan is
    # never used.
    class LinkValidator
      PRIMITIVE_TYPE_NAMES = %w[INTEGER REAL STRING BOOLEAN NUMBER BINARY
                                LOGICAL].freeze

      def initialize(index)
        @index = index
      end

      # @param links_by_file [Hash{String => Array<String>}]
      # @return [Array<LinkIssue>]
      def validate(links_by_file)
        unresolved = []
        links_by_file.each do |file, links|
          line_index = build_link_line_index(file)
          links.each do |link|
            line_idx = line_index[link]
            next unless line_idx

            issue = validate_link(link, file, line_idx)
            unresolved << issue if issue
          end
        end
        unresolved
      end

      private

      def build_link_line_index(file)
        content = File.read(file)
        index = {}
        content.lines.each_with_index do |line, idx|
          line.scan(LinkValidation::EXPRESS_LINK_PATTERN).flatten.each do |link|
            index[link] ||= idx
          end
        end
        index
      end

      def validate_link(link, file, line_idx)
        parts = link.split(".")
        if parts.size == 1
          validate_schema_only(parts[0], file, line_idx, link)
        else
          validate_element(parts, file, line_idx, link)
        end
      end

      def validate_schema_only(schema_name, file, line_idx, link)
        return if @index.find_schema(schema_name)

        issue(file, line_idx, link, "Schema '#{schema_name}' not found")
      end

      def validate_element(parts, file, line_idx, link)
        schema_name = parts[0]
        element_name = parts[1]
        schema = @index.find_schema(schema_name)
        unless schema
          return issue(file, line_idx, link,
                       "Schema '#{schema_name}' not found")
        end

        element = @index.find_element(schema_name, element_name)
        unless element
          return issue(file, line_idx, link,
                       "Element '#{element_name}' not found in schema '#{schema_name}'")
        end
        return nil unless parts.size > 2

        validate_deep_path(schema, element, parts[2..], file, line_idx, link)
      end

      def validate_deep_path(schema, element, path_parts, file, line_idx, link)
        current = element
        current_path = "#{schema.id}.#{element.id}"

        path_parts.each do |part|
          next_node, failure = navigate(schema, current, part, current_path)
          return issue(file, line_idx, link, failure) if failure

          current = next_node
          current_path += ".#{part}"
        end
        nil
      end

      # Navigate one path segment from an entity (attribute) or a type
      # (enumeration value, or the underlying named type).
      def navigate(schema, node, part, current_path)
        case node
        when Expressir::Model::Declarations::Entity
          navigate_entity(node, part, current_path)
        when Expressir::Model::Declarations::Type
          navigate_type(schema, node, part, current_path)
        else
          [nil, "Cannot navigate deeper from '#{current_path}'"]
        end
      end

      def navigate_entity(entity, part, current_path)
        attribute = Array(entity.attributes).find do |candidate|
          candidate.id&.casecmp?(part)
        end
        return [attribute, nil] if attribute

        [nil, "Attribute '#{part}' not found in entity '#{current_path}'"]
      end

      def navigate_type(schema, type, part, current_path)
        underlying = type.underlying_type
        unless underlying
          return [nil, "Cannot navigate deeper from type '#{current_path}'"]
        end

        if underlying.is_a?(Expressir::Model::DataTypes::Enumeration)
          navigate_enumeration(underlying, part, current_path)
        else
          navigate_underlying(schema, underlying, current_path)
        end
      end

      def navigate_enumeration(underlying, part, current_path)
        value = Array(underlying.items).find do |item|
          item.id&.casecmp?(part)
        end
        return [value, nil] if value

        [nil, "Enumeration value '#{part}' not found in type '#{current_path}'"]
      end

      def navigate_underlying(schema, underlying, current_path)
        base_type = resolve_base_type(schema, underlying)
        return [nil, "Base type not found for '#{current_path}'"] unless base_type

        [base_type, nil]
      end

      def resolve_base_type(schema, underlying)
        return nil if PRIMITIVE_TYPE_NAMES.include?(underlying.to_s.upcase)
        return @index.find_element(schema.id, underlying) if underlying.is_a?(String)

        underlying if underlying.is_a?(Expressir::Model::ModelElement)
      end

      def issue(file, line_idx, link, reason)
        LinkIssue.new(file: file.to_s, line: line_idx + 1, link: link,
                      reason: reason)
      end
    end
  end
end

# frozen_string_literal: true

module NextGraph
  # A namespaced schema anchor name: `namespace` is the EXPRESS schema id
  # that declares the anchor, `local_name` is the path inside that schema
  # (for example `action`, `action.name`). Expressir reference base paths
  # carry the file + `.exp.` prefix; `from_path` strips that file prefix
  # and splits the schema namespace from the local declaration name.
  #
  # This is the declaration namespace used by schema documents: every
  # declaration in a schema is scoped by its schema id, so two schemas can
  # both declare `action.name` without colliding in the graph.
  class SchemaAnchorName
    attr_reader :namespace, :local_name

    def initialize(namespace:, local_name:)
      @namespace = namespace
      @local_name = local_name
    end

    def self.from_qualified(qualified)
      parts = qualified.to_s.split(".")
      return nil if parts.empty? || parts.first.empty?

      if parts.size == 1
        new(namespace: parts.first, local_name: parts.first)
      else
        new(namespace: parts.first, local_name: parts[1..].join("."))
      end
    end

    def self.from_path(path)
      return nil if path.nil? || path.empty?

      suffix = path_after_exp(path)
      suffix && from_qualified(suffix)
    end

    # A reference resolves to the schema anchor when it is an interface's
    # schema reference (REFERENCE FROM schema), whose Expressir base path
    # is anchored to the importing schema rather than the imported schema.
    def self.from_reference(node)
      parent = node.respond_to?(:parent) ? node.parent : nil
      if parent.is_a?(Expressir::Model::Declarations::Interface) &&
          parent.schema.equal?(node)
        return new(namespace: node.id, local_name: node.id)
      end

      from_path(node.base_path)
    end

    def self.path_after_exp(path)
      parts = path.to_s.split(".")
      boundary = parts.rindex("exp")
      return nil unless boundary && boundary + 1 < parts.size

      parts[(boundary + 1)..].join(".")
    end

    # the anchor id emitted in the HTML document: the schema itself is
    # `[[schema]]`; every nested declaration is `[[schema.local]]`
    def emitted_anchor
      local_name == namespace ? namespace : "#{namespace}.#{local_name}"
    end

    def to_anchor
      MetanormaProcessor::Anchor.new(id: local_name, namespace: namespace)
    end

    def ==(other)
      other.is_a?(self.class) &&
        other.namespace == @namespace &&
        other.local_name == @local_name
    end
    alias eql? ==

    def hash
      [self.class, @namespace, @local_name].hash
    end
  end
end

# frozen_string_literal: true

require "json"
require "fileutils"
require "digest"
require "lutaml/model"
require "lutaml/model/lml"
require "lutaml/lml"

module NextGraph
  # The LML SSOT generator (#33): the lutaml-model declarations are exported
  # to one LML model definition per model, and JSON Schema documents, Ruby
  # bindings and a version manifest are generated from those LML definitions.
  #
  # The pipeline is strictly one-directional:
  #
  #   lutaml-model classes (Config::*, Projection::*)
  #     --Lutaml::Model::Lml.export_plan--> LML model documents (schema/lml/*.lml)
  #     --Lutaml::Lml.parse_document------> JSON Schema + Ruby bindings + manifest
  #
  # The JSON Schema is projected from the parsed LML rather than
  # Lutaml::Model::Schema.to_json: the framework generator emits attribute
  # names instead of the key_value wire names and does not express the
  # cardinality-required members, shared value definitions or the per-document
  # root profiles.
  #
  # `write` rewrites generated/; `write(check: true)` is the CI cleanliness
  # gate: it regenerates in memory and reports every file whose committed
  # content drifted.
  class LmlSchemaGenerator
    DIR = File.join(NextGraph::ROOT, "generated").freeze

    LML_VERSION = "1.0"
    BINDING_NAMESPACE = "NextGraph::Generated"

    class Error < GraphError; end

    class << self
      # The generated artifact map: relative path under generated/ => content.
      def files
        new.files
      end

      # Write (or check) every generated artifact below dir. Returns the
      # relative paths that were written or, with check: true, drifted.
      def write(dir = DIR, check: false)
        changed = []
        files.each do |relative, content|
          path = File.join(dir, relative)
          next if File.file?(path) && File.read(path) == content

          changed << relative
          next if check

          FileUtils.mkdir_p(File.dirname(path))
          File.write(path, content)
        end
        changed.concat(stale_files(dir)) if check
        changed
      end

      # Files under the generated tree that the generator does not produce.
      # Never deleted (the tree is the user's); reported so --check fails
      # until they are reconciled.
      def stale_files(dir)
        return [] unless File.directory?(dir)

        expected = files.keys
        Dir.glob(File.join(dir, "**", "*"), File::FNM_DOTMATCH)
           .select { |path| File.file?(path) }
           .map { |path| path.delete_prefix("#{dir}/") }
           .reject { |path| expected.include?(path) }
           .sort
      end

      def lml_texts
        new.lml_texts
      end

      def schemas
        new.schemas
      end

      def render_schema(document)
        schema = schemas[document.to_s] or
          raise Error.new("unknown schema document #{document.inspect}", code: "mxg:schema/unknown-document")
        "#{JSON.pretty_generate(schema)}\n"
      end

      def manifest
        new.manifest
      end

      def version_diagnostics(document, data, path:, text: nil)
        LmlSchemaVersionPolicy.diagnostics(document, data, path: path, text: text)
      end

      # The structural comparison against the legacy hand-maintained
      # schemas (NextGraph::GraphSchemaGenerator): a list of differing paths
      # per document. Used for the migration report (--compare); never a
      # gate: the legacy schemas remain untouched until migration.
      def compare_with_legacy
        require "next_graph/graph_schema_generator"
        generated = schemas
        legacy = GraphSchemaGenerator.schemas
        LmlSchema::DOCUMENTS.each_key.each_with_object({}) do |document, report|
          report[document] = schema_diff(
            structure_of(legacy[document.to_s]),
            structure_of(generated[document.to_s]),
          )
        end
      end

      private

      def structure_of(node)
        case node
        when Hash
          node.each_with_object({}) do |(key, value), result|
            next if %w[description title].include?(key.to_s)

            result[key.to_s] = structure_of(value)
          end
        when Array
          node.map { |item| structure_of(item) }
        else
          node
        end
      end

      def schema_diff(legacy, generated, path = "")
        if legacy.is_a?(Hash) && generated.is_a?(Hash)
          keys = (legacy.keys | generated.keys).sort
          keys.flat_map do |key|
            if !legacy.key?(key)
              [{ "path" => "#{path}/#{key}", "legacy" => nil, "generated" => generated[key] }]
            elsif !generated.key?(key)
              [{ "path" => "#{path}/#{key}", "legacy" => legacy[key], "generated" => nil }]
            else
              schema_diff(legacy[key], generated[key], "#{path}/#{key}")
            end
          end
        elsif legacy != generated
          [{ "path" => path, "legacy" => legacy, "generated" => generated }]
        else
          []
        end
      end
    end

    def initialize
      @lml_documents = nil
      @lml_texts = nil
      @parsed_models = nil
      @schemas = nil
    end

    # --- artifact map ----------------------------------------------------

    def files
      result = {}
      lml_texts.each { |path, text| result[path] = text }
      LmlSchema::DOCUMENTS.each_key do |document|
        result[LmlSchema.schema_path(document)] = "#{JSON.pretty_generate(schemas.fetch(document))}\n"
      end
      result["schema/manifest.json"] = "#{JSON.pretty_generate(manifest)}\n"
      result[binding_path] = binding_source
      result
    end

    # --- LML model definitions -------------------------------------------

    def lml_texts
      @lml_texts ||= lml_documents.each_with_object({}) do |document, map|
        name = document.classes.first.name
        header = <<~LML
          // Generated from the lutaml-model declaration #{full_model_name(name)}
          // by NextGraph::LmlSchemaGenerator — one model definition per file.
        LML
        map[LmlSchema.lml_path(name)] = header + Lutaml::Formatter::Canonical.new(document).render
      end
    end

    # The parsed LML model documents (the source for the JSON Schema and
    # bindings): short model name => Lutaml::Lml::UmlClass.
    def parsed_models
      @parsed_models ||= lml_texts.each_with_object({}) do |(path, text), map|
        document = Lutaml::Lml.parse_document(text)
        klass = document.classes.first or
          raise Error.new("LML #{path} declares no class", code: "mxg:schema/invalid-lml")
        map[klass.name] = klass
      end
    end

    # --- JSON Schema -----------------------------------------------------

    def schemas
      @schemas ||= LmlSchema::DOCUMENTS.each_key.each_with_object({}) do |document, map|
        map[document] = document_schema(document)
      end
    end

    # --- Manifest --------------------------------------------------------

    def manifest
      {
        "schema_version" => NextGraph::SCHEMA_VERSION,
        "generator" => "NextGraph::LmlSchemaGenerator",
        "policy" => {
          "compatibility" => LmlSchema::COMPATIBILITY,
          "migration" => LmlSchema::MIGRATION,
          "description" => "Exact schema_version match: any other schema_version is incompatible and " \
                           "emits a diagnostic. No automatic migration is defined.",
        },
        "models" => model_manifest,
        "documents" => document_manifest,
      }
    end

    private

    def binding_path
      "bindings/ruby/next_graph_generated.rb"
    end

    def binding_source
      LmlSchemaBindingGenerator.new(parsed_models).render
    end

    # --- export: lutaml-model -> LML domain documents --------------------

    def lml_documents
      @lml_documents ||= begin
        plan = export_plan
        plan.bundle.models.values
            .sort_by { |doc| doc["model"].to_s }
            .map do |model_doc|
          build_lml_document(model_doc)
        end
      end
    end

    def export_plan
      roots = LmlSchema::MODEL_ROOTS.map { |name| Object.const_get(name) }
      Lutaml::Model::Lml.export_plan(roots, default_bindings: default_bindings_for(roots))
    rescue Lutaml::Model::Lml::RejectedError => e
      raise Error.new("LML export failed: #{e.message}", code: "mxg:schema/export-failed")
    end

    # The exporter refuses lambda defaults (lutaml-model keeps defaults
    # declarative). Every lambda default in the config models is an empty
    # collection default; bind those explicitly to [] and refuse anything
    # else so a new opaque default cannot be silently lost.
    def default_bindings_for(roots)
      reachable_classes(roots).each_with_object({}) do |klass, bindings|
        entries = {}
        klass.attributes.each do |name, attribute|
          default = attribute.options[:default]
          next unless default.is_a?(Proc)

          unless attribute.collection?
            raise Error.new(
              "cannot export #{klass.name}.#{name}: a non-collection lambda default needs an explicit binding",
              code: "mxg:schema/lambda-default",
            )
          end
          entries[name.to_s] = []
        end
        next if entries.empty?

        bindings["#{klass.name}@default"] = entries
      end
    end

    def reachable_classes(roots)
      seen = {}
      queue = roots.dup
      until queue.empty?
        klass = queue.shift
        next if seen[klass]
        next unless klass.is_a?(Class) && klass <= Lutaml::Model::Serializable

        seen[klass] = true
        klass.attributes.each_value do |attribute|
          type = attribute.type
          type = type.first if type.is_a?(Array)
          queue << type if type.is_a?(Class) && type <= Lutaml::Model::Serializable
        end
      end
      seen.keys
    end

    def build_lml_document(model_doc)
      short = LmlSchema.short_name(model_doc["model"])
      annotations = LmlSchema.annotation(short)
      attributes = model_doc["attributes"].map do |attribute|
        build_lml_attribute(short, attribute, annotations)
      end
      mappings = build_lml_mappings(model_doc)
      uml_class = Lutaml::Lml::UmlClass.new(
        name: short,
        definition: annotations[:definition],
        attributes: attributes,
        serialization_mappings: mappings,
      )
      Lutaml::Lml::Document.new(lml_version: LML_VERSION, classes: [uml_class])
    end

    def build_lml_attribute(short, attribute, annotations)
      name = attribute["name"]
      required = Array(annotations[:required]).include?(name)
      cardinality = lml_cardinality(attribute, required)
      pattern = annotations.fetch(:patterns, {})[name]
      properties = lml_default_properties(attribute)
      definition = annotations.dig(:property_overrides, name, "description")
      Lutaml::Lml::TopElementAttribute.new(
        name: name,
        type: lml_type(attribute["type"]),
        cardinality: cardinality,
        pattern: pattern,
        definition: definition,
        properties: properties,
      )
    end

    def lml_cardinality(attribute, required)
      collection = attribute["collection"]
      if collection
        max = collection.is_a?(Hash) ? collection["max"] : nil
        max_token = max.nil? ? "n" : max.to_s
        min = required ? 1 : collection_min(collection)
        return Lutaml::Lml::Cardinality.new(min: min.to_s, max: max_token)
      end
      return Lutaml::Lml::Cardinality.new(min: "1") if required

      nil
    end

    def collection_min(collection)
      return 0 unless collection.is_a?(Hash)

      collection["min"].to_i
    end

    def lml_default_properties(attribute)
      default = attribute["default"]
      return [] unless default.is_a?(Hash) && default["present"]

      [
        Lutaml::Lml::TopElementAttribute.new(
          name: "default",
          value: Lutaml::Lml::LiteralValue.new(default["value"]),
        ),
      ]
    end

    def lml_type(type)
      kind = type["kind"]
      case kind
      when "builtin"
        BUILTIN_LML_TYPES.fetch(type["name"]) do
          raise Error.new("unsupported builtin type #{type["name"].inspect}",
                          code: "mxg:schema/unsupported-type")
        end
      when "model"
        LmlSchema.short_name(type["id"].to_s.sub(/@[^@]+\z/, ""))
      else
        raise Error.new("unsupported attribute type #{type.inspect}", code: "mxg:schema/unsupported-type")
      end
    end

    BUILTIN_LML_TYPES = {
      "string" => "String",
      "integer" => "Integer",
      "boolean" => "Boolean",
      "float" => "Float",
      "number" => "Float",
      "decimal" => "Float",
      "hash" => "Hash",
      "date" => "Date",
      "date_time" => "DateTime",
      "time" => "Time",
    }.freeze

    def build_lml_mappings(model_doc)
      rules = mapping_rules(model_doc)
      return [] if rules.empty?

      mappings = rules.map do |rule|
        wire = rule["key"]
        field = rule["to"]
        if !wire.is_a?(Array) || wire.size != 1 || field.to_s.empty?
          raise Error.new("unsupported key_value mapping rule #{rule.inspect}", code: "mxg:schema/unsupported-mapping")
        end

        Lutaml::Lml::MappingRule.new(kind: "map", wire: wire.first.to_s, field: field.to_s)
      end
      [Lutaml::Lml::SerializationMapping.new(format: "key_value", rules: mappings)]
    end

    def mapping_rules(model_doc)
      mappings = model_doc["mappings"] || {}
      rules = mappings.dig("json", "rules") || mappings.dig("yaml", "rules") || []
      rules.select { |rule| rule.is_a?(Hash) && rule["key"] && rule["to"] }
    end

    def full_model_name(short)
      short.start_with?("Config::", "Projection::") ? "NextGraph::#{short}" : short
    end

    # --- JSON Schema from the parsed LML definitions ---------------------

    def document_schema(document)
      profile = LmlSchema::DOCUMENTS.fetch(document)
      file_model = parsed_models.fetch("Config::File") do
        raise Error.new("missing LML model Config::File", code: "mxg:schema/missing-model")
      end
      wire_for = wire_names(file_model)
      properties = profile[:properties].each_with_object({}) do |attribute_name, map|
        attribute = file_model.attributes.find { |attr| attr.name == attribute_name } or
          raise Error.new("document #{document} references unknown Config::File attribute #{attribute_name.inspect}",
                          code: "mxg:schema/unknown-attribute")
        wire = wire_for[attribute_name] || attribute_name
        property = property_schema("Config::File", attribute, file_model)
        overrides = profile[:min_items] || {}
        if overrides.key?(attribute_name)
          property = property.merge("minItems" => overrides[attribute_name])
        end
        property = { "const" => NextGraph::SCHEMA_VERSION } if attribute_name == "schema_version"
        map[wire] = property
      end
      required = profile[:required].map { |name| wire_for[name] || name }

      {
        "$schema" => LmlSchema::SCHEMA_DRAFT,
        "$id" => "#{LmlSchema::BASE_ID}/#{document}.schema.json",
        "title" => profile[:title],
        "description" => profile[:description],
        "type" => "object",
        "required" => required,
        "additionalProperties" => false,
        "properties" => properties,
        "$defs" => definitions_for(properties),
      }
    end

    # The definitions reachable from the document's root properties (and the
    # shared value definitions they reference), keyed by def name.
    def definitions_for(properties)
      all = all_definitions
      needed = {}
      queue = []
      collect_refs(properties, queue)
      until queue.empty?
        name = queue.shift
        next if needed.key?(name)

        definition = all[name] or
          raise Error.new("unresolved schema reference #/$defs/#{name}", code: "mxg:schema/unresolved-ref")
        needed[name] = definition
        collect_refs(definition, queue)
      end
      needed.sort_by { |name, _| name }.to_h
    end

    def all_definitions
      @all_definitions ||= begin
        defs = {}
        parsed_models.keys.sort.each do |short|
          defs[LmlSchema.model_def_name(short)] = model_definition(short)
        end
        LmlSchema::SPECIAL_DEFINITIONS.each { |name, definition| defs[name] = definition }
        defs
      end
    end

    def collect_refs(node, names)
      case node
      when Hash
        node.each do |key, value|
          if key.to_s == "$ref" && value.to_s.start_with?("#/$defs/")
            names << value.to_s.delete_prefix("#/$defs/")
          else
            collect_refs(value, names)
          end
        end
      when Array
        node.each { |item| collect_refs(item, names) }
      end
    end

    def model_definition(short)
      klass = parsed_models.fetch(short)
      annotations = LmlSchema.annotation(short)
      wire_for = wire_names(klass)
      properties = {}
      required = []
      klass.attributes.each do |attribute|
        wire = wire_for[attribute.name] || attribute.name
        properties[wire] = property_schema(short, attribute, klass)
        required << wire if required_attribute?(attribute)
      end
      definition = {
        "type" => "object",
        "additionalProperties" => annotations.fetch(:additional_properties, false),
        "properties" => properties,
      }
      definition["required"] = required unless required.empty?
      Array(annotations[:constraints]).each { |constraint| definition.merge!(deep_copy(constraint)) }
      definition["description"] = annotations[:definition] if annotations[:definition]
      definition
    end

    def property_schema(short, attribute, klass)
      annotations = LmlSchema.annotation(short)
      name = attribute.name
      override = annotations.dig(:property_overrides, name)
      return deep_copy(override) if override

      ref = annotations.fetch(:refs, {})[name]
      return { "$ref" => "#/$defs/#{ref}" } if ref

      base = type_schema(attribute, klass)
      base["pattern"] = json_pattern(attribute.pattern) if attribute.pattern && base["type"] == "string"
      cardinality = attribute.cardinality
      if collection_attribute?(attribute)
        schema = { "type" => "array", "items" => base }
        min = cardinality&.min.to_i
        max = cardinality&.max
        schema["minItems"] = min if min && min.positive?
        schema["maxItems"] = max.to_i if max && max != "n" && max.to_i > 1
        schema["description"] = attribute.definition.to_s unless attribute.definition.to_s.empty?
        schema
      else
        base["description"] = attribute.definition.to_s unless attribute.definition.to_s.empty?
        base
      end
    end

    def type_schema(attribute, klass)
      if parsed_models.key?(attribute.type)
        def_name = LmlSchema.model_def_name(attribute.type)
        return { "$ref" => "#/$defs/#{def_name}" }
      end

      case attribute.type
      when "String", "string" then { "type" => "string" }
      when "Integer", "integer" then { "type" => "integer" }
      when "Boolean", "boolean" then { "type" => "boolean" }
      when "Float", "float", "number", "decimal" then { "type" => "number" }
      when "Hash", "hash" then { "type" => "object" }
      else
        raise Error.new("unknown attribute type #{attribute.type.inspect} for #{klass.name}.#{attribute.name}",
                        code: "mxg:schema/unsupported-type")
      end
    end

    def collection_attribute?(attribute)
      cardinality = attribute.cardinality
      return false unless cardinality

      max = cardinality.max
      max == "n" || (max && max.to_i > 1)
    end

    def required_attribute?(attribute)
      cardinality = attribute.cardinality
      return false unless cardinality

      cardinality.min.to_i >= 1
    end

    def json_pattern(pattern)
      pattern.to_s.gsub("\\/", "/")
    end

    # field name => wire key from the LML key_value mapping
    def wire_names(klass)
      mapping = Array(klass.serialization_mappings).find { |item| item.format == "key_value" }
      Array(mapping&.rules).each_with_object({}) do |rule, map|
        next if rule.wire.to_s.empty? || rule.field.to_s.empty?

        map[rule.field.to_s] = rule.wire.to_s
      end
    end

    def deep_copy(value)
      JSON.parse(JSON.generate(value))
    end

    # --- manifest --------------------------------------------------------

    def model_manifest
      LmlSchema.model_short_names.sort.each_with_object({}) do |short, result|
        path = LmlSchema.lml_path(short)
        result[short] = {
          "lml" => path,
          "schema_version" => NextGraph::SCHEMA_VERSION,
          "compatibility" => LmlSchema::COMPATIBILITY,
          "migration" => LmlSchema::MIGRATION,
          "checksum" => checksum(lml_texts.fetch(path)),
        }
      end
    end

    def document_manifest
      LmlSchema::DOCUMENTS.each_key.each_with_object({}) do |document, result|
        path = LmlSchema.schema_path(document)
        result[document] = {
          "schema" => path,
          "schema_version" => NextGraph::SCHEMA_VERSION,
          "supported_versions" => [NextGraph::SCHEMA_VERSION],
          "compatibility" => LmlSchema::COMPATIBILITY,
          "migration" => LmlSchema::MIGRATION,
          "checksum" => checksum("#{JSON.pretty_generate(schemas.fetch(document))}\n"),
        }
      end
    end

    def checksum(content)
      "sha256:#{Digest::SHA256.hexdigest(content)}"
    end
  end
end

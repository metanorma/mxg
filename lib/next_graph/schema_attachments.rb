# frozen_string_literal: true

module NextGraph
  # Schema sets in a collection graph/site (#91): an EXPRESS schema set is
  # the compiled schema documents (metanorma:html-set@1) and the exported
  # plain EXPRESS files (express:plain-schema-set@1) produced for a schema
  # manifest. This reads the schema-set graph models into per-set records
  # for the collection graph nodes and the site attachments:
  #
  #   schema_docs/<schema>/doc_<schema>.html
  #   plain_schemas/<relative path>.exp
  #
  # The set key is the expansion instance member (e.g. iso-10303-44): the
  # model id's parent segment for a `<instance>/schema-docs-html` or
  # `<instance>/plain-schemas` target, else the source id with its schema
  # suffix removed.
  class SchemaAttachments
    SET_KINDS = %w[schema_sets schema_documents schema_html plain_schemas].freeze
    SCHEMA_SUFFIXES = %w[schema-docs-html plain-schemas schema-collection
                         schema-docs-adoc schema-html].freeze

    attr_reader :groups

    def self.from_inputs(inputs)
      models = SET_KINDS.flat_map do |port|
        inputs.key?(port) ? Array(inputs[port]) : []
      end
      new(models)
    end

    def initialize(models)
      @groups = {}
      Array(models).compact.each { |model| add_model(model) }
    end

    # the site attachment files: site-relative path => file bytes
    def site_files
      files = {}
      @groups.each_value do |group|
        group[:docs].each do |doc|
          path = doc[:path].to_s
          relative = doc[:relative_path].to_s
          next if relative.empty? || path.empty? || !File.file?(path)

          files["schema_docs/#{relative}"] = File.binread(path)
        end
        group[:plain].each do |entry|
          path = entry[:path].to_s
          relative = entry[:relative_path].to_s
          next if relative.empty? || path.empty? || !File.file?(path)

          files["plain_schemas/#{relative}"] = File.binread(path)
        end
      end
      files
    end

    # every schema id carried by a set, docs first then plain-only schemas
    def schema_ids(group)
      ids = Array(group[:docs]).map { |doc| doc[:schema_id].to_s }
      ids.concat(Array(group[:plain]).map { |item| item[:schema_id].to_s })
      ids.reject(&:empty?).uniq
    end

    private

    def add_model(model)
      return if model.nil?

      kind = model.kind.to_s
      key = schema_set_key(model)
      return if key.empty?

      group = (@groups[key] ||= { docs: [], plain: [], manifests: [] })
      if kind == "express:plain-schema-set@1"
        Array(model.children).each { |child| add_plain(group, model, child) }
      elsif html_model?(model, kind)
        Array(model.children).each { |child| add_doc(group, child) }
      elsif kind == "express:schema-manifest@1"
        group[:manifests] << {
          "path" => model.path.to_s,
          "source_id" => model.attributes["source_id"].to_s,
        }
      end
    end

    def html_model?(model, kind)
      return true if kind.start_with?("metanorma:html")

      Array(model.children).any? do |child|
        child.kind.to_s.start_with?("file:metanorma+html")
      end
    end

    def add_doc(group, child)
      attributes = child.attributes || {}
      relative = attributes["relative_path"].to_s
      return if relative.empty? && !child.kind.to_s.include?("html")

      schema_id = attributes["schema_id"].to_s
      schema_id = File.basename(relative, ".*").sub(/\Adoc_/, "") if schema_id.empty?
      source_id = attributes["source_id"].to_s
      source_id = child.id.to_s if source_id.empty?
      record = {
        schema_id: schema_id,
        relative_path: relative,
        source_id: source_id,
        path: child.path.to_s,
      }
      group[:docs] << record unless group[:docs].any? do |item|
        item[:relative_path] == record[:relative_path] &&
          item[:schema_id] == record[:schema_id]
      end
    end

    def add_plain(group, model, child)
      attributes = child.attributes || {}
      relative = attributes["relative_path"].to_s
      return if relative.empty?

      schema_id = attributes["schema_id"].to_s
      schema_id = File.basename(relative, ".*") if schema_id.empty?
      path = child.path.to_s
      if path.empty? && !model.root.to_s.empty?
        path = File.join(model.root.to_s, relative)
      end
      record = {
        schema_id: schema_id,
        relative_path: relative,
        path: path,
      }
      group[:plain] << record unless group[:plain].any? do |item|
        item[:relative_path] == record[:relative_path]
      end
    end

    def schema_set_key(model)
      id = model.id.to_s
      parts = id.split("/")
      base = if parts.size > 1 && SCHEMA_SUFFIXES.include?(parts.last)
               parts[-2]
             elsif parts.size == 1
               parts.first
             else
               parts[-2]
             end
      base = base.to_s
      base = base.sub(/\Aschema-sets?-/, "")
      base = base.sub(/-(?:schemas|schema|docs|plain-schemas)\z/, "")
      base.empty? ? id : base
    end
  end
end

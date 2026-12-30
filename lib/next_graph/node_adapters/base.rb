# frozen_string_literal: true

require "date"
require "json"

module NextGraph
  module NodeAdapters
    # The identity of a node in the node contract: local id, kind CURIE
    # (namespaced, versioned — the schema CURIE), canonical identity,
    # authored anchor, aliases and content hash.
    Identity = Struct.new(:id, :kind, :schema, :canonical, :anchor, :aliases,
                          :content_hash, keyword_init: true) do
      def address
        NodeContract.address_for(
          kind: kind, id: id, canonical: canonical, anchor: anchor,
        )
      end

      def to_report
        {
          "id" => id,
          "kind" => kind,
          "schema" => schema,
          "canonical" => canonical,
          "anchor" => anchor,
          "aliases" => Array(aliases),
          "content_hash" => content_hash,
          "address" => address,
        }.compact
      end
    end

    # The node-adapter surface (#14/#27): one adapter adapts a model
    # family's native models to the node contract — identity, attributes,
    # typed relations, variants, payload, validation hooks and provenance —
    # and exposes the typed model tree for expand/collapse (zip/unzip).
    class Base
      VARIANT_FIELDS = %w[
        edition locale script language stage amendment direction
      ].freeze

      INTERNAL_ATTRIBUTES = %i[element_order].freeze

      class << self
        # the deterministic path segment of a child in an expanded model
        # tree (used for models without a stable id of their own)
        def child_path_for(parent_path, index)
          base = parent_path.to_s
          base.empty? ? index.to_s : "#{base}/#{index}"
        end
      end

      # --- registration metadata -------------------------------------------

      def family_name = nil
      def description = nil
      def category = nil
      def namespaces = []
      def model_classes = []
      def generic? = false

      def handles_model?(model)
        return false if model.nil?
        model_classes.any? { |klass| model.is_a?(klass) }
      end

      def handles_kind?(kind_ref)
        namespace = kind_ref.to_s.split(":", 2).first.to_s
        !namespace.empty? && namespaces.include?(namespace)
      end

      def adapter_name
        name = family_name.to_s
        return name unless name.empty?

        kebab(self.class.name.to_s.split("::").last)
      end

      # --- the contract surface --------------------------------------------

      def kind_for(_model, hint: nil)
        return hint.to_s unless hint.to_s.empty?
        raise NotImplementedError, "#{self.class} must map a model to its kind CURIE"
      end

      def identity(model, kind: nil, path: nil)
        curie = kind_for(model, hint: kind)
        content = content_hash(model)
        local_id = model_id(model, path: path).to_s
        local_id = path.to_s if local_id.empty? && !path.to_s.empty?
        local_id = default_id(curie, content) if local_id.empty?
        anchor_value = anchor(model).to_s
        anchor_value = local_id if anchor_value.empty?
        Identity.new(
          id: local_id,
          kind: curie,
          schema: curie,
          canonical: canonical(model),
          anchor: anchor_value,
          aliases: aliases(model),
          content_hash: content,
        )
      end

      def contract(model, family: nil, kind: nil, path: nil, relations: true)
        ident = identity(model, kind: kind, path: path)
        resolved_family = family || family_for_kind(ident.kind)
        unless resolved_family
          raise GraphResolutionError,
                "node kind #{ident.kind.inspect} has no registered node family"
        end
        relation_path = ident.id.to_s
        NodeContract.new(
          id: ident.id,
          kind: ident.kind,
          schema: ident.schema,
          family: resolved_family,
          address: NodeContract.address_for(
            kind: ident.kind, id: ident.id,
            canonical: ident.canonical, anchor: ident.anchor,
          ),
          aliases: ident.aliases,
          variants: variants(model),
          title: title(model),
          content_hash: ident.content_hash,
          attributes: attributes(model),
          relations: relations ? relations_for(model, path: relation_path) : [],
          payload: payload(model),
          validation: validate(model, kind: ident.kind),
          provenance: provenance(model),
        )
      end

      def payload(model) = model

      def family_for_kind(kind_ref)
        NodeFamilies.for_kind(kind_ref)
      end

      # --- expand / collapse (zip / unzip) ---------------------------------

      def expand(model, **options)
        NodeTree.unzip(model, adapter: self, **options)
      end
      alias unzip expand

      def collapse(nodes, **options)
        NodeTree.zip(nodes, adapter: self, **options)
      end
      alias zip collapse

      # combine collapsed model payloads into one typed model container;
      # adapters that can rebuild a domain container override this
      def compose(models)
        list = Array(models)
        list.size == 1 ? list.first : list
      end

      # --- identity fields (overridable per family) ------------------------

      def model_id(model, path: nil)
        return "" unless model.is_a?(Lutaml::Model::Serializable)

        %i[id uuid termid].each do |field|
          next unless model.class.attributes.key?(field)

          value = model.public_send(field)
          next if value.nil? || value.is_a?(Lutaml::Model::Serializable) ||
                  value.is_a?(Array)

          text = value.to_s
          return text unless text.empty?
        end
        ""
      end

      def anchor(model)
        value = scalar_attr(model, :anchor)
        value.nil? ? "" : value.to_s
      end

      def canonical(_model) = nil

      def aliases(_model) = []

      def default_id(curie, content)
        "#{kebab(curie.to_s.delete_suffix('@1'))}-#{content.to_s[0, 12]}"
      end

      # --- attributes / variants / title -----------------------------------

      def attributes(model)
        scalar_attributes(model).merge(metadata_attributes(model))
      end

      def metadata_attributes(_model) = {}

      def scalar_attributes(model)
        return {} unless model.is_a?(Lutaml::Model::Serializable)

        model.class.attributes.each_key.each_with_object({}) do |name, map|
          next if INTERNAL_ATTRIBUTES.include?(name)

          value = model.public_send(name)
          next unless scalar_value?(value)

          map[name.to_s] = normalize_scalar(value)
        end
      end

      def variants(model)
        VARIANT_FIELDS.each_with_object({}) do |field, map|
          value = scalar_attr(model, field.to_sym)
          next if value.nil?

          text = value.to_s
          map[field] = text unless text.empty?
        end
      end

      def title(model)
        return "" unless model.is_a?(Lutaml::Model::Serializable)

        %i[title name].each do |field|
          next unless model.class.attributes.key?(field)

          text = text_of(model.public_send(field))
          return text unless text.empty?
        end
        ""
      end

      # --- the typed model tree --------------------------------------------

      def children(model)
        return [] unless model.is_a?(Lutaml::Model::Serializable)

        ordered_child_models(model)
      end

      # the kind hint for a child model (a document's bibdata is a Relaton
      # bibdata, for example); nil for the child adapter's own default
      def child_kind_hint(_child, _parent) = nil

      def relations_for(model, path: nil)
        child_relations(model, path: path) + Array(relations(model))
      end

      def relations(_model) = []

      def child_relations(model, path: nil)
        children(model).each_with_index.filter_map do |child, index|
          child_adapter = NodeAdapters.for_model(child)
          next unless child_adapter

          hint = child_kind_hint(child, model)
          child_ident = child_adapter.identity(
            child, kind: hint,
            path: Base.child_path_for(path, index),
          )
          NodeRelation.new(
            type: "contains",
            target_id: child_ident.id,
            role: child_ident.kind,
            order: index + 1,
          )
        end
      end

      # --- validation hooks and provenance ---------------------------------

      def validate(model, kind: nil)
        curie = kind || kind_for(model)
        list = []
        unless NodeFamilies.for_kind(curie)
          list << validation_entry(
            "mxg:node/unknown-family", "error",
            "node kind #{curie.inspect} resolves to no registered node family",
          )
        end
        list
      end

      def validation_entry(code, severity, message)
        { "code" => code, "severity" => severity, "message" => message }
      end

      def provenance(model)
        record = {
          "adapter" => adapter_name,
          "model_class" => model.class.name.to_s,
        }
        %i[source_line source_offset source_length file].each do |field|
          value = scalar_attr(model, field)
          next if value.nil?

          record[field.to_s] = value
        end
        record
      end

      # --- serialization / content hash ------------------------------------

      def content_hash(model)
        GraphCanonical.digest(model_serialization(model))
      rescue StandardError
        GraphCanonical.digest(attributes(model))
      end

      def model_serialization(model)
        if model.is_a?(Lutaml::Model::Serializable) || relaton_item_data?(model)
          model.to_json
        else
          model.to_s
        end
      end

      # --- shared model helpers --------------------------------------------

      # the value of a declared model attribute, or of a reader method on a
      # plain model class (Relaton::Bib::ItemData is not a Lutaml model)
      def field_value(object, field)
        return nil if object.nil?

        name = field.to_sym
        if object.is_a?(Lutaml::Model::Serializable)
          if object.class.attributes.key?(name)
            object.public_send(name)
          elsif object.class.method_defined?(name)
            object.public_send(name)
          end
        elsif object.class.method_defined?(name)
          object.public_send(name)
        end
      end

      def short_class_name(model)
        model.class.name.to_s.split("::").last.to_s
      end

      def kebab(text)
        text.to_s
            .gsub(/([a-z0-9])([A-Z])/, '\1-\2')
            .gsub(/[^A-Za-z0-9]+/, "-")
            .gsub(/\A-+|-+\z/, "")
            .downcase
      end

      def scalar_value?(value)
        case value
        when nil then false
        when String, Symbol, Numeric, true, false, Date, Time then true
        when Array
          !value.empty? && value.all? { |item| scalar_leaf?(item) }
        else false
        end
      end

      def scalar_leaf?(value)
        case value
        when String, Symbol, Numeric, true, false, Date, Time then true
        else false
        end
      end

      def normalize_scalar(value)
        case value
        when Symbol then value.to_s
        when Array then value.map { |item| normalize_scalar(item) }
        else value
        end
      end

      def scalar_attr(model, field)
        return nil unless model.is_a?(Lutaml::Model::Serializable)
        return nil unless model.class.attributes.key?(field.to_sym)

        value = model.public_send(field)
        return nil if value.nil? || value.is_a?(Lutaml::Model::Serializable)
        return nil if value.is_a?(Hash)

        value
      end

      def text_of(value)
        case value
        when nil then ""
        when String, Symbol, Numeric then value.to_s
        when Array
          value.map { |item| text_of(item) }.reject(&:empty?).join(" ").strip
        when Lutaml::Model::Serializable
          return metanorma_plain_text(value) if metanorma_model?(value)

          extract_model_text(value)
        else
          ""
        end
      end

      def extract_model_text(model)
        %i[content value text designation name].each do |field|
          next unless model.class.attributes.key?(field)

          raw = model.public_send(field)
          next if raw.nil? || raw.is_a?(Lutaml::Model::Serializable)
          next if raw.is_a?(Array) &&
                  raw.any? { |item| item.is_a?(Lutaml::Model::Serializable) }

          text = text_of(raw)
          return text unless text.empty?
        end
        ""
      end

      def metanorma_model?(model)
        model.class.name.to_s.start_with?("Metanorma::") &&
          defined?(Metanorma::Document::PlainText)
      end

      def metanorma_plain_text(model)
        Metanorma::Document::PlainText.call(model).to_s
      rescue StandardError
        extract_model_text(model)
      end

      # Walk the declared attributes in document order (the model's XML
      # element_order when it has one) and keep the typed child models.
      def ordered_child_models(model)
        queues = {}
        model.class.attributes.each_key do |name|
          next if INTERNAL_ATTRIBUTES.include?(name)

          items = Array(model.public_send(name)).select { |item| child_model?(item) }
          queues[name] = items unless items.empty?
        end
        ordered = []
        element_attrs = xml_element_attrs(model.class)
        Array(model.element_order).each do |entry|
          next unless element_entry?(entry)

          attr = element_attrs[entry.name.to_s]
          queue = attr && queues[attr]
          next if queue.nil? || queue.empty?

          ordered << queue.shift
        end
        queues.each_value { |queue| ordered.concat(queue) }
        ordered
      end

      def element_entry?(entry)
        defined?(Lutaml::Xml::Element) && entry.is_a?(Lutaml::Xml::Element)
      end

      def xml_element_attrs(klass)
        cache = (@element_attrs_cache ||= {})
        cache[klass] ||= begin
          klass.mappings_for(:xml).elements.each_with_object({}) do |rule, map|
            map[rule.name.to_s] ||= rule.to
          end
        rescue StandardError
          {}
        end
      end

      def child_model?(value)
        return false if value.nil?

        value.is_a?(Lutaml::Model::Serializable) || relaton_item_data?(value)
      end

      def relaton_item_data?(value)
        defined?(::Relaton::Bib::ItemData) &&
          value.is_a?(::Relaton::Bib::ItemData)
      end
    end
  end
end

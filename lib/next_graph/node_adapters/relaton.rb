# frozen_string_literal: true

module NextGraph
  module NodeAdapters
    # Bibliography (#27): adapts Relaton bibliography models — bibdata,
    # bibitem, bibliographic items and their typed components (title,
    # docidentifier, date, contributor, relation, …) — to node contracts.
    class Relaton < Base
      ITEM_DATA_FIELDS = %i[
        id schema_version fetched type formattedref title source docidentifier
        docnumber date contributor edition version note language locale script
        abstract status copyright relation series medium place price extent
        size accesslocation license classification keyword validity depiction
        ext
      ].freeze

      BIBLIOGRAPHY_KINDS = %w[
        relaton:bibdata@1 relaton:bibitem@1 relaton:bibliographic-item@1
      ].freeze

      def family_name = "bibliography"
      def description = "Bibliography — Relaton bibliography models (bibdata, bibitem, citations)"
      def category = "bibliography"
      def namespaces = %w[relaton]

      def handles_model?(model)
        return true if relaton_item_data?(model)

        name = model.class.name.to_s
        name.start_with?("Relaton::") &&
          model.is_a?(Lutaml::Model::Serializable)
      end

      def kind_for(model, hint: nil)
        return hint.to_s unless hint.to_s.empty?
        return item_data_kind(model) if relaton_item_data?(model)

        name = model.class.name.to_s
        return "relaton:bibdata@1" if name.end_with?("::Bibdata")
        return "relaton:bibitem@1" if name.end_with?("::Bibitem")
        return "relaton:bibliographic-item@1" if name.end_with?("::Item")

        "relaton:#{kebab(name.split('::').last)}@1"
      end

      # an ItemData is the shared data model of both bibdata and bibitem:
      # the concrete wrapper class (Bibdata/Bibitem) and a parent document's
      # hint carry the distinction; an unhinted ItemData is a bibdata (the
      # document record default), overridable with a kind hint
      def item_data_kind(model)
        id = field_value(model, :id).to_s
        return "relaton:bibdata@1" if id.empty?

        "relaton:bibdata@1"
      end

      def model_id(model, path: nil)
        return field_value(model, :id).to_s if relaton_item_data?(model)

        super
      end

      def canonical(model)
        entries = Array(field_value(model, :docidentifier))
        return nil if entries.empty?

        pick = entries.find { |item| field_value(item, :primary) == true } ||
               entries.first
        text = field_value(pick, :content) || field_value(pick, :id)
        text.to_s.empty? ? nil : text.to_s
      end

      def aliases(model)
        list = Array(field_value(model, :docidentifier)).filter_map do |item|
          text = field_value(item, :content) || field_value(item, :id)
          text.to_s unless text.to_s.empty?
        end
        id = model_id(model)
        list << id unless id.empty?
        list.uniq
      end

      def variants(model)
        result = super
        edition = field_value(model, :edition)
        if edition && !edition.is_a?(String)
          edition = field_value(edition, :content)
        end
        edition_text = edition.to_s
        result["edition"] ||= edition_text unless edition_text.empty?
        languages = Array(field_value(model, :language)).map(&:to_s)
                        .reject(&:empty?)
        unless languages.empty?
          result["language"] ||= languages.first
          result["locale"] ||= languages.first
        end
        result
      rescue StandardError
        result || {}
      end

      def title(model)
        entries = Array(field_value(model, :title))
        pick = entries.find do |item|
          field_value(item, :type).to_s.start_with?("title-main")
        end
        pick ||= entries.first
        text = text_of(pick)
        return text unless text.empty?

        text = text_of(model)
        return text unless text.empty?

        super
      end

      def attributes(model)
        return item_data_attributes(model) if relaton_item_data?(model)

        super
      end

      def children(model)
        return item_data_children(model) if relaton_item_data?(model)

        super
      end

      def validate(model, kind: nil)
        list = super
        curie = kind.to_s
        if BIBLIOGRAPHY_KINDS.include?(curie)
          if canonical(model).nil?
            list << validation_entry(
              "mxg:node/missing-identifier", "warning",
              "bibliographic item has no docidentifier",
            )
          end
          if title(model).empty?
            list << validation_entry(
              "mxg:node/missing-title", "warning",
              "bibliographic item has no title",
            )
          end
        end
        list
      end

      private

      def item_data_attributes(model)
        ITEM_DATA_FIELDS.each_with_object({}) do |field, map|
          next unless model.class.method_defined?(field)

          value = model.public_send(field)
          next unless scalar_value?(value)

          map[field.to_s] = normalize_scalar(value)
        rescue StandardError
          next
        end
      end

      def item_data_children(model)
        ITEM_DATA_FIELDS.flat_map do |field|
          next [] unless model.class.method_defined?(field)

          Array(model.public_send(field)).select { |item| child_model?(item) }
        rescue StandardError
          []
        end
      end
    end
  end
end

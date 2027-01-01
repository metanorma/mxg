# frozen_string_literal: true

module NextGraph
  module NodeAdapters
    # Document components (#27): adapts the ceradoc CoreModel document tree,
    # the Metanorma::Document model tree (all flavors) and the Edoxen
    # document models to node contracts — clause, section, annex, term,
    # table, figure, formula, note, example, paragraph, bibliography — with
    # expand/collapse over the typed model tree.
    class Document < Base
      METANORMA_DOCUMENT_NAMESPACE = /\AMetanorma::(?:Document|BasicDocument)::/
      METANORMA_FLAVOR_DOCUMENT = /\AMetanorma::[A-Z][A-Za-z0-9_]*::Document::/
      METANORMA_DOCUMENT_ROOT = /::Document::Root\z/

      # ceradoc model children: the typed content attributes of the tree
      CERADOC_CHILD_ATTRIBUTES = %i[
        children rows cells items entries nested_elements
      ].freeze

      def family_name = "document"
      def description = "Document components — the ceradoc / Metanorma::Document model tree"
      def category = "document"
      def namespaces = %w[ceradoc standoc metanorma edoxen]

      def handles_model?(model)
        ceradoc_model?(model) || metanorma_document_model?(model) ||
          edoxen_model?(model)
      end

      def kind_for(model, hint: nil)
        return hint.to_s unless hint.to_s.empty?
        return ceradoc_kind(model) if ceradoc_model?(model)
        return metanorma_kind(model) if metanorma_document_model?(model)
        return edoxen_kind(model) if edoxen_model?(model)

        raise GraphResolutionError, "cannot map #{model.class} to a document kind"
      end

      # --- document model detection ----------------------------------------

      def ceradoc_model?(model)
        defined?(Ceradoc::CoreModel::Base) && model.is_a?(Ceradoc::CoreModel::Base)
      end

      def metanorma_document_model?(model)
        name = model.class.name.to_s
        return false if name.start_with?("Metanorma::Document::Collection::")
        return false if name.start_with?("Metanorma::Document::SiteModel::")

        name.match?(METANORMA_DOCUMENT_NAMESPACE) ||
          name.match?(METANORMA_FLAVOR_DOCUMENT) ||
          name.match?(METANORMA_DOCUMENT_ROOT)
      end

      def edoxen_model?(model)
        model.class.name.to_s.start_with?("Edoxen::")
      end

      def document_root?(model)
        name = model.class.name.to_s
        return true if name.match?(METANORMA_DOCUMENT_ROOT)
        return false unless name.start_with?("Metanorma::")
        return false unless model.is_a?(Lutaml::Model::Serializable)

        model.class.attributes.key?(:bibdata) &&
          (model.class.attributes.key?(:sections) ||
           model.class.attributes.key?(:preface))
      end

      # --- kind mapping -----------------------------------------------------

      def ceradoc_kind(model)
        case short_class_name(model)
        when "DocumentElement" then "ceradoc:document@1"
        when "SectionElement", "PreambleElement", "StructuralElement"
          "metanorma:section@1"
        when "ParagraphBlock" then "metanorma:paragraph@1"
        when "Table", "TableRow", "TableCell" then "metanorma:table@1"
        when "Term", "DefinitionItem" then "metanorma:term@1"
        when "StemBlock" then "metanorma:formula@1"
        when "StemElement" then "metanorma:math@1"
        when "Image" then "metanorma:figure@1"
        when "ExampleBlock"
          svgmap_example?(model) ? "metanorma:svgmap@1" : "metanorma:example@1"
        when "SvgmapElement", "SvgMapBlock" then "metanorma:svgmap@1"
        when "SvgTargetElement" then "metanorma:svgmap-target@1"
        when "KeyElement" then "metanorma:key@1"
        when "AnnotationBlock" then "metanorma:note@1"
        when "Bibliography" then "metanorma:bib@1"
        when "BibliographyEntry" then "metanorma:bib-entry@1"
        else "metanorma:block@1"
        end
      end

      def metanorma_kind(model)
        return "metanorma:document@1" if document_root?(model)

        short = short_class_name(model)
        return "metanorma:svgmap@1" if short == "SvgmapElement"
        return "metanorma:svgmap-target@1" if short == "SvgTargetElement"
        return "metanorma:key@1" if short == "KeyElement"
        return "metanorma:section@1" if %w[Sections Preface Introduction Foreword].include?(short)
        return "metanorma:clause@1" if short.include?("Clause") && short.end_with?("Section")
        return "metanorma:clause@1" if short.end_with?("Clause")
        return "metanorma:annex@1" if short.include?("Annex") && short.end_with?("Section")
        return "metanorma:section@1" if short.end_with?("Section")
        return "metanorma:term@1" if short.include?("Term")
        return "metanorma:table@1" if short.include?("Table")
        return "metanorma:figure@1" if short.include?("Figure")
        return "metanorma:formula@1" if short.include?("Formula")
        return "metanorma:math@1" if short.include?("Stem")
        return "metanorma:paragraph@1" if short.include?("Paragraph")
        return "metanorma:note@1" if short.include?("Note")
        return "metanorma:example@1" if short.include?("Example")
        return "metanorma:bib@1" if short.include?("Bib")

        "metanorma:block@1"
      end

      def svgmap_example?(model)
        model.attr("role").to_s.split(/[\s,]+/).include?("svgmap")
      rescue StandardError
        false
      end

      def edoxen_kind(model)
        "edoxen:#{kebab(short_class_name(model))}@1"
      end

      # --- identity ---------------------------------------------------------

      # a document root's identity is its document identifier (its bibdata
      # keeps the same identifier as its own canonical identity, so the
      # root is addressed as an anchor to stay distinct in the model tree)
      def model_id(model, path: nil)
        if document_root?(model)
          identifier = root_identifier(model)
          return identifier unless identifier.empty?
        end
        super
      end

      def aliases(model)
        return [] unless document_root?(model)

        identifier = model_id(model)
        identifiers(bibdata_of(model)).uniq - [identifier]
      rescue StandardError
        []
      end

      def variants(model)
        result = super
        if result.empty? && model.is_a?(Lutaml::Model::Serializable) &&
           model.class.attributes.key?(:lang)
          lang = scalar_attr(model, :lang).to_s
          unless lang.empty?
            result["language"] = lang
            result["locale"] = lang
          end
        end
        apply_bibdata_variants(result, bibdata_of(model)) if document_root?(model)
        result
      end

      def title(model)
        if document_root?(model)
          text = bibdata_title(bibdata_of(model))
          return text unless text.empty?
        end
        if ceradoc_model?(model)
          %i[term text].each do |field|
            next unless model.class.attributes.key?(field)

            text = text_of(model.public_send(field))
            return text unless text.empty?
          end
        end
        if model.is_a?(Lutaml::Model::Serializable) &&
           short_class_name(model) == "Term" &&
           model.class.attributes.key?(:preferred)
          text = metanorma_plain_text(Array(model.public_send(:preferred)))
          return text unless text.empty?
        end
        super
      end

      def attributes(model)
        attrs = super
        if ceradoc_model?(model)
          attrs.merge!(ceradoc_hash(model, :metadata))
          attrs.merge!(ceradoc_hash(model, :attr))
        end
        if document_root?(model)
          identifier = root_identifier(model)
          attrs["docidentifier"] = identifier unless identifier.empty?
        end
        attrs
      end

      # --- model tree -------------------------------------------------------

      def children(model)
        return ceradoc_children(model) if ceradoc_model?(model)

        super
      end

      def child_kind_hint(child, _parent)
        return "relaton:bibdata@1" if relaton_item_data?(child)

        nil
      end

      # --- expansion container (zip) ---------------------------------------

      def compose(models)
        list = Array(models)
        return list.first if list.size == 1

        if list.all? { |model| ceradoc_model?(model) }
          return ceradoc_document(list)
        end

        list
      end

      private

      def ceradoc_children(model)
        CERADOC_CHILD_ATTRIBUTES.flat_map do |field|
          next [] unless model.class.attributes.key?(field)

          Array(model.public_send(field)).select { |item| child_model?(item) }
        end
      end

      def ceradoc_document(models)
        require "ceradoc" unless defined?(Ceradoc::CoreModel::DocumentElement)
        Ceradoc::CoreModel::DocumentElement.new(children: models)
      rescue StandardError
        models
      end

      def ceradoc_hash(model, method)
        value = model.public_send(method)
        value.is_a?(Hash) ? value : {}
      rescue StandardError
        {}
      end

      def bibdata_of(model)
        return nil unless model.is_a?(Lutaml::Model::Serializable)
        return nil unless model.class.attributes.key?(:bibdata)

        model.public_send(:bibdata)
      end

      def root_identifier(model)
        bib = bibdata_of(model)
        return "" unless bib

        document_identifier(bib)
      rescue StandardError
        ""
      end

      def identifiers(bib)
        Array(field_value(bib, :docidentifier)).filter_map do |item|
          text = field_value(item, :content) || field_value(item, :id)
          text.to_s unless text.to_s.empty?
        end
      end

      def document_identifier(bib)
        entries = Array(field_value(bib, :docidentifier))
        return "" if entries.empty?

        pick = entries.find { |item| field_value(item, :primary) == true } ||
               entries.first
        identifier = field_value(pick, :content) || field_value(pick, :id)
        identifier.to_s
      end

      def bibdata_title(bib)
        return "" if bib.nil?

        entries = Array(field_value(bib, :title))
        pick = entries.find do |item|
          field_value(item, :type).to_s.start_with?("title-main")
        end
        pick ||= entries.first
        text_of(pick)
      rescue StandardError
        ""
      end

      def apply_bibdata_variants(result, bib)
        return result if bib.nil?

        languages = Array(field_value(bib, :language)).map(&:to_s)
                        .reject(&:empty?)
        unless languages.empty?
          result["language"] ||= languages.first
          result["locale"] ||= languages.first
        end
        edition = field_value(bib, :edition)
        edition = field_value(edition, :content) if edition
        edition_text = edition.to_s
        result["edition"] ||= edition_text unless edition_text.empty?
        result
      rescue StandardError
        result
      end
    end
  end
end

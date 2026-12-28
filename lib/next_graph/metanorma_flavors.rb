# frozen_string_literal: true

module NextGraph
  # Loads the Metanorma flavor / taste gems named by a rendering
  # configuration's profiles or by a document's :mn-document-class:, so the
  # collection actions never hardcode a flavor gem. A taste (a data package
  # over a base flavor) also loads its declared base flavor gem.
  module MetanormaFlavors
    module_function

    def load_profiles(configuration)
      flavors_from_profiles(configuration).each { |name| require_flavor(name) }
    end

    def load_document_classes(classes)
      Array(classes).map { |name| name.to_s.strip }.reject(&:empty?).uniq
                    .each { |name| require_flavor(name) }
    end

    # the :mn-document-class: declared by a parsed ceradoc document model
    # (its CoreModel attributes) or a source file's AsciiDoc header
    def document_flavor(content, path: nil)
      if defined?(Ceradoc::CoreModel::DocumentElement) &&
          content.is_a?(Ceradoc::CoreModel::DocumentElement)
        header_attribute(content, %w[mn-document-class document-class flavor])
      elsif content.is_a?(String) && !content.empty?
        flavor_from_text(content)
      elsif path && File.file?(path)
        flavor_from_text(File.read(path))
      else
        ""
      end
    end

    def header_attribute(document, keys)
      attrs = document.attributes
      return "" unless attrs

      entries = Array(attrs.entries)
      keys.each do |key|
        entry = entries.find { |item| item.key.to_s == key }
        next unless entry

        value = entry.value.to_s.strip
        return value unless value.empty?
      end
      ""
    end

    def flavor_from_text(text)
      return "" unless defined?(Metanorma::Input::Asciidoc)

      Metanorma::Input::Asciidoc.new.extract_metanorma_options(text)[:type].to_s.strip
    rescue StandardError
      ""
    end

    # the flavors named by the configuration's profiles: the taste
    # (`source: metanorma-taste`, options.taste), the flavor
    # (`source: flavor`, options.flavor) and a legacy gem: stylesheet
    # reference's gem
    def flavors_from_profiles(configuration)
      flavors = []
      Array(configuration.profiles).each do |profile|
        options = profile.options.is_a?(Hash) ? profile.options : {}
        options = options.each_with_object({}) do |(key, value), map|
          map[key.to_s] = value
        end
        source = profile.source.to_s
        taste = options["taste"].to_s.strip
        flavor = options["flavor"].to_s.strip
        flavors << taste if !taste.empty? && (source.empty? || source == "metanorma-taste")
        flavors << flavor if !flavor.empty? && (source.empty? || source == "flavor")
        stylesheet = options["stylesheet"].to_s
        if stylesheet.start_with?("gem:metanorma-")
          flavors << stylesheet.delete_prefix("gem:metanorma-").split("/", 2).first.to_s
        end
      end
      flavors.reject(&:empty?).uniq
    end

    def require_flavor(name)
      name = name.to_s.strip
      return if name.empty?

      normalized = name.delete_prefix("metanorma-")
      # standoc is the base model shipped by the metanorma gem itself
      return if normalized == "standoc"
      return if @loaded && @loaded[normalized]

      gem_name = "metanorma-#{normalized}"
      ensure_taste_loaded
      begin
        require gem_name
      rescue LoadError => e
        raise GraphActionError, "flavor gem #{gem_name.inspect} cannot be loaded: #{e.message}"
      end
      @loaded ||= {}
      @loaded[normalized] = true
      base = taste_base_flavor(normalized)
      require_flavor(base) if base && base != normalized
    end

    def ensure_taste_loaded
      require "metanorma-taste"
    rescue LoadError
      nil
    end

    def taste_base_flavor(name)
      return nil unless defined?(Metanorma::TasteRegister)

      config = Metanorma::TasteRegister.get_config(name)
      value = config&.base_flavor.to_s
      value.empty? ? nil : value
    rescue StandardError
      nil
    end
  end
end

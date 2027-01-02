# frozen_string_literal: true

module NextGraph
  # Loads the Metanorma flavor / taste gems named by a rendering
  # configuration's profiles or by a document's :mn-document-class:, so the
  # collection actions never hardcode a flavor gem. A taste (a data package
  # over a base flavor) also loads its declared base flavor gem.
  #
  # Flavor/taste v1 packages (flavor.yaml, mxg #32) are resolved through
  # FlavorPackageLoader on the find/load paths: profiles and document
  # classes resolve their package manifest by metadata when one exists, and
  # the loaded packages are kept on this module for the engine. A flavor or
  # taste whose gem still carries only the Ruby shim (no flavor.yaml) falls
  # back to the gem require path unchanged.
  module MetanormaFlavors
    module_function

    def package_loader
      @package_loader ||= FlavorPackageLoader.new
    end

    # the v1 flavor/taste packages loaded so far (keyed by manifest id)
    def packages
      @packages ||= GraphCollection.new(key: :id)
    end

    def reset_packages
      @packages = GraphCollection.new(key: :id)
    end

    def package(name)
      packages[name.to_s.strip.delete_prefix("metanorma-")]
    end

    def register_package(package)
      return nil if package.nil?

      packages << package unless packages.key?(package.id)
      package
    end

    # find a package manifest by metadata discovery; nil when the flavor
    # only ships the Ruby gem shim (backwards-compatible fallback)
    def find_package(name, source: nil, loader: package_loader)
      normalized = name.to_s.strip.delete_prefix("metanorma-")
      return nil if normalized.empty?

      loader.discover(normalized, source: source)
    rescue FlavorPackageError
      nil
    end

    # the package named by one rendering-configuration profile, or nil
    # when the profile does not name a v1 package
    def package_for_profile(profile, loader: package_loader)
      loader.load_profile(profile)
    rescue FlavorPackageError
      nil
    end

    # the v1 packages declared by a rendering configuration's profiles;
    # profiles whose flavor/taste still has no manifest are skipped (the
    # gem require path loads their Ruby shim)
    def load_packages(configuration, loader: package_loader)
      loaded = GraphCollection.new(key: :id)
      Array(configuration&.profiles).each do |profile|
        package = package_for_profile(profile, loader: loader)
        next if package.nil? || loaded.key?(package.id)

        loaded << package
        register_package(package)
      end
      loaded
    end

    def load_profiles(configuration, loader: package_loader)
      load_packages(configuration, loader: loader)
      flavors_from_profiles(configuration).each do |name|
        require_flavor(name, loader: loader)
      end
    end

    def load_document_classes(classes, loader: package_loader)
      Array(classes).map { |name| name.to_s.strip }.reject(&:empty?).uniq
                    .each { |name| require_flavor(name, loader: loader) }
    end

    # the :mn-document-class: declared by a parsed ceradoc document model
    # (its CoreModel attributes) or a source file's own header: the AsciiDoc
    # header for .adoc, the CoreModel metadata block for .sel
    def document_flavor(content, path: nil)
      if defined?(Ceradoc::CoreModel::DocumentElement) &&
          content.is_a?(Ceradoc::CoreModel::DocumentElement)
        header_attribute(content,
                         %w[mn-document-class document-class mn-flavor flavor])
      elsif content.is_a?(String) && !content.empty?
        if selagraph_path?(path)
          flavor_from_selagraph(content)
        else
          flavor_from_text(content)
        end
      elsif path && File.file?(path)
        if selagraph_path?(path)
          flavor_from_selagraph(File.read(path))
        else
          flavor_from_text(File.read(path))
        end
      else
        ""
      end
    end

    def selagraph_path?(path)
      !path.nil? && File.extname(path.to_s).downcase == ".sel"
    end

    def flavor_from_selagraph(text)
      require "ceradoc"
      core = Ceradoc.parse(text, format: :selagraph)
      header_attribute(core,
                       %w[mn-document-class document-class mn-flavor flavor])
    rescue StandardError
      ""
    end

    def header_attribute(document, keys)
      attrs = document.attributes
      entries = attrs ? Array(attrs.entries) : []
      keys.each do |key|
        entry = entries.find do |item|
          item.key.to_s == key || item.key.to_s == "meta.#{key}"
        end
        next unless entry

        value = entry.value.to_s.strip
        return value unless value.empty?
      end
      flavor_from_module_imports(document)
    end

    FLAVOR_MODULES = {
      "metanorma" => "generic",
      "iso-standard" => "iso",
      "iso" => "iso",
      "iho" => "iho",
      "bipm" => "bipm",
      "pdfa" => "pdfa",
      "generic" => "generic",
    }.freeze

    def flavor_from_module_imports(document)
      Array(document.element_attributes).each do |attribute|
        next unless attribute.name.to_s == "use"

        name = attribute.value.to_s.strip.split("@", 2).first.delete_prefix("metanorma-")
        flavor = FLAVOR_MODULES[name]
        return flavor if flavor
      end
      ""
    rescue StandardError
      ""
    end

    def flavor_from_text(text)
      return "" unless defined?(Metanorma::Input::Header)

      options = Metanorma::Input::Header.extract_metanorma_options(text)
      flavor = options[:type].to_s.strip
      return flavor unless flavor.empty?

      if text.match?(/^(?:meta\s*\{|use\s+|~~|:[\w-]+:|\{)/)
        return flavor_from_selagraph(text)
      end

      ""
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
        options = profile.options || {}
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

    def require_flavor(name, loader: package_loader)
      name = name.to_s.strip
      return if name.empty?

      normalized = name.delete_prefix("metanorma-")
      # standoc is the base model shipped by the metanorma gem itself
      return if normalized == "standoc"

      package = register_package(find_package(normalized, loader: loader))
      return if @loaded && @loaded[normalized]

      gem_name = package&.provenance&.gem.to_s
      gem_name = "metanorma-#{normalized}" if gem_name.empty?
      ensure_taste_loaded
      begin
        require gem_name
      rescue LoadError => e
        raise GraphActionError, "flavor gem #{gem_name.inspect} cannot be loaded: #{e.message}"
      end
      @loaded ||= {}
      @loaded[normalized] = true
      base = taste_base_flavor(normalized)
      require_flavor(base, loader: loader) if base && base != normalized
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

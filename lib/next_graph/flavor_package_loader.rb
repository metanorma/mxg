# frozen_string_literal: true

require "psych"

module NextGraph
  # The flavor/taste package loader and discovery (mxg #32). A package is
  # the directory carrying a v1 `flavor.yaml` manifest (FlavorPackage); it
  # is loaded by:
  #
  # * explicit path — load_path on the package directory or manifest file;
  # * explicit config ref — a rendering-config profile (`source: flavor` /
  #   `source: metanorma-taste` with options flavor/taste, data_dir/dir or
  #   path) through load_profile, or a string reference through
  #   load_reference ("flavor:iho", "taste:elf", "path:...");
  # * discovery by metadata — discover(id) scans the configured roots and
  #   the owning gems' `data/*/flavor.yaml` manifests and matches the
  #   manifest's own `id`, not the directory name;
  # * a verified package registry (#50, #51): a registry lockfile resolved
  #   offline without the registry index, or a live registry index lookup,
  #   supplies the package and its checksum-verified payload root.
  #
  # The loader is the package hook beside the Ruby MetanormaFlavors shim:
  # during migration the shim keeps loading flavor gems, while the loader
  # resolves packages that declare a v1 manifest. Precedence of declarations
  # is FlavorPrecedence: engine < flavor < taste < document < invocation.
  class FlavorPackageLoader
    MANIFEST_FILE = "flavor.yaml".freeze

    attr_reader :roots, :registry, :lock

    def initialize(roots: [], gem_directory: nil, registry: nil, lock: nil,
                   trust_policy: nil)
      @roots = Array(roots).compact
                          .map { |root| File.expand_path(root.to_s) }
                          .reject(&:empty?)
      @gem_directory = gem_directory
      @registry = registry
      @lock = lock
      @trust_policy = trust_policy
      @resolved_registry_packages = nil
    end

    # load a package by explicit path: the package directory or its
    # flavor.yaml manifest file
    def load_path(path)
      FlavorPackage.load(path)
    end

    # load a package by explicit config ref (a Config::Profile or a
    # Metanorma rendering ProfileReference)
    def load_profile(profile)
      source, options, base_dir = profile_parts(profile)
      case source
      when "", "flavor"
        load_named_package(options["flavor"], source: "flavor",
                                                options: options,
                                                base_dir: base_dir)
      when "metanorma-taste", "taste"
        load_named_package(options["taste"], source: "metanorma-taste",
                                              options: options,
                                              base_dir: base_dir)
      when "local", "file", "path"
        reference = options["path"].to_s.strip
        reference = options["file"].to_s.strip if reference.empty?
        if reference.empty?
          raise FlavorPackageError,
                "profile #{profile_name(profile).inspect}: local package source needs a path"
        end
        load_path(expand_path(reference, base_dir))
      else
        raise FlavorPackageError,
              "profile #{profile_name(profile).inspect}: source #{source.inspect} " \
              "does not name a flavor package"
      end
    end

    # load a package by explicit reference: a Config::Profile, a Metanorma
    # rendering ProfileReference, or a string reference
    def load_reference(reference, base_dir: nil)
      case reference
      when Config::Profile
        load_profile(reference)
      when String
        load_string_reference(reference, base_dir: base_dir)
      else
        if defined?(Metanorma::Document::Collection::ProfileReference) &&
            reference.is_a?(Metanorma::Document::Collection::ProfileReference)
          load_profile(reference)
        else
          raise FlavorPackageError,
                "unsupported flavor package reference #{reference.class}"
        end
      end
    end

    # load the packages named by a rendering configuration's profiles
    def load_configuration(configuration)
      load_profiles(configuration.profiles)
    end

    # load the packages named by a list of profiles, skipping profiles that
    # do not name a package (e.g. a stylesheet-only pdf profile)
    def load_profiles(profiles)
      packages = GraphCollection.new(key: :id)
      Array(profiles).each do |profile|
        next unless package_profile?(profile)

        package = load_profile(profile)
        packages << package unless packages.key?(package.id)
      end
      packages
    end

    # discover a package by its manifest metadata: scan the candidate
    # package roots (configured roots unless overridden) and the package
    # gems' data directories, match the manifest id, and load the match
    def discover(id, source: nil, roots: nil)
      package_id = id.to_s.strip
      if package_id.empty?
        raise FlavorPackageError, "flavor package id is empty"
      end

      from_registry = discover_registry_package(package_id)
      return from_registry if from_registry

      search_roots = roots.nil? ? @roots :
        Array(roots).compact.map { |root| File.expand_path(root.to_s) }
      candidates = candidate_manifest_paths(package_id, source: source,
                                                        roots: search_roots)
      candidates.each do |manifest_path|
        manifest = read_manifest(manifest_path)
        next unless manifest && manifest.id.to_s == package_id

        return FlavorPackage.load(manifest_path)
      end

      searched = candidates.empty? ? "no manifest candidates" :
        "searched #{candidates.join(', ')}"
      raise FlavorPackageError,
            "no flavor package #{package_id.inspect} found " \
            "(source #{source.inspect}, #{searched})"
    end

    # the precedence layers for loaded packages / declaration records:
    # engine < flavor < taste < document < invocation
    def precedence(flavor: nil, taste: nil, document: nil, invocation: nil,
                   engine: nil)
      FlavorPrecedence.new(
        engine: engine,
        flavor: flavor,
        taste: taste,
        document: document,
        invocation: invocation
      )
    end

    # The packages resolved from the configured registry: a lockfile is
    # resolved offline (verified against its locked checksums and optional
    # signature) without consulting the registry index; a registry without
    # a lockfile resolves and verifies each package on demand.
    def registry_packages
      return {} if @registry.nil? || @lock.nil?

      @resolved_registry_packages ||=
        @registry.resolve_lock(@lock, trust_policy: @trust_policy)
                 .each_with_object({}) do |resolved, map|
                   map[resolved.id] = resolved
                 end
    end

    def discover_registry_package(package_id)
      if @lock
        resolved = registry_packages[package_id] or return nil
        return FlavorPackage.load(resolved.root)
      end
      return nil if @registry.nil?

      resolved = begin
        @registry.resolve(package_id)
      rescue PackageRegistry::Error => e
        raise unless e.code == "mxg:registry/not-found"

        nil
      end
      return nil if resolved.nil?

      verification = @registry.verify_release(
        resolved.entry, trust_policy: @trust_policy,
      )
      unless verification.valid?
        raise FlavorPackageError,
              "registry package #{resolved.id}@#{resolved.version} failed " \
              "verification: #{verification.errors.map(&:message).join('; ')}"
      end
      FlavorPackage.load(resolved.root)
    end

    private

    def load_named_package(name, source:, options:, base_dir:)
      package_name = name.to_s.strip
      if package_name.empty?
        key = source == "metanorma-taste" ? "taste" : "flavor"
        raise FlavorPackageError, "profile names no #{key} package"
      end

      explicit = [options["data_dir"], options["dir"]]
        .map { |value| value.to_s.strip }
        .reject(&:empty?).first
      unless explicit.nil?
        expanded = expand_path(explicit, base_dir)
        nested = File.join(expanded, package_name)
        directory = File.directory?(nested) ? nested : expanded
        return load_path(directory)
      end

      discover(package_name, source: source, roots: @roots)
    end

    def load_string_reference(reference, base_dir: nil)
      value = reference.to_s.strip
      raise FlavorPackageError, "empty flavor package reference" if value.empty?

      if value.start_with?("flavor:")
        discover(value.delete_prefix("flavor:"), source: "flavor")
      elsif value.start_with?("taste:")
        discover(value.delete_prefix("taste:"), source: "metanorma-taste")
      elsif value.start_with?("metanorma-taste:")
        discover(value.delete_prefix("metanorma-taste:"),
                 source: "metanorma-taste")
      elsif value.start_with?("path:", "file:", "dir:")
        load_path(expand_path(value.split(":", 2).last, base_dir))
      elsif value.include?("/") || value.end_with?(".yaml", ".yml") ||
            value.start_with?(".", "~")
        load_path(expand_path(value, base_dir))
      else
        discover(value, source: nil, roots: @roots)
      end
    end

    def profile_parts(profile)
      if profile.is_a?(Config::Profile)
        [profile.source.to_s.strip,
         options_record(profile.options),
         profile.origin ? File.dirname(profile.origin.path) : nil]
      elsif defined?(Metanorma::Document::Collection::ProfileReference) &&
            profile.is_a?(Metanorma::Document::Collection::ProfileReference)
        [profile.source.to_s.strip, options_record(profile.options), nil]
      else
        raise FlavorPackageError,
              "unsupported flavor package profile #{profile.class}"
      end
    end

    def profile_name(profile)
      profile.name
    end

    def options_record(options)
      return GraphRecord.new unless options.is_a?(Hash)

      GraphRecord.new(
        options.map { |key, value| [key.to_s, GraphRecord.from(value)] }
      )
    end

    def package_profile?(profile)
      source, options = profile_parts(profile)
      case source
      when "flavor"
        !options["flavor"].to_s.strip.empty?
      when "metanorma-taste", "taste"
        !options["taste"].to_s.strip.empty?
      when "local", "file", "path"
        !options["path"].to_s.strip.empty? || !options["file"].to_s.strip.empty?
      else
        false
      end
    end

    def candidate_manifest_paths(id, source:, roots:)
      paths = []
      roots.each { |root| paths.concat(root_candidate_paths(root, id)) }
      gem_names_for(id, source).each do |gem_name|
        directory = gem_directory(gem_name)
        next if directory.nil? || directory.to_s.empty?

        paths.concat(gem_candidate_paths(directory, id))
      end
      if taste_source?(source)
        directory = registered_taste_directory(id)
        paths.concat(root_candidate_paths(directory, id)) if directory
      end
      paths.map { |path| File.expand_path(path) }.uniq
    end

    def root_candidate_paths(root, id)
      paths = []
      manifest = File.join(root, MANIFEST_FILE)
      paths << manifest if File.file?(manifest)
      [File.join(root, id), File.join(root, "data", id)].each do |directory|
        candidate = File.join(directory, MANIFEST_FILE)
        paths << candidate if File.file?(candidate)
      end
      Dir.glob(File.join(root, "*", MANIFEST_FILE)).sort.each { |path| paths << path }
      Dir.glob(File.join(root, "data", "*", MANIFEST_FILE)).sort.each { |path| paths << path }
      paths
    end

    def gem_candidate_paths(directory, id)
      paths = []
      manifest = File.join(directory, MANIFEST_FILE)
      paths << manifest if File.file?(manifest)
      nested = File.join(directory, "data", id, MANIFEST_FILE)
      paths << nested if File.file?(nested)
      Dir.glob(File.join(directory, "data", "*", MANIFEST_FILE)).sort.each { |path| paths << path }
      paths
    end

    def gem_names_for(id, source)
      case source
      when "flavor"
        ["metanorma-#{id}"]
      when "metanorma-taste", "taste"
        ["metanorma-taste", "metanorma-#{id}"]
      when nil, ""
        ["metanorma-#{id}", "metanorma-taste"]
      else
        raise FlavorPackageError, "unknown flavor package source #{source.inspect}"
      end
    end

    def taste_source?(source)
      source == "metanorma-taste" || source == "taste"
    end

    def registered_taste_directory(taste)
      return nil unless defined?(Metanorma::TasteRegister)

      config = Metanorma::TasteRegister.get_config(taste)
      directory = config&.directory.to_s
      directory.empty? ? nil : File.expand_path(directory)
    rescue StandardError
      nil
    end

    def gem_directory(name)
      if @gem_directory
        @gem_directory.call(name)
      else
        default_gem_directory(name)
      end
    end

    def default_gem_directory(name)
      spec = Gem.loaded_specs[name] || Gem::Specification.find_by_name(name)
      spec.full_gem_path
    rescue Gem::LoadError
      nil
    end

    def read_manifest(path)
      FlavorPackage.from_yaml(File.read(path))
    rescue SystemCallError, Psych::SyntaxError, Lutaml::Model::Error
      nil
    end

    def expand_path(path, base_dir)
      value = path.to_s.strip
      if value.start_with?("/", "~")
        File.expand_path(value)
      else
        base = base_dir || @roots.first || Dir.pwd
        File.expand_path(value, base)
      end
    end
  end
end

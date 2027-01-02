# frozen_string_literal: true

require "psych"
require "date"

module NextGraph
  module FleetConversion
    # Enumerates the fleet from local repositories: flavor gem checkouts
    # (`metanorma-<flavor>` with `data/<flavor>`), taste data directories
    # (`metanorma-taste`-style `data/<taste>`), and `mn-samples-*` sample
    # repositories. It produces a ConversionManifest mapping every sample
    # repository and its MXG configuration files to the matching flavor/taste
    # package target.
    class Discovery
      EXCLUDED_FLAVOR_REPOS = %w[
        metanorma metanorma-cli metanorma-taste metanorma-standoc metanorma-mxg
        metanorma-ladl metanorma-document metanorma-docker metanorma-snap
        metanorma-noko-moxml metanorma-numbering-profile metanorma-utils
        metanorma-generic metanorma-mko metanorma-core metanorma-ceradoc-frontend
      ].freeze

      CONFIG_BASENAMES = %w[input.yml processes.yml output.yml].freeze

      attr_reader :samples_roots, :flavors_roots, :tastes_roots,
                  :default_version, :default_authors, :default_license,
                  :default_lifecycle, :default_capabilities

      def initialize(samples_root: nil, samples_roots: nil,
                     flavors_root: nil, flavors_roots: nil,
                     tastes_root: nil, tastes_roots: nil,
                     default_version: "0.0.0",
                     default_authors: ["Metanorma"],
                     default_license: "CC0",
                     default_lifecycle: "active",
                     default_capabilities: ["metanorma"])
        @samples_roots = expand_roots(samples_roots || samples_root)
        @flavors_roots = expand_roots(flavors_roots || flavors_root)
        @tastes_roots = expand_roots(tastes_roots || tastes_root)
        @default_version = default_version.to_s
        @default_authors = Array(default_authors).map(&:to_s)
        @default_license = default_license.to_s
        @default_lifecycle = default_lifecycle.to_s
        @default_capabilities = Array(default_capabilities).map(&:to_s)
      end

      def mapping
        targets = discover_flavors + discover_tastes
        targets = deduplicate_targets(targets)
        manifest = ConversionManifest.new(
          schema_version: SCHEMA_VERSION,
          targets: [],
          unmapped_samples: [],
        )
        attach_samples(targets, manifest)
        manifest.targets = targets.sort_by { |target| target.id.to_s }
        manifest
      end

      # flavor and taste packages may share a name (e.g. iala): keep each
      # target addressable by a unique id/package id
      def deduplicate_targets(targets)
        seen = {}
        targets.map do |target|
          id = target.id.to_s
          if !seen.key?(id)
            seen[id] = true
            next target
          end
          base = target.kind.to_s == "taste" ? "taste-#{id}" : "flavor-#{id}"
          candidate = base
          index = 2
          while seen.key?(candidate)
            candidate = "#{base}-#{index}"
            index += 1
          end
          seen[candidate] = true
          target.id = candidate
          target.package_id = candidate if target.package_id.to_s == id
          target
        end
      end

      private

      def expand_roots(value)
        Array(value).compact.map { |root| File.expand_path(root.to_s) }
                     .reject(&:empty?).uniq
      end

      def child_directories(root)
        return [] unless File.directory?(root)

        Dir.children(root).sort
           .reject { |name| name.start_with?(".") }
           .map { |name| File.join(root, name) }
           .select { |path| File.directory?(path) }
      end

      # --- flavors ----------------------------------------------------------

      # Enumerate flavor repositories. A flavor worktree is either a gem
      # checkout (`metanorma-<flavor>` or a worktree such as
      # `metanorma-iho-mxg-stack` carrying `metanorma-iho.gemspec`) or a
      # directory holding `data/<flavor>/flavor.yaml` manifests (the v1
      # package manifests: IHO, ISO, ...). When a worktree already carries a
      # flavor.yaml manifest its identity, lifecycle, capabilities,
      # declaration paths and provenance come from that manifest
      # (FlavorPackage); otherwise the gemspec/version.rb metadata is used
      # and the source is `data/<flavor>`.
      def discover_flavors
        candidates = {}
        @flavors_roots.each do |root|
          child_directories(root).each do |repo|
            manifests = repo_manifests(repo)
            gemspecs = Dir.glob(File.join(repo, "*.gemspec")).sort
            metanorma_repo = File.basename(repo).start_with?("metanorma-") ||
              gemspecs.any? { |path| File.basename(path).start_with?("metanorma-") } ||
              !manifests.empty?
            next unless metanorma_repo

            gem_name = repo_gem_name(repo, manifests)
            next if excluded_flavor_repo?(gem_name, repo)
            next unless flavor_repo?(repo, gem_name, manifests)

            repo_targets(repo, gem_name, manifests).each do |target|
              existing = candidates[target.id]
              if existing.nil? ||
                 candidate_score(repo, target) > candidate_score(existing[0], existing[1])
                candidates[target.id] = [repo, target]
              end
            end
          end
        end
        candidates.values.map { |pair| pair[1] }
      end

      def repo_targets(repo, gem_name, manifests)
        unless manifests.empty?
          return manifests.filter_map do |manifest_path|
            manifest_target(repo: repo, gem_name: gem_name,
                            manifest_path: manifest_path)
          end
        end

        id = repo_flavor_id(repo, gem_name)
        return [] if id.empty?

        [flavor_target(id: id, repo: repo, gem: gem_name)]
      end

      # When a root holds several checkouts of the same flavor (for example
      # a feature worktree beside the mxg-stack worktree), prefer the
      # worktree carrying the stack convention, an existing manifest and a
      # present source directory.
      def candidate_score(repo, target)
        name = File.basename(repo)
        score = 0
        score += 4 if name.end_with?("-mxg-stack", "-ceradoc")
        score += 2 if target.manifest?
        score += 1 if File.directory?(target.source.to_s)
        score
      end

      def repo_manifests(repo)
        Dir.glob(File.join(repo, "data", "*", "flavor.yaml")).sort
      end

      def repo_gem_name(repo, manifests = [])
        gemspecs = Dir.glob(File.join(repo, "*.gemspec")).sort
        unless gemspecs.empty?
          return File.basename(gemspecs.first, ".gemspec")
        end

        manifests.each do |manifest_path|
          gem = manifest_gem_name(manifest_path)
          return gem unless gem.empty?
        end
        fallback_repo_gem_name(repo)
      end

      def manifest_gem_name(manifest_path)
        data = load_yaml(manifest_path)
        return "" unless data.is_a?(Hash)

        provenance = data["provenance"]
        return "" unless provenance.is_a?(Hash)

        provenance["gem"].to_s.strip
      end

      def fallback_repo_gem_name(repo)
        File.basename(repo).sub(/-(?:mxg-stack|ceradoc)\z/, "")
      end

      def excluded_flavor_repo?(gem_name, repo)
        names = [gem_name.to_s, File.basename(repo).sub(/-(?:mxg-stack|ceradoc)\z/, "")]
        return true if names.any? { |name| EXCLUDED_FLAVOR_REPOS.include?(name) }
        return true if names.any? { |name| name.start_with?("metanorma-plugin-") }

        false
      end

      # a flavor repository carries a v1 data manifest or follows the
      # metanorma-<flavor> gem layout (`lib/metanorma/<flavor>.rb` or
      # `data/<flavor>`), rather than being an unrelated metanorma tool
      def flavor_repo?(repo, gem_name, manifests)
        return true unless manifests.empty?
        return false unless gem_name.to_s.start_with?("metanorma-")

        id = gem_name.to_s.delete_prefix("metanorma-")
        return false if id.empty?

        File.file?(File.join(repo, "lib", "metanorma", "#{id}.rb")) ||
          File.directory?(File.join(repo, "lib", "metanorma", id)) ||
          File.directory?(File.join(repo, "data", id))
      end

      def repo_flavor_id(repo, gem_name)
        name = gem_name.to_s
        if name.start_with?("metanorma-")
          id = name.delete_prefix("metanorma-")
          return id unless id.empty?
        end

        File.basename(repo).sub(/\Ametanorma-/, "").sub(/-(?:mxg-stack|ceradoc)\z/, "")
      end

      # A flavor worktree that already carries data/<flavor>/flavor.yaml:
      # read the package manifest through FlavorPackage and map it to the
      # target. An invalid manifest is recorded as a manifest_error blocker
      # instead of aborting discovery.
      def manifest_target(repo:, gem_name:, manifest_path:)
        source_dir = File.dirname(manifest_path)
        fallback_id = File.basename(source_dir)
        begin
          package = FlavorPackage.load(source_dir)
          provenance = package.provenance || FlavorProvenance.new(
            source: "gem",
            gem: gem_name,
            version: package.version,
            path: "data/#{package.id}",
          )
          Target.new(
            id: package.id.to_s.empty? ? fallback_id : package.id,
            kind: "flavor",
            package_id: package.id.to_s.empty? ? fallback_id : package.id,
            gem: (provenance.gem.to_s.empty? ? gem_name : provenance.gem),
            name: package.name.to_s.empty? ? package.id : package.name,
            version: package.version.to_s.empty? ? default_version : package.version,
            authors: Array(package.authors).empty? ? default_authors : package.authors,
            license: (package.license.to_s.empty? ? default_license : package.license),
            lifecycle: (package.lifecycle.to_s.empty? ? default_lifecycle : package.lifecycle),
            capabilities: Array(package.capabilities).empty? ? default_capabilities : package.capabilities,
            source: source_dir,
            source_kind: "gem",
            manifest_present: true,
            manifest_path: manifest_path,
            declarations: package.declarations,
            provenance: provenance,
            samples: [],
          )
        rescue FlavorPackageError => e
          Target.new(
            id: fallback_id,
            kind: "flavor",
            package_id: fallback_id,
            gem: gem_name,
            name: fallback_id,
            version: default_version,
            authors: default_authors,
            license: default_license,
            lifecycle: default_lifecycle,
            capabilities: default_capabilities,
            source: source_dir,
            source_kind: "gem",
            manifest_present: true,
            manifest_path: manifest_path,
            manifest_error: e.message,
            provenance: FlavorProvenance.new(
              source: "gem", gem: gem_name, version: default_version,
              path: "data/#{fallback_id}"
            ),
            samples: [],
          )
        end
      end

      def flavor_target(id:, repo:, gem:)
        metadata = parse_gemspec(Dir.glob(File.join(repo, "*.gemspec")).sort.first)
        version = metadata["version"].to_s
        version = version_from_file(repo, id) if version.empty?
        version = default_version if version.empty?
        data_dir = File.join(repo, "data", id)
        legacy_dir = File.join(repo, "lib", "metanorma", id)
        legacy_source = File.directory?(legacy_dir) ? legacy_dir : nil
        # A legacy flavor gem keeps its resources under lib/metanorma/<id>;
        # use that directory as the source when no data/<id> payload exists.
        source_dir = if File.directory?(data_dir) || legacy_source.nil?
                       data_dir
                     else
                       legacy_source
                     end
        source_path = source_dir == legacy_source ? "lib/metanorma/#{id}" : "data/#{id}"
        manifest_path = File.join(data_dir, "flavor.yaml")
        manifest_present = File.file?(manifest_path)
        Target.new(
          id: id,
          kind: "flavor",
          package_id: id,
          gem: gem,
          name: flavor_display_name(id, metadata),
          version: version,
          authors: metadata["authors"].to_s.empty? ? default_authors : metadata["authors"],
          license: (metadata["license"].to_s.empty? ? default_license : metadata["license"]).to_s,
          lifecycle: default_lifecycle,
          capabilities: default_capabilities,
          source: source_dir,
          source_kind: "gem",
          legacy_source: legacy_source,
          manifest_present: manifest_present,
          manifest_path: manifest_present ? manifest_path : nil,
          provenance: FlavorProvenance.new(
            source: "gem",
            gem: gem,
            version: version,
            path: source_path,
          ),
          samples: [],
        )
      end

      # A gemspec summary ("metanorma-ietf lets you write ...") is not a
      # package display name; use an explicit non-product name when the
      # gemspec carries one, otherwise the flavor id.
      def flavor_display_name(id, metadata)
        name = metadata["name"].to_s.strip
        return id.upcase if name.empty?
        return id.upcase if name.match?(/\Ametanorma[-\s]/i)

        name
      end

      def parse_gemspec(path)
        return {} if path.nil? || !File.file?(path)

        text = File.read(path)
        result = {}
        if (match = text.match(/\.name\s*=\s*["']([^"']+)["']/))
          result["name"] = match[1]
        end
        if (match = text.match(/\.version\s*=\s*["']([^"']+)["']/))
          result["version"] = match[1]
        end
        if (match = text.match(/\.summary\s*=\s*["']([^"']+)["']/))
          result["name"] = match[1]
        end
        authors = quoted_list(text, ".authors")
        authors = [quoted_scalar(text, ".author")].compact if authors.empty?
        result["authors"] = authors unless authors.empty?
        licenses = quoted_list(text, ".licenses")
        licenses = [quoted_scalar(text, ".license")].compact if licenses.empty?
        result["license"] = licenses.first unless licenses.empty?
        result
      end

      def quoted_list(text, attribute)
        match = text.match(/#{Regexp.escape(attribute)}\s*=\s*\[([^\]]*)\]/m)
        return [] unless match

        match[1].scan(/["']([^"']+)["']/).flatten
      end

      def quoted_scalar(text, attribute)
        match = text.match(/#{Regexp.escape(attribute)}\s*=\s*["']([^"']+)["']/)
        match && match[1]
      end

      def version_from_file(repo, id)
        path = File.join(repo, "lib", "metanorma", id, "version.rb")
        return "" unless File.file?(path)

        match = File.read(path).match(/VERSION\s*=\s*["']([^"']+)["']/)
        match ? match[1] : ""
      end

      # --- tastes -----------------------------------------------------------

      def discover_tastes
        targets = []
        seen = {}
        taste_roots.each do |root|
          child_directories(root).each do |source|
            id = File.basename(source)
            next if seen[id]

            seen[id] = true
            targets << taste_target(id: id, source: source)
          end
        end
        targets
      end

      # explicit taste data roots plus the metanorma-taste worktree's data
      # directory when it sits beside the flavor worktrees
      def taste_worktree_roots
        @flavors_roots.map do |root|
          child_directories(root).map do |repo|
            next unless File.basename(repo).start_with?("metanorma-taste")

            gem = repo_gem_name(repo)
            next unless gem == "metanorma-taste"

            data_dir = File.join(repo, "data")
            File.directory?(data_dir) ? data_dir : nil
          end.compact
        end.flatten
      end

      def taste_roots
        (@tastes_roots + taste_worktree_roots).uniq
      end

      def taste_target(id:, source:)
        config = load_yaml(File.join(source, "config.yaml")) ||
          load_yaml(File.join(source, "config.yml")) || {}
        config = {} unless config.is_a?(Hash)
        taste_id = config["flavor"].to_s.strip
        taste_id = id if taste_id.empty?
        version = config["version"].to_s.strip
        version = default_version if version.empty?
        owner = config["owner"].to_s.strip
        authors = if config["authors"].is_a?(Array)
                    Array(config["authors"]).map(&:to_s)
                  elsif !owner.empty?
                    [owner]
                  else
                    default_authors
                  end
        capabilities = if config["capabilities"].is_a?(Array)
                         Array(config["capabilities"]).map(&:to_s)
                       else
                         default_capabilities
                       end
        license = config["license"].to_s.strip
        license = default_license if license.empty?
        name = config["name"].to_s.strip
        name = owner if name.empty?
        name = taste_id if name.empty?
        lifecycle = config["lifecycle"].to_s.strip
        lifecycle = default_lifecycle if lifecycle.empty?
        base_flavor = config["base-flavor"].to_s.strip
        Target.new(
          id: taste_id,
          kind: "taste",
          package_id: taste_id,
          gem: "metanorma-taste",
          name: name,
          version: version,
          authors: authors,
          license: license,
          lifecycle: lifecycle,
          capabilities: capabilities,
          base_flavor: base_flavor.empty? ? nil : base_flavor,
          source: source,
          source_kind: "taste",
          provenance: FlavorProvenance.new(
            source: "gem",
            gem: "metanorma-taste",
            version: version,
            path: "data/#{id}",
          ),
          samples: [],
        )
      end

      def load_yaml(path)
        return nil unless File.file?(path)

        Psych.safe_load(File.read(path), permitted_classes: [Date, Time],
                                          aliases: false)
      rescue Psych::Exception
        nil
      end

      # --- samples ----------------------------------------------------------

      def attach_samples(targets, manifest)
        @samples_roots.each do |root|
          child_directories(root).each do |repo|
            basename = File.basename(repo)
            match = basename.match(/\Amn-samples-(.+)\z/)
            next unless match

            suffix = match[1]
            mapping = SampleMapping.new(
              repo: basename,
              path: repo,
              configs: scan_configs(repo),
              document_classes: scan_document_classes(repo),
            )
            matched = targets.select do |target|
              classes = mapping.document_classes.map { |name| normalize_id(name) }
              classes.include?(target.id.to_s) ||
                target.id.to_s == normalize_id(suffix)
            end
            if matched.empty?
              manifest.unmapped_samples << mapping
            else
              matched.each { |target| target.samples << mapping }
            end
          end
        end
      end

      def normalize_id(value)
        value.to_s.strip.delete_prefix("metanorma-")
      end

      def scan_document_classes(dir)
        classes = []
        Dir.glob("**/*.adoc", base: dir).sort.each do |relative|
          next if relative.split("/").any? { |part| part.start_with?(".") }

          path = File.join(dir, relative)
          next unless File.file?(path)

          header = File.open(path, "rb") { |file| file.read(2048).to_s }
          header.each_line do |line|
            match = line.match(/^\s*:(?:mn-document-class|document-class):\s*([^\s#]+)/)
            next unless match

            value = match[1].strip
            classes << value unless value.empty? || classes.include?(value)
          end
        end
        classes
      end

      def scan_configs(dir)
        configs = []
        Dir.glob("**/*.{yml,yaml}", base: dir).sort.each do |relative|
          next if relative.split("/").any? { |part| part.start_with?(".") }

          path = File.join(dir, relative)
          next unless File.file?(path)

          if config_file?(path, File.basename(relative))
            configs << relative
          end
        end
        configs.uniq
      end

      def config_file?(path, basename)
        return true if CONFIG_BASENAMES.include?(basename)

        head = File.open(path, "rb") { |file| file.read(4096).to_s }
        head.include?("schema_version") &&
          %w[data_sources processes outputs].any? { |key| head.include?(key) }
      rescue SystemCallError
        false
      end
    end
  end
end

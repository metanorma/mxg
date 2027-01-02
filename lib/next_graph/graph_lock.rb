# frozen_string_literal: true

require "json"
require "psych"
require "date"
require "digest"
require "fileutils"

module NextGraph
  # The lock file — the resolved package and profile pins a build was made
  # from. The packages come from Gemfile.lock (name, version, source,
  # git revision/branch and rubygems checksum); the profiles come from the
  # rendering configuration. A build given --lock PATH verifies the lock
  # matches the resolved config/inputs and that the built artifacts
  # reproduce the lock's checksums.
  class GraphLock
    SCHEMA_VERSION = "1"

    CHECKSUM_LINE = /^\s+(\S+) \(([^)]+)\)\s+sha256=([0-9a-f]+)\s*$/.freeze

    class << self
      # the resolved packages from Gemfile.lock (or the loaded specs when
      # no lockfile is available)
      def packages(lockfile_path = default_lockfile)
        return loaded_spec_packages unless lockfile_path && File.file?(lockfile_path)

        @packages_cache ||= {}
        key = [File.expand_path(lockfile_path),
               GraphCanonical.file_sha256(lockfile_path)]
        cached = @packages_cache[key]
        return cached.map(&:dup) if cached

        entries = lockfile_packages(lockfile_path)
        @packages_cache.clear if @packages_cache.size >= 8
        @packages_cache[key] = entries.map(&:freeze).freeze
        entries.map(&:dup)
      rescue StandardError
        loaded_spec_packages
      end

      def default_lockfile
        return nil unless defined?(Bundler)

        path = Bundler.default_lockfile
        path && File.file?(path.to_s) ? path.to_s : nil
      rescue StandardError
        nil
      end

      # parse the CHECKSUMS section of Gemfile.lock: "name (version[-platform]) sha256=..."
      def lockfile_checksums(text)
        checksums = {}
        in_checksums = false
        text.each_line do |line|
          if line.start_with?("CHECKSUMS")
            in_checksums = true
            next
          end
          next unless in_checksums

          match = line.match(CHECKSUM_LINE)
          if match
            checksums["#{match[1]} (#{match[2]})"] = "sha256=#{match[3]}"
          elsif !line.start_with?(" ")
            in_checksums = false
          end
        end
        checksums
      end

      def lockfile_packages(path)
        require "bundler"
        text = File.read(path)
        parser = Bundler::LockfileParser.new(text)
        checksums = lockfile_checksums(text)
        parser.specs.sort_by { |spec| [spec.name, spec.version.to_s, spec.platform.to_s] }.map do |spec|
          package_entry(spec, checksums)
        end
      end

      def package_entry(spec, checksums)
        source = spec.source
        entry = {
          "name" => spec.name,
          "version" => spec.version.to_s,
        }
        if source.is_a?(Bundler::Source::Git)
          entry["source"] = "git"
          entry["remote"] = source.uri.to_s
          entry["branch"] = source.branch.to_s
          entry["revision"] = source.revision.to_s
        else
          entry["source"] = "rubygems"
          entry["checksum"] = checksum_for(spec, checksums)
        end
        entry["platform"] = spec.platform.to_s unless spec.platform.to_s == "ruby"
        entry.compact
      end

      def checksum_for(spec, checksums)
        keys = [
          "#{spec.name} (#{spec.version})",
          "#{spec.name} (#{spec.version}-#{spec.platform})",
        ]
        keys.each do |key|
          return checksums[key] if checksums.key?(key)
        end
        nil
      end

      def loaded_spec_packages
        Gem.loaded_specs.values.sort_by(&:name).map do |spec|
          entry = {
            "name" => spec.name,
            "version" => spec.version.to_s,
            "source" => "rubygems",
          }
          if defined?(Gem::Source::Git) && spec.source.is_a?(Gem::Source::Git)
            entry["source"] = "git"
            entry["revision"] = spec.source.revision.to_s
          end
          entry
        end
      end


      # a profile declaration from the rendering configuration with its
      # resolved file checksum (when the profile file is resolvable)
      def profile_record(profile, base_dir: nil)
        return nil unless profile

        options = profile["options"] || {}
        {
          "name" => profile["name"],
          "kind" => profile["kind"],
          "version" => profile["version"],
          "source" => profile["source"],
          "options" => options,
          "checksum" => profile_checksum(options, base_dir: base_dir),
        }.compact
      end

      def profile_checksum(options, base_dir: nil)
        path = profile_file(options, base_dir: base_dir)
        path && File.file?(path) ? GraphCanonical.file_sha256(path) : nil
      end

      def profile_file(options, base_dir: nil)
        stylesheet = options["stylesheet"].to_s
        return resolve_gem_reference(stylesheet) unless stylesheet.empty?

        file = options["file"].to_s
        return nil if file.empty?

        package = options["taste"] || options["flavor"]
        if package
          spec = gem_spec("metanorma-#{package}")
          return spec && File.join(spec.full_gem_path, file)
        end
        if base_dir
          local = File.expand_path(file, base_dir)
          return local if File.file?(local)
        end
        nil
      end

      def resolve_gem_reference(reference)
        return nil unless reference.start_with?("gem:")

        gem_name, path = reference.delete_prefix("gem:").split("/", 2)
        spec = gem_spec(gem_name.to_s)
        return nil unless spec

        File.join(spec.full_gem_path, path.to_s)
      end

      def gem_spec(name)
        Gem.loaded_specs[name] || Gem::Specification.find_by_name(name)
      rescue Gem::LoadError
        nil
      end

      # every profile pinned in a rendering configuration file
      def profile_pins(config_path)
        return [] unless config_path && File.file?(config_path)

        profile_pins_text(File.binread(config_path), config_path)
      end

      # the same profile pins from already-read bytes (source key
      # derivation reads the yaml source once for both content digest and
      # profile discovery)
      def profile_pins_text(text, config_path)
        # most yaml data sources (page inputs) declare no profiles; avoid
        # parsing every one of them just to discover an empty profile list
        return [] unless text.include?("profiles")

        utf8 = text.dup.force_encoding(Encoding::UTF_8)
        data = Psych.safe_load(utf8,
                               permitted_classes: [Date, Time], aliases: false)
        return [] unless data.is_a?(Hash)

        base_dir = File.dirname(File.expand_path(config_path))
        Array(data["profiles"]).map do |profile|
          profile_record(profile, base_dir: base_dir)
        end
      rescue Psych::Exception, SystemCallError
        []
      end

      def read(path)
        return nil unless File.file?(path)

        JSON.parse(File.read(path))
      rescue JSON::ParserError, SystemCallError
        nil
      end

      def write(path, data)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, JSON.pretty_generate(data))
        path
      end
    end
  end
end

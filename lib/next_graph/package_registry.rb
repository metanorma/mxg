# frozen_string_literal: true

require "json"
require "fileutils"

module NextGraph
  # The package registry (#50): a local filesystem package index with typed
  # publish/register entries, resolution by id/version/lifecycle, checksum
  # verification, lockfile resolution (offline builds from a lock), and
  # audit/provenance reports. A package payload lives under
  # `packages/<id>/<version>/`; the index (`registry.json`) is deterministic.
  #
  # Packages are data packages: a directory carrying `flavor.yaml`
  # (FlavorPackage, #32) and optionally the signed package envelope
  # (`mxg-package.json`, SignedPackage, #49). The registry stores the
  # directory checksum as the package checksum and, when present, the signed
  # manifest digest; verification recomputes both and can run SignedPackage
  # verification with a TrustPolicy. No network is used.
  class PackageRegistry
    SCHEMA_VERSION = "1"
    INDEX_FILE = "registry.json"
    PACKAGES_DIR = "packages"
    MANIFEST_FILE = "flavor.yaml"
    ENVELOPE_FILE = "mxg-package.json"
    CHECKSUM_ALGORITHM = "sha256"
    ID_PATTERN = /\A[A-Za-z0-9][A-Za-z0-9._-]*\z/.freeze

    # a registry operation failed (malformed index, missing package, checksum
    # mismatch, refused republish, failed signature verification)
    class Error < GraphError
      DEFAULT_CODE = "mxg:registry/error"
    end

    autoload :Version, "next_graph/package_registry/version"
    autoload :PackageRelease, "next_graph/package_registry/package_release"
    autoload :RegistryIndex, "next_graph/package_registry/registry_index"
    autoload :LockedPackage, "next_graph/package_registry/locked_package"
    autoload :PackageLock, "next_graph/package_registry/package_lock"
    autoload :ResolvedPackage, "next_graph/package_registry/resolved_package"
    autoload :Verification, "next_graph/package_registry/verification"
    autoload :FileDigest, "next_graph/package_registry/file_digest"
    autoload :PackageProvenance, "next_graph/package_registry/package_provenance"
    autoload :AuditEntry, "next_graph/package_registry/audit_entry"
    autoload :AuditReport, "next_graph/package_registry/audit_report"

    attr_reader :root

    def initialize(root)
      @root = File.expand_path(root.to_s)
    end

    def index_path
      File.join(@root, INDEX_FILE)
    end

    def packages_root
      File.join(@root, PACKAGES_DIR)
    end

    def package_dir(id, version)
      File.join(packages_root, id.to_s, version.to_s)
    end

    # --- index -------------------------------------------------------------

    def index
      @index ||= load_index
    end

    def reload_index
      @index = load_index
    end

    def load_index
      return RegistryIndex.new(schema_version: SCHEMA_VERSION, packages: []) unless File.file?(index_path)

      loaded = RegistryIndex.from_json(File.read(index_path))
      if !loaded.schema_version.to_s.empty? && loaded.schema_version.to_s != SCHEMA_VERSION
        raise Error.new(
          "unsupported registry index schema_version #{loaded.schema_version.inspect} " \
          "(this runner supports #{SCHEMA_VERSION.inspect})",
          code: "mxg:registry/schema-version",
        )
      end
      loaded
    rescue JSON::ParserError, Lutaml::Model::Error => e
      raise Error.new(
        "registry index #{index_path} is malformed: #{e.message}",
        code: "mxg:registry/index-malformed",
      )
    end

    def save_index(entries = index)
      normalized = RegistryIndex.new(
        schema_version: SCHEMA_VERSION,
        packages: entries.packages.sort { |left, right| compare_releases(left, right) },
      )
      FileUtils.mkdir_p(@root)
      File.write(index_path, self.class.pretty_json(normalized.to_json))
      @index = normalized
      index_path
    end

    def releases(id = nil)
      list = Array(index.packages)
      return list.sort { |left, right| compare_releases(left, right) } if id.nil?

      list.select { |entry| entry.id.to_s == id.to_s }
          .sort { |left, right| compare_releases(left, right) }
    end

    def package_ids
      releases.map(&:id).map(&:to_s).uniq.sort
    end

    # --- publish / register ------------------------------------------------

    # Publish a package directory into the registry. The manifest is read
    # from `flavor.yaml` (FlavorPackage) unless a manifest is supplied; id and
    # version may override the manifest values. Publishing the identical
    # payload again is idempotent; a different payload for an existing
    # version is refused (versions are immutable).
    def publish(source, manifest: nil, id: nil, version: nil, kind: nil,
                lifecycle: nil, trust_policy: nil)
      source_dir = source_directory(source)
      package_manifest = load_manifest_for_publish(source, manifest)
      package_id = (id || package_manifest&.id).to_s
      package_version = (version || package_manifest&.version).to_s
      validate_identity!(package_id, package_version)
      validate_id!(package_id)

      payload_dir = source_dir
      source_checksum = GraphCanonical.directory_sha256(payload_dir)
      existing = release(package_id, package_version)
      if existing
        return existing if existing.checksum.to_s == source_checksum

        raise Error.new(
          "version #{package_version} of package #{package_id.inspect} is already " \
          "published with checksum #{existing.checksum.inspect} (different payload)",
          code: "mxg:registry/version-exists",
        )
      end

      destination = package_dir(package_id, package_version)
      copy_payload(payload_dir, destination)
      stored_checksum = GraphCanonical.directory_sha256(destination)
      if stored_checksum != source_checksum
        raise Error.new(
          "stored package payload checksum #{stored_checksum} does not match " \
          "the source payload checksum #{source_checksum}",
          code: "mxg:registry/payload-copy-failed",
        )
      end

      envelope = read_envelope(destination, required: false)
      entry = PackageRelease.new(
        id: package_id,
        version: package_version,
        kind: (kind || package_kind(package_manifest)).to_s,
        name: package_manifest&.name,
        lifecycle: (lifecycle || package_manifest&.lifecycle || "active").to_s,
        capabilities: Array(package_manifest&.capabilities).map(&:to_s),
        checksum_algorithm: CHECKSUM_ALGORITHM,
        checksum: stored_checksum,
        manifest_checksum: envelope&.manifest&.digest,
        signed: !envelope.nil?,
        path: relative_package_path(package_id, package_version),
      )
      verify_signature!(entry, destination, trust_policy) if trust_policy

      upsert(entry)
      entry
    end

    # Register a prebuilt package entry: the entry names the identity (and
    # optionally the checksum); the payload directory is copied into the
    # registry store and its checksum/manifest facts are verified and filled.
    def register(entry, payload_dir:, trust_policy: nil)
      package_id = entry.id.to_s
      package_version = entry.version.to_s
      validate_identity!(package_id, package_version)
      validate_id!(package_id)
      source_dir = File.expand_path(payload_dir.to_s)
      unless File.directory?(source_dir)
        raise Error.new("payload directory #{source_dir} does not exist",
                        code: "mxg:registry/payload-missing")
      end

      actual_checksum = GraphCanonical.directory_sha256(source_dir)
      declared = entry.checksum.to_s
      if !declared.empty? && declared != actual_checksum
        raise Error.new(
          "entry checksum #{declared.inspect} does not match payload checksum #{actual_checksum}",
          code: "mxg:registry/checksum-mismatch",
        )
      end

      existing = release(package_id, package_version)
      if existing
        return existing if existing.checksum.to_s == actual_checksum

        raise Error.new(
          "version #{package_version} of package #{package_id.inspect} is already " \
          "published with checksum #{existing.checksum.inspect} (different payload)",
          code: "mxg:registry/version-exists",
        )
      end

      destination = package_dir(package_id, package_version)
      copy_payload(source_dir, destination)
      stored_checksum = GraphCanonical.directory_sha256(destination)
      unless stored_checksum == actual_checksum
        raise Error.new(
          "stored package payload checksum #{stored_checksum} does not match " \
          "payload checksum #{actual_checksum}",
          code: "mxg:registry/payload-copy-failed",
        )
      end

      envelope = read_envelope(destination, required: false)
      lifecycle = entry.lifecycle.to_s.empty? ? "active" : entry.lifecycle.to_s
      manifest_checksum = entry.manifest_checksum.to_s.empty? ?
        envelope&.manifest&.digest : entry.manifest_checksum.to_s
      normalized = PackageRelease.new(
        id: package_id,
        version: package_version,
        kind: entry.kind.to_s.empty? ? "data" : entry.kind.to_s,
        name: entry.name,
        lifecycle: lifecycle,
        capabilities: Array(entry.capabilities).map(&:to_s),
        checksum_algorithm: CHECKSUM_ALGORITHM,
        checksum: stored_checksum,
        manifest_checksum: manifest_checksum,
        signed: envelope.nil? ? entry.signed == true : true,
        path: relative_package_path(package_id, package_version),
      )
      verify_signature!(normalized, destination, trust_policy) if trust_policy

      upsert(normalized)
      normalized
    end

    # --- resolve -----------------------------------------------------------

    # Resolve a package by id and version/constraint. With no version (or
    # "latest"/"*"), the highest stable non-deprecated version wins; a
    # prerelease is only selected when include_prerelease is true (or the
    # requested exact version is itself a prerelease); a deprecated version
    # is skipped unless allow_deprecated is true (or pinned exactly).
    def resolve(id, version: nil, include_prerelease: false,
                allow_deprecated: false)
      release = resolve_release(id, version: version,
                                    include_prerelease: include_prerelease,
                                    allow_deprecated: allow_deprecated)
      root_dir = package_dir(release.id, release.version)
      ResolvedPackage.new(
        entry: release,
        root: root_dir,
        manifest: load_stored_manifest(root_dir),
      )
    end

    def resolve_release(id, version: nil, include_prerelease: false,
                        allow_deprecated: false)
      candidates = releases(id)
      if candidates.empty?
        raise Error.new("package #{id.to_s.inspect} is not in the registry",
                        code: "mxg:registry/not-found")
      end

      requested = version.to_s.strip
      if requested.empty? || requested == "latest" || requested == "*"
        filtered = filter_candidates(candidates, include_prerelease: include_prerelease,
                                                 allow_deprecated: allow_deprecated)
        if filtered.empty?
          raise Error.new(
            "package #{id.to_s.inspect} has no eligible version " \
            "(#{candidates.size} published; prerelease/deprecated versions excluded)",
            code: "mxg:registry/no-matching-version",
          )
        end
        return highest_version(filtered)
      end

      exact = candidates.find { |entry| entry.version.to_s == requested }
      return exact if exact

      if Version.parse(requested).nil? && constraint_operator(requested).nil?
        raise Error.new(
          "package #{id.to_s.inspect} has no version #{requested.inspect}",
          code: "mxg:registry/not-found",
        )
      end

      filtered = filter_candidates(candidates, include_prerelease: include_prerelease,
                                               allow_deprecated: allow_deprecated)
      matching = filtered.select do |entry|
        Version.satisfies?(entry.version.to_s, requested)
      end
      if matching.empty?
        raise Error.new(
          "package #{id.to_s.inspect} has no version matching #{requested.inspect}",
          code: "mxg:registry/no-matching-version",
        )
      end
      highest_version(matching)
    end

    # --- verify ------------------------------------------------------------

    def verify(id, version: nil, trust_policy: nil)
      release = if id.is_a?(PackageRelease)
                  id
                else
                  resolve_release(id, version: version)
                end
      verify_release(release, trust_policy: trust_policy)
    end

    def verify_release(entry, trust_policy: nil)
      root_dir = package_dir(entry.id, entry.version)
      diagnostics = []
      actual_checksum = if File.directory?(root_dir)
                          GraphCanonical.directory_sha256(root_dir)
                        end
      if actual_checksum.nil?
        diagnostics << diagnostic(
          "package directory #{relative_package_path(entry.id, entry.version)} is missing",
          code: "mxg:registry/payload-missing",
        )
      elsif actual_checksum != entry.checksum.to_s
        diagnostics << diagnostic(
          "package #{entry.id}@#{entry.version} checksum #{actual_checksum} does not " \
          "match the registry checksum #{entry.checksum.inspect}",
          code: "mxg:registry/checksum-mismatch",
          remediation: "the package payload was modified after publishing",
        )
      end

      envelope = nil
      if File.directory?(root_dir)
        envelope = read_envelope(root_dir, required: false, diagnostics: diagnostics)
        if envelope
          if entry.manifest_checksum.to_s.empty?
            diagnostics << diagnostic(
              "package #{entry.id}@#{entry.version} carries a signed manifest but the registry " \
              "entry has no manifest checksum",
              code: "mxg:registry/manifest-checksum-missing",
            )
          elsif envelope.manifest.digest != entry.manifest_checksum.to_s
            diagnostics << diagnostic(
              "package #{entry.id}@#{entry.version} manifest digest " \
              "#{envelope.manifest.digest} does not match the registry manifest checksum " \
              "#{entry.manifest_checksum}",
              code: "mxg:registry/manifest-mismatch",
            )
          end
        elsif entry.signed == true || !entry.manifest_checksum.to_s.empty?
          diagnostics << diagnostic(
            "package #{entry.id}@#{entry.version} is registered as signed but has no " \
            "#{ENVELOPE_FILE} envelope",
            code: "mxg:registry/envelope-missing",
          )
        end
      end

      signature_verification = nil
      if trust_policy && File.directory?(root_dir)
        signature_verification = SignedPackage.verify(root_dir, trust_policy: trust_policy)
        diagnostics.concat(signature_verification.diagnostics)
      end

      Verification.new(
        entry: entry,
        root: root_dir,
        expected_checksum: entry.checksum,
        actual_checksum: actual_checksum,
        diagnostics: diagnostics,
        signature_verification: signature_verification,
      )
    end

    # --- lock --------------------------------------------------------------

    # Resolve one package and pin it in a LockedPackage (after verifying the
    # stored payload checksum).
    def lock_entry(id, version: nil, include_prerelease: false,
                   allow_deprecated: false, trust_policy: nil)
      release = resolve_release(id, version: version,
                                    include_prerelease: include_prerelease,
                                    allow_deprecated: allow_deprecated)
      verification = verify_release(release, trust_policy: trust_policy)
      unless verification.valid?
        failure = Error.new(
          "package #{release.id}@#{release.version} failed verification: " \
          "#{verification.errors.map(&:message).join('; ')}",
          code: verification.errors.first&.code || Error.default_code,
        )
        failure.diagnostics = verification.errors
        raise failure
      end
      LockedPackage.new(
        id: release.id,
        version: release.version,
        kind: release.kind,
        lifecycle: release.lifecycle,
        checksum_algorithm: release.checksum_algorithm,
        checksum: release.checksum,
        manifest_checksum: release.manifest_checksum,
        signed: release.signed,
        path: release.path,
      )
    end

    # Build and write a lockfile: the resolved pin of every package id (or
    # the requested id → constraint map). Every locked package is verified
    # before the lock is written.
    def write_lock(path, ids: nil, constraints: {}, include_prerelease: false,
                   allow_deprecated: false, trust_policy: nil)
      requested = if ids.nil?
                    package_ids.map { |id| [id, constraints[id]] }
                  else
                    Array(ids).map { |id| [id.to_s, constraints[id.to_s]] }
                  end
      locked = requested.map do |id, constraint|
        lock_entry(id, version: constraint,
                       include_prerelease: include_prerelease,
                       allow_deprecated: allow_deprecated,
                       trust_policy: trust_policy)
      end
      lock = PackageLock.new(
        schema_version: SCHEMA_VERSION,
        packages: locked.sort_by { |item| [item.id.to_s, item.version.to_s] },
      )
      FileUtils.mkdir_p(File.dirname(File.expand_path(path)))
      File.write(path, self.class.pretty_json(lock.to_json))
      lock
    end

    def read_lock(path)
      PackageLock.from_json(File.read(path))
    rescue JSON::ParserError, Lutaml::Model::Error => e
      raise Error.new("lockfile #{path} is malformed: #{e.message}",
                      code: "mxg:registry/lock-malformed")
    end

    # Offline resolution from a lock: every locked package is read from the
    # local store by its locked path and checksum; the registry index is not
    # consulted. With verify: true a checksum change fails the build.
    def resolve_lock(lock, verify: true, trust_policy: nil)
      lock = read_lock(lock) if lock.is_a?(String)
      resolved = []
      failures = []
      lock.packages.each do |locked|
        root_dir = locked_root(locked)
        diagnostics = lock_diagnostics(locked, root_dir, verify: verify,
                                                       trust_policy: trust_policy)
        if verify && diagnostics.any?(&:error?)
          failures.concat(diagnostics)
          next
        end
        entry = PackageRelease.new(
          id: locked.id,
          version: locked.version,
          kind: locked.kind,
          lifecycle: locked.lifecycle,
          checksum_algorithm: locked.checksum_algorithm.to_s.empty? ? CHECKSUM_ALGORITHM : locked.checksum_algorithm,
          checksum: locked.checksum,
          manifest_checksum: locked.manifest_checksum,
          signed: locked.signed == true,
          path: locked.path,
        )
        resolved << ResolvedPackage.new(
          entry: entry,
          root: root_dir,
          manifest: load_stored_manifest(root_dir),
        )
      end
      unless failures.empty?
        failure = Error.new(
          "lockfile verification failed: #{failures.map(&:message).join('; ')}",
          code: failures.first&.code || Error.default_code,
        )
        failure.diagnostics = failures
        raise failure
      end
      resolved
    end

    # --- audit / provenance -------------------------------------------------

    def audit(trust_policy: nil)
      entries = releases.map do |release|
        verification = verify_release(release, trust_policy: trust_policy)
        signature_valid = if trust_policy.nil?
                            nil
                          else
                            verification.signature_verification&.valid? == true
                          end
        AuditEntry.new(
          id: release.id,
          version: release.version,
          kind: release.kind,
          lifecycle: release.lifecycle,
          prerelease: release.prerelease?,
          deprecated: release.deprecated?,
          checksum: release.checksum,
          verified: verification.valid?,
          signed: release.signed == true,
          signature_verified: signature_valid,
          issues: verification.diagnostics.map(&:code).uniq.sort,
        )
      end
      AuditReport.new(schema_version: SCHEMA_VERSION, packages: entries)
    end

    def provenance(id, version: nil)
      resolved = resolve(id, version: version)
      release = resolved.entry
      root_dir = resolved.root
      manifest = resolved.manifest
      manifest_provenance = manifest&.provenance
      verification = verify_release(release)
      files = if File.directory?(root_dir)
                GraphCanonical.directory_files(root_dir).map do |relative|
                  path = File.join(root_dir, relative)
                  FileDigest.new(
                    path: relative,
                    bytes: File.size(path),
                    sha256: GraphCanonical.file_sha256(path),
                  )
                end
              else
                []
              end
      PackageProvenance.new(
        id: release.id,
        version: release.version,
        kind: release.kind,
        lifecycle: release.lifecycle,
        checksum: release.checksum,
        manifest_checksum: release.manifest_checksum,
        signed: release.signed == true,
        verified: verification.valid?,
        package_path: release.path,
        source: manifest_provenance&.source,
        source_gem: manifest_provenance&.gem,
        source_version: manifest_provenance&.version,
        source_repository: manifest_provenance&.repository,
        source_revision: manifest_provenance&.revision,
        source_path: manifest_provenance&.path,
        files: files,
      )
    end

    # a release entry by id and exact version
    def release(id, version)
      releases(id).find { |entry| entry.version.to_s == version.to_s }
    end

    class << self
      # deterministic JSON for registry documents (framework serialization,
      # pretty printed)
      def pretty_json(json)
        "#{JSON.pretty_generate(JSON.parse(json))}\n"
      end

      # a typed registry diagnostic
      def diagnostic(message, code:, severity: GraphDiagnostic::ERROR,
                     remediation: nil, params: nil)
        GraphDiagnostic.new(
          severity: severity, message: message, code: code,
          channel: "registry", remediation: remediation, params: params,
        )
      end
    end

    private

    def diagnostic(message, code:, remediation: nil, params: nil)
      self.class.diagnostic(message, code: code, remediation: remediation,
                                            params: params)
    end

    def source_directory(source)
      expanded = File.expand_path(source.to_s)
      if File.file?(expanded)
        if File.basename(expanded) == MANIFEST_FILE
          return File.dirname(expanded)
        end
        raise Error.new("package source must be a directory or #{MANIFEST_FILE}: #{expanded}",
                        code: "mxg:registry/invalid-source")
      end
      unless File.directory?(expanded)
        raise Error.new("package source directory #{expanded} does not exist",
                        code: "mxg:registry/invalid-source")
      end
      expanded
    end

    def load_manifest_for_publish(source, manifest)
      return manifest unless manifest.nil?

      resolved = source_directory(source)
      path = File.join(resolved, MANIFEST_FILE)
      return nil unless File.file?(path)

      FlavorPackage.load(resolved)
    rescue FlavorPackageError => e
      raise Error.new("invalid package manifest: #{e.message}",
                      code: "mxg:registry/invalid-manifest")
    end

    def package_kind(manifest)
      return "data" if manifest.nil?

      "flavor"
    end

    def validate_identity!(id, version)
      if id.to_s.strip.empty? || version.to_s.strip.empty?
        raise Error.new(
          "package identity requires id and version (got id=#{id.inspect}, version=#{version.inspect})",
          code: "mxg:registry/missing-identity",
        )
      end
      if version.to_s.include?("/") || version.to_s.include?("\\") ||
          version.to_s == "." || version.to_s == ".."
        raise Error.new("invalid package version #{version.inspect}",
                        code: "mxg:registry/invalid-version")
      end
    end

    def validate_id!(id)
      return if ID_PATTERN.match?(id.to_s)

      raise Error.new(
        "invalid package id #{id.inspect} (must match #{ID_PATTERN.source})",
        code: "mxg:registry/invalid-id",
      )
    end

    def relative_package_path(id, version)
      "#{PACKAGES_DIR}/#{id}/#{version}"
    end

    def copy_payload(source_dir, destination)
      graph_files = GraphCanonical.directory_files(source_dir)
      graph_files.each do |relative|
        source_path = File.join(source_dir, relative)
        destination_path = File.join(destination, relative)
        FileUtils.mkdir_p(File.dirname(destination_path))
        FileUtils.cp(source_path, destination_path)
      end
      destination
    end

    def upsert(entry)
      remaining = Array(index.packages).reject do |item|
        item.id.to_s == entry.id.to_s && item.version.to_s == entry.version.to_s
      end
      updated = RegistryIndex.new(
        schema_version: SCHEMA_VERSION,
        packages: remaining + [entry],
      )
      save_index(updated)
    end

    def read_envelope(root_dir, required: false, diagnostics: nil)
      path = File.join(root_dir, ENVELOPE_FILE)
      unless File.file?(path)
        if required
          raise Error.new("package envelope #{ENVELOPE_FILE} is missing in #{root_dir}",
                          code: "mxg:registry/envelope-missing")
        end
        return nil
      end
      SignedPackage::Envelope.from_json(File.read(path))
    rescue JSON::ParserError, Lutaml::Model::Error => e
      if diagnostics
        diagnostics << diagnostic(
          "package envelope #{ENVELOPE_FILE} is malformed: #{e.message}",
          code: "mxg:registry/envelope-malformed",
        )
        return nil
      end
      raise Error.new("package envelope #{ENVELOPE_FILE} is malformed: #{e.message}",
                      code: "mxg:registry/envelope-malformed")
    end

    def verify_signature!(entry, destination, trust_policy)
      verification = SignedPackage.verify(destination, trust_policy: trust_policy)
      return if verification.valid?

      failure = Error.new(
        "package #{entry.id}@#{entry.version} failed signature verification: " \
        "#{verification.errors.map(&:message).join('; ')}",
        code: verification.errors.first&.code || Error.default_code,
      )
      failure.diagnostics = verification.errors
      raise failure
    end

    def filter_candidates(candidates, include_prerelease:, allow_deprecated:)
      candidates.select do |entry|
        next false if !include_prerelease && entry.prerelease?
        next false if !allow_deprecated && entry.deprecated?

        true
      end
    end

    def highest_version(candidates)
      candidates.max { |left, right| Version.compare(left.version.to_s, right.version.to_s) }
    end

    def constraint_operator(text)
      match = text.match(/\A(\^|~|>=|<=|>|<|=)/)
      match ? match[1] : nil
    end

    def compare_releases(left, right)
      id_cmp = left.id.to_s <=> right.id.to_s
      return id_cmp unless id_cmp.zero?

      version_cmp = Version.compare(left.version.to_s, right.version.to_s)
      return version_cmp unless version_cmp.zero?

      left.version.to_s <=> right.version.to_s
    end

    def load_stored_manifest(root_dir)
      path = File.join(root_dir, MANIFEST_FILE)
      return nil unless File.file?(path)

      FlavorPackage.load(root_dir, validate: false)
    rescue FlavorPackageError
      nil
    end

    def locked_root(locked)
      relative = locked.path.to_s
      if relative.empty?
        relative = relative_package_path(locked.id, locked.version)
      end
      unless safe_relative_path?(relative)
        raise Error.new("locked package path #{relative.inspect} is not a safe relative path",
                        code: "mxg:registry/invalid-lock-path")
      end
      File.expand_path(relative, @root)
    end

    def lock_diagnostics(locked, root_dir, verify:, trust_policy:)
      diagnostics = []
      unless File.directory?(root_dir)
        diagnostics << diagnostic(
          "locked package #{locked.id}@#{locked.version} payload is missing at #{locked.path}",
          code: "mxg:registry/payload-missing",
        )
        return diagnostics
      end
      return diagnostics unless verify

      actual = GraphCanonical.directory_sha256(root_dir)
      if actual != locked.checksum.to_s
        diagnostics << diagnostic(
          "locked package #{locked.id}@#{locked.version} checksum #{actual} does not " \
          "match the lock checksum #{locked.checksum.inspect}",
          code: "mxg:registry/checksum-mismatch",
          remediation: "re-resolve the lock or restore the locked package payload",
        )
      end
      envelope = read_envelope(root_dir, required: false, diagnostics: diagnostics)
      if locked.manifest_checksum.to_s.empty?
        if envelope && locked.signed == true
          diagnostics << diagnostic(
            "locked package #{locked.id}@#{locked.version} has a signed manifest but no " \
            "locked manifest checksum",
            code: "mxg:registry/manifest-checksum-missing",
          )
        end
      elsif envelope.nil?
        diagnostics << diagnostic(
          "locked package #{locked.id}@#{locked.version} is missing its #{ENVELOPE_FILE} envelope",
          code: "mxg:registry/envelope-missing",
        )
      elsif envelope.manifest.digest != locked.manifest_checksum.to_s
        diagnostics << diagnostic(
          "locked package #{locked.id}@#{locked.version} manifest digest " \
          "#{envelope.manifest.digest} does not match the lock manifest checksum " \
          "#{locked.manifest_checksum}",
          code: "mxg:registry/manifest-mismatch",
        )
      end
      if trust_policy
        verification = SignedPackage.verify(root_dir, trust_policy: trust_policy)
        diagnostics.concat(verification.diagnostics)
      end
      diagnostics
    end

    def safe_relative_path?(path)
      return false if path.empty? || path.start_with?("/")

      path.split("/").none? { |part| part.empty? || part == "." || part == ".." }
    end
  end
end

# frozen_string_literal: true

require "thor"
require "json"

module NextGraph
  # `mxg registry ...` (#50): local filesystem package registry commands —
  # publish, resolve, verify, lock and audit. Each command operates on the
  # local registry root (`--root DIR`, default `./mxg-registry` or
  # `MXG_REGISTRY_ROOT`) and prints a text summary or, with `--json`, the
  # machine-readable report. No network is used.
  class RegistryCommand < Thor
    namespace "registry"

    def self.exit_on_failure?
      true
    end

    desc "publish SOURCE",
         "Publish a package directory (carrying flavor.yaml) into the local registry"
    option :root, type: :string,
                  desc: "registry root directory (default: ./mxg-registry or MXG_REGISTRY_ROOT)"
    option :id, type: :string, desc: "package id (default: the manifest id)"
    option :version, type: :string,
                     desc: "package version (default: the manifest version)"
    option :kind, type: :string, desc: "package kind (default: flavor/data)"
    option :lifecycle, type: :string, desc: "package lifecycle"
    option :trust_policy, type: :string,
                          desc: "signed package trust policy file (YAML)"
    option :json, type: :boolean, desc: "output a JSON report"
    def publish(source)
      entry = registry.publish(
        File.expand_path(source),
        id: options[:id],
        version: options[:version],
        kind: options[:kind],
        lifecycle: options[:lifecycle],
        trust_policy: trust_policy,
      )
      emit_json(entry.report) do
        puts "published #{entry.id}@#{entry.version} (#{entry.checksum})"
      end
    end

    desc "resolve ID",
         "Resolve a package by id and version or constraint in the local registry"
    option :root, type: :string,
                  desc: "registry root directory (default: ./mxg-registry or MXG_REGISTRY_ROOT)"
    option :version, type: :string,
                     desc: "version or constraint (exact, latest, ^, ~, >=, <=, >, <, =)"
    option :include_prerelease, type: :boolean,
                                desc: "allow prerelease versions"
    option :allow_deprecated, type: :boolean,
                              desc: "allow deprecated or archived versions"
    option :json, type: :boolean, desc: "output a JSON report"
    def resolve(id)
      resolved = registry.resolve(
        id,
        version: options[:version],
        include_prerelease: options[:include_prerelease] == true,
        allow_deprecated: options[:allow_deprecated] == true,
      )
      emit_json(resolved.report) do
        puts "resolved #{resolved.id}@#{resolved.version} -> #{resolved.root}"
      end
    end

    desc "verify ID [VERSION]",
         "Verify a published package's checksum, manifest digest and signature"
    option :root, type: :string,
                  desc: "registry root directory (default: ./mxg-registry or MXG_REGISTRY_ROOT)"
    option :trust_policy, type: :string,
                          desc: "signed package trust policy file (YAML)"
    option :json, type: :boolean, desc: "output a JSON report"
    def verify(id, version = nil)
      verification = registry.verify(
        id,
        version: version,
        trust_policy: trust_policy,
      )
      emit_json(verification.report) do
        puts "#{verification.id}@#{verification.version}: " \
             "#{verification.valid? ? 'ok' : 'failed'}"
        verification.diagnostics.each do |diagnostic|
          puts "  #{diagnostic.code}: #{diagnostic.message}"
        end
      end
      return if verification.valid?

      raise_failure(
        "package #{verification.id}@#{verification.version} failed verification: " \
        "#{verification.errors.map(&:message).join('; ')}",
        verification.errors,
      )
    end

    desc "lock [IDS...]",
         "Write a lockfile pinning the resolved package versions (verified)"
    option :root, type: :string,
                  desc: "registry root directory (default: ./mxg-registry or MXG_REGISTRY_ROOT)"
    option :output, type: :string, required: true,
                    desc: "lockfile path to write"
    option :constraint, type: :array,
                        desc: "ID=CONSTRAINT binding (repeatable)"
    option :include_prerelease, type: :boolean,
                                desc: "allow prerelease versions"
    option :allow_deprecated, type: :boolean,
                              desc: "allow deprecated or archived versions"
    option :trust_policy, type: :string,
                          desc: "signed package trust policy file (YAML)"
    option :json, type: :boolean, desc: "output a JSON report"
    def lock(*ids)
      constraint_map = parse_constraints(options[:constraint])
      path = File.expand_path(options[:output])
      lock = registry.write_lock(
        path,
        ids: ids.empty? ? nil : ids,
        constraints: constraint_map,
        include_prerelease: options[:include_prerelease] == true,
        allow_deprecated: options[:allow_deprecated] == true,
        trust_policy: trust_policy,
      )
      emit_json(lock.report) do
        puts "wrote lock #{path} (#{lock.ids.join(', ')})"
      end
    end

    desc "audit",
         "Audit every published package (checksum, signature, lifecycle)"
    option :root, type: :string,
                  desc: "registry root directory (default: ./mxg-registry or MXG_REGISTRY_ROOT)"
    option :trust_policy, type: :string,
                          desc: "signed package trust policy file (YAML)"
    option :json, type: :boolean, desc: "output a JSON report"
    def audit
      report = registry.audit(trust_policy: trust_policy)
      emit_json(report.report) do
        report.packages.each do |entry|
          puts "#{entry.id}@#{entry.version}: " \
               "#{entry.verified? ? 'ok' : 'failed'} (#{entry.lifecycle})"
          entry.issues.each { |issue| puts "  #{issue}" }
        end
        summary = report.summary
        puts "audit: #{summary['verified']}/#{summary['total']} verified, " \
             "#{summary['failed']} failed, #{summary['signed']} signed"
      end
      return if report.verified?

      errors = report.failures.flat_map(&:issues)
      raise_failure(
        "audit found #{report.failures.size} failing package(s)",
        errors.map do |code|
          GraphDiagnostic.error("package audit failed", code: code)
        end,
      )
    end

    no_commands do
      def registry
        PackageRegistry.new(registry_root)
      end

      def registry_root
        value = options[:root].to_s.strip
        value = ENV["MXG_REGISTRY_ROOT"].to_s.strip if value.empty?
        value = "./mxg-registry" if value.empty?
        File.expand_path(value)
      end

      def trust_policy
        path = options[:trust_policy].to_s.strip
        return nil if path.empty?

        SignedPackage::TrustPolicy.load_file(File.expand_path(path))
      end

      def emit_json(report)
        if options[:json]
          puts JSON.pretty_generate(report)
        else
          yield
        end
      end

      def parse_constraints(values)
        Array(values).each_with_object({}) do |pair, constraints|
          id, constraint = pair.to_s.split("=", 2)
          if id.to_s.strip.empty? || constraint.nil?
            raise GraphConfigError,
                  "lock constraint must be ID=CONSTRAINT, got #{pair.inspect}"
          end
          constraints[id.strip] = constraint
        end
      end

      def raise_failure(message, diagnostics)
        error = PackageRegistry::Error.new(
          message,
          code: diagnostics.first&.code || PackageRegistry::Error::DEFAULT_CODE,
        )
        error.diagnostics = diagnostics
        raise error
      end
    end
  end
end

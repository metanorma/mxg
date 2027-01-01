# frozen_string_literal: true

require "thor"
require "json"

module NextGraph
  # `mxg standard ...` (#52): publish, update, resolve, list, diff, query,
  # evaluate and validate living-standard graph editions in a local package
  # registry. Packages are signed with a trust-policy key and verified
  # offline; the graph, its optional definition/kit, the change set with
  # impact and the publication manifest travel inside the signed package.
  #
  #   mxg standard publish GRAPH --id ID --version V --registry DIR
  #       --trust-policy FILE [--signing-key ID] [--name NAME]
  #       [--definition FILE] [--kit FILE] [--published-at TIME] [--json]
  #   mxg standard update GRAPH --id ID --version V --registry DIR
  #       --trust-policy FILE [--signing-key ID] [--name NAME]
  #       [--definition FILE] [--kit FILE] [--published-at TIME] [--json]
  #   mxg standard resolve ID --registry DIR --trust-policy FILE
  #       [--version V] [--include-prerelease] [--allow-deprecated] [--json]
  #   mxg standard versions ID --registry DIR [--json]
  #   mxg standard diff ID --registry DIR --trust-policy FILE
  #       --from V1 --to V2 [--json]
  #   mxg standard query ID --registry DIR --trust-policy FILE [--version V]
  #       --query FILE [--json]
  #   mxg standard evaluate ID --registry DIR --trust-policy FILE
  #       [--version V] [--definition FILE] [--param NAME=VALUE]...
  #       [--profile NAME]... [--profiles FILE] [--json]
  #   mxg standard validate ID --registry DIR --trust-policy FILE
  #       [--version V] [--kit FILE] [--evidence FILE] [--json]
  class StandardCommand < Thor
    namespace "standard"

    def self.exit_on_failure?
      true
    end

    def self.publish_options
      option :id, type: :string, required: true,
                  desc: "living standard id (package id)"
      option :version, type: :string, required: true,
                       desc: "edition version (published immutably)"
      option :registry, type: :string, required: true,
                        desc: "local package registry root"
      option :trust_policy, type: :string, required: true,
                            desc: "trust policy YAML (signs and verifies)"
      option :signing_key, type: :string,
                           desc: "signing key id from the trust policy (default: first usable HMAC key)"
      option :name, type: :string, desc: "standard display name"
      option :definition, type: :string,
                          desc: "projection definition YAML bundled in the package"
      option :kit, type: :string,
                   desc: "conformance kit YAML bundled in the package"
      option :lifecycle, type: :string, default: "active",
                         desc: "package lifecycle (default: active)"
      option :published_at, type: :string,
                            desc: "publication timestamp (ISO 8601; default: now)"
      option :json, type: :boolean, desc: "output a JSON report"
    end

    desc "publish GRAPH",
         "Publish a graph snapshot as a signed, versioned living-standard package"
    publish_options
    def publish(graph)
      publication = LivingStandard.publish(
        snapshot: load_graph(graph),
        id: options[:id], version: options[:version],
        signer: signer_for(trust_policy!),
        trust_policy: trust_policy!,
        registry: registry, name: options[:name],
        published_at: options[:published_at],
        definition: load_definition(options[:definition]),
        kit: load_kit(options[:kit]),
        lifecycle: options[:lifecycle],
      )
      emit_publication(publication, "published")
    end

    desc "update GRAPH",
         "Publish a new edition of an existing living standard with change impact"
    publish_options
    def update(graph)
      publication = LivingStandard.update(
        snapshot: load_graph(graph),
        id: options[:id], version: options[:version],
        signer: signer_for(trust_policy!),
        trust_policy: trust_policy!,
        registry: registry, name: options[:name],
        published_at: options[:published_at],
        definition: load_definition(options[:definition]),
        kit: load_kit(options[:kit]),
        lifecycle: options[:lifecycle],
      )
      emit_publication(publication, "updated")
    end

    desc "resolve ID",
         "Resolve, verify and load a published living-standard edition"
    option :registry, type: :string, required: true,
                      desc: "local package registry root"
    option :trust_policy, type: :string, required: true,
                          desc: "trust policy YAML"
    option :version, type: :string,
                     desc: "version or constraint (default: latest stable)"
    option :include_prerelease, type: :boolean,
                                desc: "allow prerelease versions"
    option :allow_deprecated, type: :boolean,
                              desc: "allow deprecated or archived versions"
    option :json, type: :boolean, desc: "output a JSON report"
    def resolve(id)
      publication = LivingStandard.resolve(
        registry: registry, id: id, version: options[:version],
        trust_policy: trust_policy!,
        include_prerelease: options[:include_prerelease] == true,
        allow_deprecated: options[:allow_deprecated] == true,
      )
      emit_publication(publication, "resolved")
    end

    desc "versions ID", "List the published editions of a living standard"
    option :registry, type: :string, required: true,
                      desc: "local package registry root"
    option :json, type: :boolean, desc: "output a JSON report"
    def versions(id)
      rows = LivingStandard.versions(registry: registry, id: id)
      report = { "id" => id, "versions" => rows }
      emit_json(report) do
        puts "standard #{id}: #{rows.size} edition(s)"
        rows.each do |row|
          previous = row["previous_version"] ?
            " previous=#{row['previous_version']}" : ""
          puts "  #{row['version']} #{row['lifecycle']} " \
               "signed=#{row['signed']}#{previous}"
        end
      end
    end

    desc "diff ID", "Compare two published editions into a change set with impact"
    option :registry, type: :string, required: true,
                      desc: "local package registry root"
    option :trust_policy, type: :string, required: true,
                          desc: "trust policy YAML"
    option :from, type: :string, required: true, desc: "earlier version"
    option :to, type: :string, required: true, desc: "later version"
    option :json, type: :boolean, desc: "output a JSON report"
    def diff(id)
      changes = LivingStandard.diff(
        registry: registry, id: id, from: options[:from], to: options[:to],
        trust_policy: trust_policy!,
      )
      emit_changes(changes)
    end

    desc "query ID", "Run a typed projection query over a published edition"
    option :registry, type: :string, required: true,
                      desc: "local package registry root"
    option :trust_policy, type: :string, required: true,
                          desc: "trust policy YAML"
    option :version, type: :string,
                     desc: "version or constraint (default: latest stable)"
    option :query, type: :string, required: true,
                   desc: "typed projection query file (YAML or JSON)"
    option :json, type: :boolean, desc: "output a JSON report"
    def query(id)
      publication = resolve_publication(id)
      typed_query = Agent::Loader.load_query(File.expand_path(options[:query]))
      response = LivingStandard.query(publication, typed_query)
      emit_agent_response(response, "query") do
        "query: status=#{response.status} nodes=#{Array(response.nodes).size}"
      end
    end

    desc "evaluate ID",
         "Evaluate a projection definition over a published edition"
    option :registry, type: :string, required: true,
                      desc: "local package registry root"
    option :trust_policy, type: :string, required: true,
                          desc: "trust policy YAML"
    option :version, type: :string,
                     desc: "version or constraint (default: latest stable)"
    option :definition, type: :string,
                        desc: "projection definition file (default: the packaged definition)"
    option :param, type: :string, repeatable: true,
                   desc: "projection parameter NAME=VALUE (repeatable)"
    option :profile, type: :string, repeatable: true,
                     desc: "profile name to include (repeatable)"
    option :profiles, type: :string,
                      desc: "profiles mapping file (YAML or JSON)"
    option :json, type: :boolean, desc: "output a JSON report"
    def evaluate(id)
      publication = resolve_publication(id)
      definition = options[:definition].to_s.strip.empty? ?
        nil : load_definition(options[:definition])
      profiles = Agent::Loader.load_profiles(
        names: Array(options[:profile]),
        path: options[:profiles].to_s.strip.empty? ? nil : File.expand_path(options[:profiles]),
      )
      response = LivingStandard.evaluate(
        publication, definition: definition,
        parameters: parse_params(options[:param]), profiles: profiles,
      )
      emit_agent_response(response, "evaluate") do
        summary = response.output_model
        "evaluate: status=#{response.status} " \
          "emissions=#{summary ? Array(summary.emissions).size : 0}"
      end
    end

    desc "validate ID",
         "Run a conformance kit over a published edition's graph"
    option :registry, type: :string, required: true,
                      desc: "local package registry root"
    option :trust_policy, type: :string, required: true,
                          desc: "trust policy YAML"
    option :version, type: :string,
                     desc: "version or constraint (default: latest stable)"
    option :kit, type: :string,
                 desc: "conformance kit file (default: the packaged kit)"
    option :evidence, type: :string,
                      desc: "conformance evidence file (YAML or JSON)"
    option :json, type: :boolean, desc: "output a JSON report"
    def validate(id)
      publication = resolve_publication(id)
      kit = options[:kit].to_s.strip.empty? ? nil : load_kit(options[:kit])
      evidence = load_evidence(options[:evidence])
      run = LivingStandard.validate(publication, kit: kit, evidence: evidence)
      report = run.to_report
      emit_json(report) do
        puts "validate: #{run.status} (kit #{run.kit_id}, " \
             "#{Array(run.statuses).size} requirement(s))"
        Array(run.statuses).each do |status|
          puts "  #{status.requirement.id}: #{status.status}"
          Array(status.tests).each do |test|
            puts "    #{test.test.id}: #{test.outcome}"
          end
        end
      end
      return if run.conformant?

      raise LivingStandard::Error.new(
        "living standard #{id} edition #{publication.version} is #{run.status}: " \
        "#{Array(run.statuses).map { |status| "#{status.requirement.id}=#{status.status}" }.join(', ')}",
        code: "mxg:standard/nonconformant",
      ).tap { |error| error.diagnostics = Array(run.diagnostics) }
    end

    no_commands do
      def registry
        PackageRegistry.new(File.expand_path(options[:registry].to_s))
      end

      def trust_policy!
        path = options[:trust_policy].to_s.strip
        if path.empty?
          raise LivingStandard::Error.new(
            "standard: --trust-policy is required",
            code: "mxg:standard/missing-trust-policy",
          )
        end
        SignedPackage::TrustPolicy.load_file(File.expand_path(path))
      end

      def signer_for(policy)
        key_id = options[:signing_key].to_s.strip
        at = nil
        published_at = options[:published_at].to_s.strip
        unless published_at.empty?
          at = SignedPackage.parse_timestamp(published_at)
          if at.nil?
            raise LivingStandard::Error.new(
              "standard: invalid --published-at timestamp #{options[:published_at].inspect}",
              code: "mxg:standard/invalid-timestamp",
            )
          end
        end
        policy.signer(key_id: key_id.empty? ? nil : key_id, at: at)
      end

      def load_graph(path)
        Agent::Loader.load_graph(File.expand_path(path.to_s))
      end

      def load_definition(path)
        value = path.to_s.strip
        return nil if value.empty?

        Projection::Definition.from_yaml(File.read(File.expand_path(value)))
      rescue Lutaml::Model::Error => e
        raise LivingStandard::Error.new(
          "standard: invalid definition #{path}: #{e.message}",
          code: "mxg:standard/invalid-definition",
        )
      end

      def load_kit(path)
        value = path.to_s.strip
        return nil if value.empty?

        ConformanceRunner::Kit.load_file(File.expand_path(value))
      rescue Lutaml::Model::Error => e
        raise LivingStandard::Error.new(
          "standard: invalid kit #{path}: #{e.message}",
          code: "mxg:standard/invalid-kit",
        )
      end

      def load_evidence(path)
        value = path.to_s.strip
        return [] if value.empty?

        ConformanceRunner::EvidenceFile.load_file(File.expand_path(value)).evidence
      rescue Lutaml::Model::Error => e
        raise LivingStandard::Error.new(
          "standard: invalid evidence #{path}: #{e.message}",
          code: "mxg:standard/invalid-evidence",
        )
      end

      def resolve_publication(id)
        LivingStandard.resolve(
          registry: registry, id: id, version: options[:version],
          trust_policy: trust_policy!,
        )
      end

      def parse_params(values)
        Array(values).each_with_object({}) do |pair, params|
          name, value = pair.to_s.split("=", 2)
          if name.to_s.empty? || value.nil?
            raise LivingStandard::Error.new(
              "standard: projection parameter must be NAME=VALUE, got #{pair.inspect}",
              code: "mxg:standard/invalid-parameter",
            )
          end
          params[name] = value
        end
      end

      def emit_publication(publication, action)
        emit_json(publication.to_report) do
          puts "standard #{action} #{publication.id}@#{publication.version} " \
               "key=#{publication.key_id} nodes=#{Array(publication.snapshot.nodes).size}"
          if publication.changes
            changes = publication.changes
            puts "  changes: added=#{changes.added.size} " \
                 "removed=#{changes.removed.size} modified=#{changes.modified.size}"
          end
        end
      end

      def emit_changes(changes)
        emit_json(changes.to_report) do
          puts "changes #{changes.from_version || '(none)'} -> #{changes.to_version}: " \
               "added=#{changes.added.size} removed=#{changes.removed.size} " \
               "modified=#{changes.modified.size}"
          Array(changes.impacts).each do |impact|
            next if Array(impact.impacted).empty?

            puts "  #{impact.node_id} (#{impact.change_type}) affects: " \
                 "#{Array(impact.impacted).map(&:id).join(', ')}"
          end
        end
      end

      def emit_agent_response(response, operation)
        emit_json(response.to_hash) do
          puts yield
          Array(response.diagnostics).each do |diagnostic|
            puts "  #{diagnostic.code}: #{diagnostic.message}"
          end
        end
        return if response.valid?

        errors = Array(response.diagnostics).select(&:error?)
        raise LivingStandard::Error.new(
          "standard #{operation} failed: #{errors.map(&:message).join('; ')}",
          code: errors.first&.code || "mxg:standard/operation-failed",
        )
      end

      def emit_json(report)
        if options[:json]
          puts JSON.pretty_generate(report)
        else
          yield
        end
      end
    end
  end
end

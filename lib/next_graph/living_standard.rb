# frozen_string_literal: true

require "json"
require "time"
require "tmpdir"
require "yaml"
require "fileutils"
require "lutaml/model"

module NextGraph
  # The living standard (#52, M6): a graph edition published as a signed
  # data package, versioned and resolvable from the package registry, with
  # change streams and reverse-citation impact between editions, query,
  # evaluation and conformance validation over the published graph.
  #
  # `LivingStandard.publish` packages a `Agent::GraphSnapshot` (graph.json),
  # its optional projection definition and conformance kit, the change set
  # against the previous published edition (changes.json: node-level
  # ChangeStream events with the reverse citation cone of each changed
  # node) and a `publication.json` manifest, signs the package through
  # SignedPackage and publishes it into a PackageRegistry as an immutable
  # version. `update` publishes a new edition against the current latest
  # release. `resolve` resolves a version/constraint from the registry,
  # verifies the signature against the trust policy offline and loads the
  # `AgentInterface::PublishedGraph`. `versions` lists the published
  # editions. `diff` compares two published editions. `query`, `evaluate`
  # and `validate` run the agent/projection/conformance operations over a
  # resolved publication.
  module LivingStandard
    SCHEMA_VERSION = "1"
    PUBLICATION_FILE = "publication.json"
    GRAPH_FILE = "graph.json"
    CHANGES_FILE = "changes.json"
    DEFINITION_FILE = "definition.yaml"
    KIT_FILE = "kit.yml"

    # a living-standard publication/resolution/update failed
    class Error < GraphError
      DEFAULT_CODE = "mxg:standard/error"
    end

    # One node affected by a change: the citing/dependent node from the
    # reverse citation cone, its distance from the changed node and the
    # relation type that links it.
    class ImpactedNode < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :kind, :string
      attribute :distance, :integer
      attribute :relation_type, :string

      key_value do
        map "id", to: :id
        map "kind", to: :kind
        map "distance", to: :distance
        map "relation_type", to: :relation_type
      end

      def to_report
        {
          "id" => id,
          "kind" => kind,
          "distance" => distance,
          "relation_type" => relation_type,
        }.compact
      end
    end

    # The impact record of one change event: the changed node, its change
    # type and the reverse citation cone (every document/requirement/
    # terminology node that cites or contains it, transitively).
    class ImpactRecord < Lutaml::Model::Serializable
      attribute :node_id, :string
      attribute :change_type, :string
      attribute :kind, :string
      attribute :impacted, ImpactedNode, collection: true, default: -> { [] }

      key_value do
        map "node_id", to: :node_id
        map "change_type", to: :change_type
        map "kind", to: :kind
        map "impacted", to: :impacted
      end

      def to_report
        {
          "node_id" => node_id,
          "change_type" => change_type,
          "kind" => kind,
          "impacted" => Array(impacted).map(&:to_report),
        }.compact
      end
    end

    # The change set between two published editions: the node-level
    # ChangeStream events (added/removed/modified with changed fields and
    # before/after hashes) and the impact record of each event.
    class ChangeSet < Lutaml::Model::Serializable
      attribute :schema_version, :string, default: SCHEMA_VERSION
      attribute :from_version, :string
      attribute :to_version, :string
      attribute :events, ChangeStream::Event, collection: true, default: -> { [] }
      attribute :impacts, ImpactRecord, collection: true, default: -> { [] }

      key_value do
        map "schema_version", to: :schema_version
        map "from_version", to: :from_version
        map "to_version", to: :to_version
        map "events", to: :events
        map "impacts", to: :impacts
      end

      def added
        Array(events).select(&:added?)
      end

      def removed
        Array(events).select(&:removed?)
      end

      def modified
        Array(events).select(&:modified?)
      end

      def changed?
        Array(events).any?
      end

      def to_report
        {
          "schema_version" => schema_version,
          "from_version" => from_version,
          "to_version" => to_version,
          "changed" => changed?,
          "added" => added.size,
          "removed" => removed.size,
          "modified" => modified.size,
          "events" => Array(events).map(&:to_report),
          "impacts" => Array(impacts).map(&:to_report),
        }.compact
      end
    end

    # The publication manifest stored in the signed package
    # (`publication.json`): identity, timing, graph digest and counts, the
    # previous edition and manifest digest it supersedes, the change set
    # digest, the lineage digest and the packaged definition/kit files.
    class PublicationManifest < Lutaml::Model::Serializable
      attribute :schema_version, :string, default: SCHEMA_VERSION
      attribute :id, :string
      attribute :version, :string
      attribute :name, :string
      attribute :published_at, :string
      attribute :graph_file, :string, default: GRAPH_FILE
      attribute :graph_sha256, :string
      attribute :nodes, :integer
      attribute :relations, :integer
      attribute :definition_file, :string
      attribute :kit_file, :string
      attribute :previous_version, :string
      attribute :previous_manifest_digest, :string
      attribute :changes_sha256, :string
      attribute :lineage_sha256, :string

      key_value do
        map "schema_version", to: :schema_version
        map "id", to: :id
        map "version", to: :version
        map "name", to: :name
        map "published_at", to: :published_at
        map "graph_file", to: :graph_file
        map "graph_sha256", to: :graph_sha256
        map "nodes", to: :nodes
        map "relations", to: :relations
        map "definition_file", to: :definition_file
        map "kit_file", to: :kit_file
        map "previous_version", to: :previous_version
        map "previous_manifest_digest", to: :previous_manifest_digest
        map "changes_sha256", to: :changes_sha256
        map "lineage_sha256", to: :lineage_sha256
      end

      def to_report
        to_hash
      end
    end

    # A resolved published edition: its identity, the verified signed
    # package and loaded published graph, the publication manifest, the
    # change set against its previous edition and the registry release.
    class Publication
      attr_reader :id, :version, :root, :graph, :manifest, :changes,
                  :verification, :release

      def initialize(id:, version:, root:, graph:, manifest:, changes: nil,
                     verification: nil, release: nil)
        @id = id.to_s
        @version = version.to_s
        @root = root.to_s
        @graph = graph
        @manifest = manifest
        @changes = changes
        @verification = verification
        @release = release
      end

      def snapshot
        graph.snapshot
      end

      def graph_sha256
        graph.graph_sha256
      end

      def manifest_digest
        graph.manifest_digest
      end

      def signed_at
        graph.package.signature&.signed_at
      end

      def key_id
        graph.package.signature&.key_id
      end

      def algorithm
        graph.package.signature&.algorithm
      end

      def signed?
        verification.nil? ? true : verification.valid?
      end

      def package_paths
        graph.package.paths
      end

      def definition
        text = graph.package.read(DEFINITION_FILE)
        return nil if text.nil?

        Projection::Definition.from_yaml(text)
      end

      def kit
        text = graph.package.read(KIT_FILE)
        return nil if text.nil?

        ConformanceRunner::Kit.from_yaml(text)
      end

      def to_report
        has_definition = package_paths.include?(DEFINITION_FILE)
        has_kit = package_paths.include?(KIT_FILE)
        {
          "id" => id,
          "version" => version,
          "name" => manifest.name,
          "root" => root,
          "package_id" => graph.package_id,
          "manifest_digest" => manifest_digest,
          "graph_file" => graph.graph_file,
          "graph_sha256" => graph_sha256,
          "nodes" => Array(snapshot.nodes).size,
          "relations" => Array(snapshot.relations).size,
          "published_at" => manifest.published_at,
          "key_id" => key_id,
          "algorithm" => algorithm,
          "signed_at" => signed_at,
          "valid" => signed?,
          "definition" => has_definition,
          "kit" => has_kit,
          "previous_version" => manifest.previous_version,
          "previous_manifest_digest" => manifest.previous_manifest_digest,
          "changes" => changes&.to_report,
        }.compact
      end
    end

    class << self
      # Publish a graph snapshot as a signed, versioned living-standard
      # package. With a registry the package is published there
      # immutably; without one it is written to `packages_root/<id>/<version>`.
      # The change set against the previous edition (explicit
      # `previous:` or the latest existing registry release) is computed
      # and stored with the package.
      def publish(snapshot:, id:, version:, signer:, trust_policy:,
                  registry: nil, packages_root: nil, name: nil,
                  published_at: nil, definition: nil, kit: nil,
                  previous: nil, lineage_records: nil, lifecycle: "active",
                  require_previous: false)
        validate_identity!(id, version)
        validate_signer!(signer, trust_policy)
        if registry.nil? && packages_root.to_s.empty?
          raise Error.new(
            "publish requires a registry or a packages_root destination",
            code: "mxg:standard/missing-destination",
          )
        end

        at = SignedPackage.normalize_time(published_at)
        seed_snapshot = snapshot
        previous_info = resolve_previous(
          previous: previous, registry: registry, id: id, version: version,
          trust_policy: trust_policy,
        )
        if require_previous && previous_info.nil?
          raise Error.new(
            "standard #{id.inspect} has no previous published edition to update",
            code: "mxg:standard/not-found",
          )
        end

        build = lambda do |dir|
          payload = write_payload(
            dir: dir, snapshot: seed_snapshot, id: id, version: version,
            name: name, published_at: at, definition: definition, kit: kit,
            previous: previous_info, lineage_records: lineage_records,
          )
          SignedPackage.sign_directory(
            dir, signer: signer, package_id: "#{id}@#{version}",
            lineage_records: payload[:lineage_records], signed_at: at,
          )
          payload
        end

        release = nil
        root = nil
        if registry
          Dir.mktmpdir("mxg-standard-") do |dir|
            payload = build.call(dir)
            release = registry.publish(
              dir, id: id, version: version, kind: "graph",
              lifecycle: lifecycle, trust_policy: trust_policy,
            )
            root = registry.package_dir(id, version)
            load_publication(root: root, id: id, version: version,
                             trust_policy: trust_policy, release: release,
                             payload: payload)
          end
        else
          root = File.join(File.expand_path(packages_root.to_s), id.to_s,
                           version.to_s)
          if File.directory?(root) && !Dir.children(root).empty?
            raise Error.new(
              "standard #{id.inspect} version #{version.inspect} is already " \
              "published at #{root}",
              code: "mxg:standard/version-exists",
            )
          end
          FileUtils.mkdir_p(root)
          payload = build.call(root)
          load_publication(root: root, id: id, version: version,
                           trust_policy: trust_policy, payload: payload)
        end
      end

      # Publish a new edition of an existing living standard into the
      # registry: resolves the current latest edition as the previous
      # edition, computes the change set and impact, signs and publishes
      # the new version.
      def update(snapshot:, id:, version:, signer:, trust_policy:,
                 registry:, name: nil, published_at: nil, definition: nil,
                 kit: nil, lineage_records: nil, lifecycle: "active")
        previous = previous_publication(
          registry: registry, id: id, version: version,
          trust_policy: trust_policy,
        )
        publish(
          snapshot: snapshot, id: id, version: version, signer: signer,
          trust_policy: trust_policy, registry: registry, name: name,
          published_at: published_at, definition: definition, kit: kit,
          previous: previous, lineage_records: lineage_records,
          lifecycle: lifecycle, require_previous: true,
        )
      end

      # Resolve a published edition from the registry, verify its signature
      # offline against the trust policy and load the published graph.
      def resolve(registry:, id:, trust_policy:, version: nil,
                  include_prerelease: false, allow_deprecated: false)
        validate_trust_policy!(trust_policy)
        resolved = registry.resolve(
          id, version: version, include_prerelease: include_prerelease,
          allow_deprecated: allow_deprecated,
        )
        load_publication(
          root: resolved.root, id: resolved.entry.id,
          version: resolved.entry.version, trust_policy: trust_policy,
          release: resolved.entry,
        )
      end

      # List the published editions of a standard (ascending version
      # order), with the manifest metadata when the package carries one.
      def versions(registry:, id:)
        releases = registry.releases(id)
        if releases.empty?
          raise Error.new(
            "standard #{id.inspect} is not published in the registry",
            code: "mxg:standard/not-found",
          )
        end
        releases.map do |release|
          root = registry.package_dir(release.id, release.version)
          manifest = read_manifest(root)
          {
            "id" => release.id,
            "version" => release.version,
            "kind" => release.kind,
            "lifecycle" => release.lifecycle,
            "signed" => release.signed,
            "checksum" => release.checksum,
            "manifest_checksum" => release.manifest_checksum,
            "name" => manifest&.name,
            "published_at" => manifest&.published_at,
            "nodes" => manifest&.nodes,
            "relations" => manifest&.relations,
            "previous_version" => manifest&.previous_version,
          }.compact
        end
      end

      # Compare two published editions into a ChangeSet with impact.
      def diff(registry:, id:, from:, to:, trust_policy:)
        before = resolve(registry: registry, id: id, version: from,
                         trust_policy: trust_policy)
        after = resolve(registry: registry, id: id, version: to,
                        trust_policy: trust_policy)
        change_set(
          before_snapshot: before.snapshot, after_snapshot: after.snapshot,
          from_version: before.version, to_version: after.version,
          occurred_at: after.manifest.published_at,
        )
      end

      # Run a typed projection query over a resolved publication.
      def query(publication, query)
        Agent.execute(
          Agent::Request.new(operation: "query", query: query,
                             graph: publication.snapshot),
        )
      end

      # Evaluate a projection definition over a resolved publication.
      def evaluate(publication, definition: nil, parameters: {},
                   profiles: {})
        definition ||= publication.definition
        if definition.nil?
          raise Error.new(
            "publication #{publication.id}@#{publication.version} has no " \
            "definition; supply a definition",
            code: "mxg:standard/missing-definition",
          )
        end
        Agent.execute(
          Agent::Request.new(
            operation: "evaluate", definition: definition,
            parameters: parameters || {}, profiles: profiles || {},
            graph: publication.snapshot,
          ),
        )
      end

      # Run a conformance kit over a resolved publication's graph nodes.
      def validate(publication, kit: nil, evidence: [], now: Time.at(0).utc)
        kit ||= publication.kit
        if kit.nil?
          raise Error.new(
            "publication #{publication.id}@#{publication.version} has no kit; " \
            "supply a conformance kit",
            code: "mxg:standard/missing-kit",
          )
        end
        ConformanceRunner.new(kit: kit).run(
          evidence: Array(evidence), nodes: Array(publication.snapshot.nodes),
          now: now,
        )
      end

      # Compute the node-level change set and reverse citation cone between
      # two graph snapshots.
      def change_set(before_snapshot:, after_snapshot:, from_version:,
                     to_version:, occurred_at:)
        before_contracts = node_contracts(before_snapshot)
        after_contracts = node_contracts(after_snapshot)
        diff = ChangeStream.diff(
          before: before_contracts, after: after_contracts,
          revision: to_version, occurred_at: occurred_at,
          source: "living-standard",
        )
        impacts = diff.events.map do |event|
          contracts = event.removed? ? before_contracts : after_contracts
          analyzer = ChangeStream::ImpactAnalyzer.new(nodes: contracts)
          cone = analyzer.reverse_cone(event.node_id, include_self: false)
          ImpactRecord.new(
            node_id: event.node_id,
            change_type: event.change_type,
            kind: event.kind,
            impacted: cone.entries.map do |entry|
              ImpactedNode.new(
                id: entry.node.id.to_s,
                kind: entry.node.kind.to_s,
                distance: entry.distance,
                relation_type: entry.relation_type,
              )
            end,
          )
        end
        ChangeSet.new(
          schema_version: SCHEMA_VERSION,
          from_version: from_version,
          to_version: to_version,
          events: diff.events,
          impacts: impacts,
        )
      end

      # Build NodeContract values from a graph snapshot for the change
      # stream and impact analyzer (node variants, aliases and the typed
      # relations between snapshot nodes).
      def node_contracts(snapshot)
        records = Array(snapshot.nodes)
        Array(records).map do |record|
          variants = Agent::VariantRecord::FIELDS.each_with_object({}) do |field, map|
            value = record.variant_value(field)
            map[field] = value unless value.empty?
          end
          relations = Array(snapshot.relations).select do |relation|
            relation.from.to_s == record.id.to_s &&
              NodeRelation::TYPES.include?(relation.type.to_s)
          end.map do |relation|
            NodeRelation.new(
              type: relation.type, target_id: relation.to,
              role: relation.role, order: relation.order,
            )
          end
          address = record.address.to_s
          if address.empty?
            metadata = GraphCanonical.value(record.attributes || {})
            anchor = metadata["anchor"]
            address = NodeContract.address_for(
              kind: record.kind.to_s, id: record.id.to_s,
              canonical: record.canonical, anchor: anchor,
            )
          end
          NodeContract.new(
            id: record.id.to_s,
            kind: record.kind.to_s,
            family: "data",
            address: address,
            aliases: Array(record.aliases),
            variants: variants,
            title: record.title.to_s,
            content_hash: record.content_hash,
            attributes: GraphCanonical.value(record.attributes || {}),
            relations: relations,
          )
        end
      end

      private

      def validate_identity!(id, version)
        if id.to_s.strip.empty? || version.to_s.strip.empty?
          raise Error.new(
            "living standard identity requires id and version " \
            "(got id=#{id.inspect}, version=#{version.inspect})",
            code: "mxg:standard/missing-identity",
          )
        end
      end

      def validate_signer!(signer, trust_policy)
        unless signer.is_a?(SignedPackage::Signer)
          raise Error.new(
            "publishing a living standard requires a SignedPackage::Signer",
            code: "mxg:standard/missing-signer",
          )
        end
        validate_trust_policy!(trust_policy)
      end

      def validate_trust_policy!(trust_policy)
        return if trust_policy.is_a?(SignedPackage::TrustPolicy)

        raise Error.new(
          "living standard publication requires a SignedPackage::TrustPolicy",
          code: "mxg:standard/missing-trust-policy",
        )
      end

      def resolve_previous(previous:, registry:, id:, version:,
                           trust_policy:)
        if previous.is_a?(Publication)
          return {
            snapshot: previous.snapshot,
            version: previous.version,
            manifest_digest: previous.manifest_digest,
          }
        end
        return nil if previous.nil? && registry.nil?

        if previous.nil?
          release = latest_previous_release(registry, id, version)
          return nil if release.nil?

          graph = AgentInterface::PublishedGraph.load(
            registry.package_dir(release.id, release.version),
            trust_policy: trust_policy,
          )
          return {
            snapshot: graph.snapshot,
            version: release.version,
            manifest_digest: graph.manifest_digest,
          }
        end

        if previous.is_a?(AgentInterface::PublishedGraph)
          return {
            snapshot: previous.snapshot,
            version: previous.manifest.version,
            manifest_digest: previous.manifest_digest,
          }
        end

        raise Error.new(
          "previous must be a Publication or a PublishedGraph, got #{previous.class}",
          code: "mxg:standard/invalid-previous",
        )
      end

      def previous_publication(registry:, id:, version:, trust_policy:)
        release = latest_previous_release(registry, id, version)
        if release.nil?
          raise Error.new(
            "standard #{id.inspect} is not published in the registry",
            code: "mxg:standard/not-found",
          )
        end
        resolve(registry: registry, id: id, version: release.version,
                trust_policy: trust_policy)
      end

      def latest_previous_release(registry, id, version)
        releases = registry.releases(id).reject do |release|
          release.version.to_s == version.to_s
        end
        releases.last
      end

      def write_payload(dir:, snapshot:, id:, version:, name:, published_at:,
                        definition:, kit:, previous:, lineage_records:)
        FileUtils.mkdir_p(dir)
        graph_path = File.join(dir, GRAPH_FILE)
        write_json(graph_path, snapshot.to_hash)
        graph_sha = GraphCanonical.file_sha256(graph_path)

        definition_file = write_document_pair(dir, DEFINITION_FILE, definition)
        kit_file = write_document_pair(dir, KIT_FILE, kit)

        previous_snapshot = previous ? previous[:snapshot] : empty_snapshot
        previous_version = previous ? previous[:version] : nil
        previous_manifest_digest = previous ? previous[:manifest_digest] : nil
        changes = change_set(
          before_snapshot: previous_snapshot, after_snapshot: snapshot,
          from_version: previous_version, to_version: version,
          occurred_at: published_at,
        )
        changes_path = File.join(dir, CHANGES_FILE)
        write_json(changes_path, changes.to_hash)
        changes_sha = GraphCanonical.file_sha256(changes_path)

        records = lineage_records || default_lineage(
          id: id, version: version, graph_sha: graph_sha,
          previous_version: previous_version,
          previous_manifest_digest: previous_manifest_digest,
          published_at: published_at,
        )
        records = Array(records).map { |item| GraphCanonical.value(item) }
        lineage_sha = records.empty? ? nil : GraphCanonical.digest(records)

        manifest = PublicationManifest.new(
          schema_version: SCHEMA_VERSION,
          id: id.to_s, version: version.to_s, name: name.to_s,
          published_at: published_at,
          graph_file: GRAPH_FILE, graph_sha256: graph_sha,
          nodes: Array(snapshot.nodes).size,
          relations: Array(snapshot.relations).size,
          definition_file: definition_file, kit_file: kit_file,
          previous_version: previous_version,
          previous_manifest_digest: previous_manifest_digest,
          changes_sha256: changes_sha,
          lineage_sha256: lineage_sha,
        )
        write_json(File.join(dir, PUBLICATION_FILE), manifest.to_hash)

        {
          graph_sha256: graph_sha,
          changes: changes,
          manifest: manifest,
          lineage_records: records,
        }
      end

      def empty_snapshot
        Agent::GraphSnapshot.new(
          schema_version: Agent::GraphSnapshot::SCHEMA_VERSION,
          nodes: [], relations: [],
        )
      end

      def default_lineage(id:, version:, graph_sha:, previous_version:,
                          previous_manifest_digest:, published_at:)
        record = {
          "action" => "publish",
          "package" => "#{id}@#{version}",
          "version" => version,
          "graph_sha256" => graph_sha,
          "published_at" => published_at,
        }
        if previous_version
          record["previous_version"] = previous_version
          record["previous_manifest_digest"] = previous_manifest_digest
          record["inputs"] = [{ "target" => "#{id}@#{previous_version}" }]
        else
          record["inputs"] = []
        end
        [record]
      end

      def write_document_pair(dir, filename, document)
        return nil if document.nil?

        path = File.join(dir, filename)
        content = if document.is_a?(String)
                    document.end_with?("\n") ? document : "#{document}\n"
                  else
                    document.to_yaml
                  end
        File.write(path, content)
        filename
      end

      def write_json(path, hash)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, "#{GraphCanonical.json(GraphCanonical.value(hash))}\n")
        path
      end

      def load_publication(root:, id:, version:, trust_policy:, release: nil,
                           payload: nil)
        graph = AgentInterface::PublishedGraph.load(
          root, trust_policy: trust_policy,
        )
        manifest = read_manifest(root)
        if manifest.nil?
          raise Error.new(
            "published package #{id}@#{version} has no #{PUBLICATION_FILE}",
            code: "mxg:standard/manifest-missing",
          )
        end
        changes = read_changes(root)
        changes = payload[:changes] if changes.nil? && payload
        Publication.new(
          id: manifest.id.to_s.empty? ? id : manifest.id,
          version: version,
          root: graph.root,
          graph: graph,
          manifest: manifest,
          changes: changes,
          verification: graph.package.verification,
          release: release,
        )
      end

      def read_manifest(root)
        path = File.join(root.to_s, PUBLICATION_FILE)
        return nil unless File.file?(path)

        PublicationManifest.from_json(File.read(path))
      rescue JSON::ParserError, Lutaml::Model::Error
        nil
      end

      def read_changes(root)
        path = File.join(root.to_s, CHANGES_FILE)
        return nil unless File.file?(path)

        ChangeSet.from_json(File.read(path))
      rescue JSON::ParserError, Lutaml::Model::Error
        nil
      end
    end
  end
end

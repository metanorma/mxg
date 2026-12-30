# frozen_string_literal: true

require "json"

module NextGraph
  module AgentInterface
    # A published graph: the graph snapshot carried inside a verified signed
    # data package (#49). `PublishedGraph.load` verifies the package offline
    # against the trust policy, reads the graph snapshot payload
    # (`graph.json`) and loads it through the #46 Agent loader, so an agent
    # works against a tamper-evident published graph without the original
    # sources.
    class PublishedGraph
      GRAPH_FILENAME = "graph.json"

      attr_reader :root, :package, :snapshot, :graph_file, :graph_sha256

      def initialize(root:, package:, snapshot:, graph_file: GRAPH_FILENAME,
                     graph_sha256: nil)
        @root = root
        @package = package
        @snapshot = snapshot
        @graph_file = graph_file.to_s
        @graph_sha256 = graph_sha256
      end

      def self.load(root, trust_policy:, graph_file: GRAPH_FILENAME)
        package = SignedPackage.load(root, trust_policy: trust_policy)
        entry = package.file(graph_file)
        unless entry
          raise SignedPackage::Error.new(
            "published package #{package.package_id.inspect} has no #{graph_file}",
            code: "mxg:package/graph-missing",
          )
        end

        data = JSON.parse(entry.content)
        snapshot = Agent::Loader.graph_from_data(data, label: "published graph")
        new(
          root: File.expand_path(root),
          package: package,
          snapshot: snapshot,
          graph_file: graph_file,
          graph_sha256: entry.sha256,
        )
      rescue JSON::ParserError => e
        raise SignedPackage::Error.new(
          "published package graph #{graph_file} is not valid JSON: #{e.message}",
          code: "mxg:package/graph-malformed",
        )
      end

      def package_id
        package.package_id
      end

      def manifest_digest
        package.manifest.digest
      end

      def graph_payload
        package.read(graph_file)
      end

      def lineage_records
        package.lineage_records
      end

      def to_report
        {
          "package_id" => package_id,
          "manifest_digest" => manifest_digest,
          "graph_file" => graph_file,
          "graph_sha256" => graph_sha256,
          "name" => snapshot.name.to_s,
          "nodes" => Array(snapshot.nodes).size,
          "relations" => Array(snapshot.relations).size,
        }
      end
    end
  end
end

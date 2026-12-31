# frozen_string_literal: true

require "digest"

module NextGraph
  # One written artifact of a build: the output definition, its destination
  # root and the files it owns (relative to the destination root). Lineage,
  # the build report and stale-output GC read their facts from here.
  class GraphArtifact
    attr_reader :id, :kind, :destination, :root, :files, :model, :output,
                :duration_ms

    def initialize(id:, kind:, destination:, root:, files:, model:, output:,
                   duration_ms: nil)
      @id = id
      @kind = kind
      @destination = destination
      @root = root
      @files = Array(files).map(&:to_s).uniq.sort
      @model = model
      @output = output
      @duration_ms = duration_ms
    end

    # the written files' facts: path relative to the destination root, bytes
    # and SHA-256 checksum. The artifact's files are written before the
    # artifact is built and immutable afterwards, so the scan is computed
    # once and reused by the report, lineage and checksum callers.
    def file_records
      @file_records ||= @files.filter_map do |relative|
        path = File.join(@root, relative)
        next unless File.file?(path)

        {
          "path" => relative,
          "bytes" => File.size(path),
          "sha256" => GraphCanonical.file_sha256(path),
        }
      end
    end

    # deterministic artifact checksum over its file checksums
    def checksum
      @checksum ||= begin
        lines = file_records.map do |record|
          "#{record['path']}: #{record['sha256']}"
        end
        Digest::SHA256.hexdigest(lines.join("\n"))
      end
    end

    def report
      {
        "id" => @id,
        "kind" => @kind,
        "destination" => @destination,
        "root" => @root,
        "files" => file_records,
        "checksum" => checksum,
        "duration_ms" => @duration_ms,
      }
    end
  end
end

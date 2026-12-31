# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "pathname"
require "psych"
require "time"
require "lutaml/model"

module NextGraph
  module Delivery
    # One part entry of the delivery plan: the part's identity (iso_name,
    # doc_id, year), input inventory and content hashes.
    class PlanPart < Lutaml::Model::Serializable
      attribute :part_dir, :string
      attribute :source_dir, :string
      attribute :iso_name, :string
      attribute :doc_id, :string
      attribute :year, :string
      attribute :doc_hash, :string
      attribute :deps_hash, :string
      attribute :input_files, :string, collection: true
      attribute :exp_files, :string, collection: true

      key_value do
        map "part_dir", to: :part_dir
        map "source_dir", to: :source_dir
        map "iso_name", to: :iso_name
        map "doc_id", to: :doc_id
        map "year", to: :year
        map "doc_hash", to: :doc_hash
        map "deps_hash", to: :deps_hash
        map "input_files", to: :input_files, value_map: EMPTY
        map "exp_files", to: :exp_files, value_map: EMPTY
      end
    end

    # plan.json — the delivery plan: the SRL collection manifest's docrefs,
    # enumerated with each part's identity, input inventory and content
    # hashes (doc_hash over the part's document inputs and referenced
    # .exp files; deps_hash over the .exp sources).
    class PlanDocument < Lutaml::Model::Serializable
      include PrettyJson

      attribute :version, :integer, default: -> { 1 }
      attribute :source_collection, :string
      attribute :build_commit, :string
      attribute :build_timestamp, :string
      attribute :parts_count, :integer
      attribute :parts, PlanPart, collection: true

      key_value do
        map "version", to: :version
        map "source_collection", to: :source_collection
        map "build_commit", to: :build_commit
        map "build_timestamp", to: :build_timestamp
        map "parts_count", to: :parts_count
        map "parts", to: :parts, value_map: EMPTY
      end

      def part(part_dir)
        Array(parts).find { |entry| entry.part_dir == part_dir }
      end
    end

    # The identity of one part as its collection.yml bibdata declares it:
    # the docid string, the docid type (the prefix for per-doc directory
    # names when the id carries none), and the copyright year
    # (:copyright-year: in document.adoc wins, falling back to
    # bibdata.copyright.from).
    class PartIdentity < Lutaml::Model::Serializable
      attribute :doc_id, :string
      attribute :docid_type, :string
      attribute :year, :string

      key_value do
        map "doc_id", to: :doc_id
        map "docid_type", to: :docid_type
        map "year", to: :year
      end
    end

    # Enumerates the parts of a stitched delivery from the collection
    # manifest and writes plan.json: one entry per docref with the part's
    # identity, input inventory, and content hashes. Drives the
    # per-document stitcher pipeline.
    class Plan
      DEFAULT_COLLECTION = "collection-resources.yml"

      attr_reader :repo_root, :collection, :out_path

      def initialize(repo_root:, out:, collection: DEFAULT_COLLECTION)
        @repo_root = Pathname.new(File.expand_path(repo_root))
        @collection = collection
        @out_path = Pathname.new(out)
      end

      # Enumerate the parts, write plan.json and return the PlanDocument.
      def generate
        docrefs = manifest_docrefs(load_collection_manifest)
        raise Error, "No manifest.docref entries in #{collection_path}" if docrefs.empty?

        parts = plan_parts(docrefs)
        plan = PlanDocument.new(
          version: 1,
          source_collection: collection,
          build_commit: build_commit,
          build_timestamp: Time.now.utc.iso8601,
          parts_count: parts.size,
          parts: parts,
        )
        write_plan(plan)
        plan
      end

      class << self
        def identity(part_dir)
          coll = load_yaml(File.join(part_dir.to_s, "collection.yml"))
          bibdata = coll["bibdata"] || {}
          PartIdentity.new(
            doc_id: fetch_doc_id(bibdata, part_dir),
            docid_type: docid_node(bibdata)["type"].to_s,
            year: derive_year(part_dir, bibdata),
          )
        end

        def load_yaml(path)
          Psych.safe_load(File.read(path), aliases: true)
        end

        def fetch_doc_id(bibdata, part_dir)
          id = docid_node(bibdata)["id"]
          id || Pathname.new(part_dir).basename.to_s.delete_prefix("iso-")
        end

        def derive_year(part_dir, bibdata)
          adoc = File.join(part_dir.to_s, "document.adoc")
          return copyright_from_bibdata(bibdata) unless File.exist?(adoc)

          File.foreach(adoc) do |line|
            if (match = line.match(/\A:copyright-year:\s*(\d+)/))
              return match[1]
            end
          end
          copyright_from_bibdata(bibdata)
        end

        def copyright_from_bibdata(bibdata)
          from = bibdata.dig("copyright", "from")
          from ? from.to_s : "0000"
        end

        def docid_node(bibdata)
          node = bibdata["docid"] || {}
          node = node.first if node.is_a?(Array)
          node.is_a?(Hash) ? node : {}
        end

        # collection.yml filerefs point at plain_schemas/ (build-time
        # output); the source lives at schemas/ under the same suffix.
        def resolve_exp_source(fileref, part_dir, repo_root)
          raw = (Pathname.new(part_dir) + fileref).expand_path
          return raw if raw.exist? && under_repo?(raw, repo_root)

          candidate = Pathname.new(raw.to_s.sub("/plain_schemas/", "/schemas/"))
          candidate.exist? ? candidate : nil
        end

        def under_repo?(path, repo_root)
          base = Pathname.new(repo_root).expand_path
          path.expand_path.to_s.start_with?("#{base}/")
        end

        def walk_docrefs(node, acc = [])
          return acc unless node.is_a?(Hash)

          docref = node["docref"]
          [docref].compact.flatten.each do |entry|
            next unless entry.is_a?(Hash)

            acc << entry
            walk_docrefs(entry, acc)
          end
          acc
        end
      end

      private

      def collection_path
        repo_root + collection
      end

      def load_collection_manifest
        Psych.safe_load(File.read(collection_path), aliases: true)
      end

      def manifest_docrefs(manifest)
        node = manifest.dig("manifest", "docref")
        [node].compact.flatten
      end

      def plan_parts(docrefs)
        docrefs.filter_map do |ref|
          next unless ref.is_a?(Hash) && ref["file"]

          part_collection = repo_root + ref["file"]
          unless part_collection.exist?
            warn "[mxg] WARN: docref not found: #{part_collection}"
            next
          end
          analyze_part(part_collection.parent)
        end
      end

      def analyze_part(part_dir)
        coll = self.class.load_yaml(File.join(part_dir, "collection.yml"))
        bibdata = coll["bibdata"] || {}
        identity = self.class.identity(part_dir)
        exp_files = exp_sources(part_dir, coll)
        inputs = inventory(part_dir) + exp_files
        PlanPart.new(
          part_dir: part_dir.basename.to_s,
          source_dir: part_dir.relative_path_from(repo_root).to_s,
          iso_name: "ISO_#{identity.doc_id}_#{identity.year}",
          doc_id: identity.doc_id,
          year: identity.year,
          doc_hash: "sha256:#{sha256_files(inputs)}",
          deps_hash: "sha256:#{sha256_files(exp_files)}",
          input_files: inputs.map { |path| rel_or_abs(path) },
          exp_files: exp_files.map { |path| rel_or_abs(path) },
        )
      end

      def inventory(part_dir)
        inputs = [File.join(part_dir, "collection.yml")]
        adoc = File.join(part_dir, "document.adoc")
        inputs << adoc if File.exist?(adoc)
        inputs += section_files(part_dir)
        cover = File.join(part_dir, "cover.html")
        inputs << cover if File.exist?(cover)
        inputs
      end

      def section_files(part_dir)
        sections = File.join(part_dir, "sections")
        return [] unless File.directory?(sections)

        Dir.glob(File.join(sections, "**/*")).select { |path| File.file?(path) }
           .sort.map { |path| Pathname.new(path) }
      end

      def exp_sources(part_dir, coll)
        entries = self.class.walk_docrefs(coll["manifest"] || {})
        entries.filter_map do |entry|
          ref = entry["fileref"]
          next unless ref.is_a?(String) && ref.end_with?(".exp")

          self.class.resolve_exp_source(ref, part_dir, repo_root)
        end
      end

      def sha256_files(paths)
        digest = Digest::SHA256.new
        paths.each { |path| hash_one_file(digest, path) }
        digest.hexdigest
      end

      def hash_one_file(digest, path)
        digest.update(rel_or_abs(path))
        digest.update("\0")
        File.open(path, "rb") do |file|
          while (chunk = file.read(65_536))
            digest.update(chunk)
          end
        end
        digest.update("\0\0")
      end

      def rel_or_abs(path)
        path = Pathname.new(path)
        if self.class.under_repo?(path, repo_root)
          path.relative_path_from(repo_root).to_s
        else
          path.to_s
        end
      end

      def build_commit
        @build_commit ||= begin
          git("rev-parse", "HEAD")
        rescue StandardError
          "unknown"
        end
      end

      def git(*args)
        out, err, status = Open3.capture3("git", "-C", repo_root.to_s, *args)
        raise Error, "git #{args.first} failed: #{err}" unless status.success?

        out.strip
      end

      def write_plan(plan)
        FileUtils.mkdir_p(out_path.dirname)
        File.write(out_path, plan.render_json)
        puts "plan.json written: #{out_path} " \
             "(parts: #{plan.parts_count}, commit: #{plan.build_commit})"
      end
    end
  end
end

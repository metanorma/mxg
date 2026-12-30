# frozen_string_literal: true

require "fileutils"

module NextGraph
  class ProjectionContract
    # The portable serializer contract (#48): deterministic bytes for an
    # OutputModel report — the canonical OutputModel JSON
    # (`output-model.json`), the emission route manifest (`routes.jsonl`,
    # one canonical JSON record per emission/route) and minimal static site
    # pages (`site-pages/<route path>`) for `site-*` emissions. The
    # generated TypeScript runtime implements the same serializers; the
    # parity harness compares the serialized file manifests and writes the
    # files on both sides to compare bytes. Full Metanorma SiteModel/PDF
    # serializers remain Ruby-side; this is the runtime-neutral subset.
    class Serializer
      SITE_KIND_PREFIX = "site-"
      HTML_ESCAPES = {
        "&" => "&amp;",
        "<" => "&lt;",
        ">" => "&gt;",
        '"' => "&quot;",
        "'" => "&#39;",
      }.freeze

      attr_reader :output_model

      def initialize(output_model, asset_files: {})
        @output_model = output_model || {}
        @asset_files = asset_files || {}
      end

      # the serialized files in deterministic order
      def files
        @files ||= build_files
      end

      # the serializer manifest: each file's path/bytes/sha256 and a checksum
      # over the canonical manifest
      def manifest
        reports = files.map(&:report)
        {
          "files" => reports,
          "checksum" => GraphCanonical.digest(reports),
        }
      end

      # write the serialized files below dir; returns their relative paths
      def write(dir)
        root = File.expand_path(dir.to_s)
        files.each do |file|
          path = File.join(root, file.path)
          FileUtils.mkdir_p(File.dirname(path))
          File.binwrite(path, file.content)
        end
        files.map(&:path)
      end

      private

      def build_files
        map = {}
        map["output-model.json"] = SerializedFile.new(
          path: "output-model.json",
          content: GraphCanonical.json(@output_model),
        )
        map["routes.jsonl"] = SerializedFile.new(
          path: "routes.jsonl",
          content: routes_jsonl,
        )
        site_pages.each do |path, content|
          map[path] = SerializedFile.new(path: path, content: content)
        end
        map.values
      end

      def entries_by_id
        @entries_by_id ||= begin
          map = {}
          Array(@output_model["entries"]).each do |entry|
            next unless entry.is_a?(Hash)

            id = entry["id"].to_s
            map[id] = entry unless map.key?(id)
          end
          map
        end
      end

      def routes_jsonl
        lines = []
        Array(@output_model["emissions"]).each do |emission|
          next unless emission.is_a?(Hash)

          kind = emission["kind"].to_s
          layout = emission["layout"].to_s
          destination = emission["destination"].to_s
          Array(emission["routes"]).each do |route|
            next unless route.is_a?(Hash)

            entry_id = route["entry_id"].to_s
            entry = entries_by_id[entry_id] || {}
            record = {
              "address" => entry["address"].to_s,
              "destination" => destination,
              "emission" => kind,
              "entry_id" => entry_id,
              "layout" => layout,
              "path" => route["path"].to_s,
              "title" => entry["title"].to_s,
            }
            lines << GraphCanonical.json(record)
          end
        end
        lines.empty? ? "" : "#{lines.join("\n")}\n"
      end

      def site_pages
        map = {}
        Array(@output_model["emissions"]).each do |emission|
          next unless emission.is_a?(Hash)

          kind = emission["kind"].to_s
          next unless kind.start_with?(SITE_KIND_PREFIX)

          Array(emission["routes"]).each do |route|
            next unless route.is_a?(Hash)

            entry = entries_by_id[route["entry_id"].to_s] || {}
            map["site-pages/#{route['path']}"] = page_html(entry)
          end
        end
        map
      end

      def page_html(entry)
        title = escape_html(entry["title"])
        id = escape_html(entry["id"])
        kind = escape_html(entry["kind"])
        address = escape_html(entry["address"])
        lines = []
        lines << "<!DOCTYPE html>"
        lines << '<html lang="en">'
        lines << "<head>"
        lines << '<meta charset="utf-8">'
        lines << "<title>#{title}</title>"
        lines << "</head>"
        lines << "<body>"
        lines << %(<article data-entry-id="#{id}" data-kind="#{kind}" data-address="#{address}">)
        lines << "<h1>#{title}</h1>"
        ancestors = Array(entry["ancestors"])
        unless ancestors.empty?
          lines << '<ol class="ancestors">'
          ancestors.each do |ancestor|
            next unless ancestor.is_a?(Hash)

            aid = escape_html(ancestor["id"])
            akind = escape_html(ancestor["kind"])
            atitle = escape_html(ancestor["title"])
            lines << %(<li data-id="#{aid}" data-kind="#{akind}">#{atitle}</li>)
          end
          lines << "</ol>"
        end
        lines << "</article>"
        lines << "</body>"
        lines << "</html>"
        "#{lines.join("\n")}\n"
      end

      def escape_html(value)
        text = value.to_s
        HTML_ESCAPES.each do |character, entity|
          text = text.gsub(character, entity)
        end
        text
      end
    end
  end
end

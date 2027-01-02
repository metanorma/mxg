# frozen_string_literal: true

require "pathname"
require "expressir"

module NextGraph
  module Validation
    # Deep module behind the documentation EXPRESS link gate (#94): load the
    # schema manifest, discover and read the `.adoc` documents and `.exp`
    # sources, extract every `<<express:...>>` link, index the parsed
    # schemas through the interface-scoped SchemaIndex and delegate the
    # actual resolution to LinkValidator.
    class LinkValidation
      EXPRESS_LINK_PATTERN = /<<express:([^,>]+)(?:,[^>]+)?>>/

      attr_reader :manifest, :documents

      def initialize(manifest:, documents:)
        @manifest = Pathname.new(File.expand_path(manifest.to_s))
        @documents = Pathname.new(File.expand_path(documents.to_s))
      end

      def call
        config = load_schema_manifest
        exp_files = manifest_schema_paths(config)
        adoc_files = find_adoc_files
        links_by_file = extract_links(adoc_files + exp_files)
        unresolved = validate_links(config, exp_files, links_by_file)

        report = LinkReport.new(
          adoc_count: adoc_files.size,
          exp_count: exp_files.size,
          total_links: links_by_file.values.sum(&:size),
          issues: unresolved,
        )
        Outcome.new(
          report: report,
          diagnostics: unresolved.map { |issue| diagnostic_for(issue) },
          summary: summary_for(report),
          details: unresolved.map(&:report_line),
          failure_message: "#{unresolved.size} unresolved EXPRESS link(s)",
        )
      end

      private

      def load_schema_manifest
        Expressir::SchemaManifest.from_file(manifest.to_s)
      rescue StandardError => e
        raise Error, "Error loading schemas file: #{e.message}"
      end

      def manifest_schema_paths(config)
        config.schemas.filter_map do |schema|
          path = schema.path.to_s
          path unless path.empty?
        end
      end

      def find_adoc_files
        if File.directory?(documents)
          Dir.glob(File.join(documents.to_s, "**", "*.adoc")).sort
        elsif File.file?(documents)
          [documents.to_s]
        else
          raise Error, "documents path not found: #{documents}"
        end
      end

      def extract_links(files)
        files.each_with_object({}) do |file, links_by_file|
          links = links_from_file(file)
          links_by_file[file] = links if links&.any?
        end
      end

      def links_from_file(file)
        content = File.read(file)
        content.scan(EXPRESS_LINK_PATTERN).flatten.uniq
      rescue StandardError
        nil
      end

      def validate_links(_config, exp_files, links_by_file)
        repository = Expressir::Express::Parser.from_files(exp_files)
        index = SchemaIndex.new(repository)
        LinkValidator.new(index).validate(links_by_file)
      end

      def summary_for(report)
        lines = ["Validation complete. Checked #{report.total_links} links."]
        if report.issues.empty?
          lines << "All links resolved successfully!"
        else
          lines << "Found #{report.issues.size} unresolved links:"
        end
        lines.join("\n")
      end

      def diagnostic_for(issue)
        GraphDiagnostic.error(
          "<<express:#{issue.link}>> — #{issue.reason}",
          code: "mxg:links/unresolved-link",
          channel: "links",
          origin: GraphOrigin.new(path: issue.file.to_s, line: issue.line),
          params: GraphRecord.from(
            "link" => issue.link,
            "reason" => issue.reason,
          ),
        )
      end
    end
  end
end

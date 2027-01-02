# frozen_string_literal: true

require "thor"
require "json"
require "fileutils"

module NextGraph
  # `mxg delivery ...` (#72): the delivery verification commands over a
  # built site directory — `verify` holds the site's link/fragment/shape
  # census against an expectations manifest and (optionally) a page
  # inventory baseline; `verify-published` runs the same verification over
  # an already-published artifact (a site directory or the shipped zip)
  # with no rebuild of the corpus.
  #
  # The verify report JSON (`--out`) has the delivery report shape the
  # expectations manifests (`srl-expectations.yaml`,
  # `part2-expectations.yaml`, `smol-expectations.yaml`) are stated
  # against; the same run's findings ride the typed GraphDiagnostic model
  # and its JSON / SARIF channels (`--format`, `--report`, `--sarif`).
  class DeliveryCommand < Thor
    namespace "delivery"

    def self.exit_on_failure?
      true
    end

    desc "verify SITE_DIR",
         "Verify a built delivery site: cross-file links and fragments " \
         "resolve, the diagnostic census, site inventory, page-shape " \
         "census, svgmap hotspots and the per-page inventory; enforces an " \
         "expectations manifest when given and fails on violations"
    option :expectations, type: :string,
                          desc: "YAML expectations manifest (thresholds)"
    option :out, type: :string,
                 desc: "write the verification report as JSON to this path"
    option :fragments, type: :boolean, default: true,
                       desc: "check cross-file fragments (--no-fragments: file existence only)"
    option :inventory_baseline, type: :string,
                                desc: "YAML per-page inventory baseline (page => imgs/links)"
    option :format, type: :string, default: "text",
                    desc: "diagnostics format: text | json | sarif | html"
    option :report, type: :string,
                    desc: "write the diagnostics report to FILE (format from extension)"
    option :sarif, type: :string,
                   desc: "write the diagnostics report as SARIF to FILE"
    option :json, type: :boolean,
                  desc: "print the verification report JSON on stdout"
    def verify(site_dir)
      path = File.expand_path(site_dir)
      raise Delivery::Error, "site directory not found: #{site_dir}" unless File.directory?(path)

      run_verify(path)
    end

    desc "verify-published ARTIFACT",
         "Verify the last published delivery artifact (a site directory or " \
         "the shipped zip) against an expectations manifest without " \
         "rebuilding the corpus (expectations-only change gate)"
    option :expectations, type: :string,
                          desc: "YAML expectations manifest (thresholds)"
    option :out, type: :string,
                 desc: "write the verification report as JSON to this path"
    option :fragments, type: :boolean, default: true,
                       desc: "check cross-file fragments (--no-fragments: file existence only)"
    option :inventory_baseline, type: :string,
                                desc: "YAML per-page inventory baseline (page => imgs/links)"
    option :format, type: :string, default: "text",
                    desc: "diagnostics format: text | json | sarif | html"
    option :report, type: :string,
                    desc: "write the diagnostics report to FILE (format from extension)"
    option :sarif, type: :string,
                   desc: "write the diagnostics report as SARIF to FILE"
    option :json, type: :boolean,
                  desc: "print the verification report JSON on stdout"
    def verify_published(artifact)
      Delivery::PublishedArtifact.with_site(artifact) do |site_dir|
        run_verify(site_dir)
      end
    end

    desc "plan",
         "Enumerate parts from the collection manifest and write plan.json " \
         "(per-part identity, input inventory, doc/deps content hashes)"
    option :collection, type: :string, default: "collection-resources.yml",
                        desc: "collection manifest listing one docref per part, relative to --repo-root"
    option :repo_root, type: :string, default: ".",
                       desc: "repository root"
    option :out, type: :string, required: true,
                 desc: "output plan.json path"
    def plan
      result = Delivery::Plan.new(
        repo_root: options[:repo_root],
        collection: options[:collection],
        out: options[:out],
      ).generate
      puts "Planned #{result.parts_count} parts from #{result.source_collection}"
    end

    desc "pack PART",
         "Capture a part's built _site/ into a stitcher-ready bundle: " \
         "normalize the per-doc layout, scan anchors and unresolved-eref " \
         "spans, copy the owned schema attachments and write bundle.json"
    option :srl_build_base, type: :string,
                            desc: "SRL build base holding plan.json and wt/<part>/_site (default: $SRL_BUILD_BASE or ~/work/srl-build)"
    option :repo_root, type: :string, default: ".",
                       desc: "repository root holding the part's collection.yml"
    option :skip_layout, type: :boolean, default: false,
                         desc: "skip layout normalization (assume already done)"
    def pack(part)
      result = Delivery::Pack.new(
        part: part,
        srl_build_base: options[:srl_build_base] || ENV["SRL_BUILD_BASE"] ||
          File.expand_path("~/work/srl-build"),
        repo_root: options[:repo_root],
        skip_layout: options[:skip_layout],
      ).pack
      puts "Packed #{part}: #{result.iso_name} into #{result.bundle_dir}"
    end

    desc "stitch BUNDLES_DIR",
         "Merge per-part bundles (each bundle.json + site/) into one _site/, " \
         "resolving every unresolved-eref span through the anchor/doc/" \
         "attachment registries and writing the audit records and index"
    option :plan, type: :string, required: true,
                  desc: "plan.json (part inventory: part_dir + doc_id per part)"
    option :out, type: :string, required: true,
                  desc: "output merged _site directory"
    option :assets, type: :string,
                    desc: "directory with srl_index.html, images/, sys/ frame-navigation assets"
    option :inject, type: :string, banner: "PART_DIR",
                    desc: "rebuilding one part: validate the link-signature invariants before stitching"
    option :source_repo, type: :string, default: "wg12-step",
                         desc: "source repository name recorded in build-info.json"
    option :source_commit, type: :string,
                           desc: "commit SHA recorded in build-info.json"
    option :source_branch, type: :string,
                           desc: "branch recorded in build-info.json"
    def stitch(bundles_dir)
      result = Delivery::Stitcher.new(
        bundles_dir: bundles_dir,
        plan_path: options[:plan],
        out_dir: options[:out],
        assets_dir: options[:assets],
        inject: options[:inject],
        source_repo: options[:source_repo],
        source_commit: options[:source_commit],
        source_branch: options[:source_branch],
      ).stitch
      puts "Stitched #{result.parts.size} into #{options[:out]}: " \
           "#{result.resolved} ok, #{result.broken} broken, " \
           "#{result.svgmaps_bound} svgmap hotspots bound"
    end

    desc "resolve-fragments SITE_DIR",
         "Assembly-time cross-page fragment resolution: repoint same-page " \
         "fragment hrefs whose target renders on exactly one other page of " \
         "the stitched site; ambiguous matches are left untouched"
    def resolve_fragments(site_dir)
      result = Delivery::CrossPageFragments.new(site_dir).repair
      puts "Fragments: #{result.own} own-page fine, " \
           "#{result.remapped} remapped cross-page, " \
           "#{result.ambiguous} ambiguous left, " \
           "#{result.unresolved} unresolved"
    end

    desc "bind-svgmaps SCHEMA_DOCS_DIR",
         "Assembly-time svgmap hotspot binding: rewrite the schema doc " \
         "pages' ordinal svgmap hotspots onto the owning schema pages " \
         "using the presentation XML and the schema_docs anchor index"
    def bind_svgmaps(docs_dir)
      result = Delivery::SvgmapBinder.new(docs_dir).bind
      puts "Svgmaps: #{result.bound} hotspots bound over " \
           "#{result.pages} schema pages"
    end

    desc "frame-nav SITE_DIR",
         "Post-process a stitched site for frame navigation: strip the " \
         "index chrome, build the top-level index, wire onclick index " \
         "links, inject the frameset script and add target attributes"
    def frame_nav(site_dir)
      Delivery::FrameNav.new(site_dir).process
      puts "Frame navigation applied to #{site_dir}"
    end

    desc "publish SITE_DIR CI_REPO",
         "Publish a merged site into a wg12-ci checkout on a matching " \
         "branch (orphan branch when absent), commit and push"
    option :branch, type: :string, required: true,
                    desc: "branch to publish to (main/master are refused)"
    option :source_repo, type: :string, default: "wg12-step",
                         desc: "source repository name"
    option :source_commit, type: :string,
                           desc: "source commit SHA"
    def publish(site_dir, ci_repo)
      result = Delivery::Publisher.new(
        site_dir: site_dir,
        ci_repo: ci_repo,
        branch: options[:branch],
        source_repo: options[:source_repo],
        source_commit: options[:source_commit],
      ).publish
      if result.changed
        puts "Published #{result.branch} @ #{result.commit[0, 8]}"
      else
        puts "No changes to publish on #{result.branch}"
      end
    end

    no_commands do
      def self.format_names
        %w[text json sarif html]
      end

      def run_verify(site_dir)
        outcome = build_outcome(site_dir)
        write_reports(outcome)
        emit(outcome)
        fail_on(outcome)
      end

      def build_outcome(site_dir)
        Delivery::Verifier.new(
          site_dir,
          expectations: load_expectations,
          check_fragments: options[:fragments] != false,
          inventory_baseline: load_baseline,
        ).verify
      end

      def load_expectations
        return unless options[:expectations]

        Delivery::Expectations.load(options[:expectations])
      end

      def load_baseline
        return unless options[:inventory_baseline]

        Delivery::PageInventory.load_baseline(
          File.read(File.expand_path(options[:inventory_baseline]))
        )
      rescue SystemCallError => e
        raise Delivery::Error,
              "inventory baseline cannot be read: #{options[:inventory_baseline]}: #{e.message}"
      end

      def write_reports(outcome)
        if options[:out]
          write_file(options[:out], outcome.report.render_json)
        end
        write_file(options[:sarif], diagnostics_report(outcome).render_sarif) if options[:sarif]
        if options[:report]
          format = machine_format?(options[:format]) ? options[:format] : format_from_path(options[:report])
          write_file(options[:report], render_diagnostics(outcome, format))
        end
      end

      def emit(outcome)
        if options[:json]
          puts outcome.report.render_json
          return
        end
        format = format_or_error(options[:format])
        if machine_format?(format)
          puts render_diagnostics(outcome, format)
          return
        end
        puts outcome.summary
        outcome.diagnostics.each { |diagnostic| puts diagnostic.to_s }
        puts "verify: ok" if outcome.passed?
      end

      def fail_on(outcome)
        return if outcome.passed?

        error = Delivery::Error.new(outcome.failure_message,
                                    code: "mxg:delivery/verify-failed")
        error.diagnostics = outcome.diagnostics
        raise error
      end

      def diagnostics_report(outcome)
        GraphDiagnosticReport.new(diagnostics: outcome.diagnostics,
                                  config_paths: [])
      end

      def render_diagnostics(outcome, format)
        report = diagnostics_report(outcome)
        case format.to_s
        when "json" then report.render_json
        when "sarif" then report.render_sarif
        when "html" then report.render_html
        else report.render_text
        end
      end

      def format_or_error(value)
        format = value.to_s.strip.downcase
        format = "text" if format.empty?
        return format if self.class.format_names.include?(format)

        raise Delivery::Error,
              "unknown diagnostics format #{value.inspect} (choose from #{self.class.format_names.join(', ')})"
      end

      def format_from_path(path)
        name = path.to_s.downcase
        return "sarif" if name.end_with?(".sarif", ".sarif.json")
        return "json" if name.end_with?(".json")
        return "html" if name.end_with?(".html", ".htm")

        "text"
      end

      def machine_format?(format)
        %w[json sarif html].include?(format.to_s)
      end

      def write_file(path, content)
        expanded = File.expand_path(path)
        FileUtils.mkdir_p(File.dirname(expanded))
        File.write(expanded, content)
        expanded
      end
    end
  end
end

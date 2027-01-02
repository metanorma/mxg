# frozen_string_literal: true

require "erb"
require "fileutils"
require "json"
require "pathname"
require "time"
require "leptris"

module NextGraph
  module Delivery
    # The stitch outcome: resolved/broken cross-document xref counts, the
    # stitched parts and the svgmap hotspots bound at assembly time.
    StitchResult = Struct.new(:resolved, :broken, :parts, :svgmaps_bound,
                              keyword_init: true)

    # Merge independently rendered per-part bundles into a single _site/,
    # rewriting each part's <span class="unresolved-eref"
    # data-bibitemid="…"> markers into cross-document <a href> elements
    # resolved through anchor, document and attachment registries built
    # from every bundle in the merge.
    #
    # The stitch is atomic: everything lands in <out>.tmp, and the swap
    # to <out> happens only after every step succeeded.
    class Stitcher
      # `<scope>_ISO_<docid>_<year>_…`: the scope is the lowercase
      # identifier prefix. For docs published as IS the suffix is
      # `_ISO_10303-43_2025_…`; for DIS/TS a docstage prefix appears
      # between `_ISO_` and the docid.
      ANCHOR_SCOPE_PATTERN =
        /\A([a-z][a-z0-9_]*(?:\.[a-z0-9_.]+)?)_ISO_(?:[A-Z]+_)?[A-Za-z0-9-]+_[0-9]+(?:_ISO_.+)?\z/

      # `express_<scope>_ISO_…`: schema/entity references.
      EXPRESS_BIBID_PATTERN = /\Aexpress_([a-z][a-z0-9_]*(?:\.[a-z0-9_.]+)?)_ISO_/

      # `<schema>.html_ISO_…` / `<schema>.exp_ISO_…`: attachment refs.
      ATTACHMENT_BIBID_PATTERN = /\A([a-z][a-z0-9_]*\.(?:html|exp))_ISO_/

      # Document-level bibitemid, both observed forms:
      # `ISO_<docid>_ISO_…` and the relaton-style `iso<docnum>-<part>_ISO_…`.
      DOC_LEVEL_BIBID_PATTERN =
        /\A(?:ISO_(?<a>[A-Za-z0-9-]+)|iso(?<b>\d+-\d+))_ISO_/

      SHARED_DIRS = %w[schema_docs plain_schemas].freeze
      FRAME_ASSETS = %w[srl_index.html].freeze
      FRAME_ASSET_DIRS = %w[images sys].freeze

      Registries = Struct.new(:anchors, :docs, :attachments)
      Rewrite = Struct.new(:resolved, :broken, :rewrites, :broken_records,
                           keyword_init: true)

      def initialize(bundles_dir:, plan_path:, out_dir:, assets_dir: nil,
                     inject: nil, source_repo: "wg12-step",
                     source_commit: nil, source_branch: nil)
        @bundles_dir = Pathname.new(bundles_dir)
        @plan = PlanDocument.from_json(File.read(plan_path))
        @out_dir = Pathname.new(out_dir)
        @assets_dir = assets_dir && Pathname.new(assets_dir)
        @inject = inject
        @source_repo = source_repo
        @source_commit = source_commit
        @source_branch = source_branch
      end

      def stitch
        bundles = load_bundles
        raise Error, "No bundles loaded — nothing to stitch" if bundles.empty?

        validate_injection(@inject, bundles) if @inject
        registries = build_registries(bundles)
        out_tmp = stage_merged_site(bundles)
        svgmaps_bound = bind_svgmaps(out_tmp)
        registries.attachments = build_attachment_registry(out_tmp)
        rewrite = patch_xrefs(out_tmp, registries)
        write_merged_index(out_tmp, bundles)
        copy_frame_assets(out_tmp)
        write_collection_errors(out_tmp, bundles, rewrite)
        write_build_info(out_tmp, bundles)
        write_stitch_summary(out_tmp, bundles, registries, rewrite)
        write_reorganization_log(out_tmp, bundles)
        atomic_swap(out_tmp)
        StitchResult.new(resolved: rewrite.resolved, broken: rewrite.broken,
                         parts: bundles.keys.sort,
                         svgmaps_bound: svgmaps_bound)
      end

      private

      def load_bundles
        @plan.parts.each_with_object({}) do |entry, result|
          part_dir = entry.part_dir
          path = @bundles_dir / part_dir / "bundle.json"
          result[part_dir] = Bundle.from_json(path.read) if path.exist?
        end
      end

      # -- registries --------------------------------------------------

      def build_registries(bundles)
        anchors = {}
        docs = {}
        bundles.each do |part_dir, bundle|
          iso_name = bundle.iso_name
          index_anchors(bundle).each do |file, anchor|
            scope = anchor_scope(anchor)
            anchors[scope] ||= [iso_name, file, anchor] if scope
          end
          entry = @plan.part(part_dir)
          docs["ISO_#{entry.doc_id}"] = iso_name if entry
        end
        Registries.new(anchors, docs, {})
      end

      def index_anchors(bundle)
        (bundle.anchors || {}).flat_map do |file, list|
          Array(list).map { |anchor| [file, anchor] }
        end
      end

      def anchor_scope(anchor)
        ANCHOR_SCOPE_PATTERN.match(anchor)&.[](1)
      end

      def build_attachment_registry(out_dir)
        registry = {}
        schema_docs = out_dir / "schema_docs"
        schema_docs.glob("**/doc_*.html").sort.each do |html|
          stem = html.basename.to_s.delete_suffix(".html")
          key = "#{stem.delete_prefix('doc_')}.html"
          registry[key] = [nil, html.relative_path_from(out_dir).to_s, nil]
        end
        plain = out_dir / "plain_schemas"
        plain.glob("**/*.exp").sort.each do |exp|
          registry[exp.basename.to_s] =
            [nil, exp.relative_path_from(out_dir).to_s, nil]
        end
        registry
      end

      def resolve_bibitemid(bibitemid, registries)
        return nil if bibitemid.nil? || bibitemid.empty?

        if (match = EXPRESS_BIBID_PATTERN.match(bibitemid))
          return registries.anchors[match[1]]
        end
        if (match = ATTACHMENT_BIBID_PATTERN.match(bibitemid))
          return registries.attachments[match[1]]
        end

        doc_level_target(bibitemid, registries)
      end

      def doc_level_target(bibitemid, registries)
        match = DOC_LEVEL_BIBID_PATTERN.match(bibitemid) or return nil
        docid_key = match[:a] ? "ISO_#{match[:a]}" : "ISO_#{match[:b]}"
        iso = registries.docs[docid_key] or return nil
        [iso, "#{iso}_index.html", nil]
      end

      # -- merge + rewrite ----------------------------------------------

      # The shards bind their schema pages' svgmap hotspots shard-locally
      # and stamp the ones this tree lacks (another shard's schema); the
      # merged tree sees every schema page, so the stamped remainder binds
      # here.
      def bind_svgmaps(out_dir)
        docs = out_dir.join("schema_docs")
        return 0 unless docs.directory?

        SvgmapBinder.new(docs).bind.bound
      end

      def stage_merged_site(bundles)
        out_tmp = out_tmp_dir
        FileUtils.rm_rf(out_tmp)
        FileUtils.mkdir_p(out_tmp)
        bundles.each do |part_dir, bundle|
          merge_bundle(part_dir, bundle, out_tmp)
        end
        out_tmp
      end

      def merge_bundle(part_dir, bundle, out_tmp)
        src_site = @bundles_dir / part_dir / "site"
        iso_dir = src_site / bundle.iso_name
        FileUtils.cp_r(iso_dir, out_tmp / bundle.iso_name) if iso_dir.exist?
        SHARED_DIRS.each do |shared|
          src = src_site / shared
          merge_tree(src, out_tmp / shared) if src.exist?
        end
      end

      def patch_xrefs(out_dir, registries)
        records = []
        rewrites = []
        html_files(out_dir).each do |html_file|
          patch_file_xrefs(html_file, out_dir, registries, records, rewrites)
        end
        write_broken_xrefs(out_dir, records)
        write_xref_rewrite_table(out_dir, rewrites)
        Rewrite.new(resolved: rewrites.size, broken: records.size,
                    rewrites: rewrites, broken_records: records)
      end

      # Returns the number of resolved spans in this file; broken spans
      # are recorded as audit entries.
      def patch_file_xrefs(html_file, out_dir, registries, records, rewrites)
        owning_iso = infer_owning_iso(html_file, out_dir)
        doc = Leptris::XML.parse_html(html_file.read)
        resolved = 0
        doc.css("span.unresolved-eref").each do |span|
          bibitemid = span["data-bibitemid"].to_s
          target = resolve_bibitemid(bibitemid, registries)
          if target.nil?
            records << broken_record(html_file, out_dir, span)
            next
          end
          href = target_href(owning_iso, target)
          rewrites << XrefRewriteEntry.new(
            source_file: html_file.relative_path_from(out_dir).to_s,
            bibitemid: bibitemid,
            href: href,
            display_text: span.text.to_s.strip,
          )
          span.replace(resolved_link(href, span.text))
          resolved += 1
        end
        html_file.write(doc.to_html) if resolved.positive?
        resolved
      end

      def target_href(owning_iso, target)
        target_iso, target_file, target_anchor = target
        href = link_href(owning_iso, target_iso, target_file)
        href = "#{href}##{target_anchor}" if target_anchor
        href
      end

      def broken_record(html_file, out_dir, span)
        BrokenXrefEntry.new(
          source_file: html_file.relative_path_from(out_dir).to_s,
          bibitemid: span["data-bibitemid"].to_s,
          display_text: span.text.to_s.strip,
        )
      end

      def resolved_link(href, text)
        "<a href=\"#{ERB::Util.html_escape(href)}\" " \
          "class=\"resolved-eref\">#{ERB::Util.html_escape(text)}</a>"
      end

      def link_href(owning_iso, target_iso, target_file)
        return "../#{target_file}" if target_iso.nil?
        return target_file.to_s if owning_iso == target_iso

        "../#{target_iso}/#{target_file}"
      end

      def html_files(out_dir)
        Dir.glob("#{out_dir}/**/*.html")
           .reject { |path| path.end_with?(".err.html") }
           .sort.map { |path| Pathname.new(path) }
      end

      def infer_owning_iso(html_file, out_dir)
        first = html_file.relative_path_from(out_dir).to_s
                         .split(File::SEPARATOR)[0].to_s
        first.start_with?("ISO_") ? first : ""
      end

      def merge_tree(src, dst)
        FileUtils.mkdir_p(dst)
        src.each_child do |entry|
          target = dst / entry.basename
          next if target.exist? && entry.file?

          if entry.directory?
            merge_tree(entry, target)
          else
            FileUtils.cp(entry, target)
          end
        end
      end

      # -- synthesized artifacts ----------------------------------------

      def write_merged_index(out_dir, bundles)
        rows = @plan.parts.filter_map do |entry|
          bundle = bundles[entry.part_dir] or next
          iso_name = bundle.iso_name
          %(<li><a href="#{iso_name}/#{iso_name}_index.html">#{iso_name}</a></li>)
        end
        html = <<~HTML
          <!DOCTYPE html>
          <html><head>
          <meta charset="utf-8"/>
          <title>STEP Resources Library</title>
          </head><body>
          <h1>STEP Resources Library</h1>
          <ul>
          #{rows.join("\n")}
          </ul>
          </body></html>
        HTML
        (out_dir / "index.html").write(html)
      end

      def copy_frame_assets(out_dir)
        return unless @assets_dir&.exist?

        FRAME_ASSETS.each do |name|
          src = @assets_dir / name
          FileUtils.cp(src, out_dir / name) if src.exist?
        end
        FRAME_ASSET_DIRS.each do |name|
          src = @assets_dir / name
          next unless src.directory?

          dst = out_dir / name
          FileUtils.rm_rf(dst)
          FileUtils.cp_r(src, dst)
        end
      end

      def write_collection_errors(out_dir, bundles, rewrite)
        warnings = bundles.values.flat_map do |bundle|
          Array((bundle.errors || {}).fetch("build_warnings", []))
            .map { |warning| [bundle.iso_name, warning] }
        end
        rows = Array(rewrite.broken_records).map { |entry| xref_error_row(entry) } +
          warnings.map { |iso, warning| error_row(iso, "Build warning", warning) }
        html = error_page_html(rows, rewrite, warnings.size)
        (out_dir / "collection-errors.html").write(html)
      end

      def xref_error_row(entry)
        iso = entry.source_file.to_s.split("/", 2)[0].to_s
        detail = "bibitemid=#{entry.bibitemid.to_s[0, 140]} " \
                 "text=#{entry.display_text.to_s.inspect}"
        error_row(iso, "Unresolved cross-doc xref", detail)
      end

      def error_row(iso, klass, detail)
        cell = iso.empty? ? "&nbsp;" : ERB::Util.html_escape(iso)
        "<tr><td>#{cell}</td><td>#{klass}</td>" \
          "<td><code>#{ERB::Util.html_escape(detail)}</code></td></tr>"
      end

      def error_page_html(rows, rewrite, warning_count)
        <<~HTML
          <!DOCTYPE html>
          <html><head><meta charset="utf-8"/><title>SRL Collection Errors</title>
          <style>body{font-family:sans-serif;margin:1em}table{border-collapse:collapse;width:100%}
          th,td{border:1px solid #ccc;padding:.3em .6em;text-align:left;vertical-align:top}
          th{background:#f0f0f0}code{word-break:break-all}</style>
          </head><body>
          <h1>SRL Collection Errors</h1>
          <p>Aggregated from per-bundle build warnings and unresolved cross-document references.</p>
          <p><strong>#{rewrite.resolved}</strong> cross-doc xrefs resolved, <strong>#{rewrite.broken}</strong> unresolved,
             <strong>#{warning_count}</strong> build warnings.</p>
          <table>
          <tr><th>Document</th><th>Class</th><th>Detail</th></tr>
          #{rows.join("\n")}
          </table>
          </body></html>
        HTML
      end

      def write_build_info(out_dir, bundles)
        info = BuildInfo.new(
          source_repo: @source_repo,
          source_commit: @source_commit || @plan.build_commit || "unknown",
          source_branch: @source_branch || "unknown",
          build_timestamp: Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
          build_result: "SUCCESSFUL",
          parts_count: bundles.size,
          stitcher: "mxg delivery stitch",
        )
        (out_dir / "build-info.json").write(info.render_json)
      end

      def write_stitch_summary(out_dir, bundles, registries, rewrite)
        summary = StitchSummary.new(
          version: 1,
          stitch_timestamp: Time.now.utc.iso8601,
          build_commit: @plan.build_commit,
          inject_target: @inject,
          parts_stitched: bundles.keys.sort,
          anchor_registry_size: registries.anchors.size,
          doc_registry_size: registries.docs.size,
          xrefs_resolved: rewrite.resolved,
          xrefs_broken: rewrite.broken,
        )
        (out_dir / "stitch_summary.json").write(summary.render_json)
      end

      def write_broken_xrefs(out_dir, records)
        payload = BrokenXrefs.new(version: 1, count: records.size,
                                  entries: records)
        (out_dir / "broken_xrefs.json").write(payload.render_json)
      end

      def write_xref_rewrite_table(out_dir, rewrites)
        payload = XrefRewriteTable.new(version: 1, count: rewrites.size,
                                       entries: rewrites)
        (out_dir / "xref_rewrite_table.json").write(payload.render_json)
      end

      def write_reorganization_log(out_dir, bundles)
        entries = bundles.map do |part_dir, bundle|
          ReorganizationEntry.new(
            part_dir: part_dir,
            iso_name: bundle.iso_name,
            sections: Array(bundle.sections),
            schema_docs: Array(bundle.schema_docs),
            plain_schemas: Array(bundle.plain_schemas),
          )
        end
        payload = ReorganizationLog.new(version: 1, entries: entries)
        (out_dir / "reorganization_log.json").write(payload.render_json)
      end

      def out_tmp_dir
        @out_dir.parent / "#{@out_dir.basename}.tmp"
      end

      def atomic_swap(out_tmp)
        old = @out_dir.parent / "#{@out_dir.basename}.old"
        FileUtils.rm_rf(old)
        @out_dir.exist? and FileUtils.mv(@out_dir, old)
        FileUtils.mv(out_tmp, @out_dir)
        FileUtils.rm_rf(old)
      end

      # -- inject invariants --------------------------------------------

      def validate_injection(part_dir, bundles)
        new_bundle = bundles[part_dir] or
          raise Error, "inject #{part_dir}: no current bundle loaded"
        prev_bundle = prev_bundle_for(part_dir)
        failures = injection_failures(part_dir, bundles, prev_bundle,
                                      new_bundle)
        raise Error, "inject #{part_dir} rejected:\n#{failures.join("\n")}" if failures.any?
      end

      def prev_bundle_for(part_dir)
        path = @bundles_dir / part_dir / "bundle.json.previous"
        path.exist? ? Bundle.from_json(path.read) : nil
      end

      def injection_failures(part_dir, bundles, prev_bundle, new_bundle)
        failures = []
        if prev_bundle && new_bundle.iso_name != prev_bundle.iso_name
          failures << identity_failure(prev_bundle, new_bundle)
        end
        failures.concat(anchor_regression_failure(part_dir, bundles,
                                                  prev_bundle, new_bundle))
        failures.concat(unresolvable_reference_failure(
                          bundles, new_bundle
                        ))
        failures
      end

      def identity_failure(prev_bundle, new_bundle)
        "identity: iso_name changed from #{prev_bundle.iso_name.inspect} " \
          "to #{new_bundle.iso_name.inspect}; a full re-stitch is required."
      end

      def anchor_regression_failure(part_dir, bundles, prev_bundle, new_bundle)
        return [] unless prev_bundle

        consumed = consumed_scopes(part_dir, bundles, prev_bundle)
        dropped = consumed - bundle_scopes(new_bundle)
        return [] if dropped.empty?

        ["anchor regression: #{dropped.size} scope(s) consumed by other parts " \
         "are missing from the new bundle. Examples: #{dropped.sort.first(5)}"]
      end

      def consumed_scopes(part_dir, bundles, prev_bundle)
        prev_scopes = bundle_scopes(prev_bundle)
        bundles.filter_map do |other, other_bundle|
          next if other == part_dir

          other_bundle.unresolved_xrefs.to_a
            .map { |xref| scope_from_bibitemid(xref.bibitemid.to_s) }
            .select { |scope| scope && prev_scopes.include?(scope) }
        end.flatten.uniq
      end

      def unresolvable_reference_failure(bundles, new_bundle)
        all_scopes = bundles.values.flat_map { |bundle| bundle_scopes(bundle) }.uniq
        anomalies = new_bundle.unresolved_xrefs.to_a.filter_map do |xref|
          unresolvable_scope(xref, all_scopes)
        end
        return [] if anomalies.empty?

        sample = anomalies.first(3).map { |xref| xref.bibitemid.to_s[0, 80] }
        ["unresolvable new references: #{anomalies.size} bibitemid(s) target " \
         "schemas not owned by any SRL part. Examples: #{sample}"]
      end

      def unresolvable_scope(unresolved, all_scopes)
        match = EXPRESS_BIBID_PATTERN.match(unresolved.bibitemid.to_s) or return nil
        scope = match[1]
        return nil if all_scopes.include?(scope)

        schema = scope.split(".", 2)[0]
        return nil if all_scopes.any? { |item| item.split(".", 2)[0] == schema }

        unresolved
      end

      def bundle_scopes(bundle)
        (bundle.anchors || {}).values.flatten
                         .filter_map { |anchor| anchor_scope(anchor) }.uniq
      end

      def scope_from_bibitemid(bibitemid)
        EXPRESS_BIBID_PATTERN.match(bibitemid)&.[](1)
      end
    end
  end
end

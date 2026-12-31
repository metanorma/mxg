# frozen_string_literal: true

require "fileutils"
require "json"
require "pathname"
require "time"
require "psych"
require "leptris"

module NextGraph
  module Delivery
    # Capture a part's independently rendered _site/ into a
    # stitcher-ready bundle (bundle.json + site/), fusing the layout
    # normalization into one idempotent pass:
    #
    # 1. Normalize the flat document.xml.<N> render into a per-doc
    #    directory (<docid>_section_<N>.html …), rewriting intra-site
    #    hrefs to the new layout.
    # 2. Scan anchors (every id attribute) and unresolved-eref spans
    #    through Leptris.
    # 3. Determine the schemas the part owns from its collection.yml.
    # 4. Copy the per-doc dir, owned schema_docs/ dirs, and
    #    plain_schemas/ into <base>/parts/<part>/site/.
    # 5. Write <base>/parts/<part>/bundle.json for the stitcher.
    #
    # The per-doc directory name is parsed from the docid the corpus's
    # own bibdata declares (id tokens joined with underscores, prefixed
    # with the upcased docid type when the id carries no alphabetic
    # prefix token).
    class Pack
      # The collection-processed suffix bibitemids carry
      # (`_ISO_<doc>_<doc>_<section>`); stripped before schema/entity
      # parsing.
      BIBITEMID_SUFFIX_PATTERN = /_ISO_[A-Za-z0-9_-]+_ISO_[A-Za-z0-9_-]+_.+\z/
      BARE_BIBITEMID_PATTERN = /\Aexpress_([a-z][a-z0-9_]*?)(?:\.(.+))?\z/
      SECTION_FILE_PATTERN = /\Adocument(?:\.\d+)?\.xml\.(\d+)\.html\z/
      SECTION_ERR_FILE_PATTERN = /\Adocument(?:\.\d+)?\.xml\.(\d+)\.err\.html\z/

      # The schema-link fixups: every schema_docs/plain_schemas href needs
      # one more `../` once the referencing file moves from _site/ into
      # the per-doc directory.
      SCHEMA_LINK_FIXUPS = [
        [%r{href="\.\./\.\./schema_docs/([^/]+)/([^"]+)"},
         'href="../schema_docs/\1/\2"'],
        [%r{href="\.\./\.\./plain_schemas/(resources|modules)/([^/]+)/([^"]+)"},
         'href="../plain_schemas/\1/\2/\3"'],
        [%r{href="schema_docs/([^/]+)/([^"]+)"}, 'href="../schema_docs/\1/\2"'],
        [%r{href="plain_schemas/(resources|modules)/([^/]+)/([^"]+)"},
         'href="../plain_schemas/\1/\2/\3"'],
      ].freeze

      Result = Struct.new(:bundle_dir, :iso_name, keyword_init: true)

      attr_reader :base, :repo_root

      def initialize(part:, srl_build_base:, repo_root:, skip_layout: false)
        @part = part
        @base = Pathname.new(File.expand_path(srl_build_base))
        @repo_root = Pathname.new(File.expand_path(repo_root))
        @skip_layout = skip_layout
      end

      def pack
        plan = load_plan
        entry = plan_entry(plan)
        site = check_worktree_site
        coll_path = part_collection_path(entry)
        identity = Plan.identity(coll_path.parent)

        puts "Packing bundle for #{@part} (expected #{entry.iso_name})"
        iso_dir = ensure_layout(site, identity)
        iso_name = iso_dir.basename.to_s
        note_iso_name_mismatch(entry, iso_name)

        anchors, unresolved_xrefs, sections = scan_sections(iso_dir)
        puts "  sections:         #{sections.size}"
        puts "  anchors (total):  #{anchors.values.sum(&:size)}"
        puts "  unresolved xrefs: #{unresolved_xrefs.size}"

        schema_docs, plain_schema_files = owned_attachments(coll_path)
        puts "  schemas attached: #{schema_docs.size}"

        bundle_dir = copy_artifacts(site, iso_dir, schema_docs)
        write_bundle(plan, bundle_dir, entry, identity, iso_name, sections,
                     schema_docs, plain_schema_files, anchors, unresolved_xrefs)
        puts "Bundle ready: #{bundle_dir}"
        Result.new(bundle_dir: bundle_dir.to_s, iso_name: iso_name)
      end

      private

      # -- inputs -------------------------------------------------------

      def plan_path
        base / "plan.json"
      end

      def load_plan
        raise Error, "Plan not found: #{plan_path} (run `mxg delivery plan` first)" unless
          plan_path.exist?

        PlanDocument.from_json(plan_path.read)
      end

      def plan_entry(plan)
        entry = plan.part(@part)
        raise Error, "Part '#{@part}' not in plan (#{plan_path})" unless entry

        entry
      end

      def worktree_site
        base / "wt" / @part / "_site"
      end

      def check_worktree_site
        raise Error, "Worktree not found: #{worktree_site.parent}" unless
          worktree_site.parent.exist?
        raise Error, "_site/ not found in #{worktree_site.parent} (build failed?)" unless
          worktree_site.exist?

        worktree_site
      end

      def part_collection_path(entry)
        repo_root / entry.source_dir / "collection.yml"
      end

      # -- layout normalization -----------------------------------------

      def ensure_layout(site, identity)
        rendered = rendered_doc_name(identity)
        if (existing = find_part_subdir(site, identity, rendered))
          puts "[skip] layout normalization already done"
          return existing
        end
        raise Error, no_subdir_error(site) if @skip_layout

        mapping = build_file_mapping(site, rendered)
        rewrite_hrefs(site, mapping)
        move_files(site, mapping, site / rendered)
        apply_schema_fixups_dir(site / rendered)

        find_part_subdir(site, identity, rendered) ||
          raise(Error, no_subdir_error(site))
      end

      def no_subdir_error(site)
        "No <PREFIX>_<docid>_<year>/ subdir found in #{site} for #{@part}"
      end

      # The per-doc directory name, parsed from the bibdata-declared
      # docid: id tokens joined with underscores; when the id carries no
      # alphabetic prefix token, the upcased docid type prefixes it.
      def rendered_doc_name(identity)
        doc_id = identity.doc_id.to_s
        tokens = doc_id.split
        body =
          if tokens.first&.match?(/\A[A-Za-z]+\z/)
            [tokens.first.upcase, *tokens.drop(1)].join("_")
          else
            [identity.docid_type.to_s.upcase, doc_id].reject(&:empty?).join("_")
          end
        "#{body}_#{identity.year}"
      end

      def find_part_subdir(site, identity, rendered)
        return nil unless site.exist?

        doc_key = identity.doc_id.to_s.gsub(/\s+/, "_")
        year = identity.year.to_s
        pattern = /\A[A-Z]+_#{Regexp.escape(doc_key)}_#{Regexp.escape(year)}\z/
        site.children.find do |child|
          child.directory? &&
            (pattern.match?(child.basename.to_s) ||
             child.basename.to_s == rendered)
        end
      end

      def build_file_mapping(site, rendered)
        mapping = {}
        site.children.sort.each do |file|
          next unless file.file?

          add_section_mapping(mapping, file.basename.to_s, rendered)
        end
        add_index_mapping(mapping, doc_index_file(site), rendered)
        mapping
      end

      # document.xml.<N>.html sections and their .err.html siblings become
      # <rendered>_section_<N>[.err].html.
      def add_section_mapping(mapping, name, rendered)
        if (match = SECTION_FILE_PATTERN.match(name))
          mapping[name] = "#{rendered}_section_#{match[1]}.html"
        elsif (match = SECTION_ERR_FILE_PATTERN.match(name))
          mapping[name] = "#{rendered}_section_#{match[1]}.err.html"
        end
        mapping
      end

      def add_index_mapping(mapping, index, rendered)
        return mapping unless index

        name = index.basename.to_s
        mapping[name] = "#{rendered}_index.html" unless name == "#{rendered}_index.html"
        mapping
      end

      # The top-level *_index.html produced by the single-document render.
      def doc_index_file(site)
        candidates = site.children.select do |child|
          child.file? && child.basename.to_s.end_with?("_index.html")
        end
        if candidates.size > 1
          names = candidates.map { |c| c.basename.to_s }.join(", ")
          raise Error, "Multiple per-doc index files in #{site}: #{names}"
        end

        candidates.first
      end

      # Swap every old document/index filename href for its new name,
      # preserving the optional `./` prefix, any `#fragment`, and the
      # quote style.
      def swap_hrefs(content, mapping)
        mapping.each do |old, new|
          content = content.gsub(
            /(href=["'])(\.\/)?(#{Regexp.escape(old)})(#[^"']*)?(["'])/,
          ) do
            match = Regexp.last_match
            "#{match[1]}#{match[2]}#{new}#{match[4]}#{match[5]}"
          end
        end
        content
      end

      def apply_schema_fixups(content)
        SCHEMA_LINK_FIXUPS.each do |pattern, replacement|
          content = content.gsub(pattern, replacement)
        end
        content
      end

      # Filename swaps over the flat top level and schema_docs/, the files
      # move into the per-doc dir, then the schema-link fixups run on the
      # moved files from their new depth.
      def rewrite_hrefs(site, mapping)
        swap_targets = (site.children.select do |child|
          child.file? && child.basename.to_s.end_with?(".html")
        end + Dir.glob("#{site}/schema_docs/**/*.html")
          .map { |path| Pathname.new(path) }).uniq.sort
        swap_targets.each do |file|
          rewrite_file(file) { |content| swap_hrefs(content, mapping) }
        end
      end

      def move_files(site, mapping, target_dir)
        FileUtils.mkdir_p(target_dir)
        mapping.each do |old, new|
          src = site / old
          FileUtils.mv(src, target_dir / new) if src.exist?
        end
      end

      def apply_schema_fixups_dir(dir)
        return unless dir.exist?

        dir.children.select { |child| child.file? && child.basename.to_s.end_with?(".html") }
           .sort.each do |file|
          rewrite_file(file) { |content| apply_schema_fixups(content) }
        end
      end

      def rewrite_file(file)
        content = file.read
        rewritten = yield content
        file.write(rewritten) if rewritten != content
      end

      # -- scan ---------------------------------------------------------

      def scan_sections(iso_dir)
        anchors = {}
        unresolved_xrefs = []
        sections = []
        html_files(iso_dir).each do |html_file|
          name = html_file.basename.to_s
          next if name.end_with?(".err.html")

          sections << name
          scan_html_file(html_file, name, anchors, unresolved_xrefs)
        end
        [anchors, unresolved_xrefs, sections]
      end

      def html_files(dir)
        dir.children.select { |child| child.file? && child.basename.to_s.end_with?(".html") }
           .sort
      end

      def scan_html_file(html_file, name, anchors, unresolved_xrefs)
        doc = Leptris::XML.parse_html(html_file.read)
        anchors[name] = doc.css("[id]").filter_map { |element| element["id"] }
                           .reject(&:empty?).uniq.sort
        doc.css("span.unresolved-eref").each do |span|
          bibitemid = span["data-bibitemid"].to_s
          next if bibitemid.empty?

          schema, entity = parse_bibitemid(bibitemid)
          unresolved_xrefs << UnresolvedXref.new(
            source_file: name,
            bibitemid: bibitemid,
            schema_ref: schema,
            entity_ref: entity,
            display_text: span.text.to_s.strip,
            citeas: span["data-citeas"].to_s,
          )
        end
      end

      # Strip the collection-processed `_ISO_<doc>_<doc>_<section>` suffix,
      # then split an `express_<schema>[.<entity>]` bibitemid.
      def parse_bibitemid(bibitemid)
        bare = bibitemid.gsub(BIBITEMID_SUFFIX_PATTERN, "")
        match = BARE_BIBITEMID_PATTERN.match(bare)
        match ? [match[1], match[2]] : [nil, nil]
      end

      # -- owned schema attachments -------------------------------------

      def owned_attachments(coll_path)
        coll = Psych.safe_load(File.read(coll_path), aliases: true)
        part_dir = coll_path.parent
        schema_docs = []
        plain_schema_files = []
        Plan.walk_docrefs(coll["manifest"] || {}).each do |docref|
          ref = docref["fileref"]
          next unless ref.is_a?(String)

          collect_attachment(ref, part_dir, schema_docs, plain_schema_files)
        end
        [schema_docs.uniq.sort, plain_schema_files.uniq.sort]
      end

      def collect_attachment(ref, part_dir, schema_docs, plain_schema_files)
        if ref.end_with?(".exp")
          add_exp_attachment(ref, part_dir, schema_docs, plain_schema_files)
        elsif ref.end_with?(".html") && (match = %r{schema_docs/([^/]+)/}.match(ref))
          schema_docs << match[1]
        end
      end

      # .exp filerefs resolve to their source through Plan's
      # plain_schemas→schemas rule; the owned schema_docs dir is the
      # resolved file's parent, and the recorded plain_schemas path is
      # the same suffix under plain_schemas/.
      def add_exp_attachment(ref, part_dir, schema_docs, plain_schema_files)
        source = Plan.resolve_exp_source(ref, part_dir, repo_root)
        if source
          rel = source.relative_path_from(repo_root).to_s
          plain_rel = rel.sub(%r{\Aschemas/}, "plain_schemas/")
            .delete_prefix("plain_schemas/")
          plain_schema_files << plain_rel
          schema_docs << Pathname.new(plain_rel).parent.basename.to_s
        elsif (match = %r{plain_schemas/(.+\.exp)\z}.match(ref))
          plain_schema_files << match[1]
          schema_docs << Pathname.new(match[1]).parent.basename.to_s
        end
      end

      # -- copy into the bundle -----------------------------------------

      def copy_artifacts(site, iso_dir, schema_docs)
        bundle_dir = base / "parts" / @part
        bundle_site = bundle_dir / "site"
        bundle_logs = bundle_dir / "logs"
        prior = bundle_dir / "bundle.json"
        previous = prior.exist? ? File.binread(prior) : nil

        FileUtils.rm_rf(bundle_dir)
        FileUtils.mkdir_p([bundle_site, bundle_logs])
        File.binwrite(bundle_dir / "bundle.json.previous", previous) if previous

        FileUtils.cp_r(iso_dir, bundle_site / iso_dir.basename)
        copy_owned_dirs(site / "schema_docs", bundle_site / "schema_docs",
                        schema_docs)
        plain = site / "plain_schemas"
        FileUtils.cp_r(plain, bundle_site / "plain_schemas") if plain.exist?

        [worktree_site.parent / "srl-build-#{@part}.log",
         worktree_site.parent / "collection-output.yaml"].each do |log|
          FileUtils.cp(log, bundle_logs / log.basename) if log.exist?
        end
        bundle_dir
      end

      def copy_owned_dirs(src_root, dst_root, owned)
        return unless src_root.exist?

        FileUtils.mkdir_p(dst_root)
        owned.each do |name|
          src = src_root / name
          FileUtils.cp_r(src, dst_root / name) if src.exist?
        end
      end

      # -- bundle.json --------------------------------------------------

      def write_bundle(plan, bundle_dir, entry, identity, iso_name, sections,
                       schema_docs, plain_schema_files, anchors, unresolved_xrefs)
        bundle = Bundle.new(
          version: 1,
          part_dir: entry.part_dir,
          iso_name: iso_name,
          source_dir: entry.source_dir,
          build_timestamp: Time.now.utc.iso8601,
          build_commit: plan.build_commit,
          doc_id: identity.doc_id,
          year: identity.year,
          doc_hash: entry.doc_hash,
          deps_hash: entry.deps_hash,
          input_files: entry.input_files,
          exp_files: entry.exp_files,
          sections: sections,
          schema_docs: schema_docs,
          plain_schemas: plain_schema_files,
          anchors: anchors,
          unresolved_xrefs: unresolved_xrefs,
          errors: { "build_warnings" => [] },
        )
        (bundle_dir / "bundle.json").write(bundle.render_json)
      end

      def note_iso_name_mismatch(entry, iso_name)
        return if entry.iso_name == iso_name

        puts "NOTE: plan iso_name=#{entry.iso_name.inspect} but build " \
             "produced #{iso_name.inspect} (stage prefix differs — using " \
             "rendered value)"
      end
    end
  end
end

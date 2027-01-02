# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"

RSpec.describe NextGraph::Delivery::Stitcher do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def bundle(part_dir:, iso_name:, doc_id:, year:, sections:, anchors:,
             unresolved: [], schema_docs: [], plain_schemas: [])
    NextGraph::Delivery::Bundle.new(
      version: 1,
      part_dir: part_dir,
      iso_name: iso_name,
      source_dir: "documents/#{part_dir}",
      build_timestamp: "2026-12-30T00:00:00Z",
      build_commit: "abc123",
      doc_id: doc_id,
      year: year,
      doc_hash: "sha256:doc",
      deps_hash: "sha256:deps",
      input_files: ["documents/#{part_dir}/collection.yml"],
      exp_files: [],
      sections: sections,
      schema_docs: schema_docs,
      plain_schemas: plain_schemas,
      anchors: anchors,
      unresolved_xrefs: unresolved,
      errors: { "build_warnings" => [] },
    )
  end

  def xref(bibitemid, text)
    NextGraph::Delivery::UnresolvedXref.new(
      source_file: "x.html", bibitemid: bibitemid, display_text: text,
      citeas: ""
    )
  end

  around do |example|
    Dir.mktmpdir("mxg-delivery-stitch") do |dir|
      @dir = dir
      @base = File.join(dir, "srl-build")
      @bundles = File.join(@base, "parts")
      @out = File.join(dir, "merged", "_site")
      build_fixtures
      example.run
    end
  end

  def build_fixtures
    plan = NextGraph::Delivery::PlanDocument.new(
      version: 1, source_collection: "collection-resources.yml",
      build_commit: "abc123", build_timestamp: "2026-12-30T00:00:00Z",
      parts_count: 2,
      parts: [
        NextGraph::Delivery::PlanPart.new(
          part_dir: "iso-10303-41", source_dir: "documents/iso-10303-41",
          iso_name: "ISO_10303-41_2025", doc_id: "10303-41", year: "2025",
          doc_hash: "sha256:doc", deps_hash: "sha256:deps",
          input_files: [], exp_files: [],
        ),
        NextGraph::Delivery::PlanPart.new(
          part_dir: "iso-10303-42", source_dir: "documents/iso-10303-42",
          iso_name: "ISO_10303-42_2025", doc_id: "10303-42", year: "2025",
          doc_hash: "sha256:doc", deps_hash: "sha256:deps",
          input_files: [], exp_files: [],
        ),
      ],
    )
    @plan_path = write(@base, "plan.json", plan.render_json)

    bundle_41 = bundle(
      part_dir: "iso-10303-41", iso_name: "ISO_10303-41_2025",
      doc_id: "10303-41", year: "2025",
      sections: ["ISO_10303-41_2025_index.html", "ISO_10303-41_2025_section_0.html"],
      anchors: {
        "ISO_10303-41_2025_section_0.html" => ["alpha_schema.alpha_entity_ISO_10303-41_2025_ISO_10303-41_2025_s0"],
      },
      unresolved: [
        xref("express_beta_schema.beta_entity_ISO_10303-42_2025", "beta entity"),
      ],
      schema_docs: ["action_schema"],
      plain_schemas: ["resources/action_schema/action_schema.exp"],
    )
    write(@bundles, "iso-10303-41/bundle.json", bundle_41.render_json)
    write(@bundles, "iso-10303-41/site/ISO_10303-41_2025/ISO_10303-41_2025_index.html",
          "<html><body>index 41</body></html>")
    write(@bundles, "iso-10303-41/site/ISO_10303-41_2025/ISO_10303-41_2025_section_0.html",
          <<~HTML)
            <html><body>
            <span class="unresolved-eref" data-bibitemid="express_beta_schema.beta_entity_ISO_10303-42_2025">beta entity</span>
            </body></html>
          HTML
    write(@bundles, "iso-10303-41/site/schema_docs/action_schema/doc_action_schema.html",
          "<html><body>schema</body></html>")
    write(@bundles, "iso-10303-41/site/plain_schemas/resources/action_schema/action_schema.exp",
          "SCHEMA action_schema; END_SCHEMA;\n")

    bundle_42 = bundle(
      part_dir: "iso-10303-42", iso_name: "ISO_10303-42_2025",
      doc_id: "10303-42", year: "2025",
      sections: ["ISO_10303-42_2025_index.html", "ISO_10303-42_2025_section_0.html"],
      anchors: {
        "ISO_10303-42_2025_section_0.html" => ["beta_schema.beta_entity_ISO_10303-42_2025_ISO_10303-42_2025_s1"],
      },
      unresolved: [
        xref("express_alpha_schema.alpha_entity_ISO_10303-41_2025", "alpha"),
        xref("ISO_10303-41_ISO_10303-41_2025", "ISO 10303-41"),
        xref("action_schema.html_ISO_10303-41_2025", "action schema"),
      ],
    )
    write(@bundles, "iso-10303-42/bundle.json", bundle_42.render_json)
    write(@bundles, "iso-10303-42/site/ISO_10303-42_2025/ISO_10303-42_2025_index.html",
          "<html><body>index 42</body></html>")
    write(@bundles, "iso-10303-42/site/ISO_10303-42_2025/ISO_10303-42_2025_section_0.html",
          <<~HTML)
            <html><body>
            <span id="beta_schema.beta_entity_ISO_10303-42_2025_ISO_10303-42_2025_s1">beta</span>
            <span class="unresolved-eref" data-bibitemid="express_alpha_schema.alpha_entity_ISO_10303-41_2025">alpha</span>
            <span class="unresolved-eref" data-bibitemid="ISO_10303-41_ISO_10303-41_2025">ISO 10303-41</span>
            <span class="unresolved-eref" data-bibitemid="action_schema.html_ISO_10303-41_2025">action schema</span>
            </body></html>
          HTML

    write(@dir, "assets/srl_index.html", "<html><frameset></frameset></html>")
    write(@dir, "assets/sys/frame_toc_short.htm", "<html></html>")
    write(@dir, "assets/images/logo.png", "png")
  end

  def stitcher(**options)
    described_class.new(
      bundles_dir: @bundles, plan_path: @plan_path, out_dir: @out,
      assets_dir: File.join(@dir, "assets"), **options
    )
  end

  it "merges bundles, resolves cross-document erefs and synthesizes the site" do
    result = stitcher(source_commit: "deadbeef", source_branch: "feat/mxg-stack").stitch

    expect(result.resolved).to eq(4)
    expect(result.broken).to eq(0)
    expect(result.parts).to eq(["iso-10303-41", "iso-10303-42"])

    expect(File.file?(File.join(@out, "index.html"))).to be(true)
    expect(File.read(File.join(@out, "index.html")))
      .to include("ISO_10303-41_2025/ISO_10303-41_2025_index.html")
    expect(File.file?(File.join(@out, "collection-errors.html"))).to be(true)
    expect(File.file?(File.join(@out, "build-info.json"))).to be(true)
    expect(File.file?(File.join(@out, "stitch_summary.json"))).to be(true)
    expect(File.file?(File.join(@out, "broken_xrefs.json"))).to be(true)
    expect(File.file?(File.join(@out, "xref_rewrite_table.json"))).to be(true)
    expect(File.file?(File.join(@out, "reorganization_log.json"))).to be(true)
    expect(File.file?(File.join(@out, "srl_index.html"))).to be(true)
    expect(File.file?(File.join(@out, "sys/frame_toc_short.htm"))).to be(true)
    expect(File.file?(File.join(@out, "images/logo.png"))).to be(true)
    expect(File.file?(File.join(@out, "schema_docs/action_schema/doc_action_schema.html")))
      .to be(true)
    expect(File.file?(File.join(@out, "plain_schemas/resources/action_schema/action_schema.exp")))
      .to be(true)

    page41 = File.read(
      File.join(@out, "ISO_10303-41_2025/ISO_10303-41_2025_section_0.html")
    )
    expect(page41).to include(
      '<a href="../ISO_10303-42_2025/ISO_10303-42_2025_section_0.html#beta_schema.beta_entity_ISO_10303-42_2025_ISO_10303-42_2025_s1" class="resolved-eref">beta entity</a>'
    )

    page42 = File.read(
      File.join(@out, "ISO_10303-42_2025/ISO_10303-42_2025_section_0.html")
    )
    expect(page42).to include(
      '<a href="../ISO_10303-41_2025/ISO_10303-41_2025_section_0.html#alpha_schema.alpha_entity_ISO_10303-41_2025_ISO_10303-41_2025_s0" class="resolved-eref">alpha</a>'
    )
    expect(page42).to include(
      '<a href="../ISO_10303-41_2025/ISO_10303-41_2025_index.html" class="resolved-eref">ISO 10303-41</a>'
    )
    expect(page42).to include(
      '<a href="../schema_docs/action_schema/doc_action_schema.html" class="resolved-eref">action schema</a>'
    )

    summary = JSON.parse(File.read(File.join(@out, "stitch_summary.json")))
    expect(summary["xrefs_resolved"]).to eq(4)
    expect(summary["xrefs_broken"]).to eq(0)
    expect(summary["parts_stitched"]).to eq(["iso-10303-41", "iso-10303-42"])
    expect(summary["anchor_registry_size"]).to eq(2)
    expect(summary["doc_registry_size"]).to eq(2)
    expect(summary).to have_key("inject_target")
    expect(summary["inject_target"]).to be_nil

    expect(JSON.parse(File.read(File.join(@out, "broken_xrefs.json"))))
      .to eq("version" => 1, "count" => 0, "entries" => [])
    expect(JSON.parse(File.read(File.join(@out, "xref_rewrite_table.json")))["count"])
      .to eq(4)
    info = JSON.parse(File.read(File.join(@out, "build-info.json")))
    expect(info).to include(
      "source_commit" => "deadbeef",
      "source_branch" => "feat/mxg-stack",
      "build_result" => "SUCCESSFUL",
      "parts_count" => 2,
    )
  end

  it "records unresolved cross-document references in the broken audit" do
    page = File.join(@bundles, "iso-10303-42/site/ISO_10303-42_2025",
                     "ISO_10303-42_2025_section_0.html")
    File.write(page, File.read(page).sub("action_schema.html_ISO_10303-41_2025",
                                         "missing_schema.html_ISO_19341_2025_s0"))
    result = stitcher.stitch

    expect(result.resolved).to eq(3)
    expect(result.broken).to eq(1)
    broken = JSON.parse(File.read(File.join(@out, "broken_xrefs.json")))
    expect(broken["count"]).to eq(1)
    expect(broken["entries"].first["bibitemid"])
      .to eq("missing_schema.html_ISO_19341_2025_s0")
    expect(File.read(File.join(@out, "collection-errors.html")))
      .to include("Unresolved cross-doc xref")
  end

  it "rejects an inject that changes the part identity and leaves the site untouched" do
    stitcher.stitch
    marker = File.join(@out, "marker.txt")
    File.write(marker, "kept")
    # previous bundle's iso_name differs from the new bundle's
    previous = bundle(
      part_dir: "iso-10303-41", iso_name: "ISO_10303-41_2024",
      doc_id: "10303-41", year: "2024", sections: [], anchors: {},
      schema_docs: ["action_schema"],
    )
    write(@bundles, "iso-10303-41/bundle.json.previous", previous.render_json)

    expect { stitcher(inject: "iso-10303-41").stitch }
      .to raise_error(NextGraph::Delivery::Error, /identity: iso_name changed/)

    expect(File.file?(marker)).to be(true)
    expect(File.file?(File.join(@out, "build-info.json"))).to be(true)
  end

  it "rejects an inject that drops a consumed anchor" do
    previous = bundle(
      part_dir: "iso-10303-41", iso_name: "ISO_10303-41_2025",
      doc_id: "10303-41", year: "2025",
      sections: ["ISO_10303-41_2025_section_0.html"],
      anchors: {
        "ISO_10303-41_2025_section_0.html" => [
          "alpha_schema.alpha_entity_ISO_10303-41_2025_ISO_10303-41_2025_s0",
          "dropped_schema.dropped_entity_ISO_10303-41_2025_ISO_10303-41_2025_s0",
        ],
      },
      unresolved: [
        xref("express_beta_schema.beta_entity_ISO_10303-42_2025", "beta entity"),
      ],
      schema_docs: ["action_schema"],
    )
    write(@bundles, "iso-10303-41/bundle.json.previous", previous.render_json)
    # make another part consume the dropped scope
    other = JSON.parse(
      File.read(File.join(@bundles, "iso-10303-42/bundle.json"))
    )
    other["unresolved_xrefs"] << {
      "source_file" => "ISO_10303-42_2025_section_0.html",
      "bibitemid" => "express_dropped_schema.dropped_entity_ISO_10303-41_2025",
      "schema_ref" => "dropped_schema", "entity_ref" => "dropped_entity",
      "display_text" => "dropped", "citeas" => "",
    }
    File.write(File.join(@bundles, "iso-10303-42/bundle.json"), JSON.pretty_generate(other))

    expect { stitcher(inject: "iso-10303-41").stitch }
      .to raise_error(NextGraph::Delivery::Error, /anchor regression/)
  end

  it "accepts a valid inject and atomically replaces the site" do
    stitcher.stitch
    previous = bundle(
      part_dir: "iso-10303-41", iso_name: "ISO_10303-41_2025",
      doc_id: "10303-41", year: "2025",
      sections: ["ISO_10303-41_2025_section_0.html"],
      anchors: {
        "ISO_10303-41_2025_section_0.html" => ["alpha_schema.alpha_entity_ISO_10303-41_2025_ISO_10303-41_2025_s0"],
      },
      unresolved: [
        xref("express_beta_schema.beta_entity_ISO_10303-42_2025", "beta entity"),
      ],
      schema_docs: ["action_schema"],
    )
    write(@bundles, "iso-10303-41/bundle.json.previous", previous.render_json)

    result = stitcher(inject: "iso-10303-41").stitch
    expect(result.resolved).to eq(4)
    expect(File.directory?(File.join(@dir, "merged", "_site.tmp"))).to be(false)
    expect(File.directory?(File.join(@dir, "merged", "_site.old"))).to be(false)
    summary = JSON.parse(File.read(File.join(@out, "stitch_summary.json")))
    expect(summary["inject_target"]).to eq("iso-10303-41")
  end
end

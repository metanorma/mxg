# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe NextGraph::Delivery::Expectations do
  def report(**values)
    NextGraph::Delivery::VerifyReport.new(**{
      total_links: 0, resolved_links: 0, broken_links: [],
      total_fragments: 0, resolved_fragments: 0, broken_fragments: [],
      cross_document_links: 0, total_intra_fragments: 0,
      resolved_intra_fragments: 0, broken_intra_fragments: [],
      hotspots: 0, hotspots_broken: [], missing_express_pages: [],
      build_dir_pages: [], build_dir_occurrences: 0,
      incomplete_listings: [], missing_schema_remarks: [],
      asciidoc_leak_pages: [], asciidoc_leak_occurrences: 0,
      keyed_remark_pages: [], keyed_remark_occurrences: 0,
      page_inventory: {},
      inventory: NextGraph::Delivery::Inventory.new(
        sections: 0, index_pages: 0, schema_attachments: 0, schema_docs: 0
      ),
      diagnostics: {},
    }.merge(values))
  end

  it "loads the SRL parity manifest with its thresholds" do
    manifest = described_class.load(
      File.join(NextGraph::ROOT, "expectations", "srl-expectations.yaml")
    )
    expect(manifest.sections_min).to eq(650)
    expect(manifest.index_pages).to eq(43)
    expect(manifest.schema_attachments_min).to eq(100)
    expect(manifest.schema_docs_min).to eq(100)
    expect(manifest.missing_express_max).to eq(0)
    expect(manifest.broken_links_max).to eq(3217)
    expect(manifest.build_dir_references_max).to eq(3458)
    expect(manifest.incomplete_listings_max).to eq(43)
    expect(manifest.missing_schema_remarks_max).to eq(117)
    expect(manifest.asciidoc_leaks_max).to eq(3)
    expect(manifest.hotspots_min).to eq(18702)
    expect(manifest.hotspots_broken_max).to eq(3339)
    expect(manifest.keyed_remarks_max).to eq(0)
  end

  it "loads the part2 parity manifest with its diagnostic budget" do
    manifest = described_class.load(
      File.join(NextGraph::ROOT, "expectations", "part2-expectations.yaml")
    )
    expect(manifest.diagnostics_max).to eq(
      "Referencing" => { "XrefElement" => 6 }
    )
    expect(manifest.build_dir_references_max).to eq(0)
    expect(manifest.incomplete_listings_max).to eq(0)
    expect(manifest.missing_schema_remarks_max).to eq(0)
    expect(manifest.asciidoc_leaks_max).to eq(5)
    expect(manifest.keyed_remarks_max).to eq(0)
    expect(manifest.missing_express_max).to eq(0)
    expect(manifest.broken_links_max).to eq(0)
  end

  it "loads the SMOL parity manifest" do
    manifest = described_class.load(
      File.join(NextGraph::ROOT, "expectations", "smol-expectations.yaml")
    )
    expect(manifest.sections_min).to eq(0)
    expect(manifest.index_pages).to eq(0)
    expect(manifest.schema_attachments_min).to eq(48)
    expect(manifest.schema_docs_min).to eq(48)
    expect(manifest.missing_express_max).to eq(0)
    expect(manifest.broken_links_max).to eq(0)
    expect(manifest.build_dir_references_max).to eq(1)
    expect(manifest.incomplete_listings_max).to eq(0)
    expect(manifest.missing_schema_remarks_max).to eq(0)
    expect(manifest.asciidoc_leaks_max).to eq(0)
    expect(manifest.hotspots_min).to eq(6588)
    expect(manifest.hotspots_broken_max).to eq(0)
    expect(manifest.keyed_remarks_max).to eq(0)
  end

  it "reports violations against floor, cap and exact thresholds" do
    manifest = described_class.new(
      sections_min: 10, index_pages: 2, broken_links_max: 1,
      hotspots_min: 5, hotspots_broken_max: 0, asciidoc_leaks_max: 1
    )
    passing = report(
      total_links: 4, resolved_links: 4,
      broken_links: [NextGraph::Delivery::BrokenLink.new(source: "a", href: "b")],
      hotspots: 5, asciidoc_leak_occurrences: 1,
      inventory: NextGraph::Delivery::Inventory.new(
        sections: 10, index_pages: 2, schema_attachments: 0, schema_docs: 0
      ),
    )
    expect(manifest.violations(passing)).to eq([])

    failing = report(
      broken_links: [
        NextGraph::Delivery::BrokenLink.new(source: "a", href: "b"),
        NextGraph::Delivery::BrokenLink.new(source: "a", href: "c"),
      ],
      hotspots: 4,
      asciidoc_leak_pages: ["page.html"], asciidoc_leak_occurrences: 3,
      inventory: NextGraph::Delivery::Inventory.new(
        sections: 9, index_pages: 3, schema_attachments: 0, schema_docs: 0
      ),
    )
    violations = manifest.violations(failing)
    expect(violations).to include(
      "sections_min: got 9, expected at least 10",
      "index_pages: got 3, expected exactly 2",
      "broken_links_max: got 2, expected at most 1",
      "hotspots_min: got 4, expected at least 5",
      "asciidoc_leaks_max: got 3, expected at most 1 (pages: page.html)",
    )
  end

  it "counts diagnostics_max by category and rule, absent rules zero" do
    manifest = described_class.new(
      diagnostics_max: { "Referencing" => { "XrefElement" => 2 } }
    )
    passing = report(diagnostics: { "Referencing" => { "XrefElement" => 2 } })
    expect(manifest.violations(passing)).to eq([])

    failing = report(
      diagnostics: { "Referencing" => { "XrefElement" => 3 }, "Style" => { "ISO_45" => 9 } }
    )
    expect(manifest.violations(failing)).to eq(
      ["Referencing/XrefElement: got 3, expected at most 2"]
    )
  end

  it "is silent on thresholds the manifest does not set" do
    manifest = described_class.new
    expect(manifest.violations(report(inventory: NextGraph::Delivery::Inventory.new(
      sections: 0, index_pages: 99, schema_attachments: 0, schema_docs: 0
    )))).to eq([])
  end

  it "raises a delivery error when the manifest cannot be read or parsed" do
    Dir.mktmpdir("mxg-expectations") do |dir|
      expect { described_class.load(File.join(dir, "missing.yaml")) }
        .to raise_error(NextGraph::Delivery::Error, /cannot be read/)

      invalid = File.join(dir, "invalid.yaml")
      File.write(invalid, "sections_min: [not-an-integer\n")
      expect { described_class.load(invalid) }
        .to raise_error(NextGraph::Delivery::Error, /invalid expectations manifest/)
    end
  end
end

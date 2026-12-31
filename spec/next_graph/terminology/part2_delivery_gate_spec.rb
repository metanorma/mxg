# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe "ISO 10303-2 delivery gate expectations" do
  let(:expectations_path) do
    File.join(NextGraph::ROOT, "expectations", "part2-expectations.yaml")
  end

  around do |example|
    Dir.mktmpdir("mxg-part2-gate") do |dir|
      @site = File.join(dir, "site")
      FileUtils.mkdir_p(@site)
      example.run
    end
  end

  def write_site(xref_rows:)
    File.write(File.join(@site, "document.html"),
               "<html><body><h1 id=\"title\">Document</h1></body></html>")
    rows = Array.new(xref_rows) do
      "<tr><td>1</td><th>id</th><td>XrefElement</td>" \
        "<td>Error: undefined</td><td></td><td>2</td></tr>"
    end.join("\n")
    File.write(File.join(@site, "document.err.html"), <<~HTML)
      <html><body>
      <h2>Referencing</h2>
      <table>
      #{rows}
      </table>
      </body></html>
    HTML
  end

  def verify(xref_rows:)
    write_site(xref_rows: xref_rows)
    expectations = NextGraph::Delivery::Expectations.load(expectations_path)
    NextGraph::Delivery::Verifier.new(
      @site, expectations: expectations, check_fragments: false,
    ).verify
  end

  it "loads the part2 expectations manifest with its ratchet" do
    expectations = NextGraph::Delivery::Expectations.load(expectations_path)
    expect(expectations.diagnostics_max)
      .to eq("Referencing" => { "XrefElement" => 282 })
    expect(expectations.build_dir_references_max).to eq(0)
    expect(expectations.incomplete_listings_max).to eq(0)
    expect(expectations.missing_schema_remarks_max).to eq(0)
    expect(expectations.asciidoc_leaks_max).to eq(5)
    expect(expectations.keyed_remarks_max).to eq(0)
  end

  it "passes at the measured 282 undefined cross-references" do
    outcome = verify(xref_rows: 282)

    expect(outcome.passed?).to be(true)
    expect(outcome.report.diagnostics["Referencing"]["XrefElement"]).to eq(282)
  end

  it "fails above the measured baseline" do
    outcome = verify(xref_rows: 283)

    expect(outcome.passed?).to be(false)
    expect(outcome.violations.join)
      .to include("Referencing/XrefElement: got 283, expected at most 282")
  end
end

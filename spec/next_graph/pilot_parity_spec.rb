# frozen_string_literal: true

require "spec_helper"

# The pilot parity leg (#19): the checked-in pilot fixture builds through
# the real collection pipeline (ceradoc parse → compile-documents →
# collection-graph → collection-site site-spa + site-static) and the parity
# harness passes over both built outputs.
RSpec.describe NextGraph::PilotParity do
  it "builds the fixture pilot site and passes the parity harness over both outputs" do
    result = described_class.new.run

    expect(result.passed?).to be(true)
    expect(result.parity_passed?).to be(true)
    report = result.report
    expect(report["status"]).to eq("ok")
    expect(report["artifacts"].map { |artifact| artifact["id"] })
      .to eq(["site-spa-out", "site-static-out"])
    expect(report["site_files"]["_site"]).to be > 0
    expect(report["site_files"]["_site-static"]).to be > 0
    expect(report["parity"]["output"]).to include("parity: ok (2 outputs)")
    expect(report["diagnostics"].select { |item| item["severity"] == "error" })
      .to eq([])
    expect(report["duration_ms"]).to be_a(Numeric)

    # #23: the section anchor alias derives a sibling redirect to the
    # canonical clause route, carried in the bundle redirect map and the
    # route alias list
    clause_route = "/document-4-en/document-4-en-clause-first-section.html"
    alias_route = "/document-4-en/first-section.html"
    expect(report["redirects"]).to include(
      include("from" => alias_route, "to" => clause_route, "status" => 301)
    )
    expect(report["route_aliases"]).to include(
      "path" => clause_route, "aliases" => [alias_route]
    )
  end
end

# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"

RSpec.describe NextGraph::ExpressCorpus::UrnResolver do
  let(:fixtures) { File.expand_path("../fixtures/express_corpus", __dir__) }
  let(:manifest) { File.join(fixtures, "ap_publication", "schemas.yaml") }
  let(:urn_base) { "urn:iso:std:iso:10303:-2:ed-2:en" }
  subject(:resolver) do
    described_class.new(manifest_file: manifest, urn: urn_base)
  end

  it "resolves schema, entity, type and attribute URNs" do
    schema = resolver.resolve("#{urn_base}:tech:gizmo_arm")
    expect(schema).to include(
      "kind" => "schema", "id" => "gizmo_arm",
      "elements" => %w[calibrated_gizmo gizmo gizmo_state],
    )

    entity = resolver.resolve("#{urn_base}:tech:gizmo_arm.gizmo")
    expect(entity).to include(
      "kind" => "entity", "schema" => "gizmo_arm", "id" => "gizmo",
    )

    attribute = resolver.resolve("#{urn_base}:tech:gizmo_arm.gizmo.state")
    expect(attribute).to include(
      "kind" => "attribute", "entity" => "gizmo", "id" => "state",
    )
  end

  it "raises NotFoundError for an unknown URN" do
    expect { resolver.resolve("#{urn_base}:tech:nope.missing") }
      .to raise_error(described_class::NotFoundError, /urn does not resolve/)
  end

  it "writes canonical JSON and HTML artifacts by URN path" do
    Dir.mktmpdir("mxg-urn-artifacts") do |dir|
      resolver.write(dir)

      urn = "#{urn_base}:tech:gizmo_arm.gizmo"
      json_path = File.join(dir, "urn", "iso", "std", "iso", "10303", "-2",
                            "ed-2", "en", "tech", "gizmo_arm.gizmo.json")
      expect(File.file?(json_path)).to be(true)
      expect(JSON.parse(File.read(json_path))["kind"]).to eq("entity")
      html_path = json_path.sub(/\.json\z/, ".html")
      expect(File.read(html_path)).to include(urn)
      expect(File.file?(File.join(dir, "index.html"))).to be(true)
    end
  end
end

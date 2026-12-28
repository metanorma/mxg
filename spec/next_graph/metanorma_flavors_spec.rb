# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::MetanormaFlavors do
  let(:profile_class) { Metanorma::Document::Collection::ProfileReference }
  let(:configuration_class) do
    Metanorma::Document::Collection::RenderingConfiguration
  end

  it "reads taste, flavor and stylesheet gem names from profiles" do
    configuration = configuration_class.new(
      profiles: [
        profile_class.new(
          name: "pdfa-site", kind: "site", source: "metanorma-taste",
          options: { "taste" => "pdfa", "file" => "data/pdfa/site.yaml" }
        ),
        profile_class.new(
          name: "iho-site", kind: "site", source: "flavor",
          options: { "flavor" => "iho" }
        ),
        profile_class.new(
          name: "print-pdf", kind: "pdf",
          options: {
            "stylesheet" => "gem:metanorma-iso/lib/isodoc/iso/iso.xsl",
          }
        ),
      ],
    )
    expect(described_class.flavors_from_profiles(configuration))
      .to eq(%w[pdfa iho iso])
  end
end

# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::FlavorPrecedence do
  def record(pairs)
    NextGraph::GraphRecord.new(pairs)
  end

  def package_yaml(site: "flavor-site.yaml", theme: "flavor-theme.yaml",
                   pdf: "flavor.pdf")
    <<~YAML
      schema_version: "1"
      id: demo
      version: "1.0.0"
      name: Demo Flavor
      authors:
        - Ribose Inc.
      license: BSD-2-Clause
      lifecycle: active
      capabilities:
        - site
        - theme
        - pdf
      declarations:
        site: #{site}
        theme: #{theme}
        pdf: #{pdf}
    YAML
  end

  it "orders the layers engine < flavor < taste < document < invocation" do
    expect(described_class::LEVELS)
      .to eq(%i[engine flavor taste document invocation])
  end

  it "lets each higher layer override every lower layer" do
    precedence = described_class.new(
      engine: {
        "i18n" => "engine/i18n.yaml",
        "pdf" => "engine.pdf",
        "theme" => "engine/theme.yaml",
        "site" => "engine/site.yaml",
        "assets" => "engine-assets",
      },
      flavor: {
        "pdf" => "flavor.pdf",
        "theme" => "flavor/theme.yaml",
        "site" => "flavor/site.yaml",
      },
      taste: {
        "theme" => "taste/theme.yaml",
        "site" => "taste/site.yaml",
      },
      document: {
        "site" => "document/site.yaml",
        "assets" => "document-assets",
      },
      invocation: { "assets" => "invocation-assets" }
    )

    expect(precedence.resolve("i18n")).to eq("engine/i18n.yaml")
    expect(precedence.source("i18n")).to eq(:engine)
    expect(precedence.resolve("pdf")).to eq("flavor.pdf")
    expect(precedence.source("pdf")).to eq(:flavor)
    expect(precedence.resolve("theme")).to eq("taste/theme.yaml")
    expect(precedence.source("theme")).to eq(:taste)
    expect(precedence.resolve("site")).to eq("document/site.yaml")
    expect(precedence.source("site")).to eq(:document)
    expect(precedence.resolve("assets")).to eq("invocation-assets")
    expect(precedence.source("assets")).to eq(:invocation)
  end

  it "falls through layers that do not declare a key" do
    precedence = described_class.new(
      flavor: { "site" => "flavor/site.yaml" },
      taste: { "theme" => "taste/theme.yaml" },
      document: { "pdf" => "document.pdf" }
    )

    expect(precedence.resolve("site")).to eq("flavor/site.yaml")
    expect(precedence.source("site")).to eq(:flavor)
    expect(precedence.resolve("theme")).to eq("taste/theme.yaml")
    expect(precedence.source("theme")).to eq(:taste)
    expect(precedence.resolve("pdf")).to eq("document.pdf")
    expect(precedence.source("pdf")).to eq(:document)
    expect(precedence.resolve("i18n")).to be_nil
    expect(precedence.source("i18n")).to be_nil
  end

  it "resolves nested paths and reports candidates in precedence order" do
    precedence = described_class.new(
      engine: { "site" => { "title" => "Engine", "language" => "en" } },
      flavor: { "site" => { "title" => "Flavor" } },
      document: { "site" => { "title" => "Document" } }
    )

    expect(precedence.resolve("site.title")).to eq("Document")
    expect(precedence.source("site.title")).to eq(:document)
    expect(precedence.resolve("site.language")).to eq("en")
    expect(precedence.source("site.language")).to eq(:engine)
    expect(precedence.resolve(%w[site title])).to eq("Document")
    expect(precedence.resolve(:site)).to be_a(NextGraph::GraphRecord)
    expect(precedence.resolve("site.missing")).to be_nil
    expect(precedence.source("site.missing")).to be_nil

    resolution = precedence.resolution("site.title")
    expect(resolution).to be_found
    expect(resolution.key).to eq("site.title")
    expect(resolution.value).to eq("Document")
    expect(resolution.layer).to eq(:document)
    expect(resolution.candidates.map(&:first)).to eq([:engine, :flavor, :document])
    expect(resolution.candidates.last.last).to eq("Document")
  end

  it "does not let an explicit nil clobber a lower layer" do
    precedence = described_class.new(
      flavor: { "site" => "flavor/site.yaml" },
      invocation: { "site" => nil }
    )

    expect(precedence.resolve("site")).to eq("flavor/site.yaml")
    expect(precedence.source("site")).to eq(:flavor)
  end

  it "merges the layers deeply into one record" do
    precedence = described_class.new(
      engine: {
        "site" => { "title" => "Engine", "language" => "en" },
        "theme" => { "primary" => "#000" },
      },
      flavor: { "theme" => { "accent" => "#fff" } },
      invocation: { "site" => { "title" => "Invocation" } }
    )

    merged = precedence.merged

    expect(merged).to be_a(NextGraph::GraphRecord)
    expect(merged["site"]["title"]).to eq("Invocation")
    expect(merged["site"]["language"]).to eq("en")
    expect(merged["theme"]["primary"]).to eq("#000")
    expect(merged["theme"]["accent"]).to eq("#fff")
  end

  it "accepts a FlavorPackage as a layer through its declaration paths" do
    package = NextGraph::FlavorPackage.from_yaml(package_yaml)
    precedence = described_class.new(
      engine: record([["site", "engine/site.yaml"],
                      ["theme", "engine/theme.yaml"],
                      ["pdf", "engine.pdf"]]),
      flavor: package,
      document: record([["site", "document/site.yaml"]]),
      invocation: record([["theme", "invocation/theme.yaml"]])
    )

    expect(precedence.resolve("site")).to eq("document/site.yaml")
    expect(precedence.source("site")).to eq(:document)
    expect(precedence.resolve("theme")).to eq("invocation/theme.yaml")
    expect(precedence.source("theme")).to eq(:invocation)
    expect(precedence.resolve("pdf")).to eq("flavor.pdf")
    expect(precedence.source("pdf")).to eq(:flavor)
    expect(precedence.resolve("theme")).not_to eq("engine/theme.yaml")
  end

  it "rejects a layer value that is not a record, hash or FlavorPackage" do
    expect { described_class.new(engine: "not-a-record") }
      .to raise_error(NextGraph::FlavorPackageError,
                      /precedence layer must be a record/)
  end
end

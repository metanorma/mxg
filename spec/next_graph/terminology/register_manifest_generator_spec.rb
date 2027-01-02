# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "yaml"

RSpec.describe NextGraph::Terminology::RegisterManifestGenerator do
  let(:fixtures) { File.expand_path("../fixtures/terminology", __dir__) }
  let(:urn) { "urn:iso:std:iso:10303:-2:ed-2:en:tech:*" }
  let(:output_dir) { File.join(@dir, "register") }

  around do |example|
    Dir.mktmpdir("mxg-register") do |dir|
      @dir = dir
      example.run
    end
  end

  def write_manifest(content = nil, name: "schemas.yml", **keywords)
    content = keywords if content.nil?
    path = File.join(@dir, name)
    File.write(path, YAML.dump(content))
    path
  end

  def generate(manifest_file, **options)
    described_class.new(
      manifest_file, output_dir,
      urn: urn, id: "iso10303-2-express",
      ref: "ISO 10303-2 EXPRESS Concepts",
      **options,
    )
  end

  let(:default_manifest) do
    write_manifest(
      "schemas" => {
        "topology_schema" => {
          "path" => "schemas/resources/topology_schema/topology_schema.exp",
        },
        "action_schema" => {
          "path" => "schemas/resources/action_schema/action_schema.exp",
        },
        "aic_advanced_brep" => {
          "path" => "schemas/resources/aic_advanced_brep/aic_advanced_brep.exp",
        },
        "Activity_arm" => { "path" => "schemas/modules/activity/arm.exp" },
        "Activity_mim" => { "path" => "schemas/modules/activity/mim.exp" },
        "Activity_method_assignment_mim" => {
          "path" => "schemas/modules/activity_method_assignment/mim.exp",
        },
      },
    )
  end

  it "writes register.yaml and returns a DatasetRegister" do
    result = generate(default_manifest).generate

    expect(result).to be_a(Glossarist::DatasetRegister)
    expect(File).to exist(File.join(output_dir, "register.yaml"))
  end

  it "sets the dataset identity fields" do
    result = generate(default_manifest).generate

    expect(result.id).to eq("iso10303-2-express")
    expect(result.ref).to eq("ISO 10303-2 EXPRESS Concepts")
    expect(result.urn).to eq("urn:iso:std:iso:10303:-2:ed-2:en:tech")
    expect(result.urn_aliases).to eq([urn])
    expect(result.owner).to eq("ISO/TC 184/SC 4")
    expect(result.status).to eq("current")
    expect(result.languages).to eq(["eng"])
    expect(result.tags).to eq(["dataset:iso10303-2-express"])
  end

  it "orders categories with resources before modules and groups children" do
    result = generate(default_manifest).generate
    expect(result.sections.map(&:id)).to eq(%w[resources modules])
    resources = result.sections.find { |section| section.id == "resources" }
    expect(resources.children.map(&:id))
      .to contain_exactly("topology_schema", "action_schema",
                          "aic_advanced_brep")
    modules = result.sections.find { |section| section.id == "modules" }
    expect(modules.children.map(&:id))
      .to contain_exactly("Activity_arm", "Activity_mim",
                          "Activity_method_assignment_mim")
  end

  it "names sections and children human-readably" do
    result = generate(default_manifest).generate
    resources = result.sections.find { |section| section.id == "resources" }
    topology = resources.children.find { |child| child.id == "topology_schema" }
    expect(resources.name("eng")).to eq("Resources")
    expect(topology.name("eng")).to eq("Resource: Topology")
    modules = result.sections.find { |section| section.id == "modules" }
    arm = modules.children.find { |child| child.id == "Activity_arm" }
    expect(arm.name("eng")).to eq("Module: Activity (ARM)")
  end

  it "round-trips through the generated YAML" do
    generate(default_manifest).generate
    reload = Glossarist::DatasetRegister.from_file(
      File.join(output_dir, "register.yaml"),
    )

    expect(reload).to be_a(Glossarist::DatasetRegister)
    expect(reload.id).to eq("iso10303-2-express")
    expect(reload.sections.map(&:id)).to eq(%w[resources modules])
    topology = reload.section_by_id("resources").children
      .find { |child| child.id == "topology_schema" }
    expect(topology.name("eng")).to eq("Resource: Topology")
  end

  it "groups application protocol schemas under their AP publication" do
    manifest = File.join(fixtures, "ap_publication/schemas.yaml")
    result = generate(manifest).generate
    expect(result.sections.map(&:id))
      .to eq(%w[resources application_protocols modules])
    sections = result.sections.find { |s| s.id == "application_protocols" }
    expect(sections.children.map(&:id)).to eq(["ap_gizmo"])
    expect(sections.children.first.name("eng"))
      .to eq("Application Protocol: AP Gizmo")
    expect(sections.children.first.children.map(&:id))
      .to eq(%w[ap_gizmo_arm ap_gizmo_mim])
  end

  it "covers every category and maps a standalone schema to other" do
    manifest = write_manifest(
      "schemas" => {
        "topology_schema" => {
          "path" => "schemas/resources/topology/topology_schema.exp",
        },
        "Activity_arm" => { "path" => "schemas/modules/activity/arm.exp" },
        "core_model_foo" => { "path" => "schemas/core_model/foo/foo.exp" },
        "baz_bom" => { "path" => "schemas/bom/baz/baz_bom.exp" },
        "aic_csg" => { "path" => "schemas/aic_csg/aic_csg.exp" },
      },
    )
    result = generate(manifest).generate

    expect(result.sections.map(&:id)).to eq(
      %w[resources modules business_object_models core_model other],
    )
    other = result.sections.find { |section| section.id == "other" }
    expect(other.children.map(&:id)).to eq(%w[aic_csg])
  end

  it "writes localized section names in the requested language" do
    generate(default_manifest, language_code: "fra").generate
    reload = Glossarist::DatasetRegister.from_file(
      File.join(output_dir, "register.yaml"),
    )
    expect(reload.sections.first.name("fra")).to eq("Resources")
  end

  it "uses the supplied owner" do
    result = generate(default_manifest, owner: "Custom Owner").generate
    expect(result.owner).to eq("Custom Owner")
  end

  it "records edition tags, year and supersedes" do
    result = generate(default_manifest, edition: 2, year: 2025,
                      supersedes: "urn:iso:std:iso:10303:-2:ed-1:en:tech").generate
    expect(result.tags).to include("dataset:iso10303-2-express", "edition:2")
    expect(result.year).to eq(2025)
    expect(result.supersedes).to eq("urn:iso:std:iso:10303:-2:ed-1:en:tech")
  end

  it "sorts children case-insensitively" do
    manifest = write_manifest(
      "schemas" => {
        "zebra_schema" => { "path" => "schemas/resources/zebra/zebra_schema.exp" },
        "alpha_schema" => { "path" => "schemas/resources/alpha/alpha_schema.exp" },
        "Mango_schema" => { "path" => "schemas/resources/mango/mango_schema.exp" },
      },
    )
    result = generate(manifest).generate
    children = result.sections.find { |s| s.id == "resources" }.children
    expect(children.map(&:id))
      .to eq(%w[alpha_schema Mango_schema zebra_schema])
  end

  it "raises ENOENT for a missing manifest" do
    expect { generate("/nonexistent/schemas.yml").generate }
      .to raise_error(Errno::ENOENT)
  end

  it "raises ArgumentError for an empty manifest" do
    manifest = write_manifest("schemas" => {})
    expect { generate(manifest).generate }
      .to raise_error(ArgumentError, /No schemas found/)
  end

  describe "parity with the Suma reference register" do
    it "reproduces the ap_publication register.yaml byte-for-byte" do
      manifest = File.join(fixtures, "ap_publication/schemas.yaml")
      described_class.new(
        manifest, output_dir,
        urn: urn, id: "iso10303-2-express",
        ref: "ISO 10303-2 EXPRESS Concepts",
      ).generate
      expect(File.binread(File.join(output_dir, "register.yaml")))
        .to eq(File.binread(File.join(fixtures,
                                      "golden/ap/register/register.yaml")))
    end

    it "reproduces the owl register.yaml byte-for-byte" do
      manifest = File.join(fixtures, "owl/schemas.yaml")
      described_class.new(
        manifest, output_dir,
        urn: "urn:example:gcr:example:ed-1:en:tech:*",
        id: "example-express", ref: "Example EXPRESS Concepts",
      ).generate
      expect(File.binread(File.join(output_dir, "register.yaml")))
        .to eq(File.binread(File.join(fixtures,
                                      "golden/owl/register/register.yaml")))
    end
  end
end

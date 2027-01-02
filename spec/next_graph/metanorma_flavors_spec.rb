# frozen_string_literal: true

require "spec_helper"
require "metanorma/input/header"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::MetanormaFlavors do
  let(:profile_class) { Metanorma::Document::Collection::ProfileReference }
  let(:configuration_class) do
    Metanorma::Document::Collection::RenderingConfiguration
  end

  before { described_class.reset_packages }

  def write_package(dir, id)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "flavor.yaml"), <<~YAML)
      schema_version: "1"
      id: #{id}
      version: "1.0.0"
      name: #{id.upcase} Flavor
      authors:
        - Ribose Inc.
      license: BSD-2-Clause
      lifecycle: active
      capabilities:
        - site
      declarations:
        site: site.yaml
      provenance:
        source: metanorma-#{id}
        gem: metanorma-#{id}
    YAML
    File.write(File.join(dir, "site.yaml"), "title: #{id}\n")
    dir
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

  it "loads v1 packages from profiles through the loader and skips Ruby-shim profiles" do
    Dir.mktmpdir("mxg-flavor-profiles") do |dir|
      packaged = write_package(File.join(dir, "demo"), "demo")
      loader = NextGraph::FlavorPackageLoader.new(roots: [dir])
      configuration = configuration_class.new(
        profiles: [
          profile_class.new(
            name: "demo-site", kind: "site", source: "flavor",
            options: { "flavor" => "demo" }
          ),
          profile_class.new(
            name: "missing-site", kind: "site", source: "flavor",
            options: { "flavor" => "missing" }
          ),
          profile_class.new(
            name: "print-pdf", kind: "pdf",
            options: {
              "stylesheet" => "gem:metanorma-iso/lib/isodoc/iso/iso.xsl",
            }
          ),
        ],
      )

      packages = described_class.load_packages(configuration, loader: loader)

      expect(packages).to be_a(NextGraph::GraphCollection)
      expect(packages.keys).to eq(["demo"])
      expect(packages["demo"].root).to eq(File.expand_path(packaged))
      expect(described_class.package("demo")).to eq(packages["demo"])

      missing_profile = configuration.profiles[1]
      print_profile = configuration.profiles[2]
      expect(described_class.package_for_profile(missing_profile, loader: loader))
        .to be_nil
      expect(described_class.package_for_profile(print_profile, loader: loader))
        .to be_nil
    end
  end

  it "resolves a package manifest by metadata for a flavor name" do
    Dir.mktmpdir("mxg-flavor-name") do |dir|
      write_package(File.join(dir, "renamed"), "demo")
      loader = NextGraph::FlavorPackageLoader.new(roots: [dir])

      package = described_class.find_package("demo", loader: loader)

      expect(package).not_to be_nil
      expect(package.id).to eq("demo")
      expect(package.root).to eq(File.join(File.expand_path(dir), "renamed"))
    end
  end

  it "falls back to the gem require path when no package manifest exists" do
    loader = NextGraph::FlavorPackageLoader.new
    name = "mxg-no-such-flavor"

    expect(described_class.find_package(name, loader: loader)).to be_nil
    expect { described_class.require_flavor(name, loader: loader) }
      .to raise_error(
        NextGraph::GraphActionError,
        /flavor gem "metanorma-#{name}" cannot be loaded/
      )
  end

  def iho_package_dir
    gem = Gem.loaded_specs["metanorma-iho"]
    candidates = [
      ENV["MXG_IHO_PACKAGE"],
      File.expand_path("../../wt/metanorma-iho-mxg-stack/data/iho",
                       NextGraph::ROOT),
      gem ? File.join(gem.full_gem_path, "data", "iho") : nil,
    ].compact
    candidates.find { |dir| File.file?(File.join(dir, "flavor.yaml")) }
  end

  it "registers the v1 package while loading a flavor gem" do
    package_dir = iho_package_dir
    skip "IHO flavor package is not available" unless package_dir

    loader = NextGraph::FlavorPackageLoader.new(roots: [File.dirname(package_dir)])

    described_class.require_flavor("iho", loader: loader)

    package = described_class.package("iho")
    expect(package).not_to be_nil
    expect(package.id).to eq("iho")
    expect(package.root).to eq(package_dir)
  end

  it "returns nil for document classes with no package manifest" do
    loader = NextGraph::FlavorPackageLoader.new
    expect(described_class.find_package("standoc", loader: loader)).to be_nil
    expect(described_class.find_package("", loader: loader)).to be_nil
  end

  describe ".document_flavor" do
    it "reads the flavor from a source document header" do
      text = "= Title\n:mn-document-class: iso\n\n== Clause\n"
      expect(described_class.document_flavor(text)).to eq("iso")
    end

    it "accepts bare document-class and flavor header aliases" do
      expect(described_class.document_flavor(
               "= Title\n:document-class: iho\n\nBody\n"
             )).to eq("iho")
      expect(described_class.document_flavor(
               "= Title\n:flavor: pdfa\n\nBody\n"
             )).to eq("pdfa")
      expect(described_class.document_flavor(
               "= Title\n:mn-flavor: plateau\n\nBody\n"
             )).to eq("plateau")
    end

    it "reads the flavor from a source file path" do
      Dir.mktmpdir("mxg-flavor-source") do |dir|
        path = File.join(dir, "document.adoc")
        File.write(path, "= Title\n:mn-document-class: iso\n\nBody\n")
        expect(described_class.document_flavor(nil, path: path)).to eq("iso")
      end
    end

    it "returns an empty string when no flavor is declared" do
      expect(described_class.document_flavor(
               "= Title\n\nBody\n"
             )).to eq("")
      expect(described_class.document_flavor("")).to eq("")
      expect(described_class.document_flavor(nil)).to eq("")
    end

    it "reads the flavor from a Selagraph source metadata block" do
      source = <<~SEL
        meta {
          mn-document-class: generic
          docnumber: 17301
        }

        = Rice
      SEL
      expect(described_class.document_flavor(source)).to eq("generic")
      Dir.mktmpdir("mxg-flavor-selagraph") do |dir|
        path = File.join(dir, "document.sel")
        File.write(path, source)
        expect(described_class.document_flavor(nil, path: path)).to eq("generic")
      end
    end

    it "reads the flavor from a Selagraph profile module import" do
      require "ceradoc"
      core = Ceradoc.parse("use iso-standard\n\n= Title\n", format: :selagraph)
      expect(described_class.document_flavor(core)).to eq("iso")
    end

    it "reads the flavor from a Selagraph CoreModel metadata path" do
      require "ceradoc"
      core = Ceradoc.parse(<<~SEL, format: :selagraph)
        meta {
          mn-document-class: iso
        }

        = Title
      SEL
      expect(described_class.document_flavor(core)).to eq("iso")
    end
  end

  it "resolves the PDFA taste profiles from the configuration without diagnostics" do
    configuration = configuration_class.new(
      profiles: [
        profile_class.new(
          name: "pdfa-site", kind: "site", source: "metanorma-taste",
          options: { "taste" => "pdfa", "file" => "data/pdfa/site.yaml" }
        ),
        profile_class.new(
          name: "pdfa-theme", kind: "theme", source: "metanorma-taste",
          options: { "taste" => "pdfa", "file" => "data/pdfa/theme.yaml" }
        ),
        profile_class.new(
          name: "pdfa-pdf", kind: "pdf", source: "metanorma-taste",
          options: { "taste" => "pdfa", "file" => "data/pdfa/pdfa.xsl" }
        ),
      ],
    )
    described_class.load_profiles(configuration)
    resolver = Metanorma::Document::Collection::ProfileResolver.new(
      configuration: configuration, root: Dir.pwd
    )
    resolutions = configuration.profiles.to_h do |profile|
      [profile.name, resolver.resolve(profile)]
    end

    expect(resolutions.values).to all(be_valid)
    expect(resolutions.values.flat_map(&:errors)).to be_empty
    expect(resolutions["pdfa-site"].site_profile).not_to be_nil
    expect(resolutions["pdfa-theme"].theme_profile).not_to be_nil
    expect(resolutions["pdfa-pdf"].pdf_profile.path)
      .to end_with("/data/pdfa/pdfa.xsl")
  end
end

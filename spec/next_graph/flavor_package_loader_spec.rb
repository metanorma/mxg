# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::FlavorPackageLoader do
  def manifest_yaml(id, site: "site.yaml", theme: "theme.yaml", pdf: "pdf.xsl")
    <<~YAML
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
        - theme
        - pdf
      declarations:
        site: #{site}
        theme: #{theme}
        pdf: #{pdf}
      provenance:
        source: metanorma-#{id}
    YAML
  end

  def write_package(dir, id)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "flavor.yaml"), manifest_yaml(id))
    File.write(File.join(dir, "site.yaml"), "title: #{id}\n")
    File.write(File.join(dir, "theme.yaml"), "primary: '#000'\n")
    File.write(File.join(dir, "pdf.xsl"), "<xsl:stylesheet version=\"1.0\"/>\n")
    dir
  end

  it "loads a package by explicit path" do
    Dir.mktmpdir("mxg-flavor-loader") do |dir|
      package_dir = write_package(File.join(dir, "pkg"), "demo")
      loader = described_class.new

      from_dir = loader.load_path(package_dir)
      from_file = loader.load_path(File.join(package_dir, "flavor.yaml"))

      expect(from_dir.id).to eq("demo")
      expect(from_dir.root).to eq(File.expand_path(package_dir))
      expect(from_file.id).to eq("demo")
      expect(from_file.root).to eq(File.expand_path(package_dir))
    end
  end

  it "discovers a package by manifest metadata, not directory name" do
    Dir.mktmpdir("mxg-flavor-loader") do |dir|
      write_package(File.join(dir, "renamed-dir"), "demo")
      loader = described_class.new(roots: [dir])

      package = loader.discover("demo")

      expect(package.id).to eq("demo")
      expect(package.root).to eq(File.join(File.expand_path(dir), "renamed-dir"))
      expect { loader.discover("renamed-dir") }
        .to raise_error(NextGraph::FlavorPackageError, /no flavor package "renamed-dir" found/)
    end
  end

  it "discovers a package from its flavor gem data directory" do
    Dir.mktmpdir("mxg-flavor-loader") do |dir|
      gem_root = File.join(dir, "metanorma-demo")
      write_package(File.join(gem_root, "data", "demo"), "demo")
      loader = described_class.new(
        gem_directory: ->(name) { name == "metanorma-demo" ? gem_root : nil }
      )

      package = loader.discover("demo", source: "flavor")

      expect(package.id).to eq("demo")
      expect(package.root)
        .to eq(File.join(File.expand_path(gem_root), "data", "demo"))
      expect(loader.load_reference("flavor:demo").id).to eq("demo")
    end
  end

  it "discovers a taste package from the metanorma-taste data directory" do
    Dir.mktmpdir("mxg-flavor-loader") do |dir|
      taste_root = File.join(dir, "metanorma-taste")
      write_package(File.join(taste_root, "data", "elf"), "elf")
      loader = described_class.new(
        gem_directory: ->(name) { name == "metanorma-taste" ? taste_root : nil }
      )

      package = loader.discover("elf", source: "taste")
      reference = loader.load_reference("taste:elf")

      expect(package.id).to eq("elf")
      expect(reference.id).to eq("elf")
      expect(reference.root)
        .to eq(File.join(File.expand_path(taste_root), "data", "elf"))
    end
  end

  it "loads a package by explicit config ref (Config::Profile)" do
    Dir.mktmpdir("mxg-flavor-loader") do |dir|
      packages = File.join(dir, "data")
      write_package(File.join(packages, "demo"), "demo")
      loader = described_class.new

      flavor_profile = NextGraph::Config::Profile.new(
        name: "demo-site", kind: "site", source: "flavor",
        options: { "flavor" => "demo", "data_dir" => packages }
      )
      taste_profile = NextGraph::Config::Profile.new(
        name: "demo-taste-site", kind: "site", source: "metanorma-taste",
        options: { "taste" => "demo", "data_dir" => packages }
      )
      direct_profile = NextGraph::Config::Profile.new(
        name: "demo-direct", kind: "site", source: "local",
        options: { "path" => File.join(packages, "demo") }
      )

      expect(loader.load_profile(flavor_profile).id).to eq("demo")
      expect(loader.load_profile(taste_profile).id).to eq("demo")
      expect(loader.load_profile(direct_profile).id).to eq("demo")
      expect(loader.load_reference(flavor_profile).id).to eq("demo")
    end
  end

  it "loads a package by explicit config ref through the gem directory" do
    Dir.mktmpdir("mxg-flavor-loader") do |dir|
      gem_root = File.join(dir, "metanorma-demo")
      write_package(File.join(gem_root, "data", "demo"), "demo")
      loader = described_class.new(
        gem_directory: ->(name) { name == "metanorma-demo" ? gem_root : nil }
      )
      profile = NextGraph::Config::Profile.new(
        name: "demo-site", kind: "site", source: "flavor",
        options: { "flavor" => "demo" }
      )

      expect(loader.load_profile(profile).id).to eq("demo")
    end
  end

  it "loads a package from a Metanorma rendering configuration profile" do
    Dir.mktmpdir("mxg-flavor-loader") do |dir|
      packages = File.join(dir, "data")
      write_package(File.join(packages, "demo"), "demo")
      loader = described_class.new
      configuration = Metanorma::Document::Collection::RenderingConfiguration.new(
        profiles: [
          Metanorma::Document::Collection::ProfileReference.new(
            name: "demo-site", kind: "site", source: "flavor",
            options: { "flavor" => "demo", "data_dir" => packages }
          ),
        ]
      )

      packages_loaded = loader.load_configuration(configuration)

      expect(packages_loaded.keys).to eq(["demo"])
      expect(packages_loaded["demo"].id).to eq("demo")
    end
  end

  it "loads profiles through the hook, skipping non-package profiles and deduplicating" do
    Dir.mktmpdir("mxg-flavor-loader") do |dir|
      packages = File.join(dir, "data")
      write_package(File.join(packages, "demo"), "demo")
      loader = described_class.new
      profiles = [
        NextGraph::Config::Profile.new(
          name: "demo-site", kind: "site", source: "flavor",
          options: { "flavor" => "demo", "data_dir" => packages }
        ),
        NextGraph::Config::Profile.new(
          name: "print-pdf", kind: "pdf",
          options: { "stylesheet" => "gem:metanorma-iso/lib/isodoc/iso/iso.xsl" }
        ),
        NextGraph::Config::Profile.new(
          name: "demo-site-again", kind: "site", source: "flavor",
          options: { "flavor" => "demo", "data_dir" => packages }
        ),
      ]

      loaded = loader.load_profiles(profiles)

      expect(loaded).to be_a(NextGraph::GraphCollection)
      expect(loaded.keys).to eq(["demo"])
      expect(loaded.size).to eq(1)
    end
  end

  it "loads string references for flavor, taste, path and bare ids" do
    Dir.mktmpdir("mxg-flavor-loader") do |dir|
      package_dir = write_package(File.join(dir, "data", "demo"), "demo")
      loader = described_class.new(roots: [File.join(dir, "data")])

      expect(loader.load_reference("path:#{package_dir}").id).to eq("demo")
      expect(loader.load_reference(package_dir).id).to eq("demo")
      expect(loader.load_reference("demo").id).to eq("demo")
    end
  end

  it "raises for an unknown package, unknown profile source and invalid manifest" do
    Dir.mktmpdir("mxg-flavor-loader") do |dir|
      write_package(File.join(dir, "data", "demo"), "demo")
      loader = described_class.new(roots: [dir])

      expect { loader.discover("missing") }
        .to raise_error(NextGraph::FlavorPackageError, /no flavor package "missing" found/)
      expect { loader.load_reference("flavor:missing") }
        .to raise_error(NextGraph::FlavorPackageError)
      expect { loader.load_reference(NextGraph::Config::Profile.new(
        name: "x", kind: "site", source: "url", options: {}
      )) }.to raise_error(NextGraph::FlavorPackageError, /does not name a flavor package/)

      invalid_dir = File.join(dir, "invalid")
      FileUtils.mkdir_p(invalid_dir)
      File.write(File.join(invalid_dir, "site.yaml"), "title: Invalid\n")
      File.write(File.join(invalid_dir, "flavor.yaml"), <<~YAML)
        schema_version: "1"
        id: invalid
        version: "1.0.0"
        name: Invalid
        authors:
          - Ribose Inc.
        license: BSD-2-Clause
        lifecycle: bogus
        capabilities:
          - site
        declarations:
          site: site.yaml
      YAML
      expect { loader.load_path(invalid_dir) }
        .to raise_error(NextGraph::FlavorPackageError, /lifecycle must be one of/) do |error|
        expect(error).to be_a(NextGraph::GraphConfigError)
        expect(error.diagnostics.map(&:code)).to eq(["mxg:flavor/invalid-lifecycle"])
      end
    end
  end

  it "builds precedence layers from loaded packages" do
    Dir.mktmpdir("mxg-flavor-loader") do |dir|
      package_dir = write_package(File.join(dir, "data", "demo"), "demo")
      loader = described_class.new(roots: [File.join(dir, "data")])
      package = loader.load_reference("demo")

      precedence = loader.precedence(
        engine: { "site" => "engine/site.yaml" },
        flavor: package,
        document: { "theme" => "document/theme.yaml" },
        invocation: { "pdf" => "invocation/pdf.xsl" }
      )

      expect(precedence.resolve("site")).to eq("site.yaml")
      expect(precedence.source("site")).to eq(:flavor)
      expect(precedence.resolve("theme")).to eq("document/theme.yaml")
      expect(precedence.source("theme")).to eq(:document)
      expect(precedence.resolve("pdf")).to eq("invocation/pdf.xsl")
      expect(precedence.source("pdf")).to eq(:invocation)
    end
  end
end

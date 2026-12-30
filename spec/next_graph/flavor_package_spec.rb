# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::FlavorPackage do
  def manifest_yaml(schema_version: "1", id: "demo", lifecycle: "active")
    <<~YAML
      schema_version: "#{schema_version}"
      id: #{id}
      version: "1.0.0"
      name: Demo Flavor
      authors:
        - Ribose Inc.
      license: BSD-2-Clause
      lifecycle: #{lifecycle}
      capabilities:
        - site
        - theme
        - pdf
      declarations:
        site: site.yaml
        theme: theme.yaml
        pdf: pdf.xsl
        assets: assets
        labels:
          - name: demo
            path: labels/demo.lml
      provenance:
        source: metanorma-demo
        repository: https://github.com/metanorma/metanorma-demo
        version: "1.2.3"
    YAML
  end

  def write_package(dir, yaml = manifest_yaml)
    FileUtils.mkdir_p(File.join(dir, "assets"))
    FileUtils.mkdir_p(File.join(dir, "labels"))
    File.write(File.join(dir, "flavor.yaml"), yaml)
    File.write(File.join(dir, "site.yaml"), "title: Demo\n")
    File.write(File.join(dir, "theme.yaml"), "primary: '#000'\n")
    File.write(File.join(dir, "pdf.xsl"), "<xsl:stylesheet version=\"1.0\"/>\n")
    File.write(File.join(dir, "labels", "demo.lml"), "// demo label style\n")
    dir
  end

  def diagnostics_for(yaml, root: nil)
    described_class.from_yaml(yaml).validation_diagnostics(root: root)
  end

  def codes(diagnostics)
    diagnostics.map(&:code)
  end

  it "loads a manifest and validates its declared paths" do
    Dir.mktmpdir("mxg-flavor-package") do |dir|
      write_package(dir)
      package = described_class.load(dir)

      expect(package.schema_version).to eq("1")
      expect(package.id).to eq("demo")
      expect(package.version).to eq("1.0.0")
      expect(package.name).to eq("Demo Flavor")
      expect(package.authors).to eq(["Ribose Inc."])
      expect(package.license).to eq("BSD-2-Clause")
      expect(package.lifecycle).to eq("active")
      expect(package.capabilities).to eq(%w[site theme pdf])

      expect(package.declarations.site).to eq("site.yaml")
      expect(package.declarations.theme).to eq("theme.yaml")
      expect(package.declarations.pdf).to eq("pdf.xsl")
      expect(package.declarations.assets).to eq("assets")
      expect(package.declarations.labels.map(&:name)).to eq(["demo"])
      expect(package.declarations.labels.first.path).to eq("labels/demo.lml")

      expect(package.provenance.source).to eq("metanorma-demo")
      expect(package.provenance.repository)
        .to eq("https://github.com/metanorma/metanorma-demo")
      expect(package.provenance.version).to eq("1.2.3")

      expect(package.root).to eq(File.expand_path(dir))
      expect(package.manifest_path)
        .to eq(File.join(File.expand_path(dir), "flavor.yaml"))
      expect(package.validation_diagnostics).to eq([])
      expect(package).to be_valid
      expect(package.resolve_path("site.yaml"))
        .to eq(File.join(File.expand_path(dir), "site.yaml"))
    end
  end

  it "loads the manifest file path directly" do
    Dir.mktmpdir("mxg-flavor-package") do |dir|
      write_package(dir)
      package = described_class.load(File.join(dir, "flavor.yaml"))

      expect(package.id).to eq("demo")
      expect(package.root).to eq(File.expand_path(dir))
    end
  end

  it "round-trips through lutaml-model serialization" do
    package = described_class.from_yaml(manifest_yaml)
    reloaded = described_class.from_yaml(package.to_yaml)

    expect(reloaded.to_hash).to eq(package.to_hash)
    expect(reloaded.id).to eq("demo")
    expect(reloaded.authors).to eq(["Ribose Inc."])
    expect(reloaded.capabilities).to eq(%w[site theme pdf])
    expect(reloaded.declarations.labels.map(&:name)).to eq(["demo"])
    expect(reloaded.provenance.repository)
      .to eq("https://github.com/metanorma/metanorma-demo")
    expect(package.to_hash.keys).to include("id", "declarations", "provenance")
  end

  it "exposes FlavorManifest as the manifest name" do
    expect(NextGraph::FlavorManifest).to eq(described_class)
  end

  it "exposes declaration paths as a precedence layer record" do
    package = described_class.from_yaml(manifest_yaml)
    values = package.declaration_values

    expect(values).to be_a(NextGraph::GraphRecord)
    expect(values["site"]).to eq("site.yaml")
    expect(values["theme"]).to eq("theme.yaml")
    expect(values["pdf"]).to eq("pdf.xsl")
    expect(values["assets"]).to eq("assets")
    expect(values["labels"]).to be_a(NextGraph::GraphRecord)
    expect(values["labels"]["demo"]).to eq("labels/demo.lml")
    expect(values["inputs"]).to be_nil
  end

  it "loads and validates the publisher branding block" do
    yaml = manifest_yaml.sub(
      "provenance:",
      "branding:\n  name: Demo Publisher\n  abbreviation: DP\n  logo: labels/demo.lml\nprovenance:"
    )
    package = described_class.from_yaml(yaml)
    values = package.declaration_values

    expect(package.branding).to be_a(NextGraph::FlavorBranding)
    expect(package.branding.name).to eq("Demo Publisher")
    expect(package.branding.abbreviation).to eq("DP")
    expect(package.branding.logo).to eq("labels/demo.lml")
    expect(package.validation_diagnostics(root: NextGraph::ROOT)).not_to be_empty
    expect(values["branding"]).to be_a(NextGraph::GraphRecord)
    expect(values["branding"]["abbreviation"]).to eq("DP")

    Dir.mktmpdir("mxg-flavor-branding") do |dir|
      write_package(dir, yaml)
      expect(described_class.load(dir).validation_diagnostics).to eq([])

      missing_logo = described_class.from_yaml(
        yaml.sub("  logo: labels/demo.lml\n", "")
      )
      diagnostics = missing_logo.validation_diagnostics(root: dir)
      expect(diagnostics.map(&:code)).to include("mxg:flavor/invalid-type")

      missing_abbr = described_class.from_yaml(
        yaml.sub("  abbreviation: DP\n", "")
      )
      expect(missing_abbr.validation_diagnostics(root: dir).map(&:code))
        .to include("mxg:flavor/missing-field")
    end
  end

  it "defaults schema_version to the supported v1 schema" do
    yaml = manifest_yaml.lines.reject { |line| line.start_with?("schema_version:") }.join
    package = described_class.from_yaml(yaml)

    expect(package.schema_version).to eq("1")
    expect(package.validation_diagnostics).to eq([])
  end

  it "rejects an unsupported schema_version" do
    diagnostics = diagnostics_for(manifest_yaml(schema_version: "2"))

    expect(codes(diagnostics)).to eq(["mxg:flavor/unsupported-schema-version"])
    expect(diagnostics.first.message).to include('unsupported schema_version "2"')
    expect(described_class.from_yaml(manifest_yaml(schema_version: "2"))
      .validation_diagnostics.first.error?).to be(true)
  end

  it "reports missing required fields" do
    missing_id = manifest_yaml.sub(/^id: .*\n/, "")
    missing_authors = manifest_yaml.sub(/^authors:\n(?:  - .*\n)+/m, "")
    missing_declarations = manifest_yaml.sub(/^declarations:\n(?:\s+.*\n)+/, "")
    missing_provenance_source = manifest_yaml.sub(/^  source: .*\n/, "")

    expect(codes(diagnostics_for(missing_id))).to include("mxg:flavor/missing-field")
    expect(diagnostics_for(missing_id).map(&:message).join)
      .to include('missing required manifest field "id"')
    expect(diagnostics_for(missing_authors).map(&:message).join)
      .to include('missing required manifest field "authors"')
    expect(diagnostics_for(missing_declarations).map(&:message).join)
      .to include('missing required manifest field "declarations"')
    expect(diagnostics_for(missing_provenance_source)).to eq([])
  end

  it "rejects an invalid lifecycle" do
    diagnostics = diagnostics_for(manifest_yaml(lifecycle: "bogus"))

    expect(codes(diagnostics)).to eq(["mxg:flavor/invalid-lifecycle"])
    expect(diagnostics.first.message)
      .to include("lifecycle must be one of draft, experimental, active, deprecated, archived")
  end

  it "rejects malformed identifiers and capabilities" do
    bad_id = manifest_yaml(id: "Bad Id")
    bad_capability = manifest_yaml.sub("  - site\n", "  - Site\n")
    duplicate_capability = manifest_yaml.sub("  - theme\n", "  - site\n")

    expect(codes(diagnostics_for(bad_id))).to eq(["mxg:flavor/invalid-id"])
    expect(codes(diagnostics_for(bad_capability)))
      .to eq(["mxg:flavor/invalid-capability"])
    expect(codes(diagnostics_for(duplicate_capability)))
      .to eq(["mxg:flavor/duplicate-capability"])
  end

  it "rejects duplicate labels and unknown label extensions" do
    duplicate = manifest_yaml.sub(
      "    - name: demo\n      path: labels/demo.lml\n",
      "    - name: demo\n      path: labels/demo.lml\n" \
      "    - name: demo\n      path: labels/demo.lml\n"
    )
    bad_extends = manifest_yaml.sub(
      "    - name: demo\n      path: labels/demo.lml\n",
      "    - name: demo\n      path: labels/demo.lml\n" \
      "      extends: missing\n"
    )
    self_extends = manifest_yaml.sub(
      "    - name: demo\n      path: labels/demo.lml\n",
      "    - name: demo\n      path: labels/demo.lml\n" \
      "      extends: demo\n"
    )

    expect(codes(diagnostics_for(duplicate)))
      .to include("mxg:flavor/duplicate-label")
    expect(codes(diagnostics_for(bad_extends)))
      .to include("mxg:flavor/invalid-label-extends")
    expect(codes(diagnostics_for(self_extends)))
      .to include("mxg:flavor/invalid-label-extends")
  end

  it "rejects absolute, empty and missing declaration paths" do
    absolute = manifest_yaml.sub("  site: site.yaml", "  site: /etc/site.yaml")
    expect(codes(diagnostics_for(absolute))).to eq(["mxg:flavor/invalid-path"])

    empty = manifest_yaml.sub("  theme: theme.yaml", "  theme: \"\"")
    expect(codes(diagnostics_for(empty))).to eq(["mxg:flavor/invalid-path"])

    Dir.mktmpdir("mxg-flavor-package") do |dir|
      write_package(
        dir,
        manifest_yaml.sub("  pdf: pdf.xsl", "  pdf: missing.xsl")
      )
      diagnostics = described_class.load(dir) rescue $!
      expect(diagnostics).to be_a(NextGraph::FlavorPackageError)
      expect(codes(diagnostics.diagnostics)).to eq(["mxg:flavor/missing-path"])
      expect(diagnostics.message).to include('declaration path "pdf" does not exist')
    end
  end

  it "reports a missing manifest file" do
    Dir.mktmpdir("mxg-flavor-package") do |dir|
      expect { described_class.load(dir) }
        .to raise_error(NextGraph::FlavorPackageError, /flavor manifest cannot be read/)
    end
  end

  it "reports malformed manifest YAML with its origin" do
    Dir.mktmpdir("mxg-flavor-package") do |dir|
      path = File.join(dir, "flavor.yaml")
      File.write(path, "id: [\n")

      expect { described_class.load(path) }.to raise_error(NextGraph::FlavorPackageError) do |error|
        expect(error.origin.path).to eq(path)
        expect(error.origin.line).to eq(2)
        expect(error.message).to include("invalid flavor manifest YAML")
      end
    end
  end

  it "raises a GraphConfigError subclass from validate!" do
    package = described_class.from_yaml(manifest_yaml(lifecycle: "bogus"))

    expect { package.validate! }.to raise_error(NextGraph::FlavorPackageError) do |error|
      expect(error).to be_a(NextGraph::GraphConfigError)
      expect(error.code).to eq("mxg:flavor/error")
      expect(error.diagnostics.map(&:code)).to eq(["mxg:flavor/invalid-lifecycle"])
      expect(error.origin.path).to eq("flavor.yaml")
    end
  end
end

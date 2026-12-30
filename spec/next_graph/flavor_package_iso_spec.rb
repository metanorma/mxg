# frozen_string_literal: true

require "spec_helper"
require "yaml"
require "metanorma/html"

RSpec.describe "ISO flavor package" do
  # The ISO data package lives in the metanorma-iso worktree during the
  # mxg conversion; once merged it is the flavor gem's own data/iso package.
  def iso_package_dir
    candidates = [
      ENV["MXG_ISO_PACKAGE"],
      File.expand_path("../../wt/metanorma-iso-ceradoc/data/iso", NextGraph::ROOT),
      (File.join(Gem.loaded_specs["metanorma-iso"].full_gem_path, "data", "iso") if Gem.loaded_specs["metanorma-iso"]),
    ].compact
    candidates.find { |dir| File.file?(File.join(dir, "flavor.yaml")) }
  end

  before do
    skip "ISO data package with flavor.yaml is not available" unless iso_package_dir
  end

  it "conforms to the v1 package layout and manifest" do
    package = NextGraph::FlavorPackage.load(iso_package_dir)

    expect(package.id).to eq("iso")
    expect(package.name).to eq("ISO")
    expect(package.version).to eq("1.0.0")
    expect(package.lifecycle).to eq("active")
    expect(package.capabilities)
      .to include("theme", "docx", "pdf", "labels", "i18n", "boilerplate",
                  "branding")

    expect(package.branding).to be_a(NextGraph::FlavorBranding)
    expect(package.branding.name)
      .to eq("International Organization for Standardization")
    expect(package.branding.abbreviation).to eq("ISO")
    expect(package.branding.logo)
      .to eq("outputs/theme/assets/iso-logo.svg")

    expect(package.declarations.theme)
      .to eq("outputs/theme/theme.yaml")
    expect(package.declarations.assets)
      .to eq("outputs/theme/assets")
    expect(package.declarations.docx).to eq("../../data/iso-dis")
    expect(package.declarations.pdf).to eq("outputs/pdf/pdf.xsl")
    expect(package.declarations.i18n).to eq("i18n.yaml")
    expect(package.declarations.boilerplate).to eq("boilerplate")
    expect(package.declarations.labels.map(&:name)).to eq(["iso"])
    expect(package.declarations.labels.first.path)
      .to eq("ladl/label_style.lml")

    expect(package.validation_diagnostics).to eq([])
    expect(package).to be_valid

    expect(File.file?(package.resolve_path(package.declarations.theme))).to be(true)
    expect(File.directory?(package.resolve_path(package.declarations.assets)))
      .to be(true)
    expect(File.directory?(package.resolve_path(package.declarations.docx)))
      .to be(true)
    expect(File.file?(package.resolve_path(package.declarations.pdf))).to be(true)
    expect(File.file?(package.resolve_path(package.branding.logo))).to be(true)
    package.declarations.label_entries.each do |name, path|
      expect(File.file?(package.resolve_path(path))).to be(true),
                                                         "label #{name} profile is missing"
    end
  end

  it "loads the theme and publisher marks from the package" do
    package = NextGraph::FlavorPackage.load(iso_package_dir)
    theme_dir = package.resolve_path(File.dirname(package.declarations.theme))
    theme = Metanorma::Html::Theme.from_theme_dir(theme_dir)
    asset = theme.resolve_logo_asset("iso-logo.svg")

    expect(theme.publisher_name).to eq("ISO")
    expect(theme.logo_file(publisher: "ISO", use: "cover",
                           style: "color-light")).to eq("iso-logo.svg")
    expect(File.file?(asset)).to be(true)
    expect(asset).to start_with(package.resolve_path("outputs/theme/assets"))
    expect(theme.resolve_template("index.html.liquid"))
      .to eq(File.join(theme_dir, "templates", "index.html.liquid"))
  end

  it "declares the canonical outputs/pdf profile importing the ISO stylesheet" do
    package = NextGraph::FlavorPackage.load(iso_package_dir)
    pdf = package.resolve_path(package.declarations.pdf)
    text = File.read(pdf)
    href = text[/xsl:import\s+href="([^"]+)"/, 1]

    expect(href).not_to be_nil
    expect(File.file?(File.expand_path(href, File.dirname(pdf)))).to be(true)
    expect(package.declarations.pdf).to start_with("outputs/pdf/")
  end

  it "carries the i18n locale index and locale tables" do
    package = NextGraph::FlavorPackage.load(iso_package_dir)
    index = NextGraph::FlavorLocaleIndex.load(
      package.resolve_path(package.declarations.i18n),
      root: package.root
    )

    expect(index.validation_diagnostics).to eq([])
    expect(index).to be_valid
    expect(index.default_locale).to eq("en")
    expect(index.entries.map(&:locale))
      .to include("en", "fr", "ru", "de", "ja", "zh-Hans")
    index.entries.each do |entry|
      path = index.path_for(entry.locale, root: package.root)
      expect(File.file?(path)).to be(true), "missing i18n table #{path}"
    end
    expect(index.path_for("unknown", root: package.root))
      .to eq(index.path_for("en", root: package.root))
    expect(YAML.safe_load(File.read(index.path_for("fr", root: package.root))))
      .to be_a(Hash)
  end

  it "carries the boilerplate locale index and files" do
    package = NextGraph::FlavorPackage.load(iso_package_dir)
    index = NextGraph::FlavorLocaleIndex.load(
      File.join(package.resolve_path(package.declarations.boilerplate), "index.yaml"),
      root: package.root
    )

    expect(index.validation_diagnostics).to eq([])
    expect(index).to be_valid
    expect(index.entries.map(&:locale)).to eq(%w[en fr ru])
    index.entries.each do |entry|
      path = index.path_for(entry.locale, root: package.root)
      expect(File.file?(path)).to be(true), "missing boilerplate #{path}"
    end
    expect(File.read(index.path_for("fr", root: package.root)))
      .to include("REPRODUCTION INTERDITE")
  end

  it "records provenance from the metanorma-iso gem" do
    package = NextGraph::FlavorPackage.load(iso_package_dir)

    expect(package.provenance).to be_a(NextGraph::FlavorProvenance)
    expect(package.provenance.source).to eq("metanorma-iso")
    expect(package.provenance.gem).to eq("metanorma-iso")
    expect(package.provenance.repository)
      .to eq("https://github.com/metanorma/metanorma-iso")
    expect(package.provenance.path).to eq("data/iso")
    expect(package.provenance.version).not_to be_empty
  end

  it "is discovered and loaded by profile reference" do
    data_dir = File.dirname(iso_package_dir)
    loader = NextGraph::FlavorPackageLoader.new(roots: [data_dir])

    discovered = loader.discover("iso", source: "flavor")
    expect(discovered.id).to eq("iso")
    expect(discovered.root).to eq(File.expand_path(iso_package_dir))

    profile = NextGraph::Config::Profile.new(
      name: "iso-site", kind: "theme", source: "flavor",
      options: { "flavor" => "iso", "data_dir" => data_dir }
    )
    expect(loader.load_profile(profile).id).to eq("iso")
  end

  it "resolves ISO declarations through FlavorPrecedence" do
    package = NextGraph::FlavorPackage.load(iso_package_dir)
    precedence = NextGraph::FlavorPrecedence.new(
      engine: NextGraph::GraphRecord.new([["theme", "engine/theme.yaml"]]),
      flavor: package,
      document: NextGraph::GraphRecord.new([["labels", "document-labels"]])
    )

    expect(precedence.resolve("theme"))
      .to eq("outputs/theme/theme.yaml")
    expect(precedence.source("theme")).to eq(:flavor)
    expect(precedence.resolve("pdf")).to eq("outputs/pdf/pdf.xsl")
    expect(precedence.resolve("labels")).to eq("document-labels")
    expect(precedence.resolve("branding.abbreviation")).to eq("ISO")
  end
end

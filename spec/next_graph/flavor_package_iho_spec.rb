# frozen_string_literal: true

require "spec_helper"
require "yaml"
require "metanorma/html"

RSpec.describe "IHO flavor package" do
  # The IHO data package lives in the metanorma-iho worktree during the mxg
  # conversion; once merged it is the flavor gem's own data/iho package.
  def iho_package_dir
    candidates = [
      ENV["MXG_IHO_PACKAGE"],
      File.expand_path("../../wt/metanorma-iho-mxg-stack/data/iho", NextGraph::ROOT),
      (File.join(Gem.loaded_specs["metanorma-iho"].full_gem_path, "data", "iho") if Gem.loaded_specs["metanorma-iho"]),
    ].compact
    candidates.find { |dir| File.file?(File.join(dir, "flavor.yaml")) }
  end

  before do
    skip "IHO data package with flavor.yaml is not available" unless iho_package_dir
  end

  it "conforms to the v1 package layout and manifest" do
    package = NextGraph::FlavorPackage.load(iho_package_dir)

    expect(package.id).to eq("iho")
    expect(package.name).to eq("IHO")
    expect(package.version).to eq("1.0.0")
    expect(package.lifecycle).to eq("active")
    expect(package.capabilities)
      .to include("site", "theme", "pdf", "labels", "i18n", "boilerplate",
                  "branding")

    expect(package.branding).to be_a(NextGraph::FlavorBranding)
    expect(package.branding.name)
      .to eq("International Hydrographic Organization")
    expect(package.branding.abbreviation).to eq("IHO")
    expect(package.branding.logo).to eq("outputs/theme/assets/iho-logo.svg")

    expect(package.declarations.site).to eq("site.yaml")
    expect(package.declarations.presentation)
      .to eq("presentation/site.yaml")
    expect(package.declarations.theme)
      .to eq("outputs/theme/theme.yaml")
    expect(package.declarations.pdf).to eq("pdf.xsl")
    expect(package.declarations.assets).to eq("outputs/theme/assets")
    expect(package.declarations.ladl).to eq("ladl")
    expect(package.declarations.label_selection).to eq("ladl/selection.yaml")
    expect(package.declarations.i18n).to eq("i18n.yaml")
    expect(package.declarations.boilerplate).to eq("boilerplate")
    expect(package.declarations.labels.map(&:name)).to eq(%w[iho s4])

    expect(package.validation_diagnostics).to eq([])
    expect(package).to be_valid

    %w[site.yaml theme.yaml pdf.xsl].each do |file|
      expect(File.file?(package.resolve_path(file))).to be(true), "#{file} is missing"
    end
    expect(File.directory?(package.resolve_path(package.declarations.assets)))
      .to be(true)
    expect(File.file?(package.resolve_path("assets/iho-logo.svg"))).to be(true)
    expect(File.file?(package.resolve_path(package.branding.logo))).to be(true)
    expect(File.file?(package.resolve_path(
      package.declarations.theme
    ))).to be(true)
    expect(File.file?(package.resolve_path(
      package.declarations.presentation
    ))).to be(true)
    package.declarations.label_entries.each do |name, path|
      expect(File.file?(package.resolve_path(path))).to be(true),
                                                         "label #{name} profile is missing"
    end
  end

  it "loads the theme and publisher marks from the package" do
    package = NextGraph::FlavorPackage.load(iho_package_dir)
    theme_dir = package.resolve_path(
      File.dirname(package.declarations.theme)
    )
    theme = Metanorma::Html::Theme.from_theme_dir(theme_dir)

    expect(theme.publisher_name).to eq("IHO")
    expect(theme.logo_file(publisher: "IHO", use: "cover",
                           style: "color-light", lang: "fr"))
      .to eq("iho-logo_iho-fr.svg")
    asset = theme.resolve_logo_asset("iho-logo_iho-fr.svg")
    expect(File.file?(asset)).to be(true)
    expect(asset).to start_with(package.resolve_path("outputs/theme/assets"))
    expect(theme.resolve_template("index.html.liquid"))
      .to eq(File.join(theme_dir, "templates", "index.html.liquid"))
  end

  it "declares the S-4 label style as an overlay over the IHO label style" do
    package = NextGraph::FlavorPackage.load(iho_package_dir)
    iho = package.declarations.labels.find { |label| label.name == "iho" }
    s4 = package.declarations.labels.find { |label| label.name == "s4" }

    expect(iho.extends).to be_nil
    expect(s4.extends).to eq("iho")
    expect(iho.path).to eq("ladl/label_style.lml")
    expect(s4.path).to eq("ladl/s4_label_style.lml")
  end

  it "declares the label-style selection rule as package data" do
    package = NextGraph::FlavorPackage.load(iho_package_dir)
    selection = NextGraph::FlavorLabelSelection.load(
      package.resolve_path(package.declarations.label_selection)
    )

    expect(selection.validation_diagnostics).to eq([])
    expect(selection).to be_valid
    expect(selection.default).to eq("iho")
    expect(selection.style_for(docnumber: "4", identifier_part: true)).to eq("s4")
    expect(selection.style_for(docnumber: "4", identifier_part: false)).to eq("iho")
    expect(selection.style_for(docnumber: "3", identifier_part: true)).to eq("iho")
    expect(selection.style_for(docnumber: nil, identifier_part: nil)).to eq("iho")

    label_names = package.declarations.labels.map(&:name)
    expect(label_names).to include(selection.default)
    expect(selection.rules.map(&:style).all? { |style| label_names.include?(style) })
      .to be(true)
  end

  it "carries the i18n locale tables as package data" do
    package = NextGraph::FlavorPackage.load(iho_package_dir)
    index = NextGraph::FlavorLocaleIndex.load(
      package.resolve_path(package.declarations.i18n),
      root: package.root
    )

    expect(index.validation_diagnostics).to eq([])
    expect(index).to be_valid
    expect(index.default_locale).to eq("en")
    expect(index.entries.map(&:locale)).to eq(%w[en es fr])
    index.entries.each do |entry|
      path = index.path_for(entry.locale, root: package.root)
      expect(File.file?(path)).to be(true), "missing i18n table #{path}"
    end
    french = index.path_for("fr", root: package.root)
    expect(YAML.safe_load(File.read(french))["table_of_contents"])
      .to eq("Table des matières")
    expect(index.path_for("de", root: package.root))
      .to eq(index.path_for("en", root: package.root))
  end

  it "carries the normative boilerplate as package data" do
    package = NextGraph::FlavorPackage.load(iho_package_dir)
    index = NextGraph::FlavorLocaleIndex.load(
      File.join(package.resolve_path(package.declarations.boilerplate), "index.yaml"),
      root: package.root
    )

    expect(index.validation_diagnostics).to eq([])
    expect(index).to be_valid
    expect(index.entries.map(&:locale)).to eq(%w[en es fr])
    index.entries.each do |entry|
      path = index.path_for(entry.locale, root: package.root)
      expect(File.file?(path)).to be(true), "missing boilerplate #{path}"
    end
    expect(File.read(index.path_for("fr", root: package.root)))
      .to include("Organisation hydrographique internationale")
    expect(File.read(index.path_for("es", root: package.root)))
      .to include("Organización Hidrográfica Internacional")
    expect(File.read(index.path_for("en", root: package.root)))
      .to include("International Hydrographic Organization")
  end

  it "records provenance from the metanorma-iho gem" do
    package = NextGraph::FlavorPackage.load(iho_package_dir)

    expect(package.provenance).to be_a(NextGraph::FlavorProvenance)
    expect(package.provenance.source).to eq("metanorma-iho")
    expect(package.provenance.gem).to eq("metanorma-iho")
    expect(package.provenance.repository)
      .to eq("https://github.com/metanorma/metanorma-iho")
    expect(package.provenance.path).to eq("data/iho")
    expect(package.provenance.version).not_to be_empty
  end

  it "is discovered by manifest metadata from the package data directory" do
    data_dir = File.dirname(iho_package_dir)
    loader = NextGraph::FlavorPackageLoader.new(roots: [data_dir])

    package = loader.discover("iho")

    expect(package.id).to eq("iho")
    expect(package.root).to eq(File.expand_path(iho_package_dir))
  end

  it "is discovered from the metanorma-iho gem data directory" do
    gem_root = File.dirname(File.dirname(iho_package_dir))
    loader = NextGraph::FlavorPackageLoader.new(
      gem_directory: ->(name) { name == "metanorma-iho" ? gem_root : nil }
    )

    package = loader.discover("iho", source: "flavor")

    expect(package.id).to eq("iho")
    expect(package.root).to eq(File.expand_path(iho_package_dir))
  end

  it "loads through a flavor profile reference" do
    profile = NextGraph::Config::Profile.new(
      name: "iho-site", kind: "site", source: "flavor",
      options: { "flavor" => "iho", "data_dir" => File.dirname(iho_package_dir) }
    )

    package = NextGraph::FlavorPackageLoader.new.load_profile(profile)

    expect(package.id).to eq("iho")
    expect(package.declarations.theme).to eq("outputs/theme/theme.yaml")
  end

  it "resolves IHO declarations with engine < flavor < taste < document < invocation" do
    package = NextGraph::FlavorPackage.load(iho_package_dir)
    precedence = NextGraph::FlavorPrecedence.new(
      engine: NextGraph::GraphRecord.new([
        ["site", "engine/site.yaml"],
        ["theme", "engine/theme.yaml"],
        ["pdf", "engine/pdf.xsl"],
      ]),
      flavor: package,
      document: NextGraph::GraphRecord.new([["theme", "document/theme.yaml"]]),
      invocation: NextGraph::GraphRecord.new([["site", "invocation/site.yaml"]])
    )

    expect(precedence.resolve("site")).to eq("invocation/site.yaml")
    expect(precedence.source("site")).to eq(:invocation)
    expect(precedence.resolve("theme")).to eq("document/theme.yaml")
    expect(precedence.source("theme")).to eq(:document)
    expect(precedence.resolve("pdf")).to eq("pdf.xsl")
    expect(precedence.source("pdf")).to eq(:flavor)
    expect(precedence.resolve("assets")).to eq("outputs/theme/assets")
    expect(precedence.resolve("branding.abbreviation")).to eq("IHO")
    expect(precedence.resolve("branding.logo"))
      .to eq("outputs/theme/assets/iho-logo.svg")
    labels = precedence.resolve("labels")
    expect(labels.keys).to eq(%w[iho s4])
    expect(labels["iho"]).to eq("ladl/label_style.lml")
    expect(labels["s4"]).to eq("ladl/s4_label_style.lml")
    expect(precedence.resolve("label_selection")).to eq("ladl/selection.yaml")
    expect(precedence.resolve("i18n")).to eq("i18n.yaml")
  end
end

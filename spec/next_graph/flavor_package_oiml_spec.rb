# frozen_string_literal: true

require "spec_helper"
require "metanorma/html"

RSpec.describe "OIML flavor package" do
  # The OIML data package lives in the metanorma-oiml worktree during the
  # mxg conversion; once merged it is the flavor gem's own data/oiml package.
  def oiml_package_dir
    candidates = [
      ENV["MXG_OIML_PACKAGE"],
      File.expand_path("../../wt/metanorma-oiml-mxg-stack/data/oiml", NextGraph::ROOT),
      (File.join(Gem.loaded_specs["metanorma-oiml"].full_gem_path, "data", "oiml") if Gem.loaded_specs["metanorma-oiml"]),
    ].compact
    candidates.find { |dir| File.file?(File.join(dir, "flavor.yaml")) }
  end

  before do
    skip "OIML data package with flavor.yaml is not available" unless oiml_package_dir
  end

  it "conforms to the v1 package layout and manifest" do
    package = NextGraph::FlavorPackage.load(oiml_package_dir)

    expect(package.id).to eq("oiml")
    expect(package.name).to eq("OIML")
    expect(package.lifecycle).to eq("active")
    expect(package.capabilities)
      .to include("theme", "labels", "pdf", "branding")
    expect(package.branding).to be_a(NextGraph::FlavorBranding)
    expect(package.branding.name)
      .to eq("International Organization of Legal Metrology")
    expect(package.branding.abbreviation).to eq("OIML")
    expect(package.branding.logo).to eq("assets/oiml-logo_icon-light.svg")

    expect(package.declarations.theme).to eq("outputs/theme/theme.yaml")
    expect(package.declarations.assets).to eq("outputs/theme/assets")
    expect(package.declarations.labels.map(&:name)).to eq(["oiml"])

    expect(package.validation_diagnostics).to eq([])
    expect(package).to be_valid
    expect(File.file?(package.resolve_path(package.branding.logo))).to be(true)
    expect(File.file?(package.resolve_path(package.declarations.theme)))
      .to be(true)
    expect(File.directory?(package.resolve_path(package.declarations.assets)))
      .to be(true)
  end

  it "loads the theme and publisher marks from the package" do
    package = NextGraph::FlavorPackage.load(oiml_package_dir)
    theme_dir = package.resolve_path(File.dirname(package.declarations.theme))
    theme = Metanorma::Html::Theme.from_theme_dir(theme_dir)

    expect(theme.publishers).to include("OIML")
    expect(theme.logo_file(publisher: "OIML", use: "cover",
                           style: "color-light"))
      .to eq("oiml-logo_icon-light.svg")
    asset = theme.resolve_logo_asset("oiml-logo_icon-light.svg")
    expect(File.file?(asset)).to be(true)
    expect(asset).to start_with(package.resolve_path("outputs/theme/assets"))
  end

  it "resolves the branding declaration through precedence" do
    package = NextGraph::FlavorPackage.load(oiml_package_dir)
    precedence = NextGraph::FlavorPrecedence.new(
      flavor: package,
      invocation: { "branding" => { "logo" => "custom.svg" } }
    )

    expect(precedence.resolve("branding.abbreviation")).to eq("OIML")
    expect(precedence.source("branding.abbreviation")).to eq(:flavor)
    expect(precedence.resolve("branding.logo")).to eq("custom.svg")
    expect(precedence.source("branding.logo")).to eq(:invocation)
  end
end

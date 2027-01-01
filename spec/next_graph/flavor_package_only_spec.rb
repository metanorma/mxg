# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "yaml"
require "metanorma/html"

# Package-only proof (#34): the IHO and ISO flavor packages carry the
# rendering inputs (theme, assets, label profiles and selection, i18n,
# boilerplate, site/presentation profiles, branding logo) as package data.
# Each package is copied into a directory tree that holds no flavor gem
# source, loaded from that copy alone, validated, discovered by manifest
# metadata and resolved through a rendering configuration's flavor profile,
# and every rendering input is read from the copy.
#
# Known conversion gap (#34): the publication PDF profile
# (`outputs/pdf/pdf.xsl`, IHO `pdf.xsl`) imports its stylesheet from the
# gem's `lib/metanorma/<flavor>/xsl/` tree (the flavor XSL assets live with
# the flavor presentation code, not in the package), and the ISO DOCX
# template data stays under the gem's `data/iso-dis/` beside the package
# (the package declares it as `../../data/iso-dis`). The spec proves the
# package-data surface and names the import target; it does not claim the
# XSL source is package data.
RSpec.describe "flavor packages render from package data only" do
  def package_dir(env, worktree, flavor)
    candidates = [
      ENV[env],
      File.expand_path("../../wt/#{worktree}/data/#{flavor}", NextGraph::ROOT),
      (File.join(Gem.loaded_specs["metanorma-#{flavor}"].full_gem_path,
                 "data", flavor) if Gem.loaded_specs["metanorma-#{flavor}"]),
    ].compact
    candidates.find { |dir| File.file?(File.join(dir, "flavor.yaml")) }
  end

  def iho_package_dir
    package_dir("MXG_IHO_PACKAGE", "metanorma-iho-mxg-stack", "iho")
  end

  def iso_package_dir
    package_dir("MXG_ISO_PACKAGE", "metanorma-iso-ceradoc", "iso")
  end

  # copy the package (plus any sibling data directory it declares outside
  # its own root) into a fresh directory tree with no flavor gem source
  def copy_package(dir, source_dir, siblings: {})
    data_dir = File.join(dir, "data")
    FileUtils.mkdir_p(data_dir)
    FileUtils.cp_r(source_dir, data_dir)
    siblings.each do |name, path|
      FileUtils.cp_r(path, File.join(data_dir, name))
    end
    File.join(data_dir, File.basename(source_dir))
  end

  def profile(name:, flavor:, kind: "site")
    NextGraph::Config::Profile.new(
      name: name, kind: kind, version: "1", source: "flavor",
      options: { "flavor" => flavor },
    )
  end

  def configuration_for(flavor, profiles)
    NextGraph::Config::File.new(
      schema_version: "1", id: "package-only-#{flavor}", profiles: profiles,
    )
  end

  # temporarily reset the registered flavor packages, restoring the
  # previously registered packages afterwards
  def with_reset_packages
    saved = NextGraph::MetanormaFlavors.packages.to_a
    NextGraph::MetanormaFlavors.reset_packages
    yield
  ensure
    NextGraph::MetanormaFlavors.reset_packages
    saved.each { |package| NextGraph::MetanormaFlavors.register_package(package) }
  end

  def assert_inside_package(package, copy_root, outside: {})
    root = File.expand_path(copy_root)
    package.declarations.declared_paths.each do |field, value|
      resolved = package.resolve_path(value)
      if outside.key?(field)
        expect(resolved).to start_with(
          "#{File.expand_path(outside.fetch(field))}#{File::SEPARATOR}"
        )
        next
      end

      expect(resolved).to start_with("#{root}#{File::SEPARATOR}"),
                           "declaration #{field} (#{value}) leaves the package copy"
    end
    package.declarations.label_entries.each do |name, value|
      resolved = package.resolve_path(value)
      expect(resolved).to start_with("#{root}#{File::SEPARATOR}"),
                           "label #{name} (#{value}) leaves the package copy"
      expect(File.file?(resolved)).to be(true)
    end
    logo = package.resolve_path(package.branding.logo)
    expect(logo).to start_with("#{root}#{File::SEPARATOR}")
    expect(File.file?(logo)).to be(true)
  end

  def assert_theme_from_package(package, copy_root, publisher:, logo_file:,
                                lang: nil)
    theme_dir = package.resolve_path(
      File.dirname(package.declarations.theme)
    )
    theme = Metanorma::Html::Theme.from_theme_dir(theme_dir)
    expect(theme.publisher_name).to eq(publisher)
    options = { publisher: publisher, use: "cover", style: "color-light" }
    options[:lang] = lang if lang
    expect(theme.logo_file(**options)).to eq(logo_file)
    asset = theme.resolve_logo_asset(logo_file)
    expect(File.file?(asset)).to be(true)
    expect(asset).to start_with(
      package.resolve_path(package.declarations.assets)
    )
    expect(asset).to start_with("#{File.expand_path(copy_root)}#{File::SEPARATOR}")
    template = theme.resolve_template("index.html.liquid")
    expect(File.file?(template)).to be(true)
    expect(template).to start_with(package.resolve_path(
      File.dirname(package.declarations.theme)
    ))
  end

  def assert_locale_indexes_from_package(package, copy_root)
    root = File.expand_path(copy_root)
    i18n = NextGraph::FlavorLocaleIndex.load(
      package.resolve_path(package.declarations.i18n),
      root: package.root,
    )
    expect(i18n.validation_diagnostics).to eq([])
    expect(i18n).to be_valid
    i18n.entries.each do |entry|
      path = i18n.path_for(entry.locale, root: package.root)
      expect(File.file?(path)).to be(true), "missing #{path}"
      expect(path).to start_with("#{root}#{File::SEPARATOR}")
    end
    boilerplate = NextGraph::FlavorLocaleIndex.load(
      File.join(package.resolve_path(package.declarations.boilerplate),
                "index.yaml"),
      root: package.root,
    )
    expect(boilerplate.validation_diagnostics).to eq([])
    expect(boilerplate).to be_valid
    boilerplate.entries.each do |entry|
      path = boilerplate.path_for(entry.locale, root: package.root)
      expect(File.file?(path)).to be(true), "missing #{path}"
      expect(path).to start_with("#{root}#{File::SEPARATOR}")
    end
  end

  describe "IHO package" do
    before do
      skip "IHO data package with flavor.yaml is not available" unless iho_package_dir
    end

    it "loads every rendering input from a package-only copy" do
      Dir.mktmpdir("mxg-iho-package-only") do |dir|
        copy_root = copy_package(dir, iho_package_dir)
        package = NextGraph::FlavorPackage.load(copy_root)

        expect(package).to be_valid
        expect(package.validation_diagnostics).to eq([])
        expect(package.root).to eq(File.expand_path(copy_root))
        assert_inside_package(package, copy_root)
        assert_theme_from_package(
          package, copy_root, publisher: "IHO",
          logo_file: "iho-logo_iho-fr.svg", lang: "fr",
        )
        assert_locale_indexes_from_package(package, copy_root)

        selection = NextGraph::FlavorLabelSelection.load(
          package.resolve_path(package.declarations.label_selection)
        )
        expect(selection).to be_valid
        expect(selection.style_for(docnumber: "4", identifier_part: true))
          .to eq("s4")

        # site and presentation profiles are package files, not gem sources
        %w[site presentation].each do |declaration|
          path = package.resolve_path(package.declarations.public_send(declaration))
          expect(File.file?(path)).to be(true), "#{declaration} is not a package file"
          expect(YAML.safe_load(File.read(path))).to be_a(Hash)
        end
      end
    end

    it "is discovered by manifest metadata and resolved from a flavor profile without gem sources" do
      Dir.mktmpdir("mxg-iho-package-only") do |dir|
        copy_root = copy_package(dir, iho_package_dir)
        data_dir = File.dirname(copy_root)
        loader = NextGraph::FlavorPackageLoader.new(roots: [data_dir])

        discovered = loader.discover("iho", source: "flavor")
        expect(discovered.id).to eq("iho")
        expect(discovered.root).to eq(File.expand_path(copy_root))

        configuration = configuration_for("iho", [
          profile(name: "site-web", flavor: "iho", kind: "site"),
          profile(name: "print-pdf", flavor: "iho", kind: "pdf"),
        ])
        with_reset_packages do
          loaded = NextGraph::MetanormaFlavors.load_packages(
            configuration, loader: loader
          )
          expect(loaded.map(&:id)).to eq(["iho"])
          expect(loaded.first.root).to eq(File.expand_path(copy_root))
          expect(NextGraph::MetanormaFlavors.package("iho").root)
            .to eq(File.expand_path(copy_root))
        end
      end
    end

    it "records the PDF stylesheet import target the package declares" do
      Dir.mktmpdir("mxg-iho-package-only") do |dir|
        copy_root = copy_package(dir, iho_package_dir)
        package = NextGraph::FlavorPackage.load(copy_root)
        pdf_path = package.resolve_path(package.declarations.pdf)
        href = File.read(pdf_path)[/xsl:import\s+href="([^"]+)"/, 1]

        expect(href).not_to be_nil
        # the XSL itself is still the gem's lib/metanorma/iho/xsl source
        # (gap #34): the import resolves against the package root to a path
        # outside the package copy
        target = File.expand_path(href, File.dirname(pdf_path))
        expect(target).not_to start_with(
          "#{File.expand_path(copy_root)}#{File::SEPARATOR}"
        )
        expect(target).to end_with("iho/xsl/iho.specification.xsl")
      end
    end
  end

  describe "ISO package" do
    before do
      skip "ISO data package with flavor.yaml is not available" unless iso_package_dir
    end

    def iso_copy(dir)
      source = iso_package_dir
      sibling = File.expand_path("../iso-dis", source)
      siblings = File.directory?(sibling) ? { "iso-dis" => sibling } : {}
      copy_package(dir, source, siblings: siblings)
    end

    it "loads every rendering input from a package-only copy" do
      Dir.mktmpdir("mxg-iso-package-only") do |dir|
        copy_root = iso_copy(dir)
        package = NextGraph::FlavorPackage.load(copy_root)

        expect(package).to be_valid
        expect(package.validation_diagnostics).to eq([])
        expect(package.root).to eq(File.expand_path(copy_root))
        assert_inside_package(
          package, copy_root,
          outside: { "docx" => File.dirname(copy_root) },
        )
        assert_theme_from_package(
          package, copy_root, publisher: "ISO", logo_file: "iso-logo.svg",
        )
        assert_locale_indexes_from_package(package, copy_root)

        # the DOCX template data declared beside the package resolves inside
        # the data tree (no gem lib source)
        docx = package.resolve_path(package.declarations.docx)
        expect(File.directory?(docx)).to be(true)
        expect(docx).to start_with(
          "#{File.expand_path(File.dirname(copy_root))}#{File::SEPARATOR}"
        )
      end
    end

    it "is discovered by manifest metadata and resolved from a flavor profile without gem sources" do
      Dir.mktmpdir("mxg-iso-package-only") do |dir|
        copy_root = iso_copy(dir)
        data_dir = File.dirname(copy_root)
        loader = NextGraph::FlavorPackageLoader.new(roots: [data_dir])

        discovered = loader.discover("iso", source: "flavor")
        expect(discovered.id).to eq("iso")
        expect(discovered.root).to eq(File.expand_path(copy_root))

        configuration = configuration_for("iso", [
          profile(name: "iso-theme", flavor: "iso", kind: "theme"),
          profile(name: "iso-pdf", flavor: "iso", kind: "pdf"),
        ])
        with_reset_packages do
          loaded = NextGraph::MetanormaFlavors.load_packages(
            configuration, loader: loader
          )
          expect(loaded.map(&:id)).to eq(["iso"])
          expect(loaded.first.root).to eq(File.expand_path(copy_root))
        end
      end
    end

    it "declares the canonical PDF profile and records its import target" do
      Dir.mktmpdir("mxg-iso-package-only") do |dir|
        copy_root = iso_copy(dir)
        package = NextGraph::FlavorPackage.load(copy_root)
        pdf_path = package.resolve_path(package.declarations.pdf)
        expect(package.declarations.pdf).to eq("outputs/pdf/pdf.xsl")
        href = File.read(pdf_path)[/xsl:import\s+href="([^"]+)"/, 1]

        expect(href).not_to be_nil
        target = File.expand_path(href, File.dirname(pdf_path))
        expect(target).not_to start_with(
          "#{File.expand_path(copy_root)}#{File::SEPARATOR}"
        )
        expect(target).to end_with("iso/xsl/iso.international-standard.xsl")
      end
    end
  end
end

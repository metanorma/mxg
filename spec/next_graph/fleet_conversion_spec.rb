# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "json"

RSpec.describe NextGraph::FleetConversion do
  def write_file(root, relative, content)
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def build_fleet(base)
    flavors = File.join(base, "flavors")
    tastes = File.join(base, "tastes")
    samples = File.join(base, "samples")

    iho_repo = File.join(flavors, "metanorma-iho")
    write_file(iho_repo, "metanorma-iho.gemspec", <<~RUBY)
      Gem::Specification.new do |s|
        s.name = "IHO"
        s.version = "1.2.3"
        s.authors = ["International Hydrographic Organization"]
        s.licenses = ["CC0"]
      end
    RUBY
    iho_data = File.join(iho_repo, "data", "iho")
    write_file(iho_data, "site.yaml", "base_url: https://iho.int\n")
    write_file(iho_data, "theme.yaml", "primary: '#0055aa'\n")
    write_file(iho_data, "pdf.xsl", "<xsl/>\n")
    write_file(iho_data, "iho_label_style.lml", "label style\n")
    write_file(iho_data, "i18n.yaml", "en: {}\n")
    write_file(iho_data, "copyright.adoc", "Copyright IHO\n")
    write_file(iho_data, "presentation.yaml", "profile: iho\n")
    write_file(iho_data, "logo.svg", "<svg/>\n")
    write_file(iho_data, "assets/iho.svg", "<svg/>\n")
    write_file(iho_data, "templates/cover.html.liquid", "cover\n")
    write_file(iho_data, "inputs/syntax.yaml", "syntax: adoc\n")
    write_file(iho_data, "model/composition.yaml", "model: iho\n")
    write_file(iho_data, "validation/rules.yaml", "rules: []\n")
    # a non-flavor repository is ignored
    write_file(flavors, "metanorma-taste/README.adoc", "taste gem\n")

    elf = File.join(tastes, "elf")
    write_file(elf, "config.yaml", <<~YAML)
      flavor: elf
      owner: EXPRESS Language Foundation
      base-flavor: iso
      version: 1.0.0
      license: CC0
    YAML
    write_file(elf, "elf_label_style.lml", "label style\n")
    write_file(elf, "i18n.yaml", "en: {}\n")
    write_file(elf, "copyright.adoc", "Copyright ELF\n")
    write_file(elf, "theme.yaml", "primary: '#111111'\n")
    write_file(elf, "elf.xsl", "<xsl/>\n")
    write_file(elf, "templates/cover.html.liquid", "cover\n")

    write_file(samples, "mn-samples-iho/doc.adoc",
               "= S-4\n:mn-document-class: iho\n\nText\n")
    write_file(samples, "mn-samples-iho/input.yml",
               "schema_version: \"1\"\nid: iho\n")
    write_file(samples, "mn-samples-iho/output.yml",
               "schema_version: \"1\"\nid: iho-out\n")
    write_file(samples, "mn-samples-iho/README.adoc", "= Samples\n")
    write_file(samples, "mn-samples-elf/doc.adoc",
               "= EXPRESS\n:mn-document-class: elf\n\nText\n")
    write_file(samples, "mn-samples-elf/output.yml",
               "schema_version: \"1\"\nid: elf-out\n")
    write_file(samples, "mn-samples-unknown/doc.adoc",
               "= Unknown\n:mn-document-class: unknown\n")
    write_file(samples, "mn-samples-unknown/input.yml",
               "schema_version: \"1\"\nid: unknown\n")

    NextGraph::FleetConversion::Discovery.new(
      samples_root: samples,
      flavors_root: flavors,
      tastes_root: tastes,
    )
  end

  it "discovers flavors, tastes and samples with their package/config mapping" do
    Dir.mktmpdir("mxg-fleet") do |dir|
      manifest = build_fleet(dir).mapping

      expect(manifest.ids).to eq(%w[elf iho])
      iho = manifest.target("iho")
      expect(iho.kind).to eq("flavor")
      expect(iho.package_id).to eq("iho")
      expect(iho.gem).to eq("metanorma-iho")
      expect(iho.version).to eq("1.2.3")
      expect(iho.name).to eq("IHO")
      expect(iho.authors).to eq(["International Hydrographic Organization"])
      expect(iho.license).to eq("CC0")
      expect(iho.source).to end_with("flavors/metanorma-iho/data/iho")
      expect(iho.provenance.gem).to eq("metanorma-iho")
      expect(iho.sample_repo_names).to eq(["mn-samples-iho"])
      expect(iho.config_refs).to eq(
        ["mn-samples-iho:input.yml", "mn-samples-iho:output.yml"]
      )

      elf = manifest.target("elf")
      expect(elf.kind).to eq("taste")
      expect(elf.base_flavor).to eq("iso")
      expect(elf.version).to eq("1.0.0")
      expect(elf.authors).to eq(["EXPRESS Language Foundation"])
      expect(elf.sample_repo_names).to eq(["mn-samples-elf"])
      expect(elf.config_refs).to eq(["mn-samples-elf:output.yml"])

      expect(manifest.unmapped_samples.map(&:repo)).to eq(["mn-samples-unknown"])
      expect(manifest.unmapped_samples.first.configs).to eq(["input.yml"])

      manifest_path = File.join(dir, "fleet-manifest.json")
      NextGraph::FleetConversion.write_json(manifest_path, manifest)
      loaded = NextGraph::FleetConversion.load_manifest(manifest_path)
      expect(loaded.ids).to eq(%w[elf iho])
      expect(loaded.target("iho").config_refs)
        .to eq(["mn-samples-iho:input.yml", "mn-samples-iho:output.yml"])
      expect(loaded.unmapped_samples.map(&:repo)).to eq(["mn-samples-unknown"])
    end
  end

  it "plans the conversion before anything runs" do
    Dir.mktmpdir("mxg-fleet") do |dir|
      manifest = build_fleet(dir).mapping
      packages_root = File.join(dir, "packages")
      plan = described_class.plan(manifest, packages_root: packages_root)

      expect(plan.complete?).to be(false)
      expect(plan.summary).to include(
        "targets" => 2, "complete" => 0, "failed" => 0,
        "pending" => 2, "with_blockers" => 0
      )
      entry = plan.entry("iho")
      expect(entry.status).to eq("pending")
      expect(entry.package_path).to eq(File.join(packages_root, "iho"))
      expect(entry.source_present?).to be(true)
      expect(entry.blockers).to eq([])
      expect(entry.config_refs).to include("mn-samples-iho:input.yml")
      expect(entry.steps.map(&:name)).to eq(NextGraph::FleetConversion::STEPS)
      expect(entry.steps.map(&:status).uniq).to eq(["pending"])
      expect(plan.entry("elf").report["base_flavor"]).to eq("iso")
    end
  end

  it "converts the fleet into valid v1 packages and tracks completion" do
    Dir.mktmpdir("mxg-fleet") do |dir|
      manifest = build_fleet(dir).mapping
      packages_root = File.join(dir, "packages")
      state_path = File.join(dir, "state.json")
      runner = described_class::Runner.new(
        manifest: manifest, packages_root: packages_root,
        state_path: state_path
      )
      state = runner.run

      expect(state.summary).to include(
        "targets" => 2, "complete" => 2, "failed" => 0,
        "pending" => 0, "steps_done" => 22, "steps_total" => 22
      )
      expect(File.file?(state_path)).to be(true)
      reloaded = described_class.load_state(state_path)
      expect(reloaded.summary).to eq(state.summary)

      iho_package = File.join(packages_root, "iho")
      expect(NextGraph::GraphCanonical.directory_files(iho_package)).to eq(
        [
          "boilerplate/copyright.adoc",
          "flavor.yaml",
          "i18n.yaml",
          "inputs/syntax.yaml",
          "ladl/iho_label_style.lml",
          "model/composition.yaml",
          "outputs/pdf/pdf.xsl",
          "outputs/site/site.yaml",
          "outputs/theme/assets/iho.svg",
          "outputs/theme/assets/logo.svg",
          "outputs/theme/templates/cover.html.liquid",
          "outputs/theme/theme.yaml",
          "presentation/presentation.yaml",
          "validation/rules.yaml",
        ]
      )
      package = NextGraph::FlavorPackage.load(iho_package)
      expect(package.id).to eq("iho")
      expect(package.version).to eq("1.2.3")
      expect(package.name).to eq("IHO")
      expect(package.lifecycle).to eq("active")
      expect(package.provenance.gem).to eq("metanorma-iho")
      expect(package.declarations.ladl).to eq("ladl")
      expect(package.declarations.labels.map(&:name)).to eq(["iho"])
      expect(package.declarations.labels.first.path)
        .to eq("ladl/iho_label_style.lml")
      expect(package.declarations.i18n).to eq("i18n.yaml")
      expect(package.declarations.presentation).to eq("presentation")
      expect(package.declarations.site).to eq("outputs/site")
      expect(package.declarations.theme).to eq("outputs/theme")
      expect(package.declarations.pdf).to eq("outputs/pdf")
      expect(package.declarations.assets).to eq("outputs/theme/assets")
      expect(package.declarations.inputs).to eq("inputs")
      expect(package.declarations.model).to eq("model")
      expect(package.declarations.validation).to eq("validation")

      elf_package = File.join(packages_root, "elf")
      expect(NextGraph::GraphCanonical.directory_files(elf_package)).to eq(
        [
          "boilerplate/copyright.adoc",
          "flavor.yaml",
          "i18n.yaml",
          "ladl/elf_label_style.lml",
          "model/config.yaml",
          "outputs/pdf/elf.xsl",
          "outputs/theme/templates/cover.html.liquid",
          "outputs/theme/theme.yaml",
        ]
      )
      elf = NextGraph::FlavorPackage.load(elf_package)
      expect(elf.id).to eq("elf")
      expect(elf.version).to eq("1.0.0")
      expect(elf.authors).to eq(["EXPRESS Language Foundation"])
      expect(elf.provenance.gem).to eq("metanorma-taste")

      state.targets.each do |target_state|
        expect(target_state.complete?).to be(true)
        expect(target_state.completion).to eq(100)
        expect(target_state.package_checksum).to eq(
          NextGraph::GraphCanonical.directory_sha256(target_state.package_path)
        )
        statuses = target_state.steps.map(&:status)
        expect(statuses).to all(satisfy { |status| %w[done skipped].include?(status) })
        expect(target_state.signed?).to be(false)
        expect(target_state.step("sign").status).to eq("skipped")
      end

      plan = described_class.plan(manifest, state: state, packages_root: packages_root)
      expect(plan.complete?).to be(true)
      expect(plan.summary).to include("complete" => 2, "failed" => 0)
      expect(plan.entry("iho").report).to include(
        "status" => "complete", "completion" => 100,
        "configs" => ["mn-samples-iho:input.yml", "mn-samples-iho:output.yml"]
      )
    end
  end

  it "resumes safely: completed steps skip, changed inputs and outputs rerun" do
    Dir.mktmpdir("mxg-fleet") do |dir|
      manifest = build_fleet(dir).mapping
      packages_root = File.join(dir, "packages")
      state_path = File.join(dir, "state.json")
      first = described_class::Runner.new(
        manifest: manifest, packages_root: packages_root,
        state_path: state_path
      ).run

      iho_state = first.target("iho")
      ladl_digest = iho_state.step("ladl").input_digest
      outputs_digest = iho_state.step("outputs").input_digest
      checksum = iho_state.package_checksum
      state_before = File.read(state_path)

      # a second run with unchanged inputs executes nothing and is byte-stable
      second = described_class::Runner.new(
        manifest: manifest, packages_root: packages_root,
        state_path: state_path
      ).run
      expect(File.read(state_path)).to eq(state_before)
      expect(second.target("iho").package_checksum).to eq(checksum)

      # changing one source file reruns its copy step and verification only
      source_theme = File.join(dir, "flavors", "metanorma-iho", "data", "iho",
                               "theme.yaml")
      File.write(source_theme, "primary: '#ff0000'\n")
      third = described_class::Runner.new(
        manifest: manifest, packages_root: packages_root,
        state_path: state_path
      ).run
      iho_after = third.target("iho")
      expect(iho_after.complete?).to be(true)
      expect(iho_after.step("ladl").input_digest).to eq(ladl_digest)
      expect(iho_after.step("outputs").input_digest).not_to eq(outputs_digest)
      expect(iho_after.package_checksum).not_to eq(checksum)
      expect(File.read(File.join(packages_root, "iho", "outputs", "theme",
                                 "theme.yaml")))
        .to eq("primary: '#ff0000'\n")

      # tampering a copied output causes the copy step to rerun and restore it
      tampered = File.join(packages_root, "iho", "ladl", "iho_label_style.lml")
      File.write(tampered, "tampered\n")
      fourth = described_class::Runner.new(
        manifest: manifest, packages_root: packages_root,
        state_path: state_path
      ).run
      expect(fourth.target("iho").complete?).to be(true)
      expect(File.read(tampered)).to eq("label style\n")
      expect(NextGraph::FlavorPackage.load(File.join(packages_root, "iho")).valid?)
        .to be(true)
    end
  end

  it "marks missing sources failed and resumes once the source appears" do
    Dir.mktmpdir("mxg-fleet") do |dir|
      manifest_path = File.join(dir, "flavors", "metanorma-iso", "data", "iso")
      target = NextGraph::FleetConversion::Target.new(
        id: "iso", kind: "flavor", package_id: "iso", gem: "metanorma-iso",
        name: "ISO", version: "1.0.0", authors: ["ISO"], license: "CC0",
        lifecycle: "active", capabilities: ["metanorma"],
        source: manifest_path, source_kind: "gem",
        provenance: NextGraph::FlavorProvenance.new(
          source: "gem", gem: "metanorma-iso", version: "1.0.0",
          path: "data/iso"
        ),
        samples: []
      )
      manifest = NextGraph::FleetConversion::ConversionManifest.new(
        schema_version: "1", targets: [target], unmapped_samples: []
      )
      packages_root = File.join(dir, "packages")
      state_path = File.join(dir, "state.json")

      plan = described_class.plan(manifest, packages_root: packages_root)
      expect(plan.entry("iso").blockers).to include(
        a_string_including("source directory missing")
      )

      failed_state = described_class::Runner.new(
        manifest: manifest, packages_root: packages_root,
        state_path: state_path
      ).run
      expect(failed_state.target("iso").failed?).to be(true)
      expect(failed_state.target("iso").detail).to include("source directory missing")
      expect(failed_state.summary).to include("failed" => 1, "complete" => 0)

      # the source lands later; the same state resumes and completes
      write_file(manifest_path, "ladl/iso_label_style.lml", "label style\n")
      resumed = described_class::Runner.new(
        manifest: manifest, packages_root: packages_root,
        state_path: state_path
      ).run
      expect(resumed.target("iso").complete?).to be(true)
      expect(resumed.summary).to include("complete" => 1, "failed" => 0)
      package = NextGraph::FlavorPackage.load(File.join(packages_root, "iso"))
      expect(package.id).to eq("iso")
      expect(package.declarations.labels.map(&:name)).to eq(["iso"])
      expect(File.directory?(manifest_path)).to be(true)
    end
  end

  describe "real flavor worktree manifests (IHO/ISO)" do
    let(:fixture_root) { File.join(__dir__, "fixtures", "fleet_conversion") }
    let(:discovery) do
      described_class::Discovery.new(
        samples_root: File.join(fixture_root, "samples"),
        flavors_root: File.join(fixture_root, "flavors"),
      )
    end

    def discovery_manifest
      @discovery_manifest ||= discovery.mapping
    end

    it "discovers worktree flavor.yaml manifests as packaged targets" do
      manifest = discovery_manifest

      expect(manifest.ids).to eq(%w[iho iso])
      expect(manifest.unmapped_samples).to eq([])

      iho = manifest.target("iho")
      expect(iho.kind).to eq("flavor")
      expect(iho.manifest?).to be(true)
      expect(iho.manifest_path)
        .to eq(File.join(fixture_root, "flavors", "metanorma-iho-mxg-stack",
                         "data", "iho", "flavor.yaml"))
      expect(iho.source).to end_with("metanorma-iho-mxg-stack/data/iho")
      expect(iho.gem).to eq("metanorma-iho")
      expect(iho.version).to eq("1.0.0")
      expect(iho.name).to eq("IHO")
      expect(iho.authors).to eq(["International Hydrographic Organization"])
      expect(iho.license).to eq("BSD-2-Clause")
      expect(iho.lifecycle).to eq("active")
      expect(iho.capabilities).to include(
        "site", "theme", "pdf", "labels", "i18n", "boilerplate"
      )
      expect(iho.provenance.gem).to eq("metanorma-iho")
      expect(iho.provenance.version).to eq("1.4.24")
      expect(iho.provenance.repository)
        .to eq("https://github.com/metanorma/metanorma-iho")
      expect(iho.declaration_report).to include(
        "site" => "site.yaml",
        "theme" => "theme.yaml",
        "pdf" => "pdf.xsl",
        "assets" => "assets",
        "ladl" => "ladl",
        "label_selection" => "ladl/selection.yaml",
        "i18n" => "i18n.yaml",
        "boilerplate" => "boilerplate",
      )
      expect(iho.declaration_report["labels"].map { |label| label["name"] })
        .to eq(["iho", "s4"])
      expect(iho.declaration_report["labels"].last["extends"]).to eq("iho")
      expect(iho.sample_repo_names).to eq(["mn-samples-iho"])
      expect(iho.config_refs).to eq(
        ["mn-samples-iho:input.yml", "mn-samples-iho:output.yml"]
      )

      iso = manifest.target("iso")
      expect(iso.manifest?).to be(true)
      expect(iso.source).to end_with("metanorma-iso-ceradoc/data/iso")
      expect(iso.provenance.gem).to eq("metanorma-iso")
      expect(iso.provenance.version).to eq("3.5.76")
      expect(iso.declaration_report).to include(
        "theme" => "../../lib/metanorma/iso/themes/iso/theme.yaml",
        "assets" => "../../lib/metanorma/iso/themes/iso/assets",
        "docx" => "../../data/iso-dis",
        "pdf" => "outputs/pdf/pdf.xsl",
        "i18n" => "i18n.yaml",
        "boilerplate" => "boilerplate",
      )
      expect(iso.declaration_report["labels"])
        .to eq([{ "name" => "iso", "path" => "../../lib/metanorma/iso/label_style.lml" }])
      expect(iso.sample_repo_names).to eq(["mn-samples-iso"])
      expect(iso.config_refs).to eq(["mn-samples-iso:input.yml"])

      Dir.mktmpdir("mxg-fleet-manifest") do |dir|
        path = File.join(dir, "fleet-manifest.json")
        described_class.write_json(path, manifest)
        loaded = described_class.load_manifest(path)
        loaded_iho = loaded.target("iho")
        expect(loaded_iho.manifest?).to be(true)
        expect(loaded_iho.manifest_path).to eq(iho.manifest_path)
        expect(loaded_iho.declaration_report).to eq(iho.declaration_report)
        expect(loaded.target("iso").declaration_report).to eq(iso.declaration_report)
      end
    end

    it "plans declaration-covered steps against the existing manifests" do
      Dir.mktmpdir("mxg-fleet-manifest-plan") do |dir|
        packages_root = File.join(dir, "packages")
        plan = described_class.plan(discovery_manifest,
                                    packages_root: packages_root)

        expect(plan.summary).to include(
          "targets" => 2, "packaged" => 2, "complete" => 0,
          "failed" => 0, "with_blockers" => 0
        )
        %w[iho iso].each do |id|
          entry = plan.entry(id)
          expect(entry.status).to eq("packaged")
          expect(entry.packaged?).to be(true)
          expect(entry.complete?).to be(false)
          expect(entry.manifest_present?).to be(true)
          expect(entry.blockers).to eq([])
          expect(entry.steps.select(&:done?).map(&:name))
            .to eq(%w[ladl i18n boilerplate outputs manifest verify])
          expect(entry.steps.reject(&:done?).map(&:name))
            .to eq(%w[presentation inputs model validation sign])
          expect(entry.completion).to eq(54)
        end
        iho_report = plan.entry("iho").report
        expect(iho_report).to include(
          "manifest_present" => true,
          "status" => "packaged",
          "configs" => ["mn-samples-iho:input.yml", "mn-samples-iho:output.yml"]
        )
        expect(iho_report["declarations"]["site"]).to eq("site.yaml")
        expect(plan.entry("iso").report["declarations"]["docx"])
          .to eq("../../data/iso-dis")

        iso_mapping = plan.entry("iso").report["layout_mapping"]
        expect(iso_mapping).to include(
          a_hash_including(
            "field" => "theme",
            "source" => "../../lib/metanorma/iso/themes/iso/theme.yaml",
            "canonical" => "outputs/theme/theme.yaml",
            "kind" => "file", "exists" => true,
          ),
          a_hash_including(
            "field" => "assets",
            "source" => "../../lib/metanorma/iso/themes/iso/assets",
            "canonical" => "outputs/theme/assets",
            "kind" => "directory", "exists" => true,
          ),
          a_hash_including(
            "field" => "docx",
            "source" => "../../data/iso-dis",
            "canonical" => "outputs/docx",
            "kind" => "directory", "exists" => true,
          ),
          a_hash_including(
            "field" => "pdf",
            "source" => "outputs/pdf/pdf.xsl",
            "canonical" => "outputs/pdf/pdf.xsl",
            "kind" => "file", "exists" => true,
          ),
          a_hash_including(
            "field" => "labels",
            "source" => "../../lib/metanorma/iso/label_style.lml",
            "canonical" => "ladl/label_style.lml",
            "label_name" => "iso", "kind" => "file", "exists" => true,
          ),
        )
        iho_mapping = plan.entry("iho").report["layout_mapping"]
        expect(iho_mapping).to include(
          a_hash_including("field" => "site", "source" => "site.yaml",
                           "canonical" => "outputs/site/site.yaml"),
          a_hash_including("field" => "label_selection",
                           "canonical" => "ladl/selection.yaml"),
          a_hash_including("field" => "assets", "source" => "assets",
                           "canonical" => "outputs/theme/assets",
                           "kind" => "directory"),
          a_hash_including("field" => "labels", "label_name" => "s4",
                           "canonical" => "ladl/s4_label_style.lml",
                           "label_extends" => "iho"),
        )
      end
    end

    it "maps flat manifest declarations to the canonical outputs layout" do
      mapping = NextGraph::FleetConversion::LayoutMapping
      expect(mapping.file_destination("site", "site.yaml"))
        .to eq("outputs/site/site.yaml")
      expect(mapping.file_destination("site", "outputs/site/site.yaml"))
        .to eq("outputs/site/site.yaml")
      expect(mapping.file_destination("theme", "theme.yaml"))
        .to eq("outputs/theme/theme.yaml")
      expect(mapping.file_destination("pdf", "pdf.xsl"))
        .to eq("outputs/pdf/pdf.xsl")
      expect(mapping.directory_destination("assets"))
        .to eq("outputs/theme/assets")
      expect(mapping.directory_destination("theme")).to eq("outputs/theme")
      expect(mapping.directory_destination("docx")).to eq("outputs/docx")
      expect(mapping.file_destination("labels", "lib/label_style.lml"))
        .to eq("ladl/label_style.lml")
      expect(mapping.file_destination("label_selection", "ladl/selection.yaml"))
        .to eq("ladl/selection.yaml")
      expect(mapping.file_destination("i18n", "i18n.yaml")).to eq("i18n.yaml")
      expect(mapping.directory_destination("boilerplate"))
        .to eq("boilerplate")

      manifest = discovery_manifest
      iho = NextGraph::FleetConversion::LayoutMapping.new(
        target: manifest.target("iho"),
        source_dir: manifest.target("iho").source,
      )
      site = iho.entries.find { |entry| entry.field == "site" }
      expect(site.canonical).to eq("outputs/site/site.yaml")
      expect(site.file?).to be(true)
      expect(site.exists).to be(true)
      assets = iho.entries.find { |entry| entry.field == "assets" }
      expect(assets.canonical).to eq("outputs/theme/assets")
      expect(assets.directory?).to be(true)
      s4 = iho.entries.find do |entry|
        entry.field == "labels" && entry.label_name == "s4"
      end
      expect(s4.canonical).to eq("ladl/s4_label_style.lml")
      expect(s4.label_extends).to eq("iho")
    end

    it "converts the worktree sources into valid packages deterministically" do
      Dir.mktmpdir("mxg-fleet-manifest-run") do |dir|
        source_files_before = NextGraph::GraphCanonical.directory_files(
          File.join(fixture_root, "flavors")
        )
        packages_root = File.join(dir, "packages")
        state_path = File.join(dir, "state.json")
        runner = described_class::Runner.new(
          manifest: discovery_manifest, packages_root: packages_root,
          state_path: state_path
        )
        state = runner.run
        expect(state.summary).to include("complete" => 2, "failed" => 0)

        iho_package = NextGraph::FlavorPackage.load(
          File.join(packages_root, "iho")
        )
        expect(iho_package.valid?).to be(true)
        expect(iho_package.id).to eq("iho")
        expect(iho_package.version).to eq("1.0.0")
        expect(iho_package.authors).to eq(["International Hydrographic Organization"])
        expect(iho_package.license).to eq("BSD-2-Clause")
        expect(iho_package.capabilities).to include("site", "theme", "pdf")
        expect(iho_package.provenance.gem).to eq("metanorma-iho")
        expect(iho_package.provenance.version).to eq("1.4.24")
        expect(iho_package.declarations.ladl).to eq("ladl")
        expect(iho_package.declarations.label_selection)
          .to eq("ladl/selection.yaml")
        expect(iho_package.declarations.labels.map(&:name)).to eq(%w[iho s4])
        expect(iho_package.declarations.labels.last.extends).to eq("iho")
        expect(iho_package.declarations.site).to eq("outputs/site")
        expect(iho_package.declarations.pdf).to eq("outputs/pdf")
        expect(iho_package.declarations.assets).to eq("outputs/theme/assets")
        expect(NextGraph::GraphCanonical.directory_files(
                 File.join(packages_root, "iho")
               )).to include(
                 "flavor.yaml",
                 "ladl/label_style.lml",
                 "ladl/s4_label_style.lml",
                 "ladl/selection.yaml",
                 "i18n.yaml",
                 "i18n/i18n-en.yaml",
                 "boilerplate/index.yaml",
                 "boilerplate/boilerplate.adoc",
                 "outputs/site/site.yaml",
                 "outputs/theme/theme.yaml",
                 "outputs/pdf/pdf.xsl",
                 "outputs/theme/assets/iho-logo.svg",
               )

        iso_package = NextGraph::FlavorPackage.load(
          File.join(packages_root, "iso")
        )
        expect(iso_package.valid?).to be(true)
        expect(iso_package.id).to eq("iso")
        expect(iso_package.provenance.gem).to eq("metanorma-iso")
        expect(iso_package.declarations.theme).to eq("outputs/theme")
        expect(iso_package.declarations.assets).to eq("outputs/theme/assets")
        expect(iso_package.declarations.docx).to eq("outputs/docx")
        expect(iso_package.declarations.pdf).to eq("outputs/pdf")
        expect(iso_package.declarations.ladl).to eq("ladl")
        expect(iso_package.declarations.labels.map(&:name)).to eq(["iso"])
        expect(iso_package.declarations.labels.first.path)
          .to eq("ladl/label_style.lml")
        expect(iso_package.declarations.i18n).to eq("i18n.yaml")
        expect(iso_package.declarations.boilerplate).to eq("boilerplate")
        expect(NextGraph::GraphCanonical.directory_files(
                 File.join(packages_root, "iso")
               )).to include(
                 "flavor.yaml",
                 "ladl/label_style.lml",
                 "i18n.yaml",
                 "boilerplate/index.yaml",
                 "outputs/pdf/pdf.xsl",
                 "outputs/theme/theme.yaml",
                 "outputs/theme/assets/iso-logo.svg",
                 "outputs/docx/doc_defaults.yml",
               )

        # the worktree sources are read-only: no files moved, added or deleted
        expect(NextGraph::GraphCanonical.directory_files(
                 File.join(fixture_root, "flavors")
               )).to eq(source_files_before)
        expect(File.read(File.join(
          fixture_root,
          "flavors/metanorma-iso-ceradoc/data/iso/flavor.yaml"
        ))).to include("theme: ../../lib/metanorma/iso/themes/iso/theme.yaml")
        expect(File.file?(File.join(
          fixture_root,
          "flavors/metanorma-iso-ceradoc/lib/metanorma/iso/themes/iso/theme.yaml"
        ))).to be(true)

        plan = described_class.plan(discovery_manifest, state: state,
                                                          packages_root: packages_root)
        expect(plan.complete?).to be(true)
        expect(plan.summary).to include(
          "complete" => 2, "packaged" => 2, "failed" => 0
        )
      end
    end
  end

  describe "legacy flavor gem layout" do
    def build_legacy_fleet(base)
      flavors = File.join(base, "flavors")
      repo = File.join(flavors, "metanorma-legacy")
      write_file(repo, "metanorma-legacy.gemspec", <<~RUBY)
        Gem::Specification.new do |s|
          s.name = "metanorma-legacy"
          s.version = "2.0.1"
          s.summary = "metanorma-legacy lets you write Legacy documents"
          s.authors = ["Ribose Inc."]
          s.license = "BSD-2-Clause"
        end
      RUBY
      lib = File.join(repo, "lib", "metanorma", "legacy")
      write_file(lib, "renderer.rb", "class Renderer; end\n")
      write_file(lib, "label_style.lml", "label style\n")
      write_file(lib, "s4_label_style.lml", "label style s4\n")
      write_file(lib, "boilerplate.adoc", "Copyright Legacy\n")
      write_file(lib, "legacy-style.yml", "name: Legacy\n")
      write_file(lib, "legacy.rng", "<grammar/>\n")
      write_file(lib, "themes/legacy/theme.yaml", "primary: '#123456'\n")
      write_file(lib, "themes/legacy/site.yaml", "schema_version: '1'\n")
      write_file(lib, "themes/legacy/assets/logo.svg", "<svg/>\n")
      write_file(lib, "themes/legacy/templates/cover.html.liquid", "cover\n")
      write_file(lib, "i18n/en.yaml", "en: {}\n")
      write_file(lib, "pdf/xsl/legacy.xsl", "<xsl/>\n")
      write_file(lib, "docx/style_mapping.yml", "styles: {}\n")
      write_file(lib, "validate/legacy.rng", "<grammar/>\n")
      write_file(lib, "validation_profile/house-style.yml", "rules: []\n")
      write_file(lib, "html/ui_labels.js", "export const labels = {};\n")

      NextGraph::FleetConversion::Discovery.new(
        flavors_root: flavors,
        tastes_root: File.join(base, "tastes"),
        samples_root: File.join(base, "samples"),
      )
    end

    it "discovers and converts a legacy gem layout into a canonical package" do
      Dir.mktmpdir("mxg-fleet-legacy") do |dir|
        manifest = build_legacy_fleet(dir).mapping
        expect(manifest.ids).to eq(["legacy"])
        target = manifest.target("legacy")
        expect(target.source).to end_with("metanorma-legacy/lib/metanorma/legacy")
        expect(target.legacy_source).to eq(target.source)
        expect(target.name).to eq("LEGACY")
        expect(target.version).to eq("2.0.1")

        packages_root = File.join(dir, "packages")
        plan = described_class.plan(manifest, packages_root: packages_root)
        expect(plan.entry("legacy").blockers).to eq([])
        legacy_mapping = plan.entry("legacy").report["legacy_mapping"]
        expect(legacy_mapping).to include(
          a_hash_including("source" => "themes/legacy/theme.yaml",
                           "canonical" => "outputs/theme/theme.yaml"),
          a_hash_including("source" => "themes/legacy/site.yaml",
                           "canonical" => "presentation/site.yaml"),
          a_hash_including("source" => "pdf/xsl/legacy.xsl",
                           "canonical" => "outputs/pdf/legacy.xsl"),
          a_hash_including("source" => "legacy.rng",
                           "canonical" => "inputs/grammars/legacy.rng"),
          a_hash_including("source" => "validation_profile/house-style.yml",
                           "canonical" => "validation/profile/house-style.yml"),
          a_hash_including("source" => "docx/style_mapping.yml",
                           "canonical" => "outputs/docx/style_mapping.yml"),
        )
        sources = legacy_mapping.map { |entry| entry["source"] }
        expect(sources).not_to include("renderer.rb")

        state = described_class::Runner.new(
          manifest: manifest, packages_root: packages_root,
          state_path: File.join(dir, "state.json")
        ).run
        expect(state.summary).to include("targets" => 1, "complete" => 1,
                                         "failed" => 0)
        package_dir = File.join(packages_root, "legacy")
        files = NextGraph::GraphCanonical.directory_files(package_dir)
        expect(files).to include(
          "flavor.yaml",
          "ladl/label_style.lml",
          "ladl/s4_label_style.lml",
          "boilerplate/boilerplate.adoc",
          "i18n/en.yaml",
          "outputs/theme/theme.yaml",
          "outputs/theme/assets/logo.svg",
          "outputs/theme/templates/cover.html.liquid",
          "outputs/theme/ui_labels.js",
          "outputs/pdf/legacy.xsl",
          "outputs/docx/style_mapping.yml",
          "presentation/site.yaml",
          "presentation/legacy-style.yml",
          "inputs/grammars/legacy.rng",
          "validation/grammars/legacy.rng",
          "validation/profile/house-style.yml",
        )
        expect(files.grep(/\.rb\z/)).to eq([])
        package = NextGraph::FlavorPackage.load(package_dir)
        expect(package.id).to eq("legacy")
        expect(package.capabilities).to include("theme", "pdf", "docx", "labels")
        expect(package.declarations.presentation).to eq("presentation")
        expect(package.declarations.inputs).to eq("inputs")
        expect(package.declarations.validation).to eq("validation")
        expect(package.declarations.docx).to eq("outputs/docx")
        expect(package.declarations.pdf).to eq("outputs/pdf")
        expect(package.declarations.labels.map(&:name))
          .to eq(%w[legacy s4])
      end
    end
  end

  describe "signed data packages (#49/#51)" do
    def trust_policy(material: "fleet-secret", key_id: "fleet-key",
                     revoked: false, algorithm: "hmac-sha256",
                     valid_from: "2026-01-01T00:00:00Z",
                     valid_until: "2027-12-31T00:00:00Z")
      NextGraph::SignedPackage::TrustPolicy.new(
        schema_version: "1",
        require_signature: true,
        allowed_algorithms: [algorithm],
        keys: [
          NextGraph::SignedPackage::TrustedKey.new(
            key_id: key_id, algorithm: algorithm, material: material,
            owner: "fleet-test", revoked: revoked,
            valid_from: valid_from, valid_until: valid_until,
          ),
        ],
      )
    end

    def fleet_signer(key_id: "fleet-key", secret: "fleet-secret")
      NextGraph::SignedPackage::HmacSigner.new(
        key_id: key_id, secret: secret,
      )
    end

    it "signs every converted package and verifies it against the trust policy" do
      Dir.mktmpdir("mxg-fleet-signed") do |dir|
        manifest = build_fleet(dir).mapping
        packages_root = File.join(dir, "packages")
        state_path = File.join(dir, "state.json")
        policy = trust_policy
        state = described_class::Runner.new(
          manifest: manifest, packages_root: packages_root,
          state_path: state_path, signer: fleet_signer,
          trust_policy: policy, signed_at: "2026-12-30T00:00:00Z",
        ).run

        expect(state.summary).to include(
          "targets" => 2, "complete" => 2, "failed" => 0,
        )
        %w[iho elf].each do |id|
          package_dir = File.join(packages_root, id)
          target_state = state.target(id)
          expect(target_state.signed?).to be(true)
          expect(target_state.step("sign").status).to eq("done")
          expect(target_state.step("verify").status).to eq("done")
          expect(target_state.signature.key_id).to eq("fleet-key")
          expect(target_state.signature.algorithm).to eq("hmac-sha256")
          expect(target_state.signature.signed_at).to eq("2026-12-30T00:00:00Z")
          expect(target_state.signature.valid?).to be(true)

          envelope = File.join(
            package_dir, NextGraph::SignedPackage::ENVELOPE_FILENAME,
          )
          expect(File.file?(envelope)).to be(true)
          verification = NextGraph::SignedPackage.verify(
            package_dir, trust_policy: policy,
          )
          expect(verification.valid?).to be(true)
          expect(verification.signature.key_id).to eq("fleet-key")
          expect(verification.manifest.digest)
            .to eq(target_state.signature.manifest_digest)
          loaded = NextGraph::SignedPackage.load(package_dir,
                                                 trust_policy: policy)
          expect(loaded.package_id).to eq(id)
          expect(loaded.paths).to include("flavor.yaml")
        end

        reloaded = described_class.load_state(state_path)
        expect(reloaded.target("iho").signed?).to be(true)
        expect(reloaded.target("iho").signature.manifest_digest)
          .to eq(state.target("iho").signature.manifest_digest)

        plan = described_class.plan(manifest, state: state,
                                    packages_root: packages_root)
        expect(plan.entry("iho").signed?).to be(true)
        expect(plan.entry("iho").report["signed"]).to be(true)
        expect(plan.entry("iho").report["signature"])
          .to include("key_id" => "fleet-key", "valid" => true)
      end
    end

    it "fails verification under a wrong or revoked policy and does not resume past it" do
      Dir.mktmpdir("mxg-fleet-policy") do |dir|
        manifest = build_fleet(dir).mapping
        packages_root = File.join(dir, "packages")
        state_path = File.join(dir, "state.json")
        described_class::Runner.new(
          manifest: manifest, packages_root: packages_root,
          state_path: state_path, signer: fleet_signer,
          trust_policy: trust_policy, signed_at: "2026-12-30T00:00:00Z",
        ).run

        wrong = trust_policy(material: "wrong-secret")
        failed = described_class::Runner.new(
          manifest: manifest, packages_root: packages_root,
          state_path: state_path, trust_policy: wrong,
        ).run
        expect(failed.target("iho").failed?).to be(true)
        expect(failed.target("iho").detail).to include("verify failed")
        expect(failed.target("iho").detail).to include("signature does not verify")
        expect(failed.target("elf").failed?).to be(true)

        revoked = trust_policy(revoked: true)
        revoked_state = described_class::Runner.new(
          manifest: manifest, packages_root: packages_root,
          state_path: state_path, signer: fleet_signer,
          trust_policy: revoked, signed_at: "2026-12-30T00:00:00Z",
        ).run
        expect(revoked_state.target("iho").failed?).to be(true)
        expect(revoked_state.target("iho").detail)
          .to include("signature key \"fleet-key\" is revoked")

        # the same state resumes and completes once the policy trusts the key
        resumed = described_class::Runner.new(
          manifest: manifest, packages_root: packages_root,
          state_path: state_path, signer: fleet_signer,
          trust_policy: trust_policy, signed_at: "2026-12-30T00:00:00Z",
        ).run
        expect(resumed.summary).to include("complete" => 2, "failed" => 0)
        expect(resumed.target("iho").signed?).to be(true)
      end
    end

    it "re-signs after payload changes and restores a tampered envelope" do
      Dir.mktmpdir("mxg-fleet-resign") do |dir|
        manifest = build_fleet(dir).mapping
        packages_root = File.join(dir, "packages")
        state_path = File.join(dir, "state.json")
        runner = lambda do |at: "2026-12-30T00:00:00Z"|
          described_class::Runner.new(
            manifest: manifest, packages_root: packages_root,
            state_path: state_path, signer: fleet_signer,
            trust_policy: trust_policy, signed_at: at,
          ).run
        end
        first = runner.call
        first_manifest = first.target("iho").signature.manifest_digest
        first_envelope = File.read(
          File.join(packages_root, "iho",
                    NextGraph::SignedPackage::ENVELOPE_FILENAME),
        )

        # unchanged rerun is byte-stable and keeps the signature
        second = runner.call
        expect(second.target("iho").signature.manifest_digest)
          .to eq(first_manifest)
        expect(File.read(
          File.join(packages_root, "iho",
                    NextGraph::SignedPackage::ENVELOPE_FILENAME),
        )).to eq(first_envelope)

        # a changed source payload invalidates the signature and re-signs
        File.write(
          File.join(dir, "flavors", "metanorma-iho", "data", "iho",
                    "theme.yaml"),
          "primary: '#123456'\n",
        )
        third = runner.call(at: "2026-12-31T00:00:00Z")
        expect(third.summary).to include("complete" => 2, "failed" => 0)
        expect(third.target("iho").signed?).to be(true)
        expect(third.target("iho").signature.manifest_digest)
          .not_to eq(first_manifest)
        expect(third.target("iho").signature.signed_at)
          .to eq("2026-12-31T00:00:00Z")
        expect(NextGraph::SignedPackage.verify(
                 File.join(packages_root, "iho"),
                 trust_policy: trust_policy,
               ).valid?).to be(true)

        # a tampered envelope is detected and re-signed from the payload
        envelope_path = File.join(
          packages_root, "iho", NextGraph::SignedPackage::ENVELOPE_FILENAME,
        )
        tampered = JSON.parse(File.read(envelope_path))
        tampered["signature"]["value"] = "0" * 64
        File.write(envelope_path, JSON.generate(tampered))
        expect(NextGraph::SignedPackage.verify(
                 File.join(packages_root, "iho"),
                 trust_policy: trust_policy,
               ).valid?).to be(false)

        fourth = runner.call(at: "2026-12-31T00:00:00Z")
        expect(fourth.summary).to include("complete" => 2, "failed" => 0)
        expect(fourth.target("iho").step("sign").status).to eq("done")
        expect(NextGraph::SignedPackage.verify(
                 File.join(packages_root, "iho"),
                 trust_policy: trust_policy,
               ).valid?).to be(true)
      end
    end

    it "fails verify for an unsigned package when the policy requires a signature" do
      Dir.mktmpdir("mxg-fleet-unsigned") do |dir|
        manifest = build_fleet(dir).mapping
        packages_root = File.join(dir, "packages")
        state_path = File.join(dir, "state.json")
        state = described_class::Runner.new(
          manifest: manifest, packages_root: packages_root,
          state_path: state_path, trust_policy: trust_policy,
        ).run
        expect(state.target("iho").failed?).to be(true)
        expect(state.target("iho").detail).to include("envelope")
        expect(state.target("iho").signed?).to be(false)
      end
    end
  end

  describe "rollout tracking (#51)" do
    def roster_fixture
      NextGraph::FlavorRoster.from_yaml(<<~YAML)
        schema_version: "1"
        updated: "2026-12-31"
        conversion_order: [flavor:iala, taste:iala, flavor:jcgm, taste:jcgm]
        entries:
          - {ref: flavor:iala, id: iala, kind: flavor, gem: metanorma-iala, status: planned, package: data/iala}
          - {ref: taste:iala, id: iala, kind: taste, gem: metanorma-taste, base_flavor: iala, status: planned, package: data/iala}
          - {ref: flavor:jcgm, id: jcgm, kind: flavor, gem: metanorma-jcgm, status: planned, package: data/jcgm}
          - {ref: taste:jcgm, id: jcgm, kind: taste, gem: metanorma-taste, base_flavor: jcgm, status: planned, package: data/jcgm}
      YAML
    end

    def target_state(id:, kind:, signed: true)
      described_class::TargetState.new(
        id: id, kind: kind, status: "complete", package_path: "/p/#{id}",
        signature: signed ? described_class::TargetSignature.new(
          valid: true, key_id: "k1",
        ) : nil,
      )
    end

    it "matches roster entries by kind and disambiguated collision ids" do
      state = described_class::ConversionState.new(targets: [
        target_state(id: "iala", kind: "flavor"),
        target_state(id: "taste-iala", kind: "taste"),
        target_state(id: "jcgm", kind: "taste"),
      ])
      rollout = described_class::Rollout.new(roster: roster_fixture,
                                             state: state)

      expect(rollout.entry("flavor:iala")).to be_complete
      expect(rollout.entry("flavor:iala").signed?).to be(true)
      expect(rollout.entry("taste:iala")).to be_complete
      expect(rollout.entry("taste:iala").package_path).to eq("/p/taste-iala")
      expect(rollout.entry("taste:jcgm")).to be_complete
      expect(rollout.entry("flavor:jcgm")).not_to be_complete
      expect(rollout.entry("flavor:jcgm").conversion_status).to be_nil
      expect(rollout.summary).to include(
        "roster_entries" => 4, "complete" => 3, "signed" => 3,
        "unstarted" => 1, "failed" => 0, "planned" => 4,
      )
      expect(rollout.complete?).to be(false)
      expect(rollout.signed?).to be(false)

      unsigned = described_class::Rollout.new(
        roster: roster_fixture,
        state: described_class::ConversionState.new(targets: [
          target_state(id: "iala", kind: "flavor", signed: false),
          target_state(id: "taste-iala", kind: "taste"),
          target_state(id: "jcgm", kind: "taste"),
        ]),
      )
      expect(unsigned.entry("flavor:iala").complete?).to be(true)
      expect(unsigned.entry("flavor:iala").signed?).to be(false)
      expect(unsigned.summary).to include("complete" => 3, "signed" => 2)
    end
  end
end

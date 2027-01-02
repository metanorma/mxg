# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe NextGraph::FlavorRoster do
  it "loads the fleet conversion roster and validates its ordering" do
    roster = described_class.load

    expect(roster.schema_version).to eq("1")
    expect(roster.updated).to eq("2026-12-30")
    expect(roster.validation_diagnostics).to eq([])
    expect(roster).to be_valid

    refs = roster.entries.map(&:ref)
    expect(roster.conversion_order).to eq(refs)
    expect(roster.conversion_order.uniq.size).to eq(roster.conversion_order.size)
    expect(roster.conversion_order.first(2)).to eq(%w[flavor:iho flavor:iso])
    expect(roster.ordered.map(&:ref)).to eq(roster.conversion_order)
  end

  it "lists every flavor and taste target with its status" do
    roster = described_class.load

    expect(roster.flavors.map(&:id)).to include(
      "iho", "iso", "pdfa", "oiml", "iala", "gb", "jis", "bipm", "ietf",
      "iec", "itu", "ogc", "bsi", "cc", "cie", "evs", "ieee", "m3aawg",
      "nist", "plateau", "ribose", "bsh", "un", "en", "jcgm"
    )
    expect(roster.tastes.map(&:id)).to match_array(
      %w[csa dsa elf enosema iala icc jcgm mbxif oiml-cs swf wmo]
    )

    expect(roster.status("flavor:iho")).to eq("reference")
    expect(roster.entry("flavor:iho").manifest).to eq("data/iho/flavor.yaml")
    expect(roster.status("flavor:iso")).to eq("in_progress")
    expect(roster.entry("flavor:iso").manifest).to eq("data/iso/flavor.yaml")
    expect(roster.status("flavor:oiml")).to eq("in_progress")
    expect(roster.entry("flavor:oiml").manifest).to eq("data/oiml/flavor.yaml")

    roster.tastes.each do |taste|
      expect(taste.gem).to eq("metanorma-taste")
      expect(taste.package).to eq("data/#{taste.id}")
      expect(taste.base_flavor).not_to be_empty
    end
    roster.flavors.each do |flavor|
      expect(flavor.gem).to eq("metanorma-#{flavor.id}")
      expect(flavor.package).to eq("data/#{flavor.id}")
    end
  end

  it "round-trips through its lutaml mapping" do
    roster = described_class.load
    reloaded = described_class.from_yaml(roster.to_yaml)

    expect(reloaded.to_hash).to eq(roster.to_hash)
    expect(reloaded.tastes.size).to eq(roster.tastes.size)
    expect(reloaded.entry("flavor:iso").capabilities)
      .to include("theme", "docx", "pdf", "labels", "i18n", "boilerplate")
  end

  it "reports roster validation errors" do
    bad_status = described_class.from_yaml(<<~YAML)
      schema_version: "1"
      updated: "2026-12-30"
      conversion_order: [flavor:demo]
      entries:
        - {ref: flavor:demo, id: demo, kind: flavor, gem: metanorma-demo, status: done, package: data/demo}
    YAML
    expect(bad_status.validation_diagnostics.map(&:code))
      .to include("mxg:flavor/invalid-status")

    missing_manifest = described_class.from_yaml(<<~YAML)
      schema_version: "1"
      updated: "2026-12-30"
      conversion_order: [flavor:demo]
      entries:
        - {ref: flavor:demo, id: demo, kind: flavor, gem: metanorma-demo, status: in_progress, package: data/demo}
    YAML
    expect(missing_manifest.validation_diagnostics.map(&:code))
      .to include("mxg:flavor/missing-field")

    bad_base = described_class.from_yaml(<<~YAML)
      schema_version: "1"
      updated: "2026-12-30"
      conversion_order: [taste:demo]
      entries:
        - {ref: taste:demo, id: demo, kind: taste, gem: metanorma-taste, base_flavor: missing, status: planned, package: data/demo}
    YAML
    expect(bad_base.validation_diagnostics.map(&:code))
      .to include("mxg:flavor/unknown-base-flavor")

    unordered = described_class.from_yaml(<<~YAML)
      schema_version: "1"
      updated: "2026-12-30"
      conversion_order: []
      entries:
        - {ref: flavor:demo, id: demo, kind: flavor, gem: metanorma-demo, status: planned, package: data/demo}
    YAML
    unordered_diagnostics = unordered.validation_diagnostics.map(&:code)
    expect(unordered_diagnostics).to include("mxg:flavor/missing-entry")
    expect(unordered_diagnostics).to include("mxg:flavor/missing-field")
  end

  it "loads a roster file and reports missing or malformed files" do
    Dir.mktmpdir("mxg-roster") do |dir|
      path = File.join(dir, "flavor-roster.yml")
      File.write(path, File.read(File.join(NextGraph::ROOT, "flavor-roster.yml")))
      loaded = described_class.load(path)

      expect(loaded.source_path).to eq(File.expand_path(path))
      expect(loaded).to be_valid

      expect { described_class.load(File.join(dir, "missing.yml")) }
        .to raise_error(NextGraph::FlavorPackageError, /cannot be read/)

      bad = File.join(dir, "bad.yml")
      File.write(bad, "entries: [\n")
      expect { described_class.load(bad) }
        .to raise_error(NextGraph::FlavorPackageError, /invalid flavor roster/)
    end
  end
end

# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe NextGraph::FlavorLabelSelection do
  def selection_yaml(default: "iho", schema_version: "1", rules: nil)
    rules ||= <<~YAML
      rules:
        - style: s4
          match:
            docnumber: "4"
            identifier_part: true
    YAML
    "schema_version: \"#{schema_version}\"\ndefault: #{default}\n#{rules}"
  end

  it "selects the first matching rule, else the default" do
    selection = described_class.from_yaml(selection_yaml)

    expect(selection.default).to eq("iho")
    expect(selection.style_for(docnumber: "4", identifier_part: true)).to eq("s4")
    expect(selection.style_for(docnumber: "4", identifier_part: false)).to eq("iho")
    expect(selection.style_for(docnumber: "3", identifier_part: true)).to eq("iho")
    expect(selection.style_for(docnumber: nil, identifier_part: nil)).to eq("iho")
  end

  it "tries rules in order and supports partial match conditions" do
    selection = described_class.from_yaml(selection_yaml(default: "base", rules: <<~YAML))
      rules:
        - style: first
          match:
            docnumber: "4"
        - style: second
          match:
            identifier_part: false
    YAML

    expect(selection.style_for(docnumber: "4", identifier_part: true)).to eq("first")
    expect(selection.style_for(docnumber: "5", identifier_part: false)).to eq("second")
    expect(selection.style_for(docnumber: "5", identifier_part: true)).to eq("base")
  end

  it "round-trips through its lutaml mapping" do
    selection = described_class.from_yaml(selection_yaml)
    reloaded = described_class.from_yaml(selection.to_yaml)

    expect(reloaded.to_hash).to eq(selection.to_hash)
    expect(reloaded.rules.first.match.docnumber).to eq("4")
    expect(reloaded.rules.first.match.identifier_part).to be(true)
  end

  it "validates its fields and schema version" do
    missing_default = described_class.from_yaml(selection_yaml(default: ""))
    expect(missing_default.validation_diagnostics.map(&:code))
      .to include("mxg:flavor/missing-field")

    missing_match = described_class.from_yaml(selection_yaml(rules: <<~YAML))
      rules:
        - style: s4
    YAML
    expect(missing_match.validation_diagnostics.map(&:code))
      .to include("mxg:flavor/missing-field")

    unsupported = described_class.from_yaml(selection_yaml(schema_version: "2"))
    expect(unsupported.validation_diagnostics.map(&:code))
      .to eq(["mxg:flavor/unsupported-schema-version"])
    expect(unsupported).not_to be_valid
  end

  it "loads the selection from a file and reports missing or malformed files" do
    Dir.mktmpdir("mxg-label-selection") do |dir|
      path = File.join(dir, "selection.yaml")
      File.write(path, selection_yaml)
      loaded = described_class.load(path)

      expect(loaded.source_path).to eq(File.expand_path(path))
      expect(loaded).to be_valid
      expect(loaded.style_for(docnumber: "4", identifier_part: true)).to eq("s4")

      expect { described_class.load(File.join(dir, "missing.yaml")) }
        .to raise_error(NextGraph::FlavorPackageError, /cannot be read/)

      bad = File.join(dir, "bad.yaml")
      File.write(bad, "default: [\n")
      expect { described_class.load(bad) }
        .to raise_error(NextGraph::FlavorPackageError, /invalid label selection/)
    end
  end
end

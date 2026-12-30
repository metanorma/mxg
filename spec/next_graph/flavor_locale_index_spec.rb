# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::FlavorLocaleIndex do
  def index_yaml(default_locale: "en", schema_version: "1", locales: nil)
    locales ||= <<~YAML
      locales:
        - locale: en
          path: i18n/en.yaml
        - locale: fr
          path: i18n/fr.yaml
    YAML
    "schema_version: \"#{schema_version}\"\n" \
      "default_locale: #{default_locale}\n#{locales}"
  end

  def write_index(dir, yaml = index_yaml)
    FileUtils.mkdir_p(File.join(dir, "i18n"))
    File.write(File.join(dir, "i18n.yaml"), yaml)
    File.write(File.join(dir, "i18n", "en.yaml"), "clause: Section\n")
    File.write(File.join(dir, "i18n", "fr.yaml"), "clause: Article\n")
    File.join(dir, "i18n.yaml")
  end

  it "loads the locale index and resolves locale data paths" do
    Dir.mktmpdir("mxg-locale-index") do |dir|
      path = write_index(dir)
      index = described_class.load(path)

      expect(index.schema_version).to eq("1")
      expect(index.default_locale).to eq("en")
      expect(index.entries.map(&:locale)).to eq(%w[en fr])
      expect(index.source_path).to eq(path)
      expect(index.root).to eq(File.expand_path(dir))
      expect(index.path_for("fr")).to eq(File.join(File.expand_path(dir), "i18n", "fr.yaml"))
      expect(index.locale_entry("fr").path).to eq("i18n/fr.yaml")
    end
  end

  it "falls back to the default locale for an unknown locale" do
    Dir.mktmpdir("mxg-locale-index") do |dir|
      index = described_class.load(write_index(dir))

      expect(index.locale_entry("de").locale).to eq("en")
      expect(index.path_for("de"))
        .to eq(File.join(File.expand_path(dir), "i18n", "en.yaml"))
      expect(index.path_for("en", root: File.expand_path(dir)))
        .to eq(File.join(File.expand_path(dir), "i18n", "en.yaml"))
    end
  end

  it "round-trips through its lutaml mapping" do
    index = described_class.from_yaml(index_yaml)
    reloaded = described_class.from_yaml(index.to_yaml)

    expect(reloaded.to_hash).to eq(index.to_hash)
    expect(reloaded.entries.map(&:path)).to eq(["i18n/en.yaml", "i18n/fr.yaml"])
  end

  it "validates the index fields and referenced files" do
    Dir.mktmpdir("mxg-locale-index") do |dir|
      missing_default = described_class.from_yaml(index_yaml(default_locale: ""))
      expect(missing_default.validation_diagnostics.map(&:code))
        .to include("mxg:flavor/missing-field")

      duplicate = described_class.from_yaml(index_yaml(locales: <<~YAML))
        locales:
          - locale: en
            path: i18n/en.yaml
          - locale: en
            path: i18n/en.yaml
      YAML
      expect(duplicate.validation_diagnostics.map(&:code))
        .to include("mxg:flavor/duplicate-locale")

      unsupported = described_class.from_yaml(index_yaml(schema_version: "2"))
      expect(unsupported.validation_diagnostics.map(&:code))
        .to eq(["mxg:flavor/unsupported-schema-version"])

      missing_path = described_class.from_yaml(index_yaml(locales: <<~YAML))
        locales:
          - locale: en
            path: i18n/missing.yaml
      YAML
      diagnostics = missing_path.validation_diagnostics(root: dir)
      expect(diagnostics.map(&:code)).to eq(["mxg:flavor/missing-path"])
    end
  end

  it "reports a missing or malformed index file" do
    Dir.mktmpdir("mxg-locale-index") do |dir|
      expect { described_class.load(File.join(dir, "missing.yaml")) }
        .to raise_error(NextGraph::FlavorPackageError, /cannot be read/)

      path = File.join(dir, "bad.yaml")
      File.write(path, "locales: [\n")
      expect { described_class.load(path) }
        .to raise_error(NextGraph::FlavorPackageError, /invalid flavor locale index/)
    end
  end
end

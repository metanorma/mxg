# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::Terminology::TranslationIngester do
  let(:fixtures) { File.expand_path("../fixtures/terminology", __dir__) }
  let(:golden) { File.join(fixtures, "golden") }
  let(:work_dir) { File.join(@dir, "work") }
  let(:concepts_dir) { File.join(work_dir, "concepts") }
  let(:translations_file) { File.join(work_dir, "translations.yaml") }

  around do |example|
    Dir.mktmpdir("mxg-translations") do |dir|
      @dir = dir
      NextGraph::Terminology.ensure_ready!
      FileUtils.mkdir_p(work_dir)
      FileUtils.cp_r(File.join(golden, "multilingual/concepts"), concepts_dir)
      example.run
    end
  end

  def concept_document(concept_id, dir: concepts_dir)
    path = Dir[File.join(dir, "*.yaml")].sort.find do |candidate|
      doc = Glossarist::V3::ConceptDocument.from_yamls(File.read(candidate))
      doc.concept.data.id == concept_id
    end
    raise "concept #{concept_id} not found" unless path

    Glossarist::V3::ConceptDocument.from_yamls(File.read(path))
  end

  def localization(document, language)
    document.localizations.find do |l10n|
      l10n.data.language_code == language
    end
  end

  def designation(document, language)
    localization(document, language).data.terms.first.designation
  end

  def definition_content(document, language)
    localization(document, language).data.definition.first.content
  end

  # The persisted localization "id" (Glossarist parses it as #id).
  def persisted_id(concept_id, language)
    file = Dir[File.join(concepts_dir, "*.yaml")].sort.find do |candidate|
      Glossarist::V3::ConceptDocument.from_yamls(File.read(candidate))
        .concept.data.id == concept_id
    end
    YAML.load_stream(File.read(file))
      .find { |doc| doc.dig("data", "language_code") == language }["id"]
  end

  def term_entry(designation)
    { "designation" => designation, "type" => "expression",
      "normative_status" => "preferred" }
  end

  def write_translations(entries)
    File.write(translations_file, YAML.dump(entries))
  end

  def ingest(output_dir: nil)
    described_class.new(
      concepts_dir: concepts_dir,
      translations: translations_file,
      output_dir: output_dir,
    ).ingest
  end

  it "replaces the fields a translation provides and preserves persisted ids" do
    persisted_before = persisted_id("example_schema.part", "fra")
    write_translations([{
      "concept_id" => "example_schema.part",
      "data" => {
        "language_code" => "fra",
        "terms" => [term_entry("pièce")],
      },
    }])

    ingest

    document = concept_document("example_schema.part")
    expect(designation(document, "fra")).to eq("pièce")
    expect(definition_content(document, "fra")).to include("entity data type")
    expect(document.concept.data.localized_concepts.keys)
      .to contain_exactly("eng", "fra", "deu")
    expect(persisted_id("example_schema.part", "fra")).to eq(persisted_before)
  end

  it "falls back to the source language for omitted fields" do
    write_translations([{
      "concept_id" => "example_schema.part",
      "data" => {
        "language_code" => "deu",
        "terms" => [term_entry("Teil")],
      },
    }])

    ingest

    document = concept_document("example_schema.part")
    expect(designation(document, "deu")).to eq("Teil")
    expect(definition_content(document, "deu"))
      .to eq(definition_content(document, "eng"))
  end

  it "creates a language absent from the extracted concepts via UUIDv5" do
    write_translations([{
      "concept_id" => "example_schema.part",
      "data" => {
        "language_code" => "zho",
        "terms" => [term_entry("零件")],
      },
    }])

    ingest

    document = concept_document("example_schema.part")
    expected_uuid = Glossarist::Utilities::UUID.uuid_v5(
      Glossarist::Utilities::UUID::OID_NAMESPACE,
      "example_schema.part-zho",
    )
    expect(designation(document, "zho")).to eq("零件")
    expect(definition_content(document, "zho"))
      .to eq(definition_content(document, "eng"))
    expect(persisted_id("example_schema.part", "zho")).to eq(expected_uuid)
    expect(document.concept.data.localized_concepts["zho"])
      .to eq(expected_uuid)
  end

  it "matches a translation by localized uuid" do
    localized_id = concept_document("example_schema.part")
      .concept.data.localized_concepts["fra"]
    write_translations([{
      "id" => localized_id,
      "data" => {
        "language_code" => "fra",
        "terms" => [term_entry("pièce")],
      },
    }])

    ingest

    expect(designation(concept_document("example_schema.part"), "fra"))
      .to eq("pièce")
  end

  it "round-trips the updated document through ConceptDocument" do
    write_translations([{
      "concept_id" => "example_schema.part",
      "data" => {
        "language_code" => "fra",
        "terms" => [term_entry("pièce")],
        "definition" => [{ "content" => "Pièce d'un assemblage." }],
      },
    }])

    ingest

    document = concept_document("example_schema.part")
    expect(designation(document, "fra")).to eq("pièce")
    expect(definition_content(document, "fra")).to eq("Pièce d'un assemblage.")
    expect(document.concept.data.localized_concepts.keys)
      .to contain_exactly("eng", "fra", "deu")
  end

  it "updates the concepts in place and can write elsewhere" do
    write_translations([{
      "concept_id" => "example_schema.part",
      "data" => {
        "language_code" => "fra",
        "terms" => [term_entry("pièce")],
      },
    }])
    output_dir = File.join(work_dir, "translated")

    ingest(output_dir: output_dir)

    expect(designation(concept_document("example_schema.part"), "fra"))
      .not_to eq("pièce")
    expect(designation(concept_document("example_schema.part",
                                        dir: output_dir), "fra"))
      .to eq("pièce")
  end

  it "rejects entries that match no concept" do
    write_translations([{
      "concept_id" => "example_schema.nope",
      "data" => { "language_code" => "fra" },
    }])

    expect { ingest }
      .to raise_error(NextGraph::Terminology::Error,
                      /unmatched translation entries/)
  end

  it "rejects a translations file that is not a sequence" do
    File.write(translations_file, YAML.dump("concept_id" => "example_schema.part"))

    expect { ingest }
      .to raise_error(NextGraph::Terminology::Error,
                      /must be a YAML sequence/)
  end

  it "reproduces the Suma reference translation output byte-for-byte" do
    FileUtils.cp(File.join(golden, "translation/translations.yaml"),
                 translations_file)
    ingest

    %w[example_schema.part.yaml example_schema.bolt.yaml
       example_schema.nut.yaml].each do |name|
      expect(File.binread(File.join(concepts_dir, name)))
        .to eq(File.binread(File.join(golden, "translation", name))), name
    end
  end
end

# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::Terminology::TermExtractor do
  let(:fixtures) do
    File.expand_path("../fixtures/terminology", __dir__)
  end
  let(:manifest) { File.join(fixtures, "extract_terms/schemas-smrl-all.yml") }
  let(:urn_base) { "urn:iso:std:iso:10303:-2:ed-2:en" }

  around do |example|
    Dir.mktmpdir("mxg-term-extractor") do |dir|
      @dir = dir
      @output = File.join(dir, "concepts")
      example.run
    end
  end

  def self.concept_cache
    @concept_cache ||= {}
  end

  def extract(manifest_file = manifest, **options)
    described_class.new(manifest_file, @output, urn: urn_base, **options)
  end

  # The concept objects are independent of the output location: extract once
  # per (manifest, options) and reuse across the examples that read them.
  def concepts(manifest_file = manifest, **options)
    self.class.concept_cache[[manifest_file, options]] ||= begin
      dir = Dir.mktmpdir("mxg-term-extractor-cache")
      described_class.new(manifest_file, dir, urn: urn_base, **options)
        .call.flatten
    end
  end

  def concept(id, manifest_file: manifest, **options)
    concepts(manifest_file, **options).find { |item| item.data.id == id }
  end

  def definition_content(id, **options)
    concept(id, **options).localization("eng").data.definition.first.content
  end

  def expect_golden(output_dir, golden_dir)
    expected = Dir[File.join(golden_dir, "*.yaml")].map { |path| File.basename(path) }.sort
    actual = Dir[File.join(output_dir, "*.yaml")].map { |path| File.basename(path) }.sort
    expect(actual).to eq(expected)
    expected.each do |name|
      expect(File.binread(File.join(output_dir, name)))
        .to eq(File.binread(File.join(golden_dir, name))), name
    end
  end

  describe "#call" do
    it "extracts terms for each schema in the manifest" do
      results = extract.call

      expect(results).to be_an(Array)
      expect(results.length).to eq(3)
      expect(results).to all(be_an(Array))
      expect(results.flatten).to all(be_a(Glossarist::V3::ManagedConcept))
    end

    it "creates concepts with schema-prefixed identifiers" do
      concepts.each do |item|
        expect(item.data.id).to match(/\A\w+\.\w+\z/)
      end
    end

    it "assigns stable UUIDv5 identifiers" do
      first = concepts.to_h { |item| [item.data.id, item.uuid] }
      second = concepts.to_h { |item| [item.data.id, item.uuid] }

      expect(second).to eq(first)
      first.each_value do |uuid|
        expect(uuid).to match(
          /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/,
        )
        expect(uuid).not_to match(/\A\w+\.\w+\z/)
      end
    end

    it "keys output files by concept identifier and keeps the uuid inside" do
      extract.call
      expected = concepts.map { |item| item.data.id }
      written = Dir[File.join(@output, "*.yaml")].map do |path|
        File.basename(path, ".yaml")
      end
      expect(written.sort).to eq(expected.sort)
    end

    it "raises ENOENT when the manifest does not exist" do
      expect { extract("/nonexistent/path.yml").call }
        .to raise_error(Errno::ENOENT)
    end

    it "raises ENOENT when the manifest path is a directory" do
      expect { extract(@dir).call }.to raise_error(Errno::ENOENT)
    end

    it "raises when the manifest has no schema files" do
      empty = File.join(fixtures,
                        "extract_terms/schemas-smrl-no-files.yml")
      expect { extract(empty).call }.to raise_error(StandardError)
    end
  end

  describe "parity with the Suma reference dataset" do
    it "reproduces the extract_terms fixture concepts byte-for-byte" do
      extract.call
      expect_golden(@output, File.join(fixtures, "golden/extract_terms/concepts"))
    end

    it "reproduces the ap_publication fixture concepts byte-for-byte" do
      ap = File.join(fixtures, "ap_publication/schemas.yaml")
      described_class.new(ap, @output, urn: urn_base).call
      expect_golden(@output, File.join(fixtures, "golden/ap/concepts"))
    end
  end

  describe "definitions, notes and classification" do
    it "builds entity definitions with URN cross-references" do
      content = definition_content("Activity_arm.Activity")
      expect(content).to include(
        "{{#{urn_base}:term:general.application_object,application object}}",
      )
      expect(content).to include(
        "{{#{urn_base}:term:express-language.entity,entity}}",
      )
      expect(content).to include("that represents the activity")
    end

    it "builds non-entity declaration definitions" do
      expect(definition_content("Activity_arm.activity_item"))
        .to eq("Type that represents the activity item.")
    end

    it "cleans remarks into notes" do
      data = concept("Activity_arm.Activity").localization("eng").data
      expect(data.notes.map(&:content))
        .to eq(["An **Activity** is the identification of the occurrence of an " \
                "action that has taken place, is taking place, or is expected " \
                "to take place in the future."])
    end

    it "drops redundant opening notes and rewrites xrefs in notes" do
      data = concept("Activity_mim.applied_action_assignment")
        .localization("eng").data
      expect(data.notes.map(&:content).join).to include(
        "{{#{urn_base}:tech:action_schema.action,action}}",
      )
      expect(data.notes.map(&:content).join).not_to include("is a type of")
    end

    it "classifies the schema domain and records the section reference" do
      concept = concept("Activity_arm.Activity")
      data = concept.localization("eng").data
      expect(data.domain).to eq("application module: Activity_arm")
      domain = concept.data.domains.first
      expect(domain.concept_id).to eq("section-Activity_arm")
      expect(domain.source).to eq("#{urn_base}:tech:Activity_arm")
      expect(domain.ref_type).to eq("section")
    end
  end

  describe "provenance" do
    it "records the schema URN, entity URN and edition on each concept" do
      data = concept("Activity_arm.Activity", edition: 3)
        .localization("eng").data
      source = data.sources.first
      expect(source.type).to eq("authoritative")
      expect(source.id).to eq("Activity_arm")
      expect(source.origin.ref.source).to eq("#{urn_base}:tech:Activity_arm")
      expect(source.origin.ref.version).to eq("3")
      expect(source.sourced_from.first.ref.source)
        .to eq("#{urn_base}:tech:Activity_arm.Activity")
      expect(source.sourced_from.first.ref.version).to eq("3")
    end

    it "uses the schema version when no edition is given" do
      data = concept("Activity_arm.Activity").localization("eng").data
      expect(data.sources.first.origin.ref.version).to eq("3")
    end
  end

  describe "multilingual linkage" do
    it "stores linked localizations under one managed concept" do
      item = concept("Activity_arm.Activity", language_codes: %w[fra deu])
      expect(item.data.localizations.keys).to contain_exactly("eng", "fra", "deu")
      localized_ids = item.data.localized_concepts
      expect(localized_ids.keys).to contain_exactly("eng", "fra", "deu")
      expect(localized_ids.values.uniq.length).to eq(3)

      english = item.localization("eng").data
      french = item.localization("fra").data
      expect(french.language_code).to eq("fra")
      expect(french.terms.first.designation)
        .to eq(english.terms.first.designation)
      expect(french.definition.first.content)
        .to eq(english.definition.first.content)
    end

    it "writes all localizations to one document" do
      extract(language_codes: %w[fra]).call
      document = Glossarist::V3::ConceptDocument.from_yamls(
        File.read(File.join(@output, "Activity_arm.Activity.yaml")),
      )
      expect(document.concept.data.localized_concepts.keys)
        .to contain_exactly("eng", "fra")
      expect(document.localizations.map { |l10n| l10n.data.language_code })
        .to contain_exactly("eng", "fra")
    end
  end

  describe "declaring-schema resolution through the interface closure" do
    it "qualifies imported supertype citations with the declaring schema" do
      content = definition_content("Activity_mim.applied_action_assignment")
      expect(content)
        .to include("tech:management_resources_schema.action_assignment")
      expect(content).not_to include("tech:Activity_mim.action_assignment")
    end

    it "resolves a declaration two bare USE FROMs away through branching" do
      chain = File.join(fixtures, "extract_terms/schemas-chain.yml")
      content = definition_content("Outer_arm.outer_thing", manifest_file: chain)
      expect(content).to include("tech:Deep_arm.deep_thing")
      expect(content).not_to include("tech:Middle_arm.deep_thing")
      expect(content).not_to include("tech:Outer_arm.deep_thing")
    end

    it "emits target unresolved when sibling branches disagree" do
      chain = File.join(fixtures, "extract_terms/schemas-chain.yml")
      content = definition_content("Outer_ambiguous_arm.ambiguous_thing",
                                   manifest_file: chain)
      expect(content).to include("that is a type of target unresolved")
      expect(content).not_to include("tech:Deep_arm.deep_thing")
      expect(content).not_to include("tech:Twin_arm.deep_thing")
    end

    it "resolves through a REFERENCE FROM item list" do
      chain = File.join(fixtures, "extract_terms/schemas-chain.yml")
      content = definition_content("Ref_arm.ref_thing", manifest_file: chain)
      expect(content).to include("tech:Deep_arm.deep_thing")
      expect(content).not_to include("tech:Ref_arm.deep_thing")
    end

    it "emits target unresolved for a bare name with no interface edge" do
      pair = File.join(fixtures, "extract_terms/schemas-pair.yml")
      content = definition_content("Pair_arm.paired_thing", manifest_file: pair)
      expect(content).to include("that is a type of target unresolved")
      expect(content).not_to include("tech:Pair_mim.sibling_thing")
      expect(content).not_to include("tech:Pair_arm.sibling_thing")
    end

    it "emits target unresolved when several siblings declare the name" do
      pair = File.join(fixtures, "extract_terms/schemas-pair.yml")
      content = definition_content("Pair_arm.ambiguous_thing",
                                   manifest_file: pair)
      expect(content).to include("that is a type of target unresolved")
      expect(content).not_to include("tech:Pair_mim.alt_thing")
      expect(content).not_to include("tech:Pair_twin.alt_thing")
    end
  end

  describe "interface-only resolution" do
    let(:case_manifest) { File.join(fixtures, "extract_terms/schemas-case.yml") }

    it "does not bind a case-variant supertype to a same-spelling sibling" do
      content = definition_content("Citing_arm.mismatched_thing",
                                   manifest_file: case_manifest)
      expect(content).to include("that is a type of target unresolved")
      expect(content).not_to include("tech:Other_schema.gadget")
      expect(content).not_to include("tech:Decl_arm.gadget")
    end

    it "still resolves a declaration reachable through USE FROM" do
      content = definition_content("Citing_arm.matched_thing",
                                   manifest_file: case_manifest)
      expect(content).to include("tech:Decl_arm.Holder")
    end
  end

  describe "note xref re-qualification" do
    let(:chain_manifest) do
      File.join(fixtures, "extract_terms/schemas-chain.yml")
    end

    def outer_notes(manifest_file)
      data = concept("Outer_arm.outer_thing",
                     manifest_file: manifest_file).localization("eng").data
      data.notes.map(&:content).join(" ")
    end

    it "re-qualifies a note xref the citing schema only imports" do
      notes = outer_notes(chain_manifest)
      expect(notes).to include("tech:Deep_arm.deep_thing,")
      expect(notes).not_to include("tech:Outer_arm.deep_thing")
    end

    it "drops attribute tails to their declared entity" do
      notes = outer_notes(chain_manifest)
      expect(notes).to include("tech:Deep_arm.deep_thing,")
      expect(notes).not_to include("tech:Deep_arm.deep_thing.name,")
      expect(notes).to include("tech:Outer_arm.nosuch_thing,")
    end

    it "canonicalizes case-variant schema qualifiers" do
      Dir.mktmpdir("mxg-casevariant") do |dir|
        copy = File.join(dir, "extract_terms")
        FileUtils.cp_r(File.join(fixtures, "extract_terms"), copy)
        outer_path = File.join(copy, "modules/chain/outer_arm.exp")
        File.write(outer_path, File.read(outer_path).gsub(
          "express:Outer_arm.deep_thing", "express:OUTER_ARM.deep_thing",
        ))
        notes = outer_notes(File.join(copy, "schemas-chain.yml"))
        expect(notes).to include("tech:Deep_arm.deep_thing,")
        expect(notes).not_to include("tech:OUTER_ARM.deep_thing")
      end
    end
  end
end

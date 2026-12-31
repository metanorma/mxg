# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"
require "yaml"

RSpec.describe "svgmap and module mapping drift baseline gates (#95)" do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def run_cli(*args)
    original = $stdout
    $stdout = StringIO.new
    error = nil
    begin
      NextGraph::CLI.start(args)
    rescue StandardError => e
      error = e
    end
    [$stdout.string, error]
  ensure
    $stdout = original
  end

  around do |example|
    Dir.mktmpdir("mxg-svgmap") do |dir|
      @dir = dir
      example.run
    end
  end

  def write_svg(candidates = %w[1 2])
    anchors = candidates.map { |href| %(<a href="#{href}"><rect/></a>) }.join
    write(@dir, "schemas/diagram.svg", "<svg>#{anchors}</svg>")
  end

  def write_svgmap_schema(markers: %w[1], image: "diagram.svg")
    marker_lines = markers.map do |marker|
      "* <<express:svg_schema.e>>; #{marker}"
    end.join("\n")
    block = <<~BLOCK
      (*"svg_schema.__expressg"
      [[svg_schema_expg1]]
      [.svgmap]
      ====
      image::#{image}[]

      #{marker_lines}
      ====

      *)
    BLOCK
    schema = <<~EXP
      SCHEMA svg_schema;
      #{block}
        ENTITY e;
          x : INTEGER;
        END_ENTITY;
      END_SCHEMA;
    EXP
    write(@dir, "schemas/svg.exp", schema)
    write(@dir, "schemas.yml", <<~YAML)
      schemas:
        svg_schema:
          path: schemas/svg.exp
    YAML
    File.join(@dir, "schemas.yml")
  end

  describe NextGraph::Validation::SvgmapValidator do
    it "accepts a block whose ordinal markers match the SVG shapes" do
      write_svg(%w[1 2])
      manifest = write_svgmap_schema(markers: %w[1 2])

      result = described_class.new.validate_manifest(manifest)

      expect(result.checked_schemas).to eq(1)
      expect(result.checked_blocks).to eq(1)
      expect(result.violations).to eq([])
    end

    it "reports unlisted shapes, missing shapes and missing images" do
      write_svg(%w[1 2])
      manifest = write_svgmap_schema(markers: %w[9])

      result = described_class.new.validate_manifest(manifest)
      types = result.violations.map { |v| [v.type, v.detail] }
      expect(types).to include(["missing_shape", "9"])
      expect(types).to include(["unlisted_shape", "1"])
      expect(types).to include(["unlisted_shape", "2"])
      expect(result.violations.map(&:file).uniq).to eq(["schemas/svg.exp"])

      missing_manifest = write_svgmap_schema(markers: %w[1], image: "missing.svg")
      missing = described_class.new.validate_manifest(missing_manifest)
      expect(missing.violations.map { |v| [v.type, v.detail] })
        .to include(["missing_image", "missing.svg"])
    end
  end

  describe NextGraph::Validation::SvgmapGate do
    it "floors standing violations with the baseline and fails on new ones" do
      write_svg(%w[1 2])
      manifest = write_svgmap_schema(markers: %w[1])
      baseline = File.join(@dir, "svgmap-baseline.yml")

      check = described_class.new(manifest: manifest)
      expect { check.call }.to raise_error(
        NextGraph::Validation::Error, /no svgmap baseline at/,
      )

      written = described_class.new(manifest: manifest,
                                    write_baseline: true).call
      expect(written.passed?).to be(true)
      expect(File.file?(baseline)).to be(true)
      expect(NextGraph::Validation::KeyBaseline.load(baseline).keys)
        .to eq(["schemas/svg.exp|unlisted_shape|2"])

      standing = described_class.new(manifest: manifest).call
      expect(standing.passed?).to be(true)
      expect(standing.report.violations).to eq([])
      expect(standing.diagnostics).to eq([])
      expect(standing.summary).to include("1 schemas, 1 blocks checked, 1 violations")
      expect(standing.report.total).to eq(1)

      write_svg(%w[1 2 3])
      fresh = described_class.new(manifest: manifest).call
      expect(fresh.passed?).to be(false)
      expect(fresh.report.violations.map(&:key))
        .to eq(["schemas/svg.exp|unlisted_shape|3"])
      expect(fresh.diagnostics.map(&:code))
        .to eq(["mxg:svgmap/unlisted-shape"])
      expect(fresh.diagnostics.first.params["key"])
        .to eq("schemas/svg.exp|unlisted_shape|3")
      expect(fresh.failure_message).to include("1 new svgmap violation(s)")

      rewritten = described_class.new(manifest: manifest,
                                      write_baseline: true).call
      expect(rewritten.passed?).to be(true)
      expect(NextGraph::Validation::KeyBaseline.load(baseline).keys)
        .to include("schemas/svg.exp|unlisted_shape|3")
      expect(described_class.new(manifest: manifest).call.passed?).to be(true)
    end

    it "consumes a committed Suma-style baseline unchanged" do
      write_svg(%w[1 2])
      manifest = write_svgmap_schema(markers: %w[1])
      write(@dir, "svgmap-baseline.yml", <<~YAML)
        ---
        entries:
        - key: schemas/svg.exp|unlisted_shape|2
      YAML

      outcome = described_class.new(manifest: manifest).call

      expect(outcome.passed?).to be(true)
      expect(outcome.report.violations).to eq([])
    end

    it "writes a report JSON through the model serializer" do
      write_svg(%w[1 2])
      manifest = write_svgmap_schema(markers: %w[1])
      outcome = described_class.new(manifest: manifest,
                                    write_baseline: true).call
      report = JSON.parse(outcome.report.render_json)

      expect(report["baseline_written"]).to be(true)
      expect(report["checked_schemas"]).to eq(1)
      expect(report["violations"].first["key"])
        .to eq("schemas/svg.exp|unlisted_shape|2")
    end
  end

  describe "mxg validate svgmap" do
    it "writes the baseline, checks it and fails on new violations" do
      write_svg(%w[1 2])
      manifest = write_svgmap_schema(markers: %w[1])

      output, error = run_cli("validate", "svgmap", manifest,
                              "--write-baseline")
      expect(error).to be_nil
      expect(output).to include("svgmap baseline written: 1 entrie(s)")

      output, error = run_cli("validate", "svgmap", manifest,
                              "--format", "json")
      expect(error).to be_nil
      report = JSON.parse(output)
      expect(report["violations"]).to eq([])
      expect(report["total"]).to eq(1)

      write_svg(%w[1 2 3])
      output, error = run_cli("validate", "svgmap", manifest)
      expect(error).to be_a(NextGraph::Validation::Error)
      expect(error.code).to eq("mxg:svgmap/failed")
      expect(output).to include("schemas/svg.exp: 3")

      output, error = run_cli("validate", "svgmap", manifest,
                              "--format", "sarif")
      expect(error).to be_a(NextGraph::Validation::Error)
      sarif = JSON.parse(output)
      expect(sarif["runs"].first["results"].first["ruleId"])
        .to eq("mxg:svgmap/unlisted-shape")
    end
  end

  def write_module(name, mapping, arm_schema:, mim_schema:)
    write(@dir, "documents/modules/#{name}/arm.exp", arm_schema)
    write(@dir, "documents/modules/#{name}/mim.exp", mim_schema)
    write(@dir, "documents/modules/#{name}/mapping.yaml", mapping)
  end

  def clean_module(name)
    write_module(
      name,
      <<~YAML,
        ae:
        - entity: <<express:#{name.capitalize}_arm.#{name.capitalize}_entity,#{name.capitalize}_entity>>
          aimelt: <<express:#{name.capitalize}_mim.#{name}_entity,#{name}_entity>>
          aa:
          - attribute: name
            aimelt: name
            refpath:
              content: |-
                #{name}_entity
                #{name}_entity.name
      YAML
      arm_schema: <<~EXP,
        SCHEMA #{name.capitalize}_arm;
          ENTITY #{name.capitalize}_entity;
            name : STRING;
          END_ENTITY;
        END_SCHEMA;
      EXP
      mim_schema: <<~EXP,
        SCHEMA #{name.capitalize}_mim;
          ENTITY #{name}_entity;
            name : STRING;
          END_ENTITY;
        END_SCHEMA;
      EXP
    )
  end

  def broken_module(name)
    write_module(
      name,
      <<~YAML,
        ae:
        - entity: <<express:#{name.capitalize}_arm.Missing_entity,Missing_entity>>
          aimelt: <<express:#{name.capitalize}_mim.#{name}_entity,#{name}_entity>>
          aa:
          - attribute: name
            aimelt: name
            refpath:
              content: |-
                #{name}_entity
                #{name}_entity.nope
      YAML
      arm_schema: <<~EXP,
        SCHEMA #{name.capitalize}_arm;
          ENTITY #{name.capitalize}_entity;
            name : STRING;
          END_ENTITY;
        END_SCHEMA;
      EXP
      mim_schema: <<~EXP,
        SCHEMA #{name.capitalize}_mim;
          ENTITY #{name}_entity;
            name : STRING;
          END_ENTITY;
        END_SCHEMA;
      EXP
    )
  end

  describe NextGraph::Validation::MappingDriftGate do
    it "scans module mappings and reports unknown links and refpath drift" do
      clean_module("demo")
      documents = File.join(@dir, "documents")

      drift = NextGraph::Validation::MappingDrift.new(documents)
      expect(drift.discover.map(&:mapping))
        .to eq([File.join(documents, "modules/demo/mapping.yaml")])
      expect(drift.scan.entries).to eq([])

      broken_module("broken")
      report = drift.scan
      kinds = report.entries.map(&:kind).sort
      expect(kinds).to eq(%w[refpath unknown_link])
      expect(report.keys).to include(
        "modules/broken/mapping.yaml|unknown_link|Broken_arm.Missing_entity",
      )
      refpath = report.entries.find { |e| e.kind == "refpath" }
      expect(refpath.key).to start_with(
        "modules/broken/mapping.yaml|refpath|<<express:Broken_arm.Missing_entity,Missing_entity>>.name [step 1]:",
      )
      expect(refpath.detail).to include("entity 'broken_entity' has no attribute 'nope'")
    end

    it "floors standing drift with the baseline and fails on new drift" do
      clean_module("demo")
      broken_module("broken")
      documents = File.join(@dir, "documents")
      baseline = File.join(documents, "mapping-drift-baseline.yml")

      expect { NextGraph::Validation::MappingDriftGate.new(documents: documents).call }
        .to raise_error(NextGraph::Validation::Error, /no baseline at/)

      written = NextGraph::Validation::MappingDriftGate.new(
        documents: documents, write_baseline: true,
      ).call
      expect(written.passed?).to be(true)
      expect(NextGraph::Validation::KeyBaseline.load(baseline).keys.size).to eq(2)

      standing = NextGraph::Validation::MappingDriftGate.new(documents: documents).call
      expect(standing.passed?).to be(true)
      expect(standing.diagnostics).to eq([])
      expect(standing.summary).to include("2 drift entr(ies), 0 new vs")

      broken_module("extra")
      fresh = NextGraph::Validation::MappingDriftGate.new(documents: documents).call
      expect(fresh.passed?).to be(false)
      expect(fresh.diagnostics.size).to eq(2)
      expect(fresh.diagnostics.map(&:code).sort)
        .to eq(%w[mxg:mappings/refpath mxg:mappings/unknown-link])
      expect(fresh.diagnostics.map { |d| d.params["file"] }.uniq)
        .to eq(["modules/extra/mapping.yaml"])
      expect(fresh.failure_message).to eq("2 new mapping drift")
    end

    it "reports a closure gap when an imported schema is absent from the corpus" do
      write_module(
        "gap",
        <<~YAML,
          ae:
          - entity: <<express:Gap_arm.Gap_entity,Gap_entity>>
            aimelt: <<express:Gap_mim.gap_entity,gap_entity>>
        YAML
        arm_schema: <<~EXP,
          SCHEMA Gap_arm;
            USE FROM missing_outer_schema;
            ENTITY Gap_entity;
              name : STRING;
            END_ENTITY;
          END_SCHEMA;
        EXP
        mim_schema: <<~EXP,
          SCHEMA Gap_mim;
            ENTITY gap_entity;
              name : STRING;
            END_ENTITY;
          END_SCHEMA;
        EXP
      )
      report = NextGraph::Validation::MappingDrift.new(
        File.join(@dir, "documents"),
      ).scan

      closure = report.entries.find { |e| e.kind == "closure" }
      expect(closure).not_to be_nil
      expect(closure.key).to start_with("modules/gap/mapping.yaml|closure|")
      expect(closure.detail).to include("missing_outer_schema")
      expect(closure.detail).to include("not found under STEPmod root")
    end

    it "consumes a committed Suma-style baseline unchanged" do
      clean_module("demo")
      broken_module("broken")
      documents = File.join(@dir, "documents")
      write(@dir, "documents/mapping-drift-baseline.yml", <<~YAML)
        ---
        entries:
        - key: modules/broken/mapping.yaml|unknown_link|Broken_arm.Missing_entity
        - key: 'modules/broken/mapping.yaml|refpath|<<express:Broken_arm.Missing_entity,Missing_entity>>.name
            [step 1]: entity ''broken_entity'' has no attribute ''nope'''
      YAML

      outcome = NextGraph::Validation::MappingDriftGate.new(documents: documents).call

      expect(outcome.passed?).to be(true)
      expect(outcome.diagnostics).to eq([])
    end
  end

  describe "mxg validate mappings" do
    it "writes the baseline, checks it and fails on new drift" do
      clean_module("demo")
      broken_module("broken")
      documents = File.join(@dir, "documents")

      output, error = run_cli("validate", "mappings", documents,
                              "--write-baseline")
      expect(error).to be_nil
      expect(output).to include("baseline written:")
      expect(output).to include("(2 entries)")

      output, error = run_cli("validate", "mappings", documents,
                              "--format", "json")
      expect(error).to be_nil
      report = JSON.parse(output)
      expect(report["entries"].map { |e| e["kind"] }.sort)
        .to eq(%w[refpath unknown_link])

      broken_module("extra")
      output, error = run_cli("validate", "mappings", documents)
      expect(error).to be_a(NextGraph::Validation::Error)
      expect(error.code).to eq("mxg:mappings/failed")
      expect(output).to include("2 new vs")
      expect(output).to include("modules/extra/mapping.yaml|unknown_link|Extra_arm.Missing_entity")
    end
  end
end

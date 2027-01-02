# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"
require "expressir"
require "zip"

RSpec.describe NextGraph::ExpressSchema do
  let(:corpus) { File.expand_path("fixtures/corpus", __dir__) }
  let(:dir) { Dir.mktmpdir("mxg-express-schema") }

  after { FileUtils.remove_entry(dir) }

  let(:widget) do
    File.join(corpus, "resources", "widget_schema", "widget_schema.exp")
  end
  let(:annotated) { File.join(corpus, "resources", "annotated_schema.exp") }

  it "classifies through its profile" do
    schema = described_class.new(id: "widget_schema", path: widget,
                                 output_path: dir, profile: "iso10303")
    expect(schema.type).to eq(:resource)
  end

  it "derives the output filename for manifest and standalone schemas" do
    manifest_schema = described_class.new(
      id: "widget_schema", path: widget, output_path: dir,
      profile: "iso10303",
    )
    expect(manifest_schema.filename_plain)
      .to eq(File.join(dir, "widget_schema", "widget_schema.exp"))

    standalone = described_class.new(
      id: nil, path: widget, output_path: dir, is_standalone_file: true,
    )
    expect(standalone.filename_plain)
      .to eq(File.join(dir, "widget_schema.exp"))
  end

  it "renders plain EXPRESS without tagged remarks and annotated with them" do
    schema = described_class.new(id: "annotated_schema", path: annotated,
                                 output_path: dir, is_standalone_file: true)
    expect(schema.to_plain).to include("SCHEMA annotated_schema;")
    expect(schema.to_plain).not_to include("annotated_schema.__note")
    expect(schema.to_plain).to include("ENTITY widget;")

    schema.save_exp(with_annotations: true)
    expect(File.read(schema.filename_plain))
      .to include("annotated_schema.__note")
  end

  it "reuses the parsed model through the schema cache" do
    cache_dir = File.join(dir, "cache")
    first_cache = NextGraph::SchemaCache.new(cache_dir)
    first = described_class.new(id: "widget_schema", path: widget,
                                output_path: dir, cache: first_cache)
    first.parsed
    expect(first_cache.misses).to eq(1)

    second_cache = NextGraph::SchemaCache.new(cache_dir)
    second = described_class.new(id: "widget_schema", path: widget,
                                 output_path: dir, cache: second_cache)
    expect(second.parsed.schemas.first.id).to eq("widget_schema")
    expect(second_cache.hits).to eq(1)
    expect(second_cache.misses).to eq(0)
  end

  it "releases the memoized parse result" do
    schema = described_class.new(id: "widget_schema", path: widget,
                                 output_path: dir)
    schema.parsed
    schema.release_parsed
    expect(schema.parsed.schemas.first.id).to eq("widget_schema")
  end
end

RSpec.describe NextGraph::SchemaExporter do
  let(:corpus) { File.expand_path("fixtures/corpus", __dir__) }
  let(:manifest) { File.join(corpus, "schemas.yaml") }
  let(:out) { Dir.mktmpdir("mxg-schema-exporter") }

  after { FileUtils.remove_entry(out) }

  def manifest_schemas(profile: "iso10303", cache: nil)
    Expressir::SchemaManifest.from_file(manifest).schemas.map do |entry|
      directory = NextGraph::SchemaCategory.for_schema(
        id: entry.id, path: entry.path, profile: profile,
      ).directory
      NextGraph::ExpressSchema.new(
        id: entry.id, path: entry.path.to_s,
        output_path: File.join(out, directory),
        is_standalone_file: false, profile: profile, cache: cache,
      )
    end
  end

  it "exports manifest schemas under their profile category directories" do
    described_class.new(schemas: manifest_schemas, output_path: out).export

    expect(File.file?(File.join(out, "applications", "ap_gizmo",
                                "ap_gizmo_mim.exp"))).to be(true)
    expect(File.file?(File.join(out, "resources", "widget_schema",
                                "widget_schema.exp"))).to be(true)
    expect(File.file?(File.join(out, "modules", "gizmo",
                                "arm.exp"))).to be(true)
  end

  it "exports a standalone .exp file at the output root" do
    schema = NextGraph::ExpressSchema.new(
      id: nil, path: File.join(corpus, "resources", "widget_schema",
                               "widget_schema.exp"),
      output_path: out, is_standalone_file: true,
    )
    described_class.new(schemas: [schema], output_path: out).export

    expect(File.file?(File.join(out, "widget_schema.exp"))).to be(true)
  end

  it "exports annotated output including remarks" do
    schema = NextGraph::ExpressSchema.new(
      id: "annotated_schema",
      path: File.join(corpus, "resources", "annotated_schema.exp"),
      output_path: File.join(out, "resources"),
      is_standalone_file: false, profile: "iso10303",
    )
    described_class.new(schemas: [schema], output_path: out,
                        options: { annotations: true }).export

    content = File.read(File.join(out, "resources", "resources",
                                  "annotated_schema.exp"))
    expect(content).to include("annotated_schema.__note")
  end

  it "creates a ZIP archive of the exported set" do
    described_class.new(schemas: manifest_schemas, output_path: out,
                        options: { create_zip: true }).export

    zip_path = "#{out}.zip"
    expect(File.file?(zip_path)).to be(true)
    entries = Zip::File.open(zip_path) { |zip| zip.map(&:name) }
    expect(entries).to include(
      "resources/widget_schema/widget_schema.exp",
    )
  end

  it "exports every schema through a bounded worker pool" do
    described_class.new(schemas: manifest_schemas, output_path: out,
                        options: { jobs: 2 }).export

    expect(Dir.glob(File.join(out, "**", "*.exp")).size).to eq(5)
  end

  it "defaults to the machine core count and honors an explicit jobs option" do
    expect(described_class.new(schemas: [], output_path: out).options[:jobs])
      .to eq(Etc.nprocessors)
    expect(described_class.new(schemas: [], output_path: out,
                               options: { jobs: 2 }).options[:jobs]).to eq(2)
  end

  it "reuses cached output on a warm cache" do
    cache_dir = File.join(out, "cache")
    first_cache = NextGraph::SchemaCache.new(cache_dir)
    described_class.new(schemas: manifest_schemas(cache: first_cache),
                        output_path: out).export
    expect(first_cache.misses).to eq(5)
    expect(first_cache.hits).to eq(0)

    second_cache = NextGraph::SchemaCache.new(cache_dir)
    described_class.new(schemas: manifest_schemas(cache: second_cache),
                        output_path: out).export
    expect(second_cache.hits).to eq(5)
    expect(second_cache.misses).to eq(0)
  end
end

RSpec.describe NextGraph::Publication do
  let(:manifest) { File.expand_path("fixtures/corpus/schemas.yaml", __dir__) }
  let(:out) { Dir.mktmpdir("mxg-publication") }

  after { FileUtils.remove_entry(out) }

  it "returns the lead first, then its transitive closure breadth-first" do
    ids = described_class.new(lead_id: "ap_gizmo_mim",
                              schema_manifest_file: manifest)
                        .schemas(output_path: out).map(&:id)
    expect(ids).to eq(%w[ap_gizmo_mim ap_gizmo_arm gizmo_arm widget_schema])
  end

  it "builds standalone ExpressSchema instances pointed at the output" do
    schemas = described_class.new(
      lead_id: "ap_gizmo_mim", schema_manifest_file: manifest,
    ).schemas(output_path: out)
    expect(schemas.first.is_standalone_file).to be(true)
    expect(schemas.first.output_path.to_s).to eq(out)
    expect(schemas.first.type).to eq(:application_protocol)
  end

  it "resolves paths relative to the manifest" do
    schemas = described_class.new(
      lead_id: "ap_gizmo_mim", schema_manifest_file: manifest,
    ).schemas(output_path: out)
    expect(schemas.last.path.to_s)
      .to end_with("fixtures/corpus/resources/widget_schema/widget_schema.exp")
  end

  it "raises SchemaNotFoundError naming the schema and publication" do
    broken = File.join(out, "broken.yaml")
    lead_path = File.expand_path(
      "fixtures/corpus/applications/ap_gizmo/ap_gizmo_mim.exp", __dir__
    )
    File.write(broken, <<~YAML)
      ---
      schemas:
        ap_gizmo_mim:
          path: #{lead_path}
    YAML
    publication = described_class.new(lead_id: "ap_gizmo_mim",
                                      schema_manifest_file: broken)
    expect { publication.schemas(output_path: out) }
      .to raise_error(NextGraph::Publication::SchemaNotFoundError,
                      /"ap_gizmo_arm".*"ap_gizmo_mim"/m)
  end

  it "exports the bundle flat under <output>/<lead_id>/" do
    root = File.join(out, "bundle")
    lead = "ap_gizmo_mim"
    schemas = described_class.new(
      lead_id: lead, schema_manifest_file: manifest,
    ).schemas(output_path: File.join(root, lead))
    NextGraph::SchemaExporter.new(schemas: schemas, output_path: root).export

    expect(Dir.glob(File.join(root, lead, "*.exp")).map { |f| File.basename(f) }.sort)
      .to eq(%w[ap_gizmo_arm.exp ap_gizmo_mim.exp gizmo_arm.exp widget_schema.exp])
  end
end

RSpec.describe NextGraph::SchemaManifestGenerator do
  let(:work_dir) { Dir.mktmpdir("mxg-gen-schemas") }
  let(:output_manifest) { File.join(work_dir, "schemas-site.yml") }

  after { FileUtils.remove_entry(work_dir) }

  before do
    FileUtils.mkdir_p(File.join(work_dir, "docs", "part41"))
    FileUtils.mkdir_p(File.join(work_dir, "docs", "part42"))
    FileUtils.mkdir_p(File.join(work_dir, "schemas", "widgets"))
    %w[widget_schema widget_custom_lf extra_schema].each do |name|
      File.write(File.join(work_dir, "schemas", "widgets", "#{name}.exp"),
                 "SCHEMA #{name}; END_SCHEMA;\n")
    end
    File.write(File.join(work_dir, "site.yml"), <<~YAML)
      ---
      metanorma:
        source:
          files:
            - collection.yml
    YAML
    File.write(File.join(work_dir, "collection.yml"), <<~YAML)
      ---
      manifest:
        level: collection
        documents:
        - file: docs/part41/collection.yml
        docref:
        - file: docs/part42/collection.yml
    YAML
    File.write(File.join(work_dir, "docs", "part41", "collection.yml"), <<~YAML)
      ---
      manifest:
        level: collection
        docref:
        - level: document
          docref:
          - fileref: document.adoc
            identifier: part41
        - level: attachments
          docref:
          - fileref: ../../schemas/widgets/widget_schema.exp
            identifier: widget_schema.exp
            attachment: true
    YAML
    File.write(File.join(work_dir, "docs", "part41", "schemas.yaml"), <<~YAML)
      ---
      schemas:
        widget_schema:
          path: ../../schemas/widgets/widget_schema.exp
        widget_custom_lf:
          path: ../../schemas/widgets/widget_custom_lf.exp
    YAML
    File.write(File.join(work_dir, "docs", "part42", "collection.yml"), <<~YAML)
      ---
      manifest:
        level: collection
        documents:
        - file: document.adoc
    YAML
    File.write(File.join(work_dir, "docs", "part42", "schemas.yaml"), <<~YAML)
      ---
      schemas:
        extra_schema:
          path: ../../schemas/widgets/extra_schema.exp
    YAML
  end

  def generated
    Psych.safe_load(File.read(output_manifest), aliases: true)
  end

  it "merges the collection manifests' schema manifests with rebased paths" do
    described_class.new(File.join(work_dir, "site.yml"), output_manifest)
                   .generate

    data = generated
    expect(data["schemas"].keys)
      .to eq(%w[extra_schema widget_custom_lf widget_schema])
    data["schemas"].each_value do |value|
      resolved = File.expand_path(value["path"], work_dir)
      expect(File.file?(resolved)).to be(true), resolved
    end
    expect(File.expand_path(data["schemas"]["widget_schema"]["path"], work_dir))
      .to eq(File.expand_path("schemas/widgets/widget_schema.exp", work_dir))
  end

  it "excludes schema paths matching the exclusion pattern" do
    described_class.new(File.join(work_dir, "site.yml"), output_manifest,
                        exclude_paths: "*_lf.exp").generate

    expect(generated["schemas"].keys).to eq(%w[extra_schema widget_schema])
  end

  it "is readable by Expressir as a schema manifest" do
    described_class.new(File.join(work_dir, "site.yml"), output_manifest)
                   .generate
    manifest = Expressir::SchemaManifest.from_file(output_manifest)

    expect(manifest.schemas.map(&:id))
      .to eq(%w[extra_schema widget_custom_lf widget_schema])
    manifest.schemas.each do |entry|
      expect(File.file?(entry.path.to_s)).to be(true)
    end
  end

  it "merges several schema manifests for the all-schemas output" do
    merged = File.join(work_dir, "out", "schemas-all.yml")
    described_class.write_merged(
      merged,
      [File.expand_path("fixtures/corpus/schemas.yaml", __dir__)],
    )
    manifest = Expressir::SchemaManifest.from_file(merged)
    expect(manifest.schemas.map(&:id)).to include("widget_schema")
    manifest.schemas.each do |entry|
      expect(File.file?(entry.path.to_s)).to be(true)
    end
  end
end

RSpec.describe NextGraph::ExpressReformatter do
  let(:content) do
    <<~EXP
      SCHEMA demo;

      (*"demo.__note
      Inline note
      *)

      ENTITY widget;
        id : STRING;
      END_ENTITY;


      END_SCHEMA;
    EXP
  end

  it "moves inline comment blocks to the end of the file" do
    result = described_class.call(content)

    expect(result.changed?).to be(true)
    expect(result.content).to include("SCHEMA demo;")
    expect(result.content.index("(*\"demo.__note"))
      .to be > result.content.index("END_SCHEMA;")
    expect(result.content_or_nil).to eq(result.content)
  end

  it "is idempotent" do
    once = described_class.call(content)
    twice = described_class.call(once.content)

    expect(twice.changed?).to be(false)
    expect(twice.content_or_nil).to be_nil
  end

  it "leaves content without comment blocks unchanged" do
    plain = "SCHEMA demo;\nENTITY e;\nEND_ENTITY;\nEND_SCHEMA;\n"
    result = described_class.call(plain)

    expect(result.changed?).to be(false)
    expect(result.content).to eq(plain)
  end
end

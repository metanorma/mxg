# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "expressir"

RSpec.describe NextGraph::SchemaRenderKey do
  let(:dir) { Dir.mktmpdir("mxg-render-key") }

  after { FileUtils.remove_entry(dir) }

  def key(adoc: "adoc", config: "config", source: "source", toolchain: "tc")
    described_class.digest(adoc: adoc, config: config, source: source,
                           toolchain: toolchain)
  end

  it "is stable for the same adoc, config, source and toolchain" do
    expect(key).to eq(key)
    expect(key).to match(/\A[0-9a-f]{64}\z/)
  end

  it "changes when any of the four inputs changes" do
    base = key
    expect(key(adoc: "other")).not_to eq(base)
    expect(key(config: "other")).not_to eq(base)
    expect(key(source: "other")).not_to eq(base)
    expect(key(toolchain: "other")).not_to eq(base)
  end

  it "defaults the toolchain to the rendering toolchain digest" do
    explicit = described_class.digest(
      adoc: "a", config: "c", source: "s",
      toolchain: NextGraph::Provenance.render_toolchain_digest,
    )
    expect(described_class.digest(adoc: "a", config: "c", source: "s"))
      .to eq(explicit)
  end

  it "digests a schema source file and marks a missing path" do
    path = File.join(dir, "schema.exp")
    File.write(path, "SCHEMA demo; END_SCHEMA;\n")
    digest = described_class.source_digest(path)
    expect(digest).to eq(Digest::SHA256.file(path).hexdigest)
    expect(described_class.source_digest(File.join(dir, "missing.exp")))
      .to start_with("missing:")

    File.write(path, "SCHEMA demo_changed; END_SCHEMA;\n")
    expect(described_class.source_digest(path)).not_to eq(digest)
  end

  it "stores and reads the key beside the outputs" do
    out = File.join(dir, "out")
    expect(described_class.read(out)).to be_nil
    path = described_class.write(out, "abc")
    expect(path).to eq(File.join(out, ".mxg-render-key"))
    expect(described_class.read(out)).to eq("abc")
  end

  it "is current only when the key matches and every output exists" do
    out = File.join(dir, "out")
    FileUtils.mkdir_p(out)
    html = File.join(out, "doc.html")
    File.write(html, "<html/>")
    described_class.write(out, "abc")

    expect(described_class.current?(out, "abc", [html])).to be(true)
    expect(described_class.current?(out, "other", [html])).to be(false)
    expect(described_class.current?(out, "abc",
                                    [html, File.join(out, "doc.xml")]))
      .to be(false)
    File.delete(html)
    expect(described_class.current?(out, "abc", [html])).to be(false)
  end
end

RSpec.describe "render reuse and build flags (MetanormaCompileDocuments)" do
  let(:dir) { Dir.mktmpdir("mxg-compile-flags") }

  after { FileUtils.remove_entry(dir) }

  def workspace(options = {})
    ws = NextGraph::GraphWorkspace.new(sample: dir, source_root: dir,
                                       out_root: dir)
    ws.build_options = NextGraph::BuildOptions.new(options)
    ws
  end

  def action(ws, args = {})
    input = File.join(dir, "input.yml")
    File.write(input, "schema_version: \"1\"\nid: compile-flags\ndata_sources: []\n")
    loader = NextGraph::GraphConfigLoader.new([input])
    processor = loader.processors["metanorma"]
    method = processor.method("compile-documents")
    process = NextGraph::GraphProcess.new(
      id: "compile-documents", processor: processor, method: method,
      input: NextGraph::GraphRecord.from("documents" => "documents"),
      args: method.resolve_args(NextGraph::GraphRecord.from(args)),
      output: "html",
    )
    NextGraph::MetanormaCompileDocuments.new(
      process, NextGraph::GraphPortValues.new, ws,
    )
  end

  def html_action(ws, args = {})
    input = File.join(dir, "html-input.yml")
    File.write(input, "schema_version: \"1\"\nid: html-flags\ndata_sources: []\n")
    loader = NextGraph::GraphConfigLoader.new([input])
    processor = loader.processors["metanorma"]
    method = processor.method("html")
    process = NextGraph::GraphProcess.new(
      id: "html", processor: processor, method: method,
      input: NextGraph::GraphRecord.from("document" => "document"),
      args: method.resolve_args(NextGraph::GraphRecord.from(args)),
      output: "html",
    )
    NextGraph::MetanormaHtml.new(
      process, NextGraph::GraphPortValues.new, ws,
    )
  end

  def document_child(schema_source: nil, render_required: nil,
                     extensions: nil)
    pairs = [["schema_id", "demo"], ["relative_path", "demo/doc_demo.adoc"]]
    pairs << ["schema_source", schema_source] if schema_source
    pairs << ["render_required", render_required] unless render_required.nil?
    pairs << ["extensions", extensions] if extensions
    NextGraph::GraphModel.new(
      id: "documents/demo", kind: "file:metanorma+adoc",
      path: File.join(dir, "doc_demo.adoc"),
      attributes: NextGraph::GraphRecord.new(pairs),
    )
  end

  def document_set(template: nil)
    pairs = template ? [["template", template]] : []
    NextGraph::GraphModel.new(
      id: "documents", kind: "metanorma:document-set@1",
      attributes: NextGraph::GraphRecord.new(pairs),
    )
  end

  describe "#compile_options" do
    it "compiles html only by default (semantic XML is lazy/opt-in)" do
      options = action(workspace).compile_options(
        out_dir: dir, base_dir: dir,
      )
      expect(options[:extension_keys]).to eq([:html])
      expect(options[:novalid]).to be(false)
      expect(options).not_to have_key(:unresolved_eref_markers)
    end

    it "honors --ext schema-doc output formats" do
      options = action(workspace(ext: "html")).compile_options(
        out_dir: dir, base_dir: dir,
      )
      expect(options[:extension_keys]).to eq([:html])

      xml_only = action(workspace(ext: "xml")).compile_options(
        out_dir: dir, base_dir: dir,
      )
      expect(xml_only[:extension_keys]).to eq([:xml])

      both = action(workspace(ext: "html,xml")).compile_options(
        out_dir: dir, base_dir: dir,
      )
      expect(both[:extension_keys]).to eq(%i[html xml])
    end

    it "honors a process extensions arg and --ext overrides it" do
      configured = action(workspace, "extensions" => "xml,html")
                   .compile_options(out_dir: dir, base_dir: dir)
      expect(configured[:extension_keys]).to eq(%i[xml html])

      overridden = action(workspace(ext: "html"),
                          "extensions" => "xml,html")
                   .compile_options(out_dir: dir, base_dir: dir)
      expect(overridden[:extension_keys]).to eq([:html])
    end

    it "honors the document's declared extensions unless overridden" do
      child = document_child(extensions: "xml,html")
      options = action(workspace).compile_options(
        out_dir: dir, base_dir: dir, child: child,
      )
      expect(options[:extension_keys]).to eq(%i[xml html])

      overridden = action(workspace(ext: "html")).compile_options(
        out_dir: dir, base_dir: dir, child: child,
      )
      expect(overridden[:extension_keys]).to eq([:html])
    end

    it "honors --no-valid and --unresolved-eref-markers" do
      options = action(workspace(no_valid: true,
                                 unresolved_eref_markers: true))
                .compile_options(out_dir: dir, base_dir: dir)
      expect(options[:novalid]).to be(true)
      expect(options[:unresolved_eref_markers]).to be(true)
    end

    it "keeps the process validate: false arg disabling validation" do
      options = action(workspace, "validate" => false).compile_options(
        out_dir: dir, base_dir: dir,
      )
      expect(options[:novalid]).to be(true)
    end

    it "compiles through the ceradoc model front end unconditionally" do
      options = action(workspace).compile_options(out_dir: dir, base_dir: dir)
      expect(options[:frontend]).to eq("model")
      expect(options).not_to have_key(:legacy)
      expect(NextGraph::BuildOptions.new.respond_to?(:frontend)).to be(false)
    end
  end

  describe ".cache_variant" do
    it "identifies the model front end for compile-documents and metanorma.html" do
      expect(NextGraph::MetanormaCompileDocuments.cache_variant(nil))
        .to eq("model")
      expect(NextGraph::MetanormaCompileDocuments.cache_variant(workspace))
        .to eq("model")
      expect(NextGraph::MetanormaCompileDocuments.cache_variant(workspace(compile: false)))
        .to eq("model")
      expect(NextGraph::MetanormaCompileDocuments.cache_variant(workspace(ext: "html,xml")))
        .to eq("model:ext=html,xml")
      expect(NextGraph::MetanormaHtml.cache_variant(workspace)).to eq("model")
      expect(NextGraph::MetanormaHtml.cache_variant(nil)).to eq("model")
    end
  end

  describe "MetanormaHtml compile flags" do
    it "compiles html through the model front end with validation on" do
      options = html_action(workspace).compile_options(
        out_dir: dir, base_dir: dir,
      )
      expect(options[:extension_keys]).to eq([:html])
      expect(options[:frontend]).to eq("model")
      expect(options[:novalid]).to be(false)
      expect(options).not_to have_key(:unresolved_eref_markers)
    end

    it "honors --no-valid, validate: false and --unresolved-eref-markers" do
      invalid = html_action(workspace(no_valid: true))
                .compile_options(out_dir: dir, base_dir: dir)
      expect(invalid[:novalid]).to be(true)

      markers = html_action(workspace(unresolved_eref_markers: true))
                .compile_options(out_dir: dir, base_dir: dir)
      expect(markers[:unresolved_eref_markers]).to be(true)

      unflagged = html_action(workspace, "validate" => false)
                  .compile_options(out_dir: dir, base_dir: dir)
      expect(unflagged[:novalid]).to be(true)
    end
  end

  describe "#render_key" do
    def key_for(ws, child, documents, src, args = {})
      action(ws, args).render_key(child, documents, src, dir)
    end

    it "depends on the adoc, the template, the schema source and the options" do
      adoc = File.join(dir, "doc_demo.adoc")
      File.write(adoc, "= Demo\n")
      schema = File.join(dir, "demo.exp")
      File.write(schema, "SCHEMA demo; END_SCHEMA;\n")
      template = File.join(dir, "template.liquid")
      File.write(template, "= {{ schema_id }}\n")

      child = document_child(schema_source: schema)
      documents = document_set(template: template)
      ws = workspace

      base = key_for(ws, child, documents, adoc)
      expect(key_for(ws, child, documents, adoc)).to eq(base)

      File.write(adoc, "= Demo changed\n")
      expect(key_for(ws, child, documents, adoc)).not_to eq(base)
      File.write(adoc, "= Demo\n")

      File.write(template, "= {{ schema_id }} v2\n")
      expect(key_for(ws, child, documents, adoc)).not_to eq(base)
      File.write(template, "= {{ schema_id }}\n")

      File.write(schema, "SCHEMA demo_changed; END_SCHEMA;\n")
      expect(key_for(ws, child, documents, adoc)).not_to eq(base)
      File.write(schema, "SCHEMA demo; END_SCHEMA;\n")

      expect(key_for(workspace(ext: "xml"), child, documents, adoc))
        .not_to eq(base)
      expect(key_for(workspace(no_valid: true), child, documents, adoc))
        .not_to eq(base)
    end

    it "includes the staged figure contents so a changed figure is not reused" do
      adoc = File.join(dir, "doc_demo.adoc")
      File.write(adoc, "= Demo\n\nimage::fig.svg[]\n")
      documents = document_set
      snapshot = File.join(dir, "fig.snapshot")
      File.write(snapshot, "<svg>v1</svg>")
      destination = File.join(dir, "images/fig.svg")
      records = [NextGraph::GraphRecord.new([
        ["destination", destination], ["snapshot", snapshot],
      ])]
      with_figures = NextGraph::GraphModel.new(
        id: "documents/demo", kind: "file:metanorma+adoc", path: adoc,
        attributes: NextGraph::GraphRecord.new([
          ["schema_id", "demo"], ["relative_path", "demo/doc_demo.adoc"],
          ["staged_figures", records],
        ]),
      )
      plain = NextGraph::GraphModel.new(
        id: "documents/demo", kind: "file:metanorma+adoc", path: adoc,
        attributes: NextGraph::GraphRecord.new([
          ["schema_id", "demo"], ["relative_path", "demo/doc_demo.adoc"],
        ]),
      )
      ws = workspace
      base = key_for(ws, with_figures, documents, adoc)
      expect(base).not_to eq(key_for(ws, plain, documents, adoc))
      expect(key_for(ws, with_figures, documents, adoc)).to eq(base)

      File.write(snapshot, "<svg>v2</svg>")
      expect(key_for(ws, with_figures, documents, adoc)).not_to eq(base)
    end

    it "embeds the model front end in the render key" do
      adoc = File.join(dir, "doc_demo.adoc")
      File.write(adoc, "= Demo\n")
      schema = File.join(dir, "demo.exp")
      File.write(schema, "SCHEMA demo; END_SCHEMA;\n")
      child = document_child(schema_source: schema)
      documents = document_set

      config = lambda do |frontend|
        NextGraph::GraphCanonical.json(
          "extensions" => %w[html],
          "frontend" => frontend,
          "validate" => true,
          "base_dir" => dir,
          "no_valid" => false,
          "unresolved_eref_markers" => false,
          "template" => nil,
        )
      end
      digest = lambda do |frontend|
        NextGraph::SchemaRenderKey.digest(
          adoc: File.binread(adoc), config: config.call(frontend),
          source: NextGraph::SchemaRenderKey.source_digest(schema),
        )
      end

      key = key_for(workspace, child, documents, adoc)
      expect(key).to eq(digest.call("model"))
      expect(key).not_to eq(digest.call("legacy"))
    end
  end

  describe "#reuse_render?" do
    def prepare_outputs(out)
      FileUtils.mkdir_p(out)
      html = File.join(out, "doc_demo.html")
      xml = File.join(out, "doc_demo.xml")
      File.write(html, "<html/>")
      File.write(xml, "<xml/>")
      [html, xml]
    end

    it "reuses when the key matches and the outputs exist" do
      out = File.join(dir, "doc-out")
      expected = prepare_outputs(out)
      action = action(workspace)
      child = document_child(render_required: true)

      expect(action.reuse_render?(child, out, "key", expected)).to be(false)
      NextGraph::SchemaRenderKey.write(out, "key")
      expect(action.reuse_render?(child, out, "key", expected)).to be(true)
      File.delete(expected.first)
      expect(action.reuse_render?(child, out, "key", expected)).to be(false)
    end

    it "reuses an unselected incremental schema doc without a key match" do
      out = File.join(dir, "doc-out")
      expected = prepare_outputs(out)
      action = action(workspace)
      unselected = document_child(render_required: false)
      selected = document_child(render_required: true)

      expect(action.reuse_render?(unselected, out, "new-key", expected))
        .to be(true)
      expect(action.reuse_render?(selected, out, "new-key", expected))
        .to be(false)
    end

    it "reuses existing outputs when --no-compile skips compilation" do
      out = File.join(dir, "doc-out")
      expected = prepare_outputs(out)
      action = action(workspace(compile: false))
      child = document_child(render_required: true)

      expect(action.reuse_render?(child, out, "new-key", expected))
        .to be(true)
      File.delete(expected.first)
      expect(action.reuse_render?(child, out, "new-key", expected))
        .to be(false)
    end
  end
end

RSpec.describe "incremental schema document rendering (ExpressirSchemaDocuments)" do
  let(:dir) { Dir.mktmpdir("mxg-schema-docs") }
  let(:manifest) { File.expand_path("fixtures/corpus/schemas.yaml", __dir__) }

  after { FileUtils.remove_entry(dir) }

  def repository
    require "expressir"
    paths = Expressir::SchemaManifest.from_file(manifest).schemas.map do |entry|
      entry.path.to_s
    end
    Expressir::Express::Parser.from_files(paths)
  end

  def action(ws, template_path)
    input = File.join(dir, "input.yml")
    File.write(input, "schema_version: \"1\"\nid: schema-docs\ndata_sources: []\n")
    loader = NextGraph::GraphConfigLoader.new([input])
    processor = loader.processors["expressir"]
    method = processor.method("schema-documents")
    process = NextGraph::GraphProcess.new(
      id: "schema-documents", processor: processor, method: method,
      input: NextGraph::GraphRecord.from(
        "collection" => "collection", "template" => "template",
      ),
      args: method.resolve_args(NextGraph::GraphRecord.from({})),
      output: "documents",
    )
    collection = NextGraph::GraphModel.new(
      id: "collection", kind: "express:collection@1",
      path: manifest, content: repository,
    )
    template = NextGraph::GraphModel.new(
      id: "template", kind: "file:liquid+adoc", path: template_path,
    )
    inputs = NextGraph::GraphPortValues.new(
      "collection" => collection, "template" => template,
    )
    NextGraph::ExpressirSchemaDocuments.new(process, inputs, ws)
  end

  def workspace
    NextGraph::GraphWorkspace.new(sample: dir, source_root: dir,
                                  out_root: dir)
  end

  it "renders every schema document on a full build" do
    template = File.join(dir, "template.liquid")
    File.write(template, "= {{ schema_id }}\n\nfull\n")
    ws = workspace
    model = action(ws, template).call

    expect(model.children.size).to eq(5)
    expect(model.children.map { |child| child.attributes["render_required"] })
      .to all(be(true))
    expect(model.children.map { |child| child.attributes["schema_source"] })
      .to all(be_a(String))
    expect(File.read(model.children.first.path)).to include("full")
  end

  it "re-renders only the incremental selection and reuses the rest" do
    template = File.join(dir, "template.liquid")
    File.write(template, "= {{ schema_id }}\n\nv1\n")
    full = workspace
    action(full, template).call

    File.write(template, "= {{ schema_id }}\n\nv2\n")
    incremental = workspace
    incremental.incremental_rebuild = { "widget_schema" => true }
    model = action(incremental, template).call

    by_id = model.children.to_h { |child| [child.attributes["schema_id"], child] }
    expect(by_id["widget_schema"].attributes["render_required"]).to be(true)
    expect(File.read(by_id["widget_schema"].path)).to include("v2")
    expect(by_id["gizmo_arm"].attributes["render_required"]).to be(false)
    expect(File.read(by_id["gizmo_arm"].path)).to include("v1")
  end
end

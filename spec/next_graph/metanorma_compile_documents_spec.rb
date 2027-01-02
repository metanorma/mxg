# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::MetanormaCompileDocuments::IncludeTree do
  let(:dir) { Dir.mktmpdir("include-tree") }

  after { FileUtils.remove_entry(dir) }

  def write(relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  it "resolves a nested include against the including file's directory (in tree)" do
    document = write("doc/document.adoc", "= Doc\ninclude::sections/07.adoc[]\n")
    write("doc/sections/07.adoc",
          "== Objects\ninclude::../pdf-core-art/ebnf/Example.plantuml[]\n")
    write("doc/pdf-core-art/ebnf/Example.plantuml", "@startuml\n@enduml\n")
    tree = described_class.new(document, File.join(dir, "doc"))
    expect(tree.in_tree?).to be(true)
    expect(tree.outside).to be_empty
  end

  it "reports a nested include that leaves the document directory" do
    document = write("doc/document.adoc", "include::sections/a.adoc[]\n")
    write("doc/sections/a.adoc", "include::../../shared/notes.adoc[]\n")
    write("shared/notes.adoc", "notes\n")
    tree = described_class.new(document, File.join(dir, "doc"))
    expect(tree.in_tree?).to be(false)
    expect(tree.outside).to eq([File.join(dir, "shared", "notes.adoc")])
  end

  it "expands a glob include and walks its matches" do
    document = write("doc/document.adoc", "include::sections/*.adoc[]\n")
    write("doc/sections/01.adoc", "== One\n")
    write("doc/sections/02.adoc", "include::../../elsewhere/x.adoc[]\n")
    write("elsewhere/x.adoc", "x\n")
    tree = described_class.new(document, File.join(dir, "doc"))
    expect(tree.in_tree?).to be(false)
    expect(tree.outside).to eq([File.join(dir, "elsewhere", "x.adoc")])
  end

  it "treats an attribute-parameterised target as unresolved" do
    document = write("doc/document.adoc", "include::{section-dir}/a.adoc[]\n")
    tree = described_class.new(document, File.join(dir, "doc"))
    expect(tree.in_tree?).to be(false)
    expect(tree.unresolved).to eq(["{section-dir}/a.adoc"])
  end

  it "ignores commented include lines" do
    document = write("doc/document.adoc",
                     "// include::../outside.adoc[]\n\n== Body\n")
    tree = described_class.new(document, File.join(dir, "doc"))
    expect(tree.in_tree?).to be(true)
  end
end

RSpec.describe NextGraph::MetanormaCompileDocuments::CompileRun do
  let(:dir) { Dir.mktmpdir("compile-run") }

  after { FileUtils.remove_entry(dir) }

  def write(relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def compile_job(src, expected, options = {})
    { child_id: "doc-1", src: src, expected: expected, plugins: false,
      options: { frontend: "model", extension_keys: [:html], novalid: true,
                 install_fonts: false, output_dir: dir, base_dir: dir,
                 agree_to_terms: true, continue_without_fonts: true,
                 **options } }
  end

  it "compiles a document in the caller Ractor and verifies the outputs" do
    require "metanorma"
    require "metanorma/standoc"
    src = write("document.adoc", <<~ADOC)
      = Example
      :mn-document-class: standoc
      :docfile: document.adoc
      :novalid:
      :no-isobib:

      == Scope

      A paragraph.
    ADOC
    expected = [File.join(dir, "document.html")]

    expect(described_class.call(compile_job(src, expected))).to be(true)
    expect(File.file?(expected.first)).to be(true)
    expect(File.read(expected.first)).to include("Scope")
  end

  it "raises the GraphActionError for a missing expected output" do
    require "metanorma"
    require "metanorma/standoc"
    src = write("document.adoc", <<~ADOC)
      = Example
      :mn-document-class: standoc
      :docfile: document.adoc
      :novalid:
      :no-isobib:

      == Scope

      A paragraph.
    ADOC
    expected = [File.join(dir, "document.html"),
                File.join(dir, "document.missing.xml")]

    expect { described_class.call(compile_job(src, expected)) }
      .to raise_error(NextGraph::GraphActionError,
                      /missing document\.missing\.xml for doc-1/)
  end

  it "deep-copies the compile options for the compiler" do
    options = { extension_keys: [:html], output_dir: "out", base_dir: "base" }
    copy = described_class.mutable_options(options)

    expect(copy).to eq(options)
    expect(copy).not_to equal(options)
    expect(copy[:extension_keys]).not_to equal(options[:extension_keys])
    expect(copy[:output_dir]).not_to equal(options[:output_dir])
  end
end

RSpec.describe NextGraph::MetanormaCompileDocuments do
  it "keeps worker-Ractor compiles opt-in via MXG_RACTOR_COMPILE" do
    expect(described_class.ractor_compile_enabled?({})).to be(false)
    expect(described_class.ractor_compile_enabled?({ "MXG_RACTOR_COMPILE" => "0" })).to be(false)
    expect(described_class.ractor_compile_enabled?({ "MXG_RACTOR_COMPILE" => "1" })).to be(true)
    expect(described_class.ractor_compile_enabled?({ "MXG_RACTOR_COMPILE" => "true" })).to be(true)
  end

  it "enables fork compiles by default on Ruby 4.1 with an env override" do
    expect(described_class.fork_compile_enabled?({}, ruby_version: "4.1.0"))
      .to be(true)
    expect(described_class.fork_compile_enabled?({}, ruby_version: "3.4.8"))
      .to be(false)
    expect(described_class.fork_compile_enabled?(
             { "MXG_FORK_COMPILE" => "0" }, ruby_version: "4.1.0",
           )).to be(false)
    expect(described_class.fork_compile_enabled?(
             { "MXG_FORK_COMPILE" => "1" }, ruby_version: "3.4.8",
           )).to be(true)
  end

  it "parses the fork worker cap" do
    expect(described_class.fork_workers_env({})).to be_nil
    expect(described_class.fork_workers_env({ "MXG_FORK_COMPILE_WORKERS" => "auto" }))
      .to be_nil
    expect(described_class.fork_workers_env({ "MXG_FORK_COMPILE_WORKERS" => "0" }))
      .to eq(0)
    expect(described_class.fork_workers_env({ "MXG_FORK_COMPILE_WORKERS" => "3" }))
      .to eq(3)
  end
end

RSpec.describe "NextGraph::MetanormaCompileDocuments fork compiles" do
  let(:dir) { Dir.mktmpdir("mxg-fork-compile") }

  after { FileUtils.remove_entry(dir) }

  def write_adoc(name)
    path = File.join(dir, name)
    File.write(path, <<~ADOC)
      = #{name}
      :mn-document-class: standoc
      :docfile: #{name}
      :novalid:
      :no-isobib:

      == Scope

      A paragraph for #{name}.
    ADOC
    path
  end

  def document_set(paths)
    attributes = NextGraph::GraphRecord.new([["source_id", "docs"]])
    children = paths.each_with_index.map do |path, index|
      NextGraph::GraphModel.new(
        id: "documents/doc-#{index}", kind: "file:metanorma+adoc",
        path: path,
        attributes: NextGraph::GraphRecord.new([
          ["source_id", "doc-#{index}"],
          ["relative_path", File.basename(path)],
        ]),
      )
    end
    NextGraph::GraphModel.new(
      id: "documents", kind: "metanorma:document-set@1",
      content: children, children: children, attributes: attributes,
    )
  end

  def action_for(workspace, documents)
    input = File.join(dir, "input.yml")
    File.write(input, <<~YAML)
      schema_version: "1"
      id: fork-compile
      data_sources: []
    YAML
    loader = NextGraph::GraphConfigLoader.new([input])
    processor = loader.processors["metanorma"]
    method = processor.method("compile-documents")
    process = NextGraph::GraphProcess.new(
      id: "compile-documents", processor: processor, method: method,
      input: NextGraph::GraphRecord.from("documents" => "documents"),
      args: method.resolve_args(NextGraph::GraphRecord.from({})),
      output: "html",
    )
    NextGraph::MetanormaCompileDocuments.new(
      process, NextGraph::GraphPortValues.new([["documents", documents]]),
      workspace,
    )
  end

  def with_env(values)
    previous = values.keys.to_h { |key| [key, ENV[key]] }
    values.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    yield
  ensure
    previous.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  it "compiles a multi-document set in fork workers after a parent warmup" do
    skip "fork is unavailable on this runtime" unless NextGraph::ProcessIsolation.forkable?

    paths = [write_adoc("doc-a.adoc"), write_adoc("doc-b.adoc"),
             write_adoc("doc-c.adoc")]
    documents = document_set(paths)
    workspace = NextGraph::GraphWorkspace.new(
      sample: dir, source_root: dir, out_root: dir,
    )
    workspace.build_options = NextGraph::BuildOptions.new
    action = action_for(workspace, documents)
    model = with_env("MXG_RACTOR_COMPILE" => nil,
                     "MXG_FORK_COMPILE" => "1",
                     "MXG_FORK_COMPILE_WORKERS" => "2") { action.call }

    expect(action.compile_stats).to include(
      "mode" => "fork", "workers" => 2, "items" => 3, "warmup" => true,
    )
    expect(model.children.map(&:path)).to all(satisfy { |path| File.file?(path) })
    model.children.each_with_index do |child, index|
      html = File.read(child.path)
      expect(html).to include("Scope")
      expect(html).to include(File.basename(paths[index]))
    end
  end

  it "keeps the sequential compile when MXG_FORK_COMPILE=0" do
    documents = document_set([write_adoc("doc-a.adoc"),
                              write_adoc("doc-b.adoc")])
    workspace = NextGraph::GraphWorkspace.new(
      sample: dir, source_root: dir, out_root: dir,
    )
    workspace.build_options = NextGraph::BuildOptions.new
    action = action_for(workspace, documents)
    model = with_env("MXG_RACTOR_COMPILE" => nil,
                     "MXG_FORK_COMPILE" => "0") { action.call }

    expect(action.compile_stats).to be_nil
    expect(model.children.map(&:path)).to all(satisfy { |path| File.file?(path) })
  end
end

RSpec.describe "lazy semantic XML in compile-documents and metanorma.html" do
  let(:dir) { Dir.mktmpdir("lazy-semantic-xml") }

  after { FileUtils.remove_entry(dir) }

  def write(relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def source_path
    @source_path ||= write("demo/document.adoc", <<~ADOC)
      = Example
      :mn-document-class: standoc
      :docfile: document.adoc
      :novalid:
      :no-isobib:
      :mn-output-extensions: xml,html

      == Scope

      A paragraph.
    ADOC
  end

  def workspace(options = {})
    ws = NextGraph::GraphWorkspace.new(sample: dir, source_root: dir,
                                       out_root: dir)
    ws.build_options = NextGraph::BuildOptions.new(options)
    ws
  end

  def loader
    @loader ||= begin
      input = write("input.yml",
                    "schema_version: \"1\"\nid: lazy-xml\ndata_sources: []\n")
      NextGraph::GraphConfigLoader.new([input])
    end
  end

  def process(method_name:, args: {}, input: {}, output:)
    processor = loader.processors["metanorma"]
    method = processor.method(method_name)
    NextGraph::GraphProcess.new(
      id: method_name, processor: processor, method: method,
      input: NextGraph::GraphRecord.from(input),
      args: method.resolve_args(NextGraph::GraphRecord.from(args)),
      output: output,
    )
  end

  def document_set
    child = NextGraph::GraphModel.new(
      id: "documents/demo", kind: "file:metanorma+adoc", path: source_path,
      attributes: NextGraph::GraphRecord.new(
        [["relative_path", "demo/document.adoc"], ["source_id", "demo"]],
      ),
    )
    NextGraph::GraphModel.new(
      id: "documents", kind: "metanorma:document-set@1",
      root: dir, children: [child], content: [child],
    )
  end

  def compile_documents(ws, args: {})
    ports = NextGraph::GraphPortValues.new([["documents", document_set]])
    process = process(method_name: "compile-documents", args: args,
                      input: { "documents" => "documents" },
                      output: "compiled")
    NextGraph::MetanormaCompileDocuments.new(process, ports, ws).call
  end

  def step_files(ws, target)
    Dir.glob(File.join(ws.target_dir(target), "**", "*"))
       .select { |path| File.file?(path) }
       .map { |path| File.basename(path) }
  end

  it "writes HTML and presentation XML but no semantic XML by default" do
    ws = workspace
    model = compile_documents(ws, args: { "validate" => false })

    leaf = model.children.first
    expect(leaf.path).to end_with("document.html")
    expect(File.file?(leaf.path)).to be(true)
    presentation = leaf.attributes["presentation_xml"]
    expect(presentation).to end_with("document.presentation.xml")
    expect(File.file?(presentation)).to be(true)
    expect(step_files(ws, "compiled")).not_to include("document.xml")
  end

  it "writes semantic XML when the process extensions config requests it" do
    ws = workspace
    model = compile_documents(ws, args: { "validate" => false,
                                          "extensions" => "html,xml" })

    leaf = model.children.first
    expect(File.file?(leaf.path)).to be(true)
    expect(step_files(ws, "compiled")).to include("document.xml")
  end

  it "writes semantic XML when --ext requests it" do
    ws = workspace(ext: "xml,html")
    model = compile_documents(ws, args: { "validate" => false })

    expect(step_files(ws, "compiled")).to include("document.html", "document.xml")
    expect(File.file?(model.children.first.attributes["presentation_xml"]))
      .to be(true)
  end

  it "renders standalone metanorma.html without writing semantic XML" do
    ws = workspace
    document = NextGraph::GraphModel.new(
      id: "document", kind: "ceradoc:document@1", path: source_path,
      source_path: source_path,
    )
    ports = NextGraph::GraphPortValues.new([["document", document]])
    process = process(method_name: "html",
                      input: { "document" => "document" }, output: "html")
    model = NextGraph::MetanormaHtml.new(process, ports, ws).call

    expect(File.file?(model.path)).to be(true)
    expect(model.path).to end_with("document.html")
    expect(step_files(ws, "html")).not_to include("document.xml")
  end
end

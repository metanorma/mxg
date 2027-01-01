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
end

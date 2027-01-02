# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "ceradoc"

# compile_source selection and the fidelity gate (#9, #7): a document whose
# include:: tree stays inside the compile's include jail compiles as the
# original source; an include that leaves the jail compiles from the
# resolved model's AsciiDoc serialization written under the step directory,
# rebased onto it, after the parse -> serialize -> parse fidelity gate.
RSpec.describe NextGraph::MetanormaCompileDocuments::SourceSelection do
  let(:dir) { Dir.mktmpdir("compile-source") }
  let(:step_dir) { File.join(dir, "build", "targets", "compiled") }

  after { FileUtils.remove_entry(dir) }

  def write(relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def resolved_document(path)
    document = Ceradoc.parse_file(path)
    Ceradoc.resolve_includes(
      document, base_dir: File.dirname(path), source_path: path,
      missing_include: :error, max_depth: 64, allow_unsafe: true,
    )
  end

  def child_model(id:, path:, document:, source_path: path)
    NextGraph::GraphModel.new(
      id: id, kind: "ceradoc:document@1", content: document,
      path: path, source_path: source_path,
      attributes: NextGraph::GraphRecord.new([["source_id", id]]),
    )
  end

  def selection(child:, base_dir:, relative: "doc/main.adoc")
    described_class.new(
      child: child, relative: relative, base_dir: base_dir,
      step_dir: step_dir,
    )
  end

  it "compiles the original source when the include tree stays inside the document directory" do
    main = write("doc/main.adoc", "= Demo\n\ninclude::parts/a.adoc[]\n")
    write("doc/parts/a.adoc", "== Section A\n\nBody.\n")
    document = resolved_document(main)
    child = child_model(id: "doc", path: main, document: document)

    selected = selection(child: child, base_dir: File.join(dir, "doc"))
    expect(selected.prepare).to eq(main)
    expect(selected.serialized?).to be(false)
    expect(selected.include_tree.in_tree?).to be(true)
    # nothing is written beside the outputs for an in-tree include
    expect(File.exist?(step_dir)).to be(false)
  end

  it "compiles a source without include directives as it is" do
    main = write("doc/simple.adoc", "= Demo\n\n== Section\n\nBody.\n")
    document = resolved_document(main)
    child = child_model(id: "doc", path: main, document: document)

    selected = selection(child: child, base_dir: File.join(dir, "doc"))
    expect(selected.prepare).to eq(main)
    expect(selected.serialized?).to be(false)
  end

  it "uses the original source path recorded on the parse step, not a parse copy" do
    main = write("doc/main.adoc", "= Demo\n\ninclude::parts/a.adoc[]\n")
    write("doc/parts/a.adoc", "== Section A\n\nBody.\n")
    parse_copy = write("build/parse-main.adoc", File.read(main))
    document = resolved_document(main)
    child = child_model(id: "doc", path: parse_copy, document: document,
                        source_path: main)

    selected = selection(child: child, base_dir: File.join(dir, "doc"))
    expect(selected.original_source).to eq(main)
    expect(selected.prepare).to eq(main)
    expect(selected.serialized?).to be(false)
  end

  it "honours the base_dir jail: the same include is in-tree when the jail contains it" do
    main = write("doc/main.adoc", "= Demo\n\ninclude::../shared/b.adoc[]\n")
    write("shared/b.adoc", "== Section B\n\nBody B.\n")
    document = resolved_document(main)
    child = child_model(id: "doc", path: main, document: document)

    outside = selection(child: child, base_dir: File.join(dir, "doc"))
    expect(outside.include_tree.in_tree?).to be(false)

    inside = selection(child: child, base_dir: dir)
    expect(inside.include_tree.in_tree?).to be(true)
    expect(inside.prepare).to eq(main)
    expect(inside.serialized?).to be(false)
  end

  it "serializes the resolved model under the step directory when an include leaves the jail" do
    main = write("doc/main.adoc", "= Demo\n\ninclude::../shared/b.adoc[]\n")
    write("shared/b.adoc", "== Section B\n\nBody B.\n")
    document = resolved_document(main)
    child = child_model(id: "doc", path: main, document: document)

    selected = selection(child: child, base_dir: File.join(dir, "doc"))
    expect(selected.fidelity_report).to be_lossless
    src = selected.prepare
    expect(selected.serialized?).to be(true)
    expect(src).to eq(File.join(step_dir, "doc/main.adoc"))
    expect(File.file?(src)).to be(true)
    serialized = File.read(src)
    expect(serialized).to include("Section B")
    expect(serialized).to include("Body B")
    # the original source is never modified
    expect(File.read(main)).to eq("= Demo\n\ninclude::../shared/b.adoc[]\n")
    # repeated calls reuse the prepared selection
    expect(selected.prepare).to eq(src)
  end

  it "rebases the header's file references onto the serialized copy's directory" do
    main = write("doc/main.adoc", <<~ADOC)
      = Demo
      :imagesdir: ./images

      include::../shared/b.adoc[]
    ADOC
    write("shared/b.adoc", "== Section B\n\nimage::shot.png[Shot]\n")
    write("doc/images/shot.png", "PNG")
    document = resolved_document(main)
    child = child_model(id: "doc", path: main, document: document)

    src = selection(child: child, base_dir: File.join(dir, "doc")).prepare
    serialized = File.read(src)
    expect(serialized).to include(":imagesdir: #{File.join(dir, 'doc', 'images')}")
  end

  it "fails the fidelity gate when the serialization does not round-trip the model" do
    main = write("doc/main.adoc", "= Demo\n\ninclude::../shared/b.adoc[]\n")
    write("shared/b.adoc", "== Section B\n\nBody B.\n")
    # a real document model whose section title carries a line break: the
    # AsciiDoc serialization cannot round-trip it (the title comes back
    # changed), so the parse -> serialize -> parse gate reports a loss
    document = Ceradoc::CoreModel::DocumentElement.new(
      title: "Demo", attributes: nil,
      children: [
        Ceradoc::CoreModel::SectionElement.new(
          id: "a", title: "Line\n== Injected", level: 1, children: [],
          attributes: nil,
        ),
      ],
    )
    child = child_model(id: "doc", path: main, document: document)

    selected = selection(child: child, base_dir: File.join(dir, "doc"))
    report = selected.fidelity_report
    expect(report).not_to be_lossless
    expect(report.losses.reject(&:added?)).not_to be_empty

    expect { selected.prepare }.to raise_error(
      NextGraph::GraphActionError,
      /the serialized source of doc failed the fidelity gate .*SectionElement/,
    )
    # the serialized copy is never written when the gate fails
    expect(File.exist?(File.join(step_dir, "doc/main.adoc"))).to be(false)
  end

  it "never serializes an in-tree include even when the model serialization would be lossy" do
    main = write("doc/main.adoc", "= Demo\n\ninclude::parts/a.adoc[]\n")
    write("doc/parts/a.adoc", "== Section A\n\nBody.\n")
    document = Ceradoc::CoreModel::DocumentElement.new(
      title: "Demo", attributes: nil,
      children: [
        Ceradoc::CoreModel::SectionElement.new(
          id: "a", title: "Line\n== Injected", level: 1, children: [],
          attributes: nil,
        ),
      ],
    )
    child = child_model(id: "doc", path: main, document: document)

    selected = selection(child: child, base_dir: File.join(dir, "doc"))
    expect(selected.fidelity_report).not_to be_lossless
    expect(selected.prepare).to eq(main)
    expect(selected.serialized?).to be(false)
    expect(File.exist?(step_dir)).to be(false)
  end

  it "compiles the original source when the path is not a ceradoc document model" do
    main = write("doc/main.adoc", "= Demo\n\ninclude::../shared/b.adoc[]\n")
    child = NextGraph::GraphModel.new(
      id: "doc", kind: "ceradoc:document@1", content: "not a document model",
      path: main,
    )
    selected = selection(child: child, base_dir: File.join(dir, "doc"))
    expect(selected.serialized?).to be(false)
    expect(selected.prepare).to eq(main)
  end
end

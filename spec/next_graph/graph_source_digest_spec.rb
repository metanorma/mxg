# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::GraphSourceDigest do
  let(:dir) { Dir.mktmpdir("mxg-digest") }
  after { FileUtils.remove_entry(dir) }

  def write(relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  it "hashes an AsciiDoc source together with its nested include tree" do
    document = write("doc.adoc", "= Doc\ninclude::sections/a.adoc[]\n")
    section = write("sections/a.adoc", "== A\ninclude::b.adoc[]\n")
    nested = write("sections/b.adoc", "nested text\n")

    before = described_class.path_digest(document)
    expect(described_class.path_digest(document)).to eq(before)

    File.write(nested, "nested text changed\n")
    after = described_class.path_digest(document)
    expect(after).not_to eq(before)

    File.write(section, "== A changed\ninclude::b.adoc[]\n")
    expect(described_class.path_digest(document)).not_to eq(after)
  end

  it "expands glob includes in sorted order and tracks added matches" do
    document = write("doc.adoc", "include::sections/*.adoc[]\n")
    write("sections/01.adoc", "one\n")
    before = described_class.path_digest(document)

    write("sections/02.adoc", "two\n")
    after = described_class.path_digest(document)
    expect(after).not_to eq(before)

    File.write(File.join(dir, "sections/02.adoc"), "two changed\n")
    expect(described_class.path_digest(document)).not_to eq(after)
  end

  it "changes when an include target is missing or appears" do
    document = write("doc.adoc", "include::sections/a.adoc[]\n")
    before = described_class.path_digest(document)
    write("sections/a.adoc", "== A\n")
    expect(described_class.path_digest(document)).not_to eq(before)
  end

  it "records attribute-parameterised includes without resolving them" do
    write("sections/a.adoc", "== A\n")
    document = write("doc.adoc", "include::{dir}/a.adoc[]\n")
    before = described_class.path_digest(document)
    File.write(File.join(dir, "sections/a.adoc"), "== A changed\n")
    expect(described_class.path_digest(document)).to eq(before)

    File.write(document, "include::{other}/a.adoc[]\n")
    expect(described_class.path_digest(document)).not_to eq(before)
  end

  it "hashes directories by their sorted content manifest" do
    write("source/a.yaml", "a: 1\n")
    before = described_class.digest(File.join(dir, "source"))
    write("source/b.yaml", "b: 2\n")
    expect(described_class.digest(File.join(dir, "source"))).not_to eq(before)
  end

  it "reports a stable missing marker for an absent path" do
    expect(described_class.digest(File.join(dir, "missing.adoc"))).to eq("missing")
    expect(described_class.digest(nil)).to eq("missing")
  end
end

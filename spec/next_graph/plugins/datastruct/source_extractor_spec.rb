# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe NextGraph::Plugins::Datastruct::SourceExtractor do
  let(:fixtures) { File.expand_path("fixtures", __dir__) }

  def document(base_dir: fixtures, docfile: nil)
    NextGraph::Plugins::Datastruct::Document.new(
      base_dir: base_dir, docfile: docfile,
    )
  end

  def extract(document, lines)
    described_class.extract(document, lines)
  end

  it "extracts every anchor and its delimited source block" do
    document = document(base_dir: Dir.pwd)
    input_lines = <<~INPUT.split("\n")
      some text before anchor

      [[foo]]
      ----
      - Lorem
      - Ipsum
      ----

      some more text

      [[bar]]
      ---
      { "a": "some text" }
      ---

      some text after anchor
    INPUT

    extract(document, input_lines)

    expect(document.attributes["source_blocks"]).to eq(
      "foo" => "- Lorem\n- Ipsum",
      "bar" => '{ "a": "some text" }',
    )
  end

  it "extracts anchors from an included file" do
    Dir.mktmpdir do |dir|
      include_path = File.join(dir, "file.adoc")
      File.write(include_path, <<~CONTENT)
        [#abc]
        --
        abc anchor data
        --

        [source,id="def"]
        ---
        def anchor data
        ---
      CONTENT
      document = document(base_dir: dir)

      extract(document, ["include::file.adoc[]"])

      expect(document.attributes["source_blocks"]).to eq(
        "abc" => "abc anchor data",
        "def" => "def anchor data",
      )
    end
  end

  it "extracts anchors from the fixtures include" do
    document = document(docfile: File.join(fixtures, "document.adoc"))

    extract(document, ["include::file1.adoc[]"])

    expect(document.attributes["source_blocks"]).to eq(
      "abc" => "- lorem\n- ipsum\n- dolor",
    )
  end

  ANCHOR_FORMS = {
    "[[anchor_name]]" => "anchor_name",
    "[#anchor_name]" => "anchor_name",
    "[source#anchor_name,ruby]" => "anchor_name",
    "[id=anchor_name]" => "anchor_name",
    "[source,id='anchor_name']" => "anchor_name",
    '[source,id="anchor_name"]' => "anchor_name",
  }.freeze

  ANCHOR_FORMS.each do |anchor_line, expected_id|
    it "extracts the anchor id from #{anchor_line}" do
      document = document(base_dir: Dir.pwd)

      extract(document, [anchor_line, "----", "data", "----"])

      expect(document.attributes["source_blocks"])
        .to have_key(expected_id)
    end
  end

  it "closes a section only on the matching delimiter" do
    document = document(base_dir: Dir.pwd)
    input_lines = <<~SECTION.split("\n")
      [[section1]]
      ----
      content inside the section
      will not end at
      ---
      so this will be inside the section
      ----
      some text
      after section
    SECTION

    extract(document, input_lines)

    expect(document.attributes["source_blocks"]["section1"]).to eq(
      "content inside the section\nwill not end at\n---\n" \
      "so this will be inside the section",
    )
  end
end

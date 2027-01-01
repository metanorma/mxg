# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::MetanormaDocumentPreprocessor do
  let(:origin) { "/origin/document" }
  let(:out) { "/out/step" }

  it "rebases the imagesdir and express index from the document attributes" do
    text = <<~ADOC
      = Title
      :imagesdir: images
      :lutaml-express-index: schemas; ../../schemas.yml;

      Body
    ADOC
    attributes = {
      "imagesdir" => "images",
      "lutaml-express-index" => "schemas; ../../schemas.yml;",
    }
    rebased = described_class.rebase_file_references(
      text, origin, out, attributes: attributes
    )
    expect(rebased).to include(
      ":imagesdir: #{File.expand_path('images', origin)}"
    )
    expect(rebased).to include(
      ":lutaml-express-index: schemas; " \
      "#{File.expand_path('../../schemas.yml', origin)};"
    )
  end

  it "rebases from the header lines when no document attributes are supplied" do
    text = "= Title\n:imagesdir: images\n"
    rebased = described_class.rebase_file_references(text, origin, out)
    expect(rebased).to include(
      ":imagesdir: #{File.expand_path('images', origin)}"
    )
  end

  it "returns the text unchanged when the document stays in place" do
    text = "= Title\n:imagesdir: images\n"
    expect(described_class.rebase_file_references(text, origin, origin))
      .to eq(text)
    expect(described_class.rebase_file_references(text, origin, nil))
      .to eq(text)
  end

  it "keeps the blank line after an included file with no trailing newline" do
    Dir.mktmpdir do |dir|
      sections = File.join(dir, "sections")
      FileUtils.mkdir_p(sections)
      File.write(File.join(dir, "document.adoc"), <<~ADOC)
        = Title

        include::sections/norm.adoc[]

        include::sections/terms.adoc[]
      ADOC
      File.write(File.join(sections, "norm.adoc"),
                 "[bibliography]\n== Normative references\n\n* [[[a,A]]], _ref._")
      File.write(File.join(sections, "terms.adoc"),
                 "== Terms and definitions\n\nText.\n")

      out = File.join(dir, "out", "document.adoc")
      described_class.new(collection: Object.new).preprocess(
        File.join(dir, "document.adoc"), out_path: out, base_dir: dir,
      )

      expect(File.read(out)).to include(
        "* [[[a,A]]], _ref._\n\n== Terms and definitions",
      )
    end
  end
end

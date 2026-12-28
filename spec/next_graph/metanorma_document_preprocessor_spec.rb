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
end

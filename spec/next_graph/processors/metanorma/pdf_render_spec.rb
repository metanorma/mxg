# frozen_string_literal: true

require "spec_helper"
require "metanorma"

RSpec.describe NextGraph::MetanormaProcessor::PdfRender do
  describe ".stylesheets" do
    it "merges a flavor's pdf-stylesheet-override over the base flavor's stylesheet" do
      NextGraph::MetanormaFlavors.load_document_classes(["pdfa"])
      data = Metanorma::Registry.instance.find_processor(:pdfa).flavor_data
      override = File.join(data.directory, "pdfa.xsl")

      main, over = described_class.stylesheets(stylesheet: override, flavor: "pdfa")

      expect(over).to eq(override)
      expect(File.basename(main)).to eq("ribose.standard.xsl")
      expect(File.file?(main)).to be(true)
    end

    it "keeps a complete stylesheet as the main stylesheet with no override" do
      main, over = described_class.stylesheets(
        stylesheet: "/tmp/complete-stylesheet.xsl", flavor: "pdfa",
      )

      expect(main).to eq("/tmp/complete-stylesheet.xsl")
      expect(over).to be_nil
    end
  end
end

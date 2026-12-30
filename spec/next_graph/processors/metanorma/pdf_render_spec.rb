# frozen_string_literal: true

require "spec_helper"
require "metanorma"
require "metanorma/mirror/output/pipeline"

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

  describe ".presentation_fonts" do
    it "reads the document's own fonts from the presentation metadata model" do
      root = Metanorma::Mirror::Output::Pipeline::Steps::ParseXml.new
        .flavor_class("standoc").from_xml(<<~XML)
          <metanorma xmlns="https://www.metanorma.org/ns/standoc" type="presentation" version="3.6.17" schema-version="v2.3.0" flavor="standoc">
            <metanorma-extension>
              <presentation-metadata>
                <fonts>Noto Sans</fonts>
                <fonts>Noto Sans Mono</fonts>
              </presentation-metadata>
            </metanorma-extension>
          </metanorma>
        XML

      expect(described_class.presentation_fonts(root))
        .to eq(["Noto Sans", "Noto Sans Mono"])
    end
  end
end

# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::SchemaTemplate do
  describe "Plain" do
    let(:template) { described_class::Plain.new("action_schema") }

    it "returns xml,html extensions" do
      expect(template.extensions).to eq("xml,html")
    end

    it "renders the schema id, document class and output extensions" do
      rendered = template.render(listing: "SCHEMA action_schema;\nEND_SCHEMA;")
      aggregate_failures do
        expect(rendered).to start_with("= action_schema\n")
        expect(rendered).to include(":bare: true")
        expect(rendered).to include(":mn-document-class: iso")
        expect(rendered).to include(":mn-output-extensions: xml,html")
      end
    end

    it "anchors the section and emits the anchor block on the header line" do
      rendered = template.render(
        listing: "SCHEMA action_schema;\nEND_SCHEMA;",
        anchors: %w[action_schema.entities action_schema.action_type
                    action_type.name action_schema.action],
      )
      aggregate_failures do
        expect(rendered).to include("[[action_schema]]\n[%unnumbered,type=express]")
        expect(rendered).to include(
          "== action_schema [[action_schema_funds]]" \
          "[[action_schema.entities]][[action_schema.action_type]]" \
          "[[action_type.name]][[action_schema.action]]",
        )
      end
    end

    it "renders tagged remarks before the listing" do
      rendered = template.render(
        listing: "SCHEMA action_schema;\nEND_SCHEMA;",
        remarks: ["This schema demonstrates the remark contract.", ""],
      )
      expect(rendered).to include(
        "This schema demonstrates the remark contract.\n\n[source%unnumbered,subs=\"+macros\"]",
      )
    end

    it "renders the listing inside a source block ending with END_SCHEMA" do
      rendered = template.render(listing: "SCHEMA action_schema;\nEND_SCHEMA;")
      aggregate_failures do
        expect(rendered).to include("[source%unnumbered,subs=\"+macros\"]\n----")
        expect(rendered).to include("SCHEMA action_schema;\nEND_SCHEMA;\n----")
      end
    end

    it "lengthens the listing fence so a dash run cannot close it early" do
      rendered = template.render(listing: "SCHEMA action_schema;\n----\nEND_SCHEMA;")
      aggregate_failures do
        expect(rendered).to include("[source%unnumbered,subs=\"+macros\"]\n-----\n")
        expect(rendered).to end_with("END_SCHEMA;\n-----\n")
      end
    end
  end

  describe "Document" do
    let(:template) { described_class::Document.new("action_schema") }

    it "returns xml-only extensions" do
      expect(template.extensions).to eq("xml")
    end

    it "declares only xml as the output extension" do
      rendered = template.render(listing: "SCHEMA action_schema;\nEND_SCHEMA;")
      aggregate_failures do
        expect(rendered).to include(":mn-output-extensions: xml\n")
        expect(rendered).not_to include("xml,html")
      end
    end
  end

  describe "Plain vs Document" do
    it "differs only in output extensions" do
      listing = "SCHEMA action_schema;\nEND_SCHEMA;"
      plain = described_class::Plain.new("action_schema")
      document = described_class::Document.new("action_schema")

      aggregate_failures do
        expect(plain.extensions).to eq("xml,html")
        expect(document.extensions).to eq("xml")
        expect(plain.render(listing: listing, anchors: ["action_schema.a"]))
          .to eq(document.render(listing: listing, anchors: ["action_schema.a"])
            .sub(":mn-output-extensions: xml\n",
                 ":mn-output-extensions: xml,html\n"))
      end
    end
  end

  describe ".for" do
    it "resolves the built-in template classes by name or extensions" do
      expect(described_class.for("plain")).to eq(described_class::Plain)
      expect(described_class.for("document")).to eq(described_class::Document)
      expect(described_class.for("xml,html")).to eq(described_class::Plain)
      expect(described_class.for("xml")).to eq(described_class::Document)
    end

    it "raises on an unknown template" do
      expect { described_class.for("fancy") }
        .to raise_error(NextGraph::GraphConfigError,
                        /unknown schema template "fancy"/)
    end
  end

  describe "#fence_for" do
    it "uses at least four dashes" do
      template = described_class::Plain.new("s")
      expect(template.fence_for("SCHEMA s;\nEND_SCHEMA;")).to eq("----")
    end

    it "is one longer than the longest line-start dash run" do
      template = described_class::Plain.new("s")
      expect(template.fence_for("SCHEMA s;\n------\n--\nEND_SCHEMA;"))
        .to eq("-------")
    end
  end
end

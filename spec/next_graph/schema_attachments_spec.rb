# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::SchemaAttachments do
  it "collects schema document and plain schema attachments per set" do
    Dir.mktmpdir("mxg-schema-attachments") do |dir|
      doc_path = File.join(dir, "doc_product_structure_schema.html")
      exp_path = File.join(dir, "product_structure_schema.exp")
      File.write(doc_path, "<html>schema doc</html>")
      File.write(exp_path, "SCHEMA product_structure_schema;")

      html_child = NextGraph::GraphModel.new(
        id: "schema-sets/iso-10303-44/schema-docs-html/product_structure_schema",
        kind: "file:metanorma+html", path: doc_path,
        attributes: NextGraph::GraphRecord.new([
          ["schema_id", "product_structure_schema"],
          ["relative_path", "product_structure_schema/doc_product_structure_schema.html"],
          ["source_id", "schema-sets/iso-10303-44/schema-docs-html/product_structure_schema"],
        ]),
      )
      plain_child = NextGraph::GraphModel.new(
        id: "plain-schemas/product_structure_schema",
        kind: "file:exp", path: exp_path,
        attributes: NextGraph::GraphRecord.new([
          ["schema_id", "product_structure_schema"],
          ["relative_path", "resources/product_structure_schema/product_structure_schema.exp"],
        ]),
      )
      html_set = NextGraph::GraphModel.new(
        id: "schema-sets/iso-10303-44/schema-docs-html",
        kind: "metanorma:html-set@1", children: [html_child],
      )
      plain_set = NextGraph::GraphModel.new(
        id: "schema-sets/iso-10303-44/plain-schemas",
        kind: "express:plain-schema-set@1", root: dir,
        children: [plain_child],
      )

      attachments = described_class.new([html_set, plain_set])
      group = attachments.groups["iso-10303-44"]
      expect(group[:docs].first[:schema_id]).to eq("product_structure_schema")
      expect(group[:plain].first[:schema_id]).to eq("product_structure_schema")
      expect(attachments.schema_ids(group)).to eq(["product_structure_schema"])

      files = attachments.site_files
      expect(files.keys.sort).to eq([
        "plain_schemas/resources/product_structure_schema/product_structure_schema.exp",
        "schema_docs/product_structure_schema/doc_product_structure_schema.html",
      ])
      expect(files[
        "schema_docs/product_structure_schema/doc_product_structure_schema.html"
      ]).to eq("<html>schema doc</html>")
      expect(files[
        "plain_schemas/resources/product_structure_schema/product_structure_schema.exp"
      ]).to eq("SCHEMA product_structure_schema;")
    end
  end
end

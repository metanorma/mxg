# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::ProcessorMethodArgument do
  subject(:nav) do
    described_class.new(
      name: "nav", type: "object",
      properties: {
        "groups" => described_class.new(
          name: "groups", type: "object", collection: true,
          properties: {
            "name" => described_class.new(name: "name", type: "string"),
            "priority" => described_class.new(name: "priority", type: "integer"),
            "documents" => described_class.new(
              name: "documents", type: "string", collection: true
            ),
            "where" => described_class.new(name: "where", type: "object"),
            "order" => described_class.new(name: "order", type: "object"),
          }
        )
      }
    )
  end

  it "accepts a structured object matching the declared properties" do
    value = NextGraph::GraphRecord.from(
      "groups" => [
        { "name" => "Specifications", "priority" => 20,
          "where" => { "doctype" => "specification" },
          "order" => { "by" => "docnumber" } },
        { "name" => "PDF Reference", "priority" => 10,
          "documents" => ["pdf-reference/pdf-reference"] },
      ]
    )
    expect(nav.accepts?(value)).to be(true)
    expect(nav.validate(value)).to eq([])
  end

  it "rejects an unknown nested property" do
    value = NextGraph::GraphRecord.from(
      "groups" => [{ "name" => "Specs", "priority" => 1, "bogus" => true }]
    )
    errors = nav.validate(value)
    expect(errors).to include(/nav\.groups\[0\]: unknown property "bogus"/)
  end

  it "rejects a malformed collection item type" do
    value = NextGraph::GraphRecord.from(
      "groups" => [{ "name" => "Specs", "priority" => "high" }]
    )
    errors = nav.validate(value)
    expect(errors).to include(/nav\.groups\[0\]\.priority: expected integer/)
  end

  it "rejects a malformed collection property" do
    value = NextGraph::GraphRecord.from(
      "groups" => [{ "name" => "Specs", "priority" => 1,
                     "documents" => "not-a-list" }]
    )
    errors = nav.validate(value)
    expect(errors).to include(
      /nav\.groups\[0\]\.documents: expected a collection/
    )
  end
end

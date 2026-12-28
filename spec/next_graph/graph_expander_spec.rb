# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::GraphExpander do
  def graph_input(id, kind)
    NextGraph::GraphInput.new(id: id, kind: kind)
  end

  def port_declaration(kind)
    { "kind" => kind }
  end

  def config_model(id, kind)
    NextGraph::Config::Model.new(id: id, kind: kind)
  end

  def config_process(id:, processor:, method:, input:, output:)
    NextGraph::Config::Process.new(
      id: id, processor: processor, processor_method: method,
      input: input, output: output
    )
  end

  let(:component) do
    NextGraph::Config::Component.new(
      id: "part",
      inputs: {
        "bibdata" => port_declaration("relaton:bibdata@1"),
        "documents" => port_declaration(["file:metanorma+adoc"]),
      },
      outputs: {
        "bibdata" => "$in.bibdata",
        "documents" => "parsed-documents",
        "html" => "part-html",
      },
      models: [
        config_model("parsed-documents", "metanorma:document-set@1"),
        config_model("part-html", "metanorma:html-set@1"),
      ],
      processes: [
        config_process(
          id: "parse-documents", processor: "ceradoc",
          method: "parse-documents",
          input: { "sources" => "$in.documents" },
          output: "parsed-documents"
        ),
        config_process(
          id: "compile-documents", processor: "metanorma",
          method: "compile-documents",
          input: { "documents" => "parsed-documents" },
          output: "part-html"
        ),
      ],
    )
  end

  let(:inputs) do
    [
      graph_input("part-a/bibdata", "relaton:bibdata@1"),
      graph_input("part-a/a-100", "file:metanorma+adoc"),
      graph_input("part-a/a-200", "file:metanorma+adoc"),
      graph_input("part-b/bibdata", "relaton:bibdata@1"),
      graph_input("part-b/b-100", "file:metanorma+adoc"),
    ]
  end

  let(:expansion) do
    NextGraph::Config::Expansion.new(
      id: "parts", component: "part", members: %w[part-a part-b]
    )
  end

  subject(:expander) do
    described_class.new(components: [component], expansions: [expansion],
                        inputs: inputs)
  end

  it "expands one instance per member and qualifies the local targets" do
    result = expander.expand
    expect(result.models.map(&:id)).to eq(
      %w[parts/part-a/parsed-documents parts/part-a/part-html
         parts/part-b/parsed-documents parts/part-b/part-html]
    )
    expect(result.models.map(&:kind)).to eq(
      %w[metanorma:document-set@1 metanorma:html-set@1
         metanorma:document-set@1 metanorma:html-set@1]
    )
    expect(result.processes.map(&:id)).to eq(
      %w[parts/part-a/parse-documents parts/part-a/compile-documents
         parts/part-b/parse-documents parts/part-b/compile-documents]
    )
    compile = result.processes.find do |process|
      process.id == "parts/part-a/compile-documents"
    end
    expect(compile.input["documents"]).to eq("parts/part-a/parsed-documents")
  end

  it "binds an unbound port to the member child of the same name" do
    result = expander.expand
    expect(result.output("parts", "bibdata")).to eq(
      %w[part-a/bibdata part-b/bibdata]
    )
  end

  it "binds an unbound port to the member's sources of the port kind" do
    result = expander.expand
    parse = result.processes.find do |process|
      process.id == "parts/part-a/parse-documents"
    end
    expect(parse.input["sources"]).to eq(%w[part-a/a-100 part-a/a-200])
    expect(result.output("parts", "documents")).to eq(
      %w[parts/part-a/parsed-documents parts/part-b/parsed-documents]
    )
  end

  it "resolves $expansion tokens against the expansion outputs" do
    result = expander.expand
    expect(expander.resolve_value("$expansion.parts.html", result)).to eq(
      %w[parts/part-a/part-html parts/part-b/part-html]
    )
  end

  it "resolves $expansion tokens in a later expansion's bind" do
    combined = NextGraph::Config::Expansion.new(
      id: "combined", component: "part", members: ["part-c"],
      bind: { "documents" => "$expansion.parts.html" }
    )
    result = described_class.new(
      components: [component], expansions: [expansion, combined],
      inputs: inputs
    ).expand
    parse = result.processes.find do |process|
      process.id == "combined/part-c/parse-documents"
    end
    expect(parse.input["sources"]).to eq(
      %w[parts/part-a/part-html parts/part-b/part-html]
    )
  end
end

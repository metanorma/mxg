# frozen_string_literal: true

require "open3"
require "rbconfig"
require "spec_helper"

# The content-extensible M4 extensions (interop projections, adhoc LML node
# families and the M4 derive transforms) register their output models,
# artifact kinds and transforms when the library loads, so projection
# definitions can declare interop/adhoc emit kinds and the M4 derive
# transforms without an explicit require or setup.
RSpec.describe "M4 extension registration" do
  it "registers the M4 derive transforms on load" do
    expect(NextGraph::Projection::Transforms.names).to include(
      "fold-amendment-state", "locale-variant-routing", "evaluate-formulas",
      "interop-map"
    )
  end

  it "registers the interop and adhoc output models and artifact kinds" do
    expect(NextGraph::OutputModels.lookup("InteropModel")).not_to be_nil
    expect(NextGraph::OutputModels.lookup("AdhocLmlModel")).not_to be_nil
    %w[interop-jsonld interop-turtle interop-ntriples
       adhoc-json adhoc-yaml adhoc-xml].each do |kind|
      expect(NextGraph::ArtifactKinds.lookup(kind)).not_to be_nil,
        "artifact kind #{kind} is not registered"
    end
  end

  it "keeps the extension artifact kinds across an artifact registry reset" do
    NextGraph::ArtifactKinds.reset!
    expect(NextGraph::ArtifactKinds.names).to include(
      "interop-jsonld", "interop-turtle", "interop-ntriples",
      "adhoc-json", "adhoc-yaml", "adhoc-xml"
    )
    expect(NextGraph::ArtifactKinds.lookup("interop-jsonld").output_model)
      .to eq("InteropModel")
    expect(NextGraph::ArtifactKinds.lookup("adhoc-json").output_model)
      .to eq("AdhocLmlModel")
  end

  it "registers the extensions in a fresh process without an explicit require" do
    script = <<~RUBY
      require "next_graph"
      puts NextGraph::Projection::Transforms.names.include?("interop-map")
      puts NextGraph::Projection::Transforms.names.include?("fold-amendment-state")
      puts NextGraph::Projection::Transforms.names.include?("locale-variant-routing")
      puts NextGraph::Projection::Transforms.names.include?("evaluate-formulas")
      puts NextGraph::ArtifactKinds.lookup("interop-jsonld") ? "yes" : "no"
      puts NextGraph::ArtifactKinds.lookup("adhoc-json") ? "yes" : "no"
    RUBY
    stdout, stderr, status = Open3.capture3(
      RbConfig.ruby, "-I", File.join(NextGraph::ROOT, "lib"), "-e", script,
    )
    expect(status.success?).to be(true), stderr
    expect(stdout.lines.map(&:strip)).to eq(%w[true true true true yes yes])
  end

  it "validates and evaluates projections using the extension artifact kinds" do
    definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
      schema_version: "1"
      name: extension-probe
      select:
        kind: section
      emit:
        - {kind: interop-jsonld, destination: out, path_template: "{slug}.jsonld"}
        - {kind: adhoc-json, destination: out, path_template: "{slug}.json"}
    YAML
    nodes = [
      NextGraph::GraphObject.new(
        id: "s1", kind: "section",
        attributes: NextGraph::GraphRecord.from(
          "title" => "Section", "canonical" => "urn:x#s1",
          "anchor" => "s1", "content_hash" => "h",
        ),
      ),
    ]
    result = NextGraph::Projection::Evaluator.new(
      definition: definition, nodes: nodes,
    ).evaluate
    expect(result).to be_valid
    expect(result.output_model.emissions.map(&:kind))
      .to eq(%w[interop-jsonld adhoc-json])
  end
end

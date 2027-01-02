# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::SchemaChangeClassification do
  describe ".classify" do
    {
      "added" => "additive",
      "removed" => "breaking",
      "modified" => "breaking",
      "mapping" => "editorial",
    }.each do |action, expected|
      it "classifies #{action.inspect} as #{expected.inspect}" do
        expect(described_class.classify(action: action)).to eq(expected)
      end
    end

    it "accepts symbol actions" do
      expect(described_class.classify(action: :added)).to eq("additive")
    end

    it "raises on an unknown action" do
      expect { described_class.classify(action: "renamed") }
        .to raise_error(NextGraph::GraphConfigError,
                        /unknown change action "renamed"/)
    end
  end

  it "lists the taxonomy values" do
    expect(described_class::ALL).to eq(
      %w[additive compatible breaking editorial],
    )
  end
end

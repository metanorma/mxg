# frozen_string_literal: true

require "spec_helper"
require "metanorma"

RSpec.describe NextGraph::RactorCompat do
  it "prepares the model-front-end caches without changing main-Ractor behavior" do
    expect(described_class.prepare_metanorma!).to be(true)
    expect(Metanorma::Document::Builder::Labels.default)
      .to be_a(Metanorma::Document::Builder::Labels)
    expect(Metanorma::Document::ClauseTypes.default)
      .to be_a(Metanorma::Document::ClauseTypes)
  end

  it "gives worker Ractors per-Ractor Labels and ClauseTypes caches" do
    skip "Ractors are unavailable on this runtime" unless NextGraph::RactorPool.available?

    described_class.prepare_metanorma!
    worker = Ractor.new do
      [
        Metanorma::Document::Builder::Labels.default.class.name,
        Metanorma::Document::ClauseTypes.default.class.name,
      ]
    end
    expect(worker.value).to eq(
      %w[Metanorma::Document::Builder::Labels Metanorma::Document::ClauseTypes],
    )
  end
end

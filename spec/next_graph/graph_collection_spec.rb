# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::GraphCollection do
  Item = Struct.new(:id, :value)

  it "indexes items by key while preserving insertion order" do
    collection = described_class.new(key: :id)
    first = Item.new("a", 1)
    second = Item.new("b", 2)
    collection << first
    collection << second

    expect(collection["a"]).to equal(first)
    expect(collection["b"]).to equal(second)
    expect(collection.key?("a")).to be(true)
    expect(collection.key?("missing")).to be(false)
    expect(collection.keys).to eq(%w[a b])
    expect(collection.values).to eq([first, second])
  end

  it "refreshes the lookup index when items are appended" do
    collection = described_class.new(key: :id)
    first = Item.new("a", 1)
    collection << first
    expect(collection["a"]).to equal(first)

    second = Item.new("b", 2)
    collection << second
    expect(collection["b"]).to equal(second)
  end

  it "keeps the first item for a duplicated key, matching linear lookup" do
    collection = described_class.new(key: :id)
    first = Item.new("a", 1)
    second = Item.new("a", 2)
    collection << first
    collection << second

    expect(collection["a"]).to equal(first)
    expect(collection.size).to eq(2)
  end
end

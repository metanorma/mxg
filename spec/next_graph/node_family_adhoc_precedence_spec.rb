# frozen_string_literal: true

require "spec_helper"

# NodeFamilies.for_kind resolves a kind reference by namespace. When a
# content-defined (adhoc, #45) family shares a namespace with a built-in
# family — the built-in `custom` family carries the `acme` and `iho`
# namespaces — the adhoc family wins; everything else keeps the first
# matching family.
RSpec.describe "NodeFamilies.for_kind adhoc precedence" do
  around do |example|
    saved_families = NextGraph::NodeFamilies.registered_families.dup
    saved_adapters = NextGraph::NodeAdapters.registry.dup
    begin
      example.run
    ensure
      NextGraph::NodeFamilies.registered_families.replace(saved_families)
      NextGraph::NodeAdapters.registry.replace(saved_adapters)
    end
  end

  it "returns the built-in custom family for an acme kind before any adhoc registration" do
    family = NextGraph::NodeFamilies.for_kind("acme:record@1")

    expect(family).not_to be_nil
    expect(family.name).to eq("custom")
    expect(family.category).to eq("custom")
    expect(family.namespaces).to include("acme")
  end

  it "prefers a matching adhoc family over the built-in family sharing its namespace" do
    adhoc = NextGraph::NodeFamily.new(
      name: "adhoc:acme",
      namespaces: ["acme"],
      description: "content-defined acme schema",
      category: "adhoc",
    )
    NextGraph::NodeFamilies.register(adhoc)

    resolved = NextGraph::NodeFamilies.for_kind("acme:record@1")
    expect(resolved).to be(adhoc)
    expect(resolved.name).to eq("adhoc:acme")
    expect(resolved.category).to eq("adhoc")

    # sibling namespaces of the built-in family are untouched
    sibling = NextGraph::NodeFamilies.for_kind("iho:record@1")
    expect(sibling.name).to eq("custom")

    # an unknown namespace stays unresolved
    expect(NextGraph::NodeFamilies.for_kind("unknown:thing@1")).to be_nil
    expect(NextGraph::NodeFamilies.family_for_kind?("unknown:thing@1"))
      .to be(false)
  end

  it "returns the first matching family when no adhoc family shares the namespace" do
    other = NextGraph::NodeFamily.new(
      name: "second-acme",
      namespaces: ["acme"],
      description: "a second non-adhoc family on the same namespace",
      category: "custom",
    )
    NextGraph::NodeFamilies.register(other)

    resolved = NextGraph::NodeFamilies.for_kind("acme:record@1")
    expect(resolved.name).to eq("custom")
    expect(resolved).not_to be(other)
  end
end

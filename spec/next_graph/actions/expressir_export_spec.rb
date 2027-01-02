# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe NextGraph::ExpressirExport do
  around do |example|
    Dir.mktmpdir("mxg-expressir-export") do |dir|
      @dir = dir
      example.run
    end
  end

  def manifest_path
    File.expand_path("../fixtures/schema_profiles/schemas.yaml", __dir__)
  end

  def config_path
    @config_path ||= begin
      path = File.join(@dir, "input.yml")
      File.write(path, <<~YAML)
        schema_version: "1"
        id: export-spec
        data_sources: []
      YAML
      path
    end
  end

  def processor
    @processor ||= NextGraph::GraphConfigLoader.new([config_path])
      .processors["expressir"]
  end

  def call_method(name, inputs:, args: {}, output:)
    method = processor.method(name)
    process = NextGraph::GraphProcess.new(
      id: "step", processor: processor, method: method,
      input: NextGraph::GraphRecord.from(
        inputs.keys.to_h { |port| [port.to_s, port.to_s] },
      ),
      args: method.resolve_args(NextGraph::GraphRecord.from(args)),
      output: output,
    )
    ports = NextGraph::GraphPortValues.new(
      inputs.map { |port, model| [port.to_s, model] },
    )
    workspace = NextGraph::GraphWorkspace.new(
      sample: @dir, source_root: @dir, out_root: @dir,
    )
    method.action.new(process, ports, workspace).call
  end

  def export(profile:)
    manifest = NextGraph::GraphModel.new(
      id: "manifest", kind: "express:schema-manifest@1", path: manifest_path,
    )
    collection = call_method("collection", inputs: { manifest: manifest },
                                            output: "collection")
    call_method("export", inputs: { collection: collection },
                          args: { "profile" => profile },
                          output: "plain-schemas")
  end

  def relative_paths(model)
    model.children.to_h { |child| [child.attributes["schema_id"], child.attributes["relative_path"]] }
  end

  it "lays out the export by the ISO 10303 category directories by default" do
    model = export(profile: "iso10303")

    expect(model.attributes["profile"]).to eq("iso10303")
    expect(relative_paths(model)).to eq(
      "topology_schema" => "resources/topology_schema/topology_schema.exp",
      "activity_arm" => "modules/activity/arm.exp",
      "ap_gizmo_mim" => "applications/ap_gizmo/ap_gizmo_mim.exp",
      "core_schema" => "core_model/core_model/core_schema.exp",
      "foo_bom" => "business_object_models/business/foo_bom.exp",
      "custom_schema" => "standalone/custom.exp",
    )
    model.children.each do |child|
      expect(File.file?(child.path)).to be(true)
    end
  end

  it "classifies and names each schema through the profile" do
    model = export(profile: :iso10303)

    by_id = model.children.to_h { |child| [child.attributes["schema_id"], child] }
    expect(by_id["topology_schema"].attributes["category"]).to eq("resources")
    expect(by_id["topology_schema"].attributes["display_name"]).to eq("Topology")
    expect(by_id["activity_arm"].attributes["category"]).to eq("modules")
    expect(by_id["activity_arm"].attributes["display_name"]).to eq("Activity (ARM)")
    expect(by_id["ap_gizmo_mim"].attributes["category"]).to eq("application_protocols")
    expect(by_id["ap_gizmo_mim"].attributes["display_name"]).to eq("AP Gizmo (MIM)")
    expect(by_id["foo_bom"].attributes["category"]).to eq("business_object_models")
    expect(by_id["foo_bom"].attributes["display_name"]).to eq("Foo (BOM)")
  end

  it "keeps standalone schemas at the export root under the generic profile" do
    model = export(profile: "generic")

    expect(model.attributes["profile"]).to eq("generic")
    expect(relative_paths(model)).to eq(
      "topology_schema" => "topology_schema/topology_schema.exp",
      "activity_arm" => "activity/arm.exp",
      "ap_gizmo_mim" => "ap_gizmo/ap_gizmo_mim.exp",
      "core_schema" => "core_model/core_schema.exp",
      "foo_bom" => "business/foo_bom.exp",
      "custom_schema" => "standalone/custom.exp",
    )
    by_id = model.children.to_h { |child| [child.attributes["schema_id"], child] }
    expect(by_id["topology_schema"].attributes["category"]).to eq("other")
    expect(by_id["topology_schema"].attributes["display_name"]).to eq("Topology Schema")
    expect(by_id["activity_arm"].attributes["display_name"]).to eq("Activity Arm")
  end

  it "keeps standalone schemas at the export root under the ifc profile" do
    model = export(profile: "ifc")

    expect(model.attributes["profile"]).to eq("ifc")
    expect(relative_paths(model)).to eq(
      "topology_schema" => "topology_schema/topology_schema.exp",
      "activity_arm" => "activity/arm.exp",
      "ap_gizmo_mim" => "ap_gizmo/ap_gizmo_mim.exp",
      "core_schema" => "core_model/core_schema.exp",
      "foo_bom" => "business/foo_bom.exp",
      "custom_schema" => "standalone/custom.exp",
    )
  end
end

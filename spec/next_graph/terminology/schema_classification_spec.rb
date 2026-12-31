# frozen_string_literal: true

require "spec_helper"

RSpec.describe "terminology classification and URN helpers" do
  describe NextGraph::Terminology::TermClassification do
    it "maps a schema type to its domain label and entity term" do
      resource = described_class.for_schema(
        id: "widget_schema",
        path: "schemas/resources/widget/widget_schema.exp",
      )
      expect(resource.domain_for("widget_schema"))
        .to eq("resource: widget_schema")
      expect(resource.entity_term).to eq("express-language.entity_data_type")

      arm = described_class.for_schema(
        id: "Activity_arm", path: "schemas/modules/activity/arm.exp",
      )
      expect(arm.domain_for("Activity_arm"))
        .to eq("application module: Activity_arm")
      expect(arm.entity_term).to eq("general.application_object")
      expect(arm.entity_display).to eq("application object")
    end

    it "accepts a schema profile instance from the shared profile registry" do
      profile = NextGraph::SchemaProfile.fetch("iso10303")
      classification = described_class.for_schema(
        id: "ap_gizmo_arm", path: "schemas/applications/ap_gizmo/arm.exp",
        profile: profile,
      )
      expect(classification.domain_label).to eq("application protocol")
      expect(classification.entity_term).to eq("express-language.entity_data_type")
    end
  end

  describe NextGraph::Terminology::Urn do
    it "strips a trailing wildcard and composes leaf URNs" do
      urn = described_class.new("urn:iso:std:iso:10303:-2:ed-2:en:tech:*")
      expect(urn.to_s).to eq("urn:iso:std:iso:10303:-2:ed-2:en:tech")
      expect(urn.wildcard).to eq("urn:iso:std:iso:10303:-2:ed-2:en:tech:*")
      expect(urn.aliases).to eq(["urn:iso:std:iso:10303:-2:ed-2:en:tech:*"])
      base = described_class.new("urn:iso:std:iso:10303:-2:ed-2:en")
      expect(base.for_schema("action_schema"))
        .to eq("urn:iso:std:iso:10303:-2:ed-2:en:tech:action_schema")
      expect(base.for_term("express-language.entity"))
        .to eq("urn:iso:std:iso:10303:-2:ed-2:en:term:express-language.entity")
    end

    it "strips only one trailing :*" do
      expect(described_class.new("urn:iso:std:*:x:tech:*").to_s)
        .to eq("urn:iso:std:*:x:tech")
    end

    it "is idempotent when constructed from a wildcard URN" do
      urn = described_class.new("urn:iso:std:iso:10303:-2:ed-2:en:tech:*")
      expect(described_class.new(urn.wildcard).wildcard).to eq(urn.wildcard)
    end

    it "composes tech entity URNs" do
      urn = described_class.new("urn:iso:std:iso:10303:-2:ed-2:en")
      expect(urn.for_entity("action_schema.action"))
        .to eq("urn:iso:std:iso:10303:-2:ed-2:en:tech:action_schema.action")
    end
  end
end

# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::SchemaAnchorValidator do
  describe ".validate_adoc" do
    it "passes when every xref hits an emitted anchor" do
      adoc = <<~ADOC
        == schema [[schema]] [[schema.entity]] [[schema.entity.attr]] [[entity.attr]]
        [source]
        ----
        [[schema.entity]]
        attr : <<entity.attr,attr>>;
        ----
      ADOC
      expect(described_class.validate_adoc(adoc)).to eq([])
    end

    it "reports an xref with no anchor in the anchor block" do
      adoc = <<~ADOC
        == schema [[schema.entity]]
        SEE <<schema.missing,missing>>
      ADOC
      violations = described_class.validate_adoc(adoc)
      expect(violations.map(&:link)).to eq(["schema.missing"])
      expect(violations.first.reason).to include("no anchor")
    end

    it "validates against an explicit anchor list when given" do
      adoc = "== schema [[schema.a]]\nSEE <<schema.b,b>>\n"
      violations = described_class.validate_adoc(
        adoc, anchors: %w[schema.a schema.b],
      )
      expect(violations).to eq([])
    end

    it "ignores cross-document targets" do
      adoc = "== schema [[schema]]\ninclude::other.adoc#anchor[]\n<<other#frag,x>>\n"
      expect(described_class.validate_adoc(adoc)).to eq([])
    end
  end

  describe ".validate_html" do
    it "passes when the xrefs and fragments resolve in the HTML" do
      adoc = "[[schema.entity]]\nSEE <<schema.entity,e>>\n"
      html = <<~HTML
        <html><body>
        <span id="schema.entity"></span>
        <a href="#schema.entity">e</a>
        </body></html>
      HTML
      expect(described_class.validate_html(html, adoc: adoc)).to eq([])
    end

    it "reports a cross-reference with no id in the rendered HTML" do
      adoc = "SEE <<schema.missing,m>>\n"
      html = "<html><body><span id=\"schema.entity\"></span></body></html>"
      violations = described_class.validate_html(html, adoc: adoc)
      expect(violations.map(&:link)).to eq(["schema.missing"])
    end

    it "reports an in-page fragment href with no id" do
      adoc = "no xrefs\n"
      html = "<html><body><a href=\"#gone\">gone</a></body></html>"
      violations = described_class.validate_html(html, adoc: adoc)
      expect(violations.map(&:link)).to eq(["#gone"])
      expect(violations.first.reason).to include("no anchor")
    end
  end

  describe "#validate" do
    around do |example|
      Dir.mktmpdir("mxg-anchor-validator") do |dir|
        @dir = dir
        example.run
      end
    end

    def write(relative, content)
      path = File.join(@dir, relative)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
      path
    end

    it "passes a compiled schema doc whose xrefs and fragments resolve" do
      write("schema/doc_schema.adoc",
            "[[schema.entity]]\nSEE <<schema.entity,e>>\n")
      write("schema/doc_schema.html", <<~HTML)
        <html><body>
        <span id="schema.entity"></span>
        <a href="#schema.entity">e</a>
        </body></html>
      HTML
      expect(described_class.new(@dir).validate).to eq([])
    end

    it "reports a schema doc with no rendered HTML sibling" do
      write("schema/doc_schema.adoc", "[[schema]]\n")
      violations = described_class.new(@dir).validate
      expect(violations.map(&:reason))
        .to include("no rendered HTML next to the adoc source")
    end

    it "reports a dead in-page link in a rendered document" do
      write("schema/doc_schema.adoc", "[[schema]]\n")
      write("schema/doc_schema.html",
            "<html><body><span id=\"schema\"></span><a href=\"#dead\">d</a></body></html>")
      violations = described_class.new(@dir).validate
      expect(violations.map(&:link)).to eq(["#dead"])
    end

    it "ignores adoc files that are not schema documents" do
      write("schema/notes.adoc", "SEE <<nowhere>>\n")
      expect(described_class.new(@dir).validate).to eq([])
    end
  end
end

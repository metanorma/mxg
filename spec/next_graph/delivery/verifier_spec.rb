# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe "delivery verification gate" do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  around do |example|
    Dir.mktmpdir("mxg-delivery-gate") do |dir|
      @site = File.join(dir, "site")
      FileUtils.mkdir_p(@site)
      write(@site, "index.html", <<~HTML)
        <html><body><a href="part.html#intro">intro</a></body></html>
      HTML
      write(@site, "part.html", "<html><body><h2 id=\"intro\">I</h2></body></html>")
      example.run
    end
  end

  describe NextGraph::Delivery::PageInventory do
    it "loads a baseline mapping and reports moved page counts" do
      baseline = described_class.load_baseline(<<~YAML)
        index.html:
          imgs: 0
          links: 1
      YAML
      expect(baseline).to eq("index.html" => { "imgs" => 0, "links" => 1 })

      current = {
        "index.html" => { "imgs" => 2, "links" => 1 },
        "part.html" => { "imgs" => 0, "links" => 1 },
      }
      changes = described_class.changes(current, baseline)
      expect(changes).to eq(
        "index.html" => { "imgs" => [0, 2] },
        "part.html" => { "links" => [0, 1] }
      )
      expect(described_class.format_changes(changes))
        .to eq("index.html (imgs 0->2); part.html (links 0->1)")
    end

    it "rejects a baseline that is not a mapping" do
      expect { described_class.load_baseline("- a\n- b\n") }
        .to raise_error(NextGraph::Delivery::Error, /YAML mapping/)
    end
  end

  describe NextGraph::Delivery::Verifier do
    it "passes a clean site without expectations" do
      outcome = described_class.new(@site).verify
      expect(outcome.passed?).to be(true)
      expect(outcome.broken_count).to eq(0)
      expect(outcome.diagnostics).to eq([])
      expect(outcome.summary).to include("Links: 1 total, 0 broken")
    end

    it "fails a broken link without expectations" do
      write(@site, "index.html", "<html><body><a href=\"gone.html\">x</a></body></html>")
      outcome = described_class.new(@site).verify
      expect(outcome.passed?).to be(false)
      expect(outcome.failure_message).to eq("broken links found (1)")
      expect(outcome.diagnostics.first.code).to eq("mxg:delivery/broken-links")
    end

    it "lets broken_links_max govern when an expectations manifest is given" do
      write(@site, "index.html", "<html><body><a href=\"gone.html\">x</a></body></html>")
      manifest = NextGraph::Delivery::Expectations.new(broken_links_max: 1)
      outcome = described_class.new(@site, expectations: manifest).verify
      expect(outcome.passed?).to be(true)
    end

    it "fires the page inventory ratchet even when the links are green" do
      outcome = described_class.new(@site).verify
      baseline = { "index.html" => { "imgs" => 1, "links" => 1 } }
      gated = described_class.new(@site, inventory_baseline: baseline).verify
      expect(outcome.passed?).to be(true)
      expect(gated.passed?).to be(false)
      expect(gated.failure_message)
        .to eq("page inventory changed: index.html (imgs 1->0)")
      expect(gated.diagnostics.first.code)
        .to eq("mxg:delivery/page-inventory-drift")
    end
  end
end

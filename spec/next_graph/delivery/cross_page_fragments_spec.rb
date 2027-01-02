# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::Delivery::CrossPageFragments do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  around do |example|
    Dir.mktmpdir("mxg-delivery-fragments") do |dir|
      @site = dir
      example.run
    end
  end

  it "repoints unique cross-page fragments and leaves ambiguous and own-page ones" do
    write(@site, "page_a.html", <<~HTML)
      <html><body>
      <a href="#only_b">to b</a>
      <a href="#dup">dup</a>
      <a href="#mine">mine</a>
      <a href="#nowhere">none</a>
      <span id="mine">m</span>
      </body></html>
    HTML
    write(@site, "page_b.html",
          "<html><body><span id=\"only_b\">b</span><span id=\"dup\">d</span></body></html>")
    write(@site, "sub/page_c.html",
          "<html><body><span id=\"dup\">d</span></body></html>")

    result = described_class.new(@site).repair

    expect(result.own).to eq(1)
    expect(result.remapped).to eq(1)
    expect(result.ambiguous).to eq(1)
    expect(result.unresolved).to eq(1)
    html = File.read(File.join(@site, "page_a.html"))
    expect(html).to include('<a href="page_b.html#only_b">to b</a>')
    expect(html).to include('<a href="#dup">dup</a>')
    expect(html).to include('<a href="#mine">mine</a>')
    expect(html).to include('<a href="#nowhere">none</a>')
  end

  it "resolves a fragment naming a stamped anchor scope and keeps the target's directory" do
    write(@site, "ISO_10303-41_2025/ISO_10303-41_2025_section_0.html", <<~HTML)
      <html><body>
      <span id="alpha_schema.alpha_entity_ISO_10303-41_2025_ISO_10303-41_2025_s0">a</span>
      </body></html>
    HTML
    write(@site, "schema_docs/alpha/doc_alpha.html", <<~HTML)
      <html><body><a href="#alpha_entity">term</a></body></html>
    HTML

    result = described_class.new(@site).repair

    expect(result.remapped).to eq(1)
    expect(File.read(File.join(@site, "schema_docs/alpha/doc_alpha.html")))
      .to include(
        'href="../../ISO_10303-41_2025/ISO_10303-41_2025_section_0.html#alpha_schema.alpha_entity_ISO_10303-41_2025_ISO_10303-41_2025_s0"'
      )
  end
end

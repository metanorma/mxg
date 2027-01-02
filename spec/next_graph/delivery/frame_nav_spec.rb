# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::Delivery::FrameNav do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  around do |example|
    Dir.mktmpdir("mxg-delivery-frame") do |dir|
      @site = dir
      example.run
    end
  end

  it "wires the frameset index, adds target attributes and injects the CSS override" do
    write(@site, "index.html", <<~HTML)
      <html><head><title>Site</title></head><body>
      <nav><ul>
        <li><a href="ISO_10303-41_2025/ISO_10303-41_2025_index.html">ISO_10303-41_2025</a></li>
        <li><p>Attachments</p><ul><li>schema.exp</li></ul></li>
      </ul></nav>
      </body></html>
    HTML
    write(@site, "ISO_10303-41_2025/ISO_10303-41_2025_index.html",
          "<html><body><a href=\"ISO_10303-41_2025_section_0.html\">s</a></body></html>")
    write(@site, "ISO_10303-41_2025/ISO_10303-41_2025_section_0.html",
          "<html><head></head><body><div id=\"toggle\"><span>t</span></div><p>x</p></body></html>")

    top_level = described_class.new(@site).process

    expect(top_level).to eq(
      "ISO_10303-41_2025/ISO_10303-41_2025_index.html" =>
        "ISO_10303-41_2025/ISO_10303-41_2025_section_0.html"
    )
    index = File.read(File.join(@site, "index.html"))
    expect(index).to include("window.self===window.top")
    expect(index).to include("parent.index.location.replace('ISO_10303-41_2025/ISO_10303-41_2025_index.html');")
    expect(index).to include("parent.info.location='ISO_10303-41_2025/ISO_10303-41_2025_section_0.html'")
    expect(index).not_to include("Attachments")

    doc_index = File.read(
      File.join(@site, "ISO_10303-41_2025/ISO_10303-41_2025_index.html")
    )
    expect(doc_index).to include('target="info"')

    section = File.read(
      File.join(@site, "ISO_10303-41_2025/ISO_10303-41_2025_section_0.html")
    )
    expect(section).to include("nav{display:none !important}")
    expect(section).to include("DRAFT")
    expect(section).not_to include('id="toggle"')

    # idempotent on re-runs
    described_class.new(@site).process
    expect(File.read(File.join(@site, "index.html")).scan("window.self===window.top").size)
      .to eq(1)
    reprocessed = File.read(
      File.join(@site, "ISO_10303-41_2025/ISO_10303-41_2025_section_0.html")
    )
    expect(reprocessed.scan("nav{display:none !important}").size).to eq(1)
  end
end

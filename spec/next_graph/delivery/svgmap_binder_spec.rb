# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::Delivery::SvgmapBinder do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  around do |example|
    Dir.mktmpdir("mxg-delivery-svgmap") do |dir|
      @docs = File.join(dir, "schema_docs")
      write(@docs, "beta/doc_beta.html",
            "<html><body><span id=\"beta.entity\">e</span></body></html>")
      example.run
    end
  end

  it "binds ordinal hotspots from the presentation XML and stamps missing targets" do
    write(@docs, "alpha/doc_alpha.html", <<~HTML)
      <html><body>
      <div id="fig1"><svg><a href="1">bound</a><a href="2">stamped</a></svg></div>
      </body></html>
    HTML
    write(@docs, "alpha/doc_alpha.presentation.xml", <<~XML)
      <?xml version="1.0"?>
      <root>
        <svgmap>
          <figure anchor="fig1"/>
          <target href="1"><eref bibitemid="express_beta.entity"/></target>
          <target href="2"><eref bibitemid="express_gamma.entity"/></target>
        </svgmap>
      </root>
    XML

    result = described_class.new(@docs).bind

    expect(result.bound).to eq(1)
    html = File.read(File.join(@docs, "alpha/doc_alpha.html"))
    expect(html).to include('href="../beta/doc_beta.html#beta.entity"')
    expect(html).to include('href="2" data-svgmap-bibitemid="express_gamma.entity"')

    # the assembled tree later gains the gamma page; the stamped anchor binds
    write(@docs, "gamma/doc_gamma.html",
          "<html><body><span id=\"gamma.entity\">g</span></body></html>")
    second = described_class.new(@docs).bind
    expect(second.bound).to eq(1)
    html = File.read(File.join(@docs, "alpha/doc_alpha.html"))
    expect(html).to include('href="../gamma/doc_gamma.html#gamma.entity"')
    expect(html).not_to include("data-svgmap-bibitemid")
  end

  it "leaves ordinals with no live anchor anywhere and is idempotent" do
    write(@docs, "alpha/doc_alpha.html",
          "<html><body><div id=\"fig1\"><svg><a href=\"1\">dead</a></svg></div></body></html>")
    write(@docs, "alpha/doc_alpha.presentation.xml", <<~XML)
      <?xml version="1.0"?>
      <root><svgmap><figure anchor="fig1"/>
      <target href="1"><eref bibitemid="express_unknown.entity"/></target>
      </svgmap></root>
    XML

    first = described_class.new(@docs).bind
    second = described_class.new(@docs).bind

    expect(first.bound).to eq(0)
    expect(second.bound).to eq(0)
    expect(File.read(File.join(@docs, "alpha/doc_alpha.html")))
      .to include('href="1"')
  end
end

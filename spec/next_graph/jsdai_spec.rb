# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::Jsdai::Figure do
  let(:dir) { Dir.mktmpdir("mxg-jsdai") }
  let(:xml_file) { File.join(dir, "action_schemaexpg1.xml") }
  let(:gif_file) { File.join(dir, "action_schemaexpg1.gif") }

  before do
    File.write(xml_file, <<~XML)
      <?xml version="1.0" encoding="UTF-8"?>
      <imgfile.content module="fundamentals_of_product_description_and_support" file="action_schemaexpg1.xml">
        <img src="action_schemaexpg1.gif">
          <img.area shape="rect" coords="210,186,343,227" href="../../resources/action_schema/action_schema.xml#action_schema.utilized_in"/>
          <img.area shape="poly" coords="61,0,61,56,175,56,175,0,61,0" href="../activity_method/armexpg1.xml"/>
        </img>
      </imgfile.content>
    XML
    # minimal GIF89a header: width 100, height 50 (little-endian shorts)
    File.binwrite(gif_file, "GIF89a" + [100, 50].pack("S<S<") + "\x00".b)
  end

  after { FileUtils.remove_entry(dir) }

  it "parses the JSDAI XML descriptor" do
    figure = described_class.new(xml_file, gif_file)

    expect(figure.xml).to be_a(NextGraph::Jsdai::FigureXml)
    expect(figure.xml.module)
      .to eq("fundamentals_of_product_description_and_support")
    expect(figure.xml.file).to eq("action_schemaexpg1.xml")
    expect(figure.xml.img.src).to eq("action_schemaexpg1.gif")
    expect(figure.xml.img.areas.count).to eq(2)
  end

  it "reads GIF dimensions from the image header" do
    expect(NextGraph::Jsdai::FigureImage.new(gif_file).dimensions)
      .to eq([100, 50])
  end

  it "generates an SVG with the embedded image and clickable areas" do
    svg = described_class.new(xml_file, gif_file).to_svg

    expect(svg).to include('<?xml version="1.0" encoding="UTF-8"?>')
    expect(svg).to include('xmlns="http://www.w3.org/2000/svg"')
    expect(svg).to include('<image href="data:image/gif;base64,')
    expect(svg).to include('height="50" width="100"')
    expect(svg).to include('<a href="1">')
    expect(svg).to include('height="41" width="133" y="186" x="210"')
    expect(svg).to include("<polygon")
    expect(svg).to include('points="61,0,61,56,175,56,175,0,61,0"')
    expect(svg.scan("<a href=").count).to eq(2)
    expect(svg).to include("</svg>")
  end

  it "generates the EXPRESS-g svgmap remark block" do
    exp = described_class.new(xml_file, gif_file).to_exp

    expect(exp).to include("(*\"action_schema.__expressg\"")
    expect(exp).to include("[[action_schema_expg1]]")
    expect(exp).to include("[.svgmap]")
    expect(exp).to include("image::action_schemaexpg1.svg[]")
    expect(exp).to include("* <<express:action_schema.utilized_in>>; 1")
    expect(exp).to include("* <<Activity_method_arm_expg1>>; 2")
    expect(exp).to include("*)")
  end

  it "rejects unsupported image types" do
    png = File.join(dir, "figure.png")
    File.binwrite(png, "\x89PNG\r\n\x1a\n".b)
    image = NextGraph::Jsdai::FigureImage.new(png)
    expect { image.dimensions }
      .to raise_error(ArgumentError, /Unsupported image type/)
  end
end

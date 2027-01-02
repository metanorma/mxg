# frozen_string_literal: true

module NextGraph
  # JSDAI figure conversion (metanorma/mxg#109): a JSDAI XML figure
  # descriptor plus its image file become an SVG with clickable areas and
  # an EXPRESS-g `[.svgmap]` remark block.
  module Jsdai
    autoload :Figure,      "next_graph/jsdai/figure"
    autoload :FigureImage, "next_graph/jsdai/figure_image"
    autoload :FigureXml,   "next_graph/jsdai/figure_xml"
  end
end

# frozen_string_literal: true

module NextGraph
  module Jsdai
    # Converts one JSDAI figure (XML descriptor + image) into the SVG with
    # embedded image and clickable areas, and the EXPRESS-g `.svgmap`
    # remark block naming the anchors.
    class Figure
      attr_reader :xml, :image

      def initialize(xml_file, image_file)
        @xml = FigureXml.from_xml(File.read(xml_file))
        @image = FigureImage.new(image_file)
        @xml_file = xml_file
      end

      def to_svg
        width, height = @image.dimensions
        parts = svg_head(width, height)
        parts << "<image href=\"#{@image.to_base64}\" height=\"#{height}\" " \
                 "width=\"#{width}\" style=\"overflow:visible;\">\n\t\t\t</image>\n\t\t\t"
        areas = Array(@xml.img&.areas)
        unless areas.empty?
          parts << areas.each_with_index.map do |area, index|
            "<a href=\"#{index + 1}\">#{shape_element(area)}</a>"
          end.join
        end
        parts << "\n\t\t</svg>"
        parts.join
      end

      def to_exp
        basename = File.basename(@xml_file, ".xml")
        schema_name = extract_schema_name(basename)
        anchor_id = extract_anchor_id(basename)
        lines = [
          "(*\"#{schema_name}.__expressg\"",
          "\n[[#{anchor_id}]]",
          "\n[.svgmap]",
          "\n====",
          "\nimage::#{basename}.svg[]",
        ]
        areas = Array(@xml.img&.areas)
        unless areas.empty?
          lines << "\n"
          areas.each_with_index do |area, index|
            target = extract_target_from_href(area.href)
            lines << "\n* <<#{target}>>; #{index + 1}"
          end
        end
        lines << "\n===="
        lines << "\n*)\n"
        lines.join
      end

      private

      def svg_head(width, height)
        [
          '<?xml version="1.0" encoding="UTF-8"?>',
          '<svg xmlns="http://www.w3.org/2000/svg" ',
          'xml:space="preserve" ',
          'style="enable-background:new 0 0 595.28 841.89;" ',
          "height=\"#{height}\" ",
          "width=\"#{width}\" ",
          "viewBox=\"0 0 #{width} #{height}\" ",
          'y="0px" x="0px" id="Layer_1" version="1.1">',
          "\n\t\t\t\n\t\t\t",
        ]
      end

      def shape_element(area)
        attrs = shape_attrs
        case area.shape
        when "poly", "polygon"
          "<polygon #{attrs}points=\"#{area.coords}\"/>"
        else
          rect_element(area, attrs)
        end
      end

      def rect_element(area, attrs)
        coords = parse_rect_coords(area.coords)
        "<rect #{attrs}height=\"#{coords[:height]}\" " \
          "width=\"#{coords[:width]}\" y=\"#{coords[:y]}\" x=\"#{coords[:x]}\"/>"
      end

      def shape_attrs
        'onmouseout="this.style.opacity=0" ' \
          'onmouseover="this.style.opacity=1" ' \
          'style="opacity: 0; fill: rgb(33, 128, 255); ' \
          'fill-opacity: 0.3; stroke: rgb(0, 128, 255); ' \
          'stroke-width: 1px; stroke-linecap: butt; ' \
          'stroke-linejoin: miter; stroke-opacity: 1;" '
      end

      def parse_rect_coords(coords_str)
        parts = coords_str.to_s.split(",").map(&:to_i)
        {
          x: parts[0],
          y: parts[1],
          width: parts[2] - parts[0],
          height: parts[3] - parts[1],
        }
      end

      def extract_anchor_id(basename)
        if basename =~ /^(arm|mim)expg(\d+)$/
          schema_name = extract_schema_name(basename)
          "#{schema_name}_expg#{::Regexp.last_match(2)}"
        else
          basename.sub("expg", "_expg")
        end
      end

      def extract_schema_name(basename)
        if basename =~ /^(arm|mim)expg\d+$/
          module_name = @xml.module.to_s.split("_").map.with_index do |part, idx|
            idx.zero? ? part.capitalize : part
          end.join("_")
          "#{module_name}_#{::Regexp.last_match(1)}"
        else
          basename.sub(/expg\d+$/, "")
        end
      end

      def extract_target_from_href(href)
        case href.to_s
        when /#(.+)$/
          "express:#{::Regexp.last_match(1)}"
        when %r{^\.\./([\w_]+)/(arm|mim)expg(\d+)\.xml$}
          module_dir = ::Regexp.last_match(1)
          schema_type = ::Regexp.last_match(2)
          expg_num = ::Regexp.last_match(3)
          module_name = module_dir.split("_").map.with_index do |part, idx|
            idx.zero? ? part.capitalize : part
          end.join("_")
          "#{module_name}_#{schema_type}_expg#{expg_num}"
        when %r{/([^/]+)expg(\d+)\.xml$}
          "#{::Regexp.last_match(1)}_expg#{::Regexp.last_match(2)}"
        when %r{/([^/]+)\.xml$}
          "express:#{::Regexp.last_match(1)}"
        else
          href.to_s
        end
      end
    end
  end
end

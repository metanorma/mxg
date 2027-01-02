# frozen_string_literal: true

require "base64"

module NextGraph
  module Jsdai
    # A JSDAI figure image file: its base64 data URI and (for GIF/JPEG)
    # its pixel dimensions read from the image header.
    class FigureImage
      attr_reader :path, :width, :height

      def initialize(image_file)
        @path = image_file
        @base64_data = nil
        @width = nil
        @height = nil
        @image_type = File.extname(@path.to_s).delete(".").downcase
      end

      def to_base64
        @to_base64 ||= begin
          image_data = File.binread(@path)
          "data:image/#{@image_type};base64," \
            "#{Base64.strict_encode64(image_data)}"
        end
      end

      def dimensions
        extract_dimensions unless @width && @height
        [@width, @height]
      end

      private

      def extract_dimensions
        case @image_type
        when "gif"
          extract_gif_dimensions
        when "jpg", "jpeg"
          extract_jpeg_dimensions
        else
          raise ArgumentError, "Unsupported image type: #{@image_type}"
        end
      end

      def extract_gif_dimensions
        File.open(@path, "rb") do |file|
          file.read(6) # Skip "GIF87a" or "GIF89a"
          width_bytes = file.read(2)
          height_bytes = file.read(2)

          @width = width_bytes.unpack1("S<")
          @height = height_bytes.unpack1("S<")
        end
      end

      def extract_jpeg_dimensions
        File.open(@path, "rb") do |file|
          return unless file.read(2) == "\xFF\xD8".b

          loop do
            marker = file.read(2)
            break unless marker

            if sof_marker?(marker)
              file.read(3) # length (2 bytes) and precision (1 byte)
              height_bytes = file.read(2)
              width_bytes = file.read(2)
              @height = height_bytes.unpack1("n")
              @width = width_bytes.unpack1("n")
              break
            end

            length = file.read(2)&.unpack1("n")
            break unless length

            file.seek(length - 2, IO::SEEK_CUR)
          end
        end
      end

      # SOF markers: 0xFFC0-0xFFC3, 0xFFC5-0xFFC7, 0xFFC9-0xFFCB,
      # 0xFFCD-0xFFCF (excluding DHT 0xC4, JPG 0xC8, DAC 0xCC).
      def sof_marker?(marker)
        marker.bytesize == 2 &&
          marker.getbyte(0) == 0xFF &&
          marker.getbyte(1).between?(0xC0, 0xCF) &&
          ![0xC4, 0xC8, 0xCC].include?(marker.getbyte(1))
      end
    end
  end
end

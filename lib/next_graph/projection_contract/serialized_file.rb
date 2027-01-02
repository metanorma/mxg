# frozen_string_literal: true

require "digest"

module NextGraph
  class ProjectionContract
    # One file of the portable serializer output: its relative path, the
    # UTF-8 content, byte length and SHA-256 digest.
    class SerializedFile
      attr_reader :path, :content

      def initialize(path:, content:)
        @path = path.to_s
        @content = content.to_s
      end

      def bytes
        @content.bytesize
      end

      def sha256
        Digest::SHA256.hexdigest(@content)
      end

      def report
        {
          "path" => @path,
          "bytes" => bytes,
          "sha256" => sha256,
        }
      end
    end
  end
end

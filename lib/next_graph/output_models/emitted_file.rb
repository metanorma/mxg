# frozen_string_literal: true

require "digest"

module NextGraph
  class OutputModels
    # One file emitted by an OutputModel serializer: its relative path,
    # media type, content and content digest. Serializers hold emitted bytes
    # in memory; writing them to a destination is the caller's decision.
    class EmittedFile
      attr_reader :path, :media_type, :content, :checksum

      def initialize(path:, content:, media_type: nil, checksum: nil)
        @path = path.to_s
        @media_type = media_type
        @content = content.to_s
        @checksum = checksum || Digest::SHA256.hexdigest(@content)
      end

      def bytes
        @content.bytesize
      end

      def sha256
        @checksum
      end

      def report
        {
          "path" => @path,
          "media_type" => @media_type,
          "bytes" => bytes,
          "sha256" => sha256,
        }.compact
      end
    end

    # The result of running an OutputModel serializer: emitted files, the
    # serializer diagnostics (when any) and an optional emission manifest.
    # It mirrors the artifact serializer surface (`files`, `valid?`,
    # `errors`, `paths`) so every artifact kind consumes serializers through
    # the same contract.
    class EmitResult
      attr_reader :files, :diagnostics, :manifest

      def initialize(files: [], diagnostics: [], manifest: nil)
        @files = Array(files)
        @diagnostics = Array(diagnostics)
        @manifest = manifest
      end

      def valid?
        errors.empty?
      end

      def errors
        @diagnostics.select { |item| item.is_a?(GraphDiagnostic) && item.error? }
      end

      def warnings
        @diagnostics.select { |item| item.is_a?(GraphDiagnostic) && item.warning? }
      end

      def error_codes
        errors.map(&:code)
      end

      def paths
        @files.map(&:path)
      end

      def file(path)
        @files.find { |item| item.path == path.to_s }
      end

      def html_files
        @files.select do |item|
          item.media_type.to_s.start_with?("text/html") ||
            item.path.end_with?(".html")
        end
      end
    end
  end
end

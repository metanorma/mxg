# frozen_string_literal: true

require "digest"
require "fileutils"

module NextGraph
  # The per-schema render reuse key (metanorma/mxg#107, Suma
  # SchemaCompiler render key parity): a rendered schema document is reused
  # when the generated adoc, the compile configuration, the schema source
  # and the rendering toolchain are unchanged since the outputs were
  # written.
  #
  # The key is stored beside the outputs in the schema document's output
  # directory (`.mxg-render-key`). A caller reuses the outputs when the
  # stored key matches the computed key and every expected output file is
  # still present.
  class SchemaRenderKey
    FILE_NAME = ".mxg-render-key"

    # The key file path in +directory+.
    def self.key_file(directory)
      File.join(directory, FILE_NAME)
    end

    # The key over the generated adoc, the compile configuration, the
    # schema source and the rendering toolchain. Each of adoc/config/source
    # is content (a String) — file contents or canonical digests.
    def self.digest(adoc:, config:, source:,
                    toolchain: Provenance.render_toolchain_digest)
      Digest::SHA256.hexdigest([
        Digest::SHA256.hexdigest(adoc.to_s),
        Digest::SHA256.hexdigest(config.to_s),
        Digest::SHA256.hexdigest(source.to_s),
        toolchain.to_s,
      ].join("\0"))
    end

    # The content digest of a schema source file: its bytes when present,
    # a "missing" marker naming the path when absent (so the key changes
    # when the file appears).
    def self.source_digest(path)
      return "missing" if path.nil?
      return "missing:#{path}" unless File.file?(path)

      Digest::SHA256.file(path).hexdigest
    rescue SystemCallError
      "missing:#{path}"
    end

    # The stored key in +directory+, or nil when no render ran there.
    def self.read(directory)
      path = key_file(directory)
      return nil unless File.file?(path)

      File.read(path, encoding: "UTF-8").strip
    end

    # True when +directory+ carries the same key and every expected output
    # file is present.
    def self.current?(directory, key, expected_files)
      read(directory) == key &&
        expected_files.all? { |file| File.file?(file) }
    end

    # Store the key beside the outputs; returns the key file path.
    def self.write(directory, key)
      FileUtils.mkdir_p(directory)
      path = key_file(directory)
      File.write(path, key)
      path
    end
  end
end

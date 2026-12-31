# frozen_string_literal: true

require "fileutils"
require "pathname"

module NextGraph
  # One EXPRESS schema to export: its manifest identity (or nil for a
  # standalone `.exp` file), its source path, the output root/area it
  # writes into and its optional schema parse cache.
  #
  # Rendering a schema's plain/annotated form parses the source through
  # Expressir; the parsed ExpFile is fetched from the content-addressed
  # SchemaCache when one is given, so a warm-cache export parses nothing.
  class ExpressSchema
    attr_accessor :path, :id, :parsed, :output_path, :is_standalone_file

    def initialize(id:, path:, output_path:, is_standalone_file: false,
                   profile: nil, cache: nil)
      @path = Pathname.new(path.to_s).expand_path
      @id = id
      @output_path = Pathname.new(output_path.to_s).expand_path
      @is_standalone_file = is_standalone_file
      @profile = profile
      @cache = cache
    end

    # The export category of this schema under its profile.
    def type
      @type ||= SchemaProfile.fetch(@profile).classify(id: @id, path: @path)
    end

    # The parsed Expressir ExpFile (from the schema cache when warm).
    def parsed
      return @parsed if @parsed

      source = File.read(@path.to_s, encoding: "UTF-8")
      @parsed = @cache&.fetch_parsed(source) || parse_and_cache(source)
      @id = @parsed.schemas.first&.id
      @parsed
    end

    # Drop the memoized parse result; the next #parsed reloads it (from
    # the cache when present). Long schema batches release between
    # schemas, so a whole-corpus export holds one parsed model per worker
    # instead of every model on the heap.
    def release_parsed
      @parsed = nil
    end

    # The plain EXPRESS text: schema bodies without remarks, joined by a
    # blank line, preceded by the source's pre-SCHEMA header comment and
    # ending in a newline — identical to the ExpFile formatter apart from
    # the header comments the parser drops.
    def to_plain
      body = parsed.schemas.map do |schema|
        schema.format(no_remarks: true, keep_untagged_remarks: true)
      end.join("\n\n")
      "#{header_from_source}#{body}\n"
    end

    # The output file path: `<id>.exp` under the output root for a
    # standalone file, or `<output_path>/<parent dir>/<source basename>`
    # for a manifest entry (preserving the source layout).
    def filename_plain
      ensure_id_loaded
      build_output_filename
    end

    # Write the plain or annotated EXPRESS output to #filename_plain.
    def save_exp(with_annotations: false)
      FileUtils.mkdir_p(File.dirname(filename_plain))
      content = with_annotations ? parsed.format(no_remarks: false) : to_plain
      File.write(filename_plain, content)
      filename_plain
    end

    private

    def ensure_id_loaded
      parsed if @id.nil? || @id.to_s.empty?
    end

    def build_output_filename
      if @is_standalone_file
        File.join(@output_path, "#{@id}.exp")
      else
        parent_dir = File.basename(File.dirname(@path))
        File.join(@output_path, parent_dir, File.basename(@path))
      end
    end

    # The source's pre-SCHEMA header comment (expressir drops it at parse
    # time): the scan skips comment bodies, so a "SCHEMA" line inside a
    # header comment is not mistaken for the statement; a file with no
    # SCHEMA statement (express-g diagram stubs) is all commentary and is
    # kept whole.
    PRE_SCHEMA_TOKEN = /
      \(\*.*?\*\)          # block comment (EXPRESS comments do not nest)
      | --[^\n]*           # line comment
      | ^[ \t]*SCHEMA\b    # the statement keyword
    /mx

    def header_from_source
      source = File.read(@path.to_s, encoding: "UTF-8")
      pos = 0
      while (match = PRE_SCHEMA_TOKEN.match(source, pos))
        return source[0, match.begin(0)] if schema_keyword?(match.to_s)

        pos = match.end(0)
      end
      source
    end

    def schema_keyword?(token)
      token.lstrip.upcase.start_with?("SCHEMA")
    end

    def parse_and_cache(source)
      require "expressir"

      repository = Expressir::Express::Parser.from_file(@path.to_s)
      @cache&.store_parsed(source, repository)
      repository
    end
  end
end

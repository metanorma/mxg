# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "psych"

module NextGraph
  # Source preflight for the fail-nice contract: before a build runs any
  # action it scans the configured sources for missing references (images,
  # includes, anchors/xrefs), invalid SVG (using Claricle/Eikogram repair
  # when available) and malformed YAML/JSON/LML. Every finding is a typed
  # GraphDiagnostic, and preview/editor profiles get a sanitized working
  # copy (visible placeholder / deterministic repaired SVG) so the build
  # can continue without raw exceptions.
  class DiagnosticPreflight
    Result = Struct.new(:prepared_path, :diagnostics, keyword_init: true)

    IMAGE_BLOCK = /^(\s*)image::([^\s\[]+)\[([^\]]*)\]\s*$/
    IMAGE_INLINE = /(?<!:)image:([^\s\[]+)\[([^\]]*)\]/
    INCLUDE_DIRECTIVE = /^(\s*)include::([^\s\[]+)\[([^\]]*)\]\s*$/
    ANCHOR_PATTERNS = [
      /\[\[\[?([A-Za-z0-9_.:-]+)(?:,[^\]]*)?\]\]\]?/,
      /\[#([A-Za-z0-9_.:-]+)/,
      /anchor:([A-Za-z0-9_.:-]+)\[/,
      /\[id=["']?([A-Za-z0-9_.:-]+)["']?\]/,
    ].freeze
    XREF_TARGET = /<<([^<>,]+?)(?:,[^>]*)?>>|xref:([^\s\[]+)\[/
    URL_OR_ATTR = %r{\A(?:https?://|mailto:|express:|#|\.|\{)[^ ]*}i

    attr_reader :workspace, :diagnostics

    def initialize(workspace:)
      @workspace = workspace
      @diagnostics = []
      @scanned_documents = {}
      @scanned_data = {}
      @prepared_sources = {}
      @original_sources = {}
      @anchors = nil
      @placeholder_cache = {}
    end

    def prepared_source(path)
      @prepared_sources[File.expand_path(path.to_s)] || path
    end

    def original_source(path)
      @original_sources[File.expand_path(path.to_s)] || path
    end

    def scan_inputs(resolver)
      inputs = resolver.inputs.map do |input|
        next unless input.file

        [workspace.resolve_data_path(input.file, input.base_dir,
                                     input.config_dir), input.kind.to_s]
      end.compact
      adoc_paths = inputs.select { |path, kind| adoc_source?(path, kind) }
                         .map(&:first).uniq
      @anchors = collect_anchors(adoc_paths)
      inputs.each do |path, kind|
        next unless File.file?(path)

        if adoc_source?(path, kind)
          scan_document(path, base_dir: File.dirname(path))
        else
          scan_data_file(path, kind: kind)
        end
      end
      @diagnostics
    end

    # Scan one adoc file; idempotent. Returns Result(prepared_path, new
    # diagnostics) so actions can report diagnostics discovered on demand.
    def scan_document(path, base_dir: nil)
      expanded = File.expand_path(path.to_s)
      key = expanded
      return Result.new(prepared_path: prepared_source(expanded),
                        diagnostics: []) if @scanned_documents[key]

      @scanned_documents[key] = true
      @anchors ||= collect_anchors([expanded])
      before = @diagnostics.size
      return Result.new(prepared_path: expanded, diagnostics: []) unless File.file?(expanded)

      text = File.read(expanded, encoding: "UTF-8")
      prepared_text, = analyze_document(expanded, text, base_dir || File.dirname(expanded))
      if prepared_text && prepared_text != text
        prepared = write_prepared_source(expanded, prepared_text)
        @prepared_sources[expanded] = prepared
        @original_sources[File.expand_path(prepared)] = expanded
      end
      Result.new(prepared_path: prepared_source(expanded),
                 diagnostics: @diagnostics[before..] || [])
    rescue SystemCallError => e
      add_diagnostic(
        GraphDiagnostic.error(
          "cannot read source #{expanded}: #{e.message}",
          origin: GraphOrigin.new(path: expanded, line: 1),
          code: "data.missing_asset",
          params: { "path" => expanded },
          remediation: "check the source file exists and is readable",
        )
      )
      Result.new(prepared_path: expanded, diagnostics: @diagnostics[before..] || [])
    end

    def scan_data_file(path, kind: nil)
      expanded = File.expand_path(path.to_s)
      return Result.new(prepared_path: expanded, diagnostics: []) if @scanned_data[expanded]

      @scanned_data[expanded] = true
      before = @diagnostics.size
      return Result.new(prepared_path: expanded, diagnostics: []) unless File.file?(expanded)

      format = data_format(expanded, kind)
      return Result.new(prepared_path: expanded, diagnostics: []) unless format

      validate_data_file(expanded, format)
      Result.new(prepared_path: expanded, diagnostics: @diagnostics[before..] || [])
    end

    private

    def adoc_source?(path, kind)
      kind.include?("metanorma+adoc") || kind.include?("asciidoc") ||
        %w[.adoc .asciidoc .asc].include?(File.extname(path.to_s).downcase)
    end

    def data_format(path, kind)
      ext = File.extname(path).downcase
      return :lml if ext == ".lml" || kind.to_s.include?("lml")
      return :json if ext == ".json" || kind.to_s == "file:json"
      return :yaml if %w[.yaml .yml].include?(ext) || kind.to_s == "file:yaml"

      nil
    end

    def validate_data_file(path, format)
      text = File.read(path, encoding: "UTF-8")
      case format
      when :yaml
        Psych.parse(text)
      when :json
        JSON.parse(text)
      when :lml
        require "lutaml/lml"
        Lutaml::Lml.parse_document(text)
      end
    rescue Psych::SyntaxError => e
      add_diagnostic(
        GraphDiagnostic.error(
          "invalid YAML in #{File.basename(path)}: #{e.problem} " \
          "(line #{e.line}, column #{e.column})",
          origin: GraphOrigin.new(path: path, line: e.line || 1),
          code: "data.invalid_yaml",
          params: { "path" => path, "line" => e.line,
                    "column" => e.column, "problem" => e.problem },
          remediation: "fix the YAML syntax at the reported position",
        )
      )
    rescue JSON::ParserError => e
      line, column = json_error_position(e.message)
      add_diagnostic(
        GraphDiagnostic.error(
          "invalid JSON in #{File.basename(path)}: #{first_line(e.message)}",
          origin: GraphOrigin.new(path: path, line: line),
          code: "data.invalid_json",
          params: { "path" => path, "line" => line, "column" => column },
          remediation: "fix the JSON syntax at the reported position",
        )
      )
    rescue StandardError => e
      return unless format == :lml

      line, column = lml_error_position(e.message)
      add_diagnostic(
        GraphDiagnostic.error(
          "invalid LML in #{File.basename(path)}: #{first_line(e.message)}",
          origin: GraphOrigin.new(path: path, line: line),
          code: "data.invalid_lml",
          params: { "path" => path, "line" => line, "column" => column },
          remediation: "fix the LML model syntax at the reported position",
        )
      )
    end

    def json_error_position(message)
      if (match = message.match(/line (\d+) column (\d+)/i))
        return [match[1].to_i, match[2].to_i]
      end
      [1, 1]
    end

    def lml_error_position(message)
      if (match = message.match(/line (\d+) char (\d+)/i))
        return [match[1].to_i, match[2].to_i]
      end
      [1, 1]
    end

    def first_line(message)
      message.to_s.lines.first.to_s.strip
    end

    def analyze_document(path, text, base_dir)
      lines = text.lines
      images_dir = document_images_dir(text, base_dir)
      diagnostics = []
      replacements = {}
      xref_changes = {}

      lines.each_with_index do |line, index|
        line_number = index + 1
        next if line.strip.start_with?("//")

        if (match = INCLUDE_DIRECTIVE.match(line.chomp))
          target = match[2].to_s.strip
          options = include_options(match[3])
          if !target.empty? && !target.match?(/\{/) &&
             !optional_include?(options) && !target.match?(%r{\Ahttps?://})
            resolved = File.expand_path(target, base_dir)
            unless File.file?(resolved)
              diagnostics << include_diagnostic(path, line_number, target,
                                                 match.begin(2) + 1)
              replacements[index] =
                "*[MISSING INCLUDE: #{target}]*\n"
            end
          end
          next
        end

        # block images
        if (match = IMAGE_BLOCK.match(line.chomp))
          replacement_line, diags = analyze_image_line(
            path, line, line_number, match[2], match[3], base_dir,
            images_dir:, block: true, match_start: match.begin(2)
          )
          diagnostics.concat(diags)
          replacements[index] = replacement_line if replacement_line
          next
        end

        # inline images
        if line.include?("image:") && !line.include?("image::")
          updated = line.dup
          offset = 0
          line.scan(IMAGE_INLINE) do
            md = Regexp.last_match
            src = md[1].to_s.strip
            alt = md[2].to_s
            start = md.begin(0) + offset
            diags = analyze_image(path, line_number, src, alt, base_dir,
                                  images_dir: images_dir, match_start: start + 1)
            if diags.any?
              diagnostics.concat(diags)
              if (replacement = (diags.first.respond_to?(:replacement) ? diags.first.replacement : nil))
                original_token = md[0]
                updated = updated.sub(original_token, replacement)
                offset += replacement.length - original_token.length
              end
            end
          end
          replacements[index] = updated if updated != line
        end
      end

      # xrefs checked against the global anchor set
      if @anchors
        xref_changes = rewrite_xrefs(path, lines, base_dir, diagnostics)
      end
      diagnostics.each { |diag| add_diagnostic(diag) }

      prepared_lines = lines.each_with_index.map do |line, index|
        replacements.key?(index) ? replacements[index] : line
      end
      prepared_text = prepared_lines.join
      if xref_changes.any?
        prepared_lines = prepared_text.lines
        xref_changes.each do |index, new_line|
          prepared_lines[index] = new_line if prepared_lines[index]
        end
        prepared_text = prepared_lines.join
      end
      [prepared_text, diagnostics]
    end

    def analyze_image_line(path, line, line_number, src, alt, base_dir,
                           images_dir:, block:, match_start:)
      diags = analyze_image(path, line_number, src, alt, base_dir,
                            images_dir: images_dir, match_start: match_start)
      return [nil, diags] if diags.empty?

      replacement = diags.first.respond_to?(:replacement) ? diags.first.replacement : nil
      return [line, diags] unless replacement

      new_line = if block
                   line.sub("image::#{src}[#{alt}]", replacement)
                 else
                   line.sub("image:#{src}[#{alt}]", replacement)
                 end
      [new_line, diags]
    end

    def analyze_image(path, line_number, src, alt, base_dir,
                      images_dir:, match_start:)
      source = src.to_s.strip
      return [] if source.empty? || URL_OR_ATTR.match?(source)
      return [] if source.include?("{")

      resolved = resolve_asset(source, base_dir, images_dir)
      extension = File.extname(resolved).downcase
      unless File.file?(resolved)
        return [asset_diagnostic(path, line_number, source, resolved,
                                 match_start, alt)]
      end

      return [] unless extension == ".svg"

      validate_svg_asset(path, line_number, source, resolved, match_start, alt)
    end

    def placeholder_macro_for(source, alt = nil)
      placeholder = placeholder_svg(source)
      label = "MISSING IMAGE: #{source}"
      alt_text = alt.to_s.empty? ? label : "#{alt} (#{label})"
      "image::#{placeholder}[#{alt_text}]"
    end

    def asset_diagnostic(path, line_number, source, resolved, column, alt = nil)
      diag = GraphDiagnostic.error(
        "missing image asset #{source.inspect} referenced from #{File.basename(path)}",
        origin: GraphOrigin.new(path: path, line: line_number),
        code: "data.missing_asset",
        params: {
          "asset" => source,
          "resolved_path" => resolved,
          "line" => line_number,
          "column" => column,
        },
        remediation: "add the missing asset at #{resolved} or correct the image reference",
      )
      replacement = placeholder_macro_for(source, alt)
      diag.define_singleton_method(:replacement) { replacement }
      diag
    end

    def resolve_asset(source, base_dir, images_dir)
      return File.expand_path(source) if source.start_with?("/")

      root = images_dir && !images_dir.empty? ? images_dir : base_dir
      File.expand_path(source, root)
    end

    def document_images_dir(text, base_dir)
      match = text.match(/^:imagesdir:\s*(.+?)\s*$/)
      return nil unless match

      value = match[1].to_s.strip
      return nil if value.empty?

      File.expand_path(value, base_dir)
    end

    def include_diagnostic(path, line_number, target, column)
      GraphDiagnostic.error(
        "missing include #{target.inspect} referenced from #{File.basename(path)}",
        origin: GraphOrigin.new(path: path, line: line_number),
        code: "data.missing_include",
        params: { "target" => target, "line" => line_number,
                  "column" => column },
        remediation: "add the included file or mark the include optional with opts=optional",
      )
    end

    def validate_svg_asset(path, line_number, source, resolved, column, alt = nil)
      require "metanorma"
      require "metanorma/document/reference/validators/svg"
      validator = Metanorma::Document::Reference::Validators::Svg.new
      result = validator.validate(resolved, repair: true, profile: nil,
                                  include_content: true)
      original = File.binread(resolved)
      repaired_content = result.content
      changed = repaired_content && repaired_content.b != original
      if changed && repaired_content &&
         !Array(result.diagnostics).any? { |item| item.severity == 1 }
        checksum = Digest::SHA256.hexdigest(repaired_content.to_s)
        repaired_path = write_repaired_svg(resolved, repaired_content, checksum)
        diag = GraphDiagnostic.warning(
          "repaired SVG image #{source.inspect}: #{first_line(svg_message(result))}",
          origin: GraphOrigin.new(path: path, line: line_number),
          code: "data.svg_repaired",
          params: {
            "asset" => source,
            "path" => resolved,
            "repaired_path" => repaired_path,
            "sha256" => checksum,
            "line" => line_number,
            "column" => column,
          },
          remediation: "the deterministic repaired copy #{repaired_path} is embedded",
        )
        replacement = "image::#{repaired_path}[#{alt.to_s.empty? ? alt_for(source) : alt} (repaired SVG: #{source})]"
        diag.define_singleton_method(:replacement) { replacement }
        return [diag]
      end

      if !result.valid?
        diag = GraphDiagnostic.error(
          "invalid SVG image #{source.inspect}: #{first_line(svg_message(result))}",
          origin: GraphOrigin.new(path: path, line: line_number),
          code: "data.invalid_svg",
          params: {
            "asset" => source,
            "path" => resolved,
            "line" => line_number,
            "column" => column,
          },
          remediation: "repair or replace the SVG with well-formed SVG 1.1 markup",
        )
        replacement = placeholder_macro_for(source, alt)
        diag.define_singleton_method(:replacement) { replacement }
        return [diag]
      end

      []
    rescue StandardError => e
      diag = GraphDiagnostic.error(
        "invalid SVG image #{source.inspect}: #{e.class}: #{e.message}",
        origin: GraphOrigin.new(path: path, line: line_number),
        code: "data.invalid_svg",
        params: { "asset" => source, "path" => resolved,
                  "line" => line_number, "column" => column },
        remediation: "repair or replace the SVG with well-formed SVG 1.1 markup",
      )
      replacement = placeholder_macro_for(source, alt)
      diag.define_singleton_method(:replacement) { replacement }
      [diag]
    end

    def svg_message(result)
      diagnostic = Array(result.diagnostics).find { |item| item.severity == 1 } ||
                   Array(result.diagnostics).first
      diagnostic&.message.to_s
    end

    def alt_for(source)
      "SVG image: #{source}"
    end

    def placeholder_svg(source)
      key = Digest::SHA256.hexdigest(source.to_s)[0, 16]
      @placeholder_cache[key] ||= begin
        dir = File.join(workspace.work, "diagnostics", "placeholders")
        FileUtils.mkdir_p(dir)
        path = File.join(dir, "missing-#{key}.svg")
        label = source.to_s.gsub(/[<>&"]/, "")
        content = <<~SVG
          <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 480 80">
            <rect x="1" y="1" width="478" height="78" fill="#f6f8fa" stroke="#cf222e" stroke-width="2"/>
            <text x="12" y="46" font-family="sans-serif" font-size="16" fill="#cf222e">MISSING IMAGE: #{label}</text>
          </svg>
        SVG
        File.write(path, content)
        path
      end
    end

    def write_repaired_svg(original_path, content, checksum)
      dir = File.join(workspace.work, "diagnostics", "repaired_svg")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "#{checksum[0, 16]}-#{File.basename(original_path)}")
      File.write(path, content.to_s)
      path
    end

    def write_prepared_source(original_path, text)
      digest = Digest::SHA256.hexdigest(File.expand_path(original_path))[0, 16]
      dir = File.join(workspace.work, "preflight", digest)
      FileUtils.mkdir_p(dir)
      path = File.join(dir, File.basename(original_path))
      File.write(path, text)
      path
    end

    def rewrite_xrefs(path, lines, _base_dir, diagnostics)
      changes = {}
      lines.each_with_index do |line, index|
        next if line.strip.start_with?("//")
        next unless line.include?("<<") || line.include?("xref:")

        updated = line.dup
        line.scan(XREF_TARGET) do
          md = Regexp.last_match
          target = (md[1] || md[2]).to_s.strip
          next if target.empty? || skip_xref_target?(target)
          next if @anchors.include?(target)

          token = md[0]
          replacement = "*[UNRESOLVED XREF: #{target}]*"
          updated = updated.sub(token, replacement)
          diagnostics << GraphDiagnostic.error(
            "missing anchor/xref target #{target.inspect} referenced from #{File.basename(path)}",
            origin: GraphOrigin.new(path: path, line: index + 1),
            code: "data.missing_anchor",
            params: {
              "target" => target,
              "line" => index + 1,
              "column" => md.begin(0) + 1,
            },
            remediation: "define an anchor [[#{target}]] or correct the xref target",
          )
        end
        changes[index] = updated if updated != line
      end
      changes
    end

    def skip_xref_target?(target)
      return true if URL_OR_ATTR.match?(target)
      return true if target.include?(":") || target.include?("/") || target.include?("{")
      return true if target.match?(/\A[A-Z]/)

      false
    end

    def collect_anchors(primary_paths)
      anchors = {}
      seen = {}
      queue = primary_paths.dup
      until queue.empty?
        path = File.expand_path(queue.shift)
        next if seen[path]
        seen[path] = true
        next unless File.file?(path)

        text = File.read(path, encoding: "UTF-8")
        ANCHOR_PATTERNS.each do |pattern|
          text.scan(pattern) { |match| anchors[match[0].to_s] = true }
        end
        text.each_line do |line|
          next if line.strip.start_with?("//")

          if (match = INCLUDE_DIRECTIVE.match(line.chomp))
            target = match[2].to_s.strip
            next if target.empty? || target.match?(/\{/) || target.match?(%r{\Ahttps?://})

            resolved = File.expand_path(target, File.dirname(path))
            queue << resolved if File.file?(resolved)
          end
        end
      end
      anchors
    end

    def include_options(text)
      options = {}
      text.to_s.split(",").each do |token|
        key, value = token.split("=", 2)
        options[key.to_s.strip] = value.to_s.strip if key && value
      end
      options
    end

    def optional_include?(options)
      options["opts"].to_s.split(",").map(&:strip).include?("optional")
    end

    def add_diagnostic(diagnostic)
      @diagnostics << diagnostic
    end
  end
end

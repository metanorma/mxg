# frozen_string_literal: true

require "json"
require "digest"

module NextGraph
  # The aggregated diagnostic report — the typed diagnostic list rendered
  # for every channel: text, JSON, SARIF 2.1.0 and a navigable HTML page.
  # Enforces the gate policy: errors fail the build; warnings report unless
  # the strict policy is on.
  class GraphDiagnosticReport
    SARIF_SCHEMA = "https://json.schemastore.org/sarif-2.1.0.json"
    SARIF_VERSION = "2.1.0"
    TOOL_NAME = "mxg"
    TOOL_URI = "https://github.com/metanorma/mxg"

    attr_reader :diagnostics, :config_paths, :strict

    def initialize(diagnostics: [], config_paths: [], strict: false)
      @diagnostics = Array(diagnostics)
      @config_paths = Array(config_paths).map { |path| File.expand_path(path) }
      @strict = strict == true
    end

    def errors
      @diagnostics.select(&:error?)
    end

    def warnings
      @diagnostics.select(&:warning?)
    end

    def infos
      @diagnostics.select(&:info?)
    end

    def valid?
      errors.empty?
    end

    # the gate: errors always fail; strict makes warnings fail too
    def passed?
      valid? && (!@strict || warnings.empty?)
    end

    def counts
      {
        "error" => errors.size,
        "warning" => warnings.size,
        "info" => infos.size,
        "total" => @diagnostics.size,
      }
    end

    # the machine-readable report (JSON channel)
    def report
      {
        "schema_version" => SCHEMA_VERSION,
        "tool" => tool_report,
        "config" => @config_paths,
        "strict" => @strict,
        "valid" => valid?,
        "passed" => passed?,
        "summary" => counts,
        "diagnostics" => self.class.diagnostic_reports(@diagnostics),
      }
    end

    def render_json
      JSON.pretty_generate(report)
    end

    def render_text
      lines = []
      @diagnostics.each { |diagnostic| lines << diagnostic.to_s }
      lines << "diagnostics: #{counts['error']} error(s), #{counts['warning']} warning(s), " \
               "#{counts['info']} info; policy: #{@strict ? 'strict' : 'standard'}"
      lines.join("\n")
    end

    def render_sarif
      JSON.pretty_generate(sarif_report)
    end

    def render_html
      title = "mxg diagnostics report"
      lines = []
      lines << "<!DOCTYPE html>"
      lines << '<html lang="en">'
      lines << "<head>"
      lines << '<meta charset="utf-8">'
      lines << '<meta name="viewport" content="width=device-width, initial-scale=1">'
      lines << "<title>#{escape(title)}</title>"
      lines << "<style>"
      lines << "body{font-family:system-ui,-apple-system,sans-serif;margin:2rem;color:#1b1f23;line-height:1.45}"
      lines << "h1{font-size:1.4rem}h2{font-size:1.1rem;margin-top:2rem}"
      lines << "table{border-collapse:collapse;width:100%;font-size:.9rem}"
      lines << "th,td{border:1px solid #d0d7de;padding:.4rem .5rem;text-align:left;vertical-align:top}"
      lines << "th{background:#f6f8fa}.error{color:#cf222e}.warning{color:#9a6700}.info{color:#0969da}"
      lines << "code{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:.85em}"
      lines << ".summary a{margin-right:1rem}"
      lines << "</style>"
      lines << "</head>"
      lines << "<body>"
      lines << "<h1>#{escape(title)}</h1>"
      lines << '<p class="summary">'
      active_codes.each do |code|
        lines << %(<a href="##{code_anchor(code)}">#{escape(code)} (#{diagnostics.count { |d| d.code == code }})</a>)
      end
      lines << "</p>"
      lines << "<p>Errors: #{counts['error']} &middot; Warnings: #{counts['warning']} &middot; " \
               "Info: #{counts['info']} &middot; Policy: #{@strict ? 'strict' : 'standard'} &middot; " \
               "Result: #{passed? ? 'passed' : 'failed'}</p>"
      lines << "<table>"
      lines << "<thead><tr><th>Severity</th><th>Code</th><th>Position</th><th>Message</th><th>Remediation</th></tr></thead>"
      lines << "<tbody>"
      seen_codes = {}
      @diagnostics.each_with_index do |diagnostic, index|
        anchor = code_anchor(diagnostic.code)
        row_id = seen_codes[diagnostic.code] ? "row-#{anchor}-#{index}" : anchor
        seen_codes[diagnostic.code] = true
        lines << %(<tr id="#{row_id}">)
        lines << %(<td class="#{escape(diagnostic.severity)}">#{escape(diagnostic.severity)}</td>)
        lines << %(<td><code>#{escape(diagnostic.code)}</code></td>)
        lines << "<td>#{diagnostic.position ? "<code>#{escape(diagnostic.position)}</code>" : ''}</td>"
        lines << "<td>#{escape(diagnostic.message)}</td>"
        lines << "<td>#{diagnostic.remediation ? escape(diagnostic.remediation) : ''}</td>"
        lines << "</tr>"
      end
      lines << "</tbody>"
      lines << "</table>"
      lines << "</body>"
      lines << "</html>"
      lines.join("\n")
    end

    # the per-diagnostic JSON record (shared by plan --json and reports)
    def self.diagnostic_reports(diagnostics)
      Array(diagnostics).map { |diagnostic| diagnostic_report(diagnostic) }
    end

    def self.diagnostic_report(diagnostic)
      {
        "code" => diagnostic.code,
        "severity" => diagnostic.severity,
        "message" => diagnostic.message,
        "message_ref" => diagnostic.message_ref,
        "params" => record_value(diagnostic.params),
        "position" => diagnostic.position,
        "path" => diagnostic.path,
        "line" => diagnostic.line,
        "section" => diagnostic.origin&.section,
        "id" => diagnostic.origin&.id,
        "channel" => diagnostic.channel,
        "remediation" => diagnostic.remediation,
      }
    end

    def self.record_value(value)
      case value
      when nil then nil
      when GraphRecord
        value.each_with_object({}) { |(key, item), map| map[key.to_s] = record_value(item) }
      when Array then value.map { |item| record_value(item) }
      when Hash then value.each_with_object({}) { |(key, item), map| map[key.to_s] = record_value(item) }
      else value
      end
    end

    private

    def tool_report
      {
        "name" => TOOL_NAME,
        "version" => VERSION,
        "information_uri" => TOOL_URI,
      }
    end

    def active_codes
      @diagnostics.map(&:code).uniq.sort
    end

    def code_anchor(code)
      "code-#{code.to_s.gsub(/[^A-Za-z0-9_-]+/, '-')}"
    end

    # SARIF 2.1.0 report for CI code scanning
    def sarif_report
      rules = sarif_rules
      results = @diagnostics.map { |diagnostic| sarif_result(diagnostic) }
      {
        "$schema" => SARIF_SCHEMA,
        "version" => SARIF_VERSION,
        "runs" => [
          {
            "tool" => {
              "driver" => {
                "name" => TOOL_NAME,
                "version" => VERSION,
                "informationUri" => TOOL_URI,
                "rules" => rules,
              },
            },
            "results" => results,
          },
        ],
      }
    end

    def sarif_rules
      @diagnostics.map(&:code).uniq.sort.map do |code|
        sample = @diagnostics.find { |diagnostic| diagnostic.code == code }
        {
          "id" => code,
          "shortDescription" => { "text" => code_message(code) },
          "help" => sarif_rule_help(sample),
        }
      end
    end

    def code_message(code)
      code.to_s.split(%r{[/]}).last.to_s.tr("-", " ")
    end

    def sarif_rule_help(diagnostic)
      help = { "text" => diagnostic.remediation.to_s }
      help["text"] = code_message(diagnostic.code) if help["text"].empty?
      help
    end

    def sarif_result(diagnostic)
      result = {
        "ruleId" => diagnostic.code,
        "level" => sarif_level(diagnostic.severity),
        "message" => { "text" => diagnostic.message },
        "properties" => {
          "severity" => diagnostic.severity,
          "channel" => diagnostic.channel,
          "remediation" => diagnostic.remediation,
          "message_ref" => diagnostic.message_ref,
          "params" => self.class.record_value(diagnostic.params),
        }.compact,
      }
      location = sarif_location(diagnostic)
      result["locations"] = [location] if location
      result
    end

    def sarif_level(severity)
      case severity.to_s
      when GraphDiagnostic::ERROR then "error"
      when GraphDiagnostic::WARNING then "warning"
      else "note"
      end
    end

    def sarif_location(diagnostic)
      path = diagnostic.path
      return nil if path.to_s.empty?

      physical = {
        "artifactLocation" => { "uri" => path.to_s },
      }
      if diagnostic.line
        physical["region"] = { "startLine" => diagnostic.line.to_i }
      end
      { "physicalLocation" => physical }
    end

    def escape(text)
      text.to_s
          .gsub("&", "&amp;")
          .gsub("<", "&lt;")
          .gsub(">", "&gt;")
          .gsub('"', "&quot;")
    end
  end
end

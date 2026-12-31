# frozen_string_literal: true

require "spec_helper"

# Teardown guards (#65/#66): the runner library carries no executable
# Asciidoctor or IsoDoc references. Comments may still explain the legacy
# behavior; code may not load or name the legacy namespaces.
RSpec.describe "mxg teardown guards" do
  def code_lines(path)
    File.foreach(path).each_with_index.filter_map do |line, index|
      stripped = line.strip
      next if stripped.empty? || stripped.start_with?("#")

      [index + 1, line]
    end
  end

  def lib_files
    Dir.glob(File.join(NextGraph::ROOT, "lib", "**", "*.rb")).sort
  end

  it "carries no executable Asciidoctor reference in lib/" do
    offenders = lib_files.flat_map do |path|
      code_lines(path).filter_map do |line, text|
        next unless text.match?(/\bAsciidoctor\b/) ||
                    text.match?(/require\s+["']asciidoctor/)

        "#{path}:#{line}: #{text.strip}"
      end
    end
    expect(offenders).to eq([])
  end

  it "carries no executable IsoDoc reference in lib/" do
    offenders = lib_files.flat_map do |path|
      code_lines(path).filter_map do |line, text|
        next unless text.match?(/\bIsoDoc\b/) ||
                    text.match?(/module\s+IsoDoc\b/) ||
                    text.match?(/require\s+["']isodoc/)

        "#{path}:#{line}: #{text.strip}"
      end
    end
    expect(offenders).to eq([])
  end

  # the compile front end is always the ceradoc model front end: every
  # Metanorma::Compile invocation passes frontend: "model" and no code
  # selects a legacy front end
  it "compiles only through the ceradoc model front end" do
    offenders = lib_files.flat_map do |path|
      lines = code_lines(path)
      found = []
      if lines.any? { |_line, text| text.include?("Metanorma::Compile.new") } &&
          lines.none? { |_line, text| text.match?(/frontend:\s*["']model["']/) }
        found << "#{path}: Metanorma::Compile without frontend: \"model\""
      end
      lines.each do |line, text|
        next unless text.match?(/frontend\s*(?:=>|:)\s*["']legacy["']/) ||
                    text.match?(/--frontend/)

        found << "#{path}:#{line}: #{text.strip}"
      end
      found
    end
    expect(offenders).to eq([])
  end
end

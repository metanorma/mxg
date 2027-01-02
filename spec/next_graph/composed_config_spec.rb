# frozen_string_literal: true

require "spec_helper"
require "json"
require "json_schemer"
require "psych"
require "fileutils"
require "stringio"
require "tmpdir"

RSpec.describe "composed build specification" do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def line_of(path, needle)
    File.readlines(path).index { |line| line.include?(needle) } + 1
  end

  def write_composed(dir)
    write(dir, "base.yml", <<~YAML)
      schema_version: "1"
      id: base
      views:
        - name: site-pages
          description: base view
          query: {kind: document}
      layouts:
        - {name: routes, strategy: one-entry-per-route, path_template: "{slug}.html"}
      profiles:
        - {name: web, kind: site, version: "1", source: flavor, options: {flavor: iho}}
      site:
        base_url: https://example.test/demo
        start_route: index.html
        routing_policy: {latest_segment: latest}
        redirects:
          - {from: /old.html, to: /index.html, status: 301}
        metadata: {title: Demo}
      variants:
        edition: "1"
        locale: en
    YAML
    write(dir, "build.yml", <<~YAML)
      schema_version: "1"
      id: composed
      strict: true
      include:
        - base.yml
      data_sources:
        - {id: data, file: data.yaml, kind: file:yaml}
      models:
        - {id: out, kind: file:metanorma+adoc}
      processes:
        - id: render
          processor: datastruct
          method: data2text
          input: {data: data}
          output: out
      outputs:
        - id: out
          processor: files
          method: write
          input: {model: out}
          args: {destination: out}
      views:
        - name: site-pages
          description: overridden view
          query: {kind: section}
        - name: leaf-pages
          query: {kind: annex}
      parameters:
        - {name: edition, type: string, default: "1"}
      transforms:
        - {name: fold-amendments}
      projections:
        - name: demo-pages
          select:
            kind: section
          compose:
            order: spine
          emit:
            - {kind: site-spa, destination: _site, path_template: "{slug}.html"}
    YAML
    write(dir, "data.yaml", "title: Demo\n")
  end

  it "loads one composed config with includes and exposes rendering/projection sections" do
    Dir.mktmpdir("mxg-composed") do |dir|
      write_composed(dir)
      input = File.join(dir, "build.yml")
      resolver = NextGraph::GraphResolver.new([input])

      expect(resolver.strict?).to be(true)
      expect(resolver.views.map(&:name)).to eq(%w[site-pages leaf-pages])
      expect(resolver.views["site-pages"].description).to eq("overridden view")
      expect(resolver.layouts["routes"].strategy).to eq("one-entry-per-route")
      expect(resolver.profiles["web"].source).to eq("flavor")
      expect(resolver.parameters["edition"].default).to eq("1")
      expect(resolver.transforms["fold-amendments"].name).to eq("fold-amendments")
      expect(resolver.projections["demo-pages"].select.kind).to eq("section")
      expect(resolver.variants["locale"]).to eq("en")
      expect(resolver.site.base_url).to eq("https://example.test/demo")
      expect(resolver.site.redirects.map(&:from)).to eq(["/old.html"])

      validator = NextGraph::GraphValidator.new(resolver)
      expect(validator.valid?).to be(true)
      expect(validator.diagnostics).to eq([])

      report = JSON.parse(
        NextGraph::GraphConfigReport.new(NextGraph::GraphConfigLoader.new([input])).render_json
      )
      expect(report["views"].map { |view| view["name"] }).to eq(%w[site-pages leaf-pages])
      expect(report["views"].first["origin"])
        .to eq("#{input}:#{line_of(input, "- name: site-pages")}")
      expect(report["layouts"].first["origin"])
        .to eq("#{dir}/base.yml:#{line_of("#{dir}/base.yml", "name: routes")}")
      expect(report["profiles"].first["origin"])
        .to eq("#{dir}/base.yml:#{line_of("#{dir}/base.yml", "name: web")}")
      expect(report["parameters"].first["origin"])
        .to eq("#{input}:#{line_of(input, "name: edition")}")
      expect(report["transforms"].first["origin"])
        .to eq("#{input}:#{line_of(input, "name: fold-amendments")}")
      expect(report["projections"].first["name"]).to eq("demo-pages")
      expect(report["projections"].first["emit"].first["kind"]).to eq("site-spa")
      expect(report["site"]).to include(
        "base_url" => "https://example.test/demo",
        "start_route" => "index.html",
        "origin" => "#{dir}/base.yml:#{line_of("#{dir}/base.yml", "site:")}"
      )
      expect(report["site"]["redirects"]).to eq(
        [{ "from" => "/old.html", "to" => "/index.html", "status" => 301 }]
      )
      expect(report["variants"]).to eq("edition" => "1", "locale" => "en")
    end
  end

  it "validates a composed config against the generated JSON Schema and the runtime schema check" do
    Dir.mktmpdir("mxg-composed") do |dir|
      write_composed(dir)
      input = File.join(dir, "build.yml")
      data = Psych.safe_load(File.read(input))
      generated = NextGraph::GraphSchemaGenerator.schemas
      schema = JSONSchemer.schema(generated["config"])
      expect(schema.valid?(data)).to be(true)

      resolver = NextGraph::GraphResolver.new([input])
      expect(resolver.config_diagnostics).to eq([])

      broken = File.read(input).sub(
        "  - name: site-pages\n    description: overridden view\n    query: {kind: section}\n",
        "  - description: overridden view\n    query: {kind: section}\n"
      )
      File.write(input, broken)
      parsed = Psych.safe_load(File.read(input))
      expect(schema.valid?(parsed)).to be(false)
      diagnostics = NextGraph::GraphResolver.new([input]).config_diagnostics
      expect(diagnostics.map(&:code)).to include("mxg:config/missing-key")
    end
  end

  it "reports unknown keys and bad types in the site and rendering sections" do
    Dir.mktmpdir("mxg-composed") do |dir|
      path = write(dir, "input.yml", <<~YAML)
        schema_version: "1"
        id: demo
        data_sources:
          - {id: doc, file: doc.adoc, kind: file:metanorma+adoc}
        site:
          base_url: https://example.test
          bogus_site_key: 1
        variants:
          edition: "1"
          bogus_axis: x
        views:
          - {name: site-pages, query: {kind: document}, bogus_view_key: 1}
        profiles:
          - {name: web}
        layouts:
          - {strategy: one-entry-per-route}
      YAML
      diagnostics = NextGraph::GraphConfigSchema.new(path, File.read(path)).diagnostics
      unknown = diagnostics.select { |item| item.code == "mxg:config/unknown-key" }
      expect(unknown.map { |item| item.params["key"] })
        .to contain_exactly("bogus_site_key", "bogus_axis", "bogus_view_key")
      expect(diagnostics.map(&:code)).to include("mxg:config/missing-key")
      expect(unknown.map(&:line).compact).not_to be_empty
    end
  end

  it "builds a composed config through the normal build path" do
    Dir.mktmpdir("mxg-composed") do |dir|
      write_composed(dir)
      input = File.join(dir, "build.yml")
      original = $stdout
      $stdout = StringIO.new
      begin
        lockfile = write(dir, "fixture.lock", <<~LOCK)
          GEM
            remote: https://rubygems.org/
            specs:
              demo (1.0.0)

          PLATFORMS
            ruby

          DEPENDENCIES
            demo

          BUNDLED WITH
             4.1.1
        LOCK
        NextGraph::Build.new([input], lockfile: lockfile).run
      ensure
        $stdout = original
      end
      report = JSON.parse(File.read(File.join(dir, "build", "report.json")))
      expect(report["status"]).to eq("ok")
      expect(report["strict"]).to be(true)
      expect(File.file?(File.join(dir, "out", "data.adoc"))).to be(true)
    end
  end
end

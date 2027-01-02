# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"

RSpec.describe NextGraph::Config::SelagraphLoader do
  def write(dir, name, content)
    path = File.join(dir, name)
    File.write(path, content)
    path
  end

  def sel_config(dir)
    write(dir, "base.sel", <<~SEL)
      {
      type: mxg.config
      schema_version: "1"
      id: base

      {
      type: mxg.view
      name: site-pages
      description: base view
      query { kind: document }
      }

      {
      type: mxg.layout
      name: routes
      strategy: one-entry-per-route
      path_template: "{slug}.html"
      }

      {
      type: mxg.profile
      name: web
      kind: site
      version: "1"
      source: flavor
      options { flavor: iho }
      }

      {
      type: mxg.site
      base_url: https://example.test/demo
      start_route: index.html
      routing_policy { latest_segment: latest }

      {
      type: mxg.redirect
      from: /old.html
      to: /index.html
      status: 301
      }

      metadata { title: Demo }
      }

      {
      type: mxg.variants
      edition: "1"
      locale: en
      }
      }
    SEL
    write(dir, "build.sel", <<~SEL)
      {
      type: mxg.config
      schema_version: "1"
      id: composed
      strict: true
      include: ["base.sel"]

      {
      type: mxg.data-source
      id: data
      file: data.yaml
      kind: "file:yaml"
      }

      {
      type: mxg.model
      id: out
      kind: "file:metanorma+adoc"
      }

      {
      type: mxg.process
      id: render
      processor: datastruct
      method: data2text
      input { data: data }
      output: out
      }

      {
      type: mxg.output
      id: out
      processor: files
      method: write
      input { model: out }
      args { destination: out }
      }

      {
      type: mxg.view
      name: site-pages
      description: overridden view
      query { kind: section }
      }

      {
      type: mxg.view
      name: leaf-pages
      query { kind: annex }
      }

      {
      type: mxg.parameter
      name: edition
      type: string
      default: "1"
      }

      {
      type: mxg.transform
      name: fold-amendments
      }

      {
      type: mxg.projection
      name: demo-pages
      select { kind: section }
      compose { order: spine }

      {
      type: mxg.emit
      kind: site-spa
      destination: _site
      path_template: "{slug}.html"
      }
      }
      }
    SEL
    write(dir, "data.yaml", "title: Demo\n")
    File.join(dir, "build.sel")
  end

  def yaml_config(dir)
    write(dir, "base.yml", <<~YML)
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
    YML
    write(dir, "build.yml", <<~YML)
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
    YML
    write(dir, "data.yaml", "title: Demo\n")
    File.join(dir, "build.yml")
  end

  it "loads the same graph from Selagraph and YAML config documents" do
    Dir.mktmpdir("mxg-selagraph-config") do |dir|
      sel = NextGraph::GraphConfigLoader.new([sel_config(dir)])
      yml = NextGraph::GraphConfigLoader.new([yaml_config(dir)])
      expect(sel.strict?).to be(true)
      expect(sel.inputs.map(&:id)).to eq(yml.inputs.map(&:id))
      expect(sel.views.map { |v| [v.name, v.description, v.query] })
        .to eq(yml.views.map { |v| [v.name, v.description, v.query] })
      expect(sel.layouts.map { |l| [l.name, l.strategy, l.path_template] })
        .to eq(yml.layouts.map { |l| [l.name, l.strategy, l.path_template] })
      expect(sel.profiles.map { |p| [p.name, p.kind, p.source, p.options] })
        .to eq(yml.profiles.map { |p| [p.name, p.kind, p.source, p.options] })
      expect(sel.site.base_url).to eq(yml.site.base_url)
      expect(sel.site.redirects.map { |r| [r.from, r.to, r.status] })
        .to eq(yml.site.redirects.map { |r| [r.from, r.to, r.status] })
      expect(sel.variants.to_h).to eq(yml.variants.to_h)
      expect(sel.parameters.map { |p| [p.name, p.default] })
        .to eq(yml.parameters.map { |p| [p.name, p.default] })
      expect(sel.transforms.map(&:name)).to eq(yml.transforms.map(&:name))
      expect(sel.projections.map do |p|
        [p.name, p.select.kind, p.compose.order, p.emits.map(&:kind)]
      end).to eq(yml.projections.map do |p|
        [p.name, p.select.kind, p.compose.order, p.emits.map(&:kind)]
      end)
    end
  end

  it "validates and builds the same artifact as the YAML config" do
    Dir.mktmpdir("mxg-selagraph-build") do |dir|
      sel_dir = File.join(dir, "sel")
      yml_dir = File.join(dir, "yml")
      FileUtils.mkdir_p([sel_dir, yml_dir])
      sel_path = sel_config(sel_dir)
      yml_path = yaml_config(yml_dir)
      sel_out = File.join(dir, "sel-out")
      yml_out = File.join(dir, "yml-out")
      NextGraph::Build.new([sel_path], out_root: sel_out, cache: false).run
      NextGraph::Build.new([yml_path], out_root: yml_out, cache: false).run
      expect(File.binread(File.join(sel_out, "out", "data.adoc")))
        .to eq(File.binread(File.join(yml_out, "out", "data.adoc")))
    end
  end

  it "reports a malformed Selagraph config as a GraphConfigError" do
    Dir.mktmpdir("mxg-selagraph-invalid") do |dir|
      path = write(dir, "bad.sel", "= not a config\n")
      expect { NextGraph::GraphConfigLoader.new([path]) }
        .to raise_error(NextGraph::GraphConfigError, /expected a top-level/)
    end
  end
  it "validates, plans and builds a multi-file Selagraph pilot like its YAML twin" do
    Dir.mktmpdir("mxg-selagraph-multifile") do |dir|
      sel_dir = File.join(dir, "sel")
      yml_dir = File.join(dir, "yml")
      FileUtils.mkdir_p([sel_dir, yml_dir])
      [sel_dir, yml_dir].each { |d| write(d, "data.yaml", "title: Demo\n") }
      sel_input = write(sel_dir, "input.sel", <<~SEL)
        {
        type: mxg.config
        schema_version: "1"
        id: pilot-input

        {
        type: mxg.data-source
        id: data
        file: data.yaml
        kind: "file:yaml"
        }
        }
      SEL
      write(sel_dir, "processes.sel", <<~SEL)
        {
        type: mxg.config
        schema_version: "1"
        id: pilot-processes

        {
        type: mxg.model
        id: out
        kind: "file:metanorma+adoc"
        }

        {
        type: mxg.process
        id: render
        processor: datastruct
        method: data2text
        input { data: data }
        output: out
        }
        }
      SEL
      write(sel_dir, "output.sel", <<~SEL)
        {
        type: mxg.config
        schema_version: "1"
        id: pilot-output

        {
        type: mxg.output
        id: out
        processor: files
        method: write
        input { model: out }
        args { destination: out }
        }
        }
      SEL
      yml_input = write(yml_dir, "input.yml", <<~YML)
        schema_version: "1"
        id: pilot-input
        data_sources:
          - {id: data, file: data.yaml, kind: file:yaml}
      YML
      write(yml_dir, "processes.yml", <<~YML)
        schema_version: "1"
        id: pilot-processes
        models:
          - {id: out, kind: file:metanorma+adoc}
        processes:
          - id: render
            processor: datastruct
            method: data2text
            input: {data: data}
            output: out
      YML
      write(yml_dir, "output.yml", <<~YML)
        schema_version: "1"
        id: pilot-output
        outputs:
          - id: out
            processor: files
            method: write
            input: {model: out}
            args: {destination: out}
      YML

      sel_resolver = NextGraph::GraphResolver.new([sel_input])
      yml_resolver = NextGraph::GraphResolver.new([yml_input])
      expect(NextGraph::GraphValidator.new(sel_resolver).diagnostics).to eq([])
      sel_plan = NextGraph::GraphPlan.new(resolver: sel_resolver, dag: sel_resolver.dag,
                                          config_paths: [sel_input])
      yml_plan = NextGraph::GraphPlan.new(resolver: yml_resolver, dag: yml_resolver.dag,
                                          config_paths: [yml_input])
      normalize_plan = lambda do |plan|
        report = JSON.parse(plan.render_json)
        report = report.reject { |key, _| %w[config source_root out_root].include?(key) }
        %w[nodes processes artifacts].each do |key|
          report[key] = report[key].map { |entry| entry.reject { |k, _| k == "origin" } }
        end
        report
      end
      expect(normalize_plan.call(sel_plan)).to eq(normalize_plan.call(yml_plan))

      sel_out = File.join(dir, "sel-out")
      yml_out = File.join(dir, "yml-out")
      NextGraph::Build.new([sel_input], out_root: sel_out, cache: false).run
      NextGraph::Build.new([yml_input], out_root: yml_out, cache: false).run
      expect(File.binread(File.join(sel_out, "out", "data.adoc")))
        .to eq(File.binread(File.join(yml_out, "out", "data.adoc")))
    end
  end

  it "composes Selagraph config files through an include directive" do
    require "ceradoc"
    begin
      probe = Ceradoc::Selagraph.parse("include \"base.sel\"\n")
    rescue StandardError
      probe = nil
    end
    include_block = probe &&
      probe.blocks.find do |block|
        block.class.name == "Ceradoc::Selagraph::Model::Include"
      end
    skip "ceradoc Selagraph include directive unavailable" unless include_block

    Dir.mktmpdir("mxg-selagraph-include") do |dir|
      write(dir, "base.sel", <<~SEL)
        {
        type: mxg.config
        schema_version: "1"
        id: base

        {
        type: mxg.view
        name: site-pages
        query { kind: document }
        }
        }
      SEL
      child = write(dir, "child.sel", <<~SEL)
        include "base.sel"

        {
        type: mxg.config
        schema_version: "1"
        id: child

        {
        type: mxg.data-source
        id: data
        file: data.yaml
        kind: "file:yaml"
        }
        }
      SEL
      write(dir, "data.yaml", "title: Demo\n")
      loader = NextGraph::GraphConfigLoader.new([child])
      expect(loader.views.map(&:name)).to include("site-pages")
      expect(loader.inputs.map(&:id)).to eq(["data"])
    end
  end

end

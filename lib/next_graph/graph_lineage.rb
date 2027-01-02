# frozen_string_literal: true

require "json"
require "psych"
require "date"
require "fileutils"

module NextGraph
  # The artifact lineage record — what each output was built from: the exact
  # node set (with variants), the projection definition (rendering
  # configuration hash, view/layout/output, profile versions), the engine
  # version, the inputs' content hashes, the diagnostics summary and the
  # artifact's checksum. Written per artifact under build/lineage/.
  class GraphLineage
    SCHEMA_VERSION = "1"

    VARIANT_FIELDS = %w[edition locale script language stage amendment
                        direction].freeze

    attr_reader :resolver, :workspace, :store, :artifacts, :diagnostics,
                :strict, :history

    def initialize(resolver:, workspace:, store:, artifacts:,
                   diagnostics: [], strict: false, history: nil)
      @resolver = resolver
      @workspace = workspace
      @store = store
      @artifacts = Array(artifacts)
      @diagnostics = Array(diagnostics)
      @strict = strict == true
      @history = history
    end

    # write one record per artifact under dir; returns the records keyed by
    # artifact id
    def write_all(dir)
      FileUtils.mkdir_p(dir)
      @artifacts.each_with_object({}) do |artifact, records|
        record = record_for(artifact)
        json = JSON.pretty_generate(record)
        path = File.join(dir, "#{artifact.id}.json")
        unless File.file?(path) && File.read(path) == json
          File.write(path, json)
        end
        records[artifact.id] = record
      end
    end

    def record_for(artifact)
      graph_model = collection_graph_model(artifact)
      nodes = graph_model ? collection_nodes(graph_model) : model_tree_nodes(artifact)
      {
        "schema_version" => SCHEMA_VERSION,
        "artifact" => artifact_record(artifact),
        "engine" => engine_record,
        "projection" => projection_record(artifact),
        "inputs" => inputs_record(artifact),
        "node_set" => {
          "source" => graph_model ? "collection-graph" : "model-tree",
          "count" => nodes.size,
          "nodes" => nodes,
        },
        "diagnostics" => diagnostics_record,
      }
    end

    private

    def artifact_record(artifact)
      {
        "id" => artifact.id,
        "kind" => artifact.kind,
        "destination" => artifact.destination,
        "files" => artifact.file_records,
        "checksum" => artifact.checksum,
      }
    end

    def engine_record
      @engine_record ||= {
        "name" => "mxg",
        "version" => VERSION,
        "schema_version" => SCHEMA_VERSION,
      }
    end

    def inputs_record(artifact)
      artifact.output.required_targets.filter_map do |ref|
        model = @store[ref]
        if model
          {
            "target" => ref.to_s,
            "kind" => model.kind.to_s,
            "sha256" => GraphCanonical.model_sha256(model),
          }
        else
          record = history_record(ref)
          next unless record && record.sha256

          {
            "target" => ref.to_s,
            "kind" => record.kind,
            "sha256" => record.sha256,
          }
        end
      end
    end

    # the rendering configuration projection (when the output reads one)
    def projection_record(artifact)
      config_path = configuration_path(artifact)
      emission = GraphCanonical.value(artifact.model.emission || upstream_emission(artifact))
      config = config_path ? load_yaml(config_path) : nil
      config = {} unless config.is_a?(Hash)
      config_value = GraphCanonical.value(config)
      output_name = emission ? emission["output"].to_s : artifact.id
      output_config = Array(config_value["outputs"]).find do |output|
        output["name"].to_s == output_name.to_s
      end
      output_config ||= Array(config_value["outputs"]).find do |output|
        output["destination"].to_s == artifact.destination.to_s
      end
      profile_name = output_config && output_config["profile"]
      profile = Array(config_value["profiles"]).find do |item|
        item["name"].to_s == profile_name.to_s
      end
      profile = GraphLock.profile_record(profile)
      {
        "definition" => {
          "configuration" => config_path ? {
            "path" => config_path,
            "sha256" => GraphCanonical.file_sha256(config_path),
          } : nil,
          "collection" => config_value["collection"],
          "edition" => config_value["edition"],
          "view" => (emission && emission["view"]) || output_config&.fetch("view", nil),
          "layout" => (emission && emission["layout"]) || output_config&.fetch("layout", nil),
          "output" => output_name,
          "profile" => profile,
        }.compact,
        "config" => config_hashes,
        "output" => {
          "id" => artifact.output.id.to_s,
          "processor" => artifact.output.processor.name.to_s,
          "method" => artifact.output.method.name.to_s,
          "inputs" => GraphCanonical.value(artifact.output.input),
          "args" => GraphCanonical.value(artifact.output.args),
        },
      }
    end

    # the rendering configuration path of the artifact: the configuration
    # input of the artifact's process (found through the upstream target
    # graph, not only the output's direct input)
    def configuration_path(artifact)
      upstream_processes(artifact).each do |process|
        value = process.input["configuration"]
        refs = value.is_a?(Array) ? value : [value]
        refs.compact.each do |ref|
          model = @store[ref.to_s]
          path = model&.path
          path = history_record(ref)&.path if path.nil?
          next unless path && File.file?(path)

          return path
        end
      end
      nil
    end

    # the output emission that produced the artifact: the emission of the
    # built upstream model (s4-site, …), when the output writes it
    def upstream_emission(artifact)
      upstream_refs(artifact).each do |ref|
        model = @store[ref]
        emission = model ? model.emission : history_record(ref)&.emission
        return emission if emission
      end
      nil
    end

    # every target upstream of the artifact in the resolved target graph
    # (the output's target and each process input port's targets,
    # transitively), in breadth-first order
    def upstream_refs(artifact)
      @upstream_refs ||= {}
      @upstream_refs[artifact.id] ||= begin
        refs = []
        seen = {}
        queue = artifact.output.required_targets.map(&:to_s)
        until queue.empty?
          ref = queue.shift
          next if seen[ref]

          seen[ref] = true
          refs << ref
          target = @resolver.target(ref)
          producer = target&.producer
          queue.concat(producer.required_targets.map(&:to_s)) if producer
        end
        refs
      end
    end

    # every model upstream of the artifact, when still in the store
    def upstream_models(artifact)
      @upstream_models ||= {}
      @upstream_models[artifact.id] ||= upstream_refs(artifact).filter_map do |ref|
        @store[ref]
      end
    end

    def history_record(ref)
      @history&.record(ref)
    end

    def upstream_processes(artifact)
      @upstream_processes ||= {}
      @upstream_processes[artifact.id] ||= upstream_refs(artifact).filter_map do |ref|
        @resolver.target(ref)&.producer
      end
    end

    def config_hashes
      @config_hashes ||= @resolver.config_document_paths.map do |path|
        { "path" => path, "sha256" => GraphCanonical.path_sha256(path) }
      end
    end

    def load_yaml(path)
      @loaded_yaml ||= {}
      return @loaded_yaml[path] if @loaded_yaml.key?(path)

      @loaded_yaml[path] = Psych.safe_load(
        File.read(path), permitted_classes: [Date, Time], aliases: false
      )
    rescue Psych::Exception, SystemCallError
      @loaded_yaml[path] = nil
    end

    def collection_graph_model(artifact)
      upstream_models(artifact).find do |model|
        collection_graph?(model.content)
      end
    end

    def collection_graph?(content)
      return false unless defined?(Metanorma::Document::Collection::Graph)

      content.is_a?(Metanorma::Document::Collection::Graph)
    end

    def collection_nodes(model)
      model.content.nodes.map do |node|
        variant = node.variant
        variant_hash = {}
        if variant
          VARIANT_FIELDS.each do |field|
            value = variant.public_send(field).to_s
            variant_hash[field] = value unless value.empty?
          end
        end
        {
          "id" => node.id.to_s,
          "kind" => node.kind.to_s,
          "title" => node.title.to_s,
          "canonical" => node.identity&.canonical.to_s,
          "aliases" => Array(node.identity&.aliases),
          "variant" => variant_hash,
          "payload_ref" => node.payload&.ref.to_s,
        }
      end
    end

    def model_tree_nodes(artifact)
      nodes = []
      artifact.output.required_targets.each do |ref|
        model = @store[ref]
        if model
          collect_tree_nodes(model, nodes)
        else
          nodes.concat(Array(history_record(ref)&.tree_nodes))
        end
      end
      nodes.uniq { |node| [node["id"], node["kind"]] }
    end

    def collect_tree_nodes(model, nodes)
      nodes << { "id" => model.id.to_s, "kind" => model.kind.to_s }
      model.children.each do |child|
        collect_tree_nodes(child, nodes) if child.is_a?(GraphObject)
      end
    end

    def diagnostics_record
      @diagnostics_record ||= begin
        report = GraphDiagnosticReport.new(
          diagnostics: @diagnostics, config_paths: [], strict: @strict
        )
        unresolved = @diagnostics.count do |diagnostic|
          diagnostic.code == "mxg:link/unresolved-need"
        end
        {
          "summary" => report.counts,
          "codes" => @diagnostics.map(&:code).uniq.sort,
          "unresolved_needs" => unresolved,
          "policy" => @strict ? "strict" : "standard",
        }
      end
    end
  end
end

# frozen_string_literal: true

require "json"

module NextGraph
  module Agent
    # Loads the agent protocol documents — graph snapshots (the typed
    # snapshot mapping, a normalized graph.json, or a native Collection
    # graph), typed queries, projection definitions, revision pins, profile
    # mappings and structured request JSON — from files or inline YAML/JSON
    # text. Every failure is an AgentError with a namespaced diagnostic code.
    module Loader
      INVALID_GRAPH = "mxg:agent/invalid-graph"
      INVALID_QUERY = "mxg:agent/invalid-query"
      INVALID_DEFINITION = "mxg:agent/invalid-definition"
      INVALID_PIN = "mxg:agent/invalid-pin"
      INVALID_REQUEST = "mxg:agent/invalid-request"

      module_function

      def load_graph(path)
        text = read_file(path, label: "graph", code: INVALID_GRAPH)
        data = parse_document(text, label: "graph", code: INVALID_GRAPH, path: path)
        graph_from_data(data)
      end

      # accept the typed GraphSnapshot mapping, the normalized graph.json
      # (Graph object interface + edges) or a native Collection::Graph
      def graph_from_data(data, label: "graph")
        unless data.is_a?(Hash)
          raise AgentError.new("#{label}: expected a mapping", code: INVALID_GRAPH)
        end
        return GraphSnapshot.from_hash(data) if snapshot_data?(data)
        return graph_json_snapshot(data) if graph_json_data?(data)

        collection_graph_snapshot(data, label)
      rescue Lutaml::Model::Error => e
        raise AgentError.new("#{label}: #{e.message}", code: INVALID_GRAPH)
      end

      def load_query(source)
        text = document_text(source, label: "query", code: INVALID_QUERY)
        data = parse_document(text, label: "query", code: INVALID_QUERY)
        unless data.is_a?(Hash)
          raise AgentError.new("query: expected a mapping", code: INVALID_QUERY)
        end
        Projection::Query.from_hash(data)
      rescue Lutaml::Model::Error => e
        raise AgentError.new("query: #{e.message}", code: INVALID_QUERY)
      end

      def load_definition(path)
        text = read_file(path, label: "definition", code: INVALID_DEFINITION)
        data = parse_document(text, label: "definition",
                                    code: INVALID_DEFINITION, path: path)
        unless data.is_a?(Hash)
          raise AgentError.new("definition: expected a mapping",
                               code: INVALID_DEFINITION)
        end
        Projection::Definition.from_hash(data)
      rescue Lutaml::Model::Error => e
        raise AgentError.new("definition: #{e.message}", code: INVALID_DEFINITION)
      end

      def load_pin(path)
        text = read_file(path, label: "pin", code: INVALID_PIN)
        data = parse_document(text, label: "pin", code: INVALID_PIN, path: path)
        unless data.is_a?(Hash)
          raise AgentError.new("pin: expected a mapping", code: INVALID_PIN)
        end
        Projection::RevisionPin.from_hash(data)
      rescue Lutaml::Model::Error => e
        raise AgentError.new("pin: #{e.message}", code: INVALID_PIN)
      end

      def load_profiles(names: [], path: nil)
        profiles = {}
        if path
          data = parse_document(
            read_file(path, label: "profiles", code: INVALID_REQUEST),
            label: "profiles", code: INVALID_REQUEST, path: path,
          )
          unless data.is_a?(Hash)
            raise AgentError.new("profiles: expected a mapping",
                                 code: INVALID_REQUEST)
          end
          data.each { |name, value| profiles[name.to_s] = value }
        end
        Array(names).each { |name| profiles[name.to_s] ||= {} }
        profiles
      end

      def load_request(path)
        text = if path.to_s == "-"
                 $stdin.read
               else
                 read_file(path, label: "request", code: INVALID_REQUEST)
               end
        data = parse_document(text, label: "request", code: INVALID_REQUEST,
                                    path: path)
        unless data.is_a?(Hash)
          raise AgentError.new("request: expected a mapping",
                               code: INVALID_REQUEST)
        end
        request_from_data(data, base_dir: request_base_dir(path))
      rescue Lutaml::Model::Error => e
        raise AgentError.new("request: #{e.message}", code: INVALID_REQUEST)
      end

      # --- graph shapes ----------------------------------------------------

      def snapshot_data?(data)
        nodes = data["nodes"]
        return false unless nodes.is_a?(Array)
        return true if data.key?("name")

        nodes.any? { |node| node.is_a?(Hash) && node.key?("address") }
      end

      def graph_json_data?(data)
        return true if data["edges"].is_a?(Array)

        nodes = data["nodes"]
        nodes.is_a?(Array) && !nodes.empty? &&
          nodes.all? { |node| node.is_a?(Hash) && node.key?("attributes") } &&
          nodes.none? { |node| node.key?("identity") }
      end

      def graph_json_snapshot(data)
        nodes = Array(data["nodes"]).map do |node|
          GraphObject.new(
            id: node["id"], kind: node["kind"],
            attributes: GraphRecord.from(node["attributes"] || {}),
            content: node["content"], attach_to: node["attach_to"],
            aliases: node["aliases"],
          )
        end
        relations = Array(data["edges"]).map do |edge|
          RelationRecord.new(
            type: edge["type"], from: edge["from"], to: edge["to"],
            role: edge["role"], order: edge["order"],
          )
        end
        GraphSnapshot.from_nodes(nodes, name: data["collection"],
                                        relations: relations)
      rescue ArgumentError => e
        raise AgentError.new("graph: #{e.message}", code: INVALID_GRAPH)
      end

      def collection_graph_snapshot(data, label)
        require "metanorma/document" unless defined?(Metanorma::Document::Collection::Graph)
        graph = Metanorma::Document::Collection::Graph.from_json(
          JSON.generate(data)
        )
        GraphSnapshot.from_graph(graph)
      rescue Lutaml::Model::Error, JSON::GeneratorError => e
        raise AgentError.new("#{label}: #{e.message}", code: INVALID_GRAPH)
      end

      # --- request normalisation -------------------------------------------

      def request_from_data(data, base_dir:)
        Request.new(
          schema_version: (data["schema_version"] || Request::SCHEMA_VERSION).to_s,
          operation: data["operation"],
          target: data["target"],
          pin: request_model(data["pin"], Projection::RevisionPin, "pin"),
          query: request_model(data["query"], Projection::Query, "query"),
          definition: request_model(data["definition"],
                                    Projection::Definition, "definition"),
          parameters: request_hash(data["parameters"], "parameters"),
          profiles: request_hash(data["profiles"], "profiles"),
          formula: request_model(data["formula"],
                                 Projection::Formula::FormulaNode, "formula"),
          environment: request_hash(data["environment"], "environment"),
          contract: request_model(data["contract"],
                                  Projection::Formula::EvaluationContract,
                                  "contract"),
          graph: request_graph(data["graph"], base_dir),
          before_graph: request_graph(data["before"], base_dir),
          after_graph: request_graph(data["after"], base_dir),
        )
      end

      def request_model(value, klass, label)
        case value
        when nil then nil
        when klass then value
        when Hash then klass.from_hash(value)
        else
          raise AgentError.new("request #{label}: expected a mapping",
                               code: INVALID_REQUEST)
        end
      end

      def request_hash(value, label)
        case value
        when nil then nil
        when Hash then value
        else
          raise AgentError.new("request #{label}: expected a mapping",
                               code: INVALID_REQUEST)
        end
      end

      def request_graph(value, base_dir)
        case value
        when nil then nil
        when GraphSnapshot then value
        when String
          load_graph(File.expand_path(value, base_dir))
        when Hash
          graph_from_data(value, label: "request graph")
        else
          raise AgentError.new(
            "request graph: expected a snapshot mapping or graph file path",
            code: INVALID_REQUEST,
          )
        end
      end

      def request_base_dir(path)
        value = path.to_s
        return Dir.pwd if value == "-" || !File.file?(value)

        File.dirname(File.expand_path(value))
      end

      # --- document parsing ------------------------------------------------

      def document_text(source, label:, code:)
        value = source.to_s
        return read_file(value, label: label, code: code) if File.file?(value)

        value
      end

      def read_file(path, label:, code:)
        File.read(path)
      rescue SystemCallError => e
        raise AgentError.new(
          "#{label} file cannot be read: #{path}: #{e.message}", code: code
        )
      end

      def parse_document(text, label:, code: INVALID_REQUEST, path: nil)
        JSON.parse(text)
      rescue JSON::ParserError
        parse_yaml(text, label: label, code: code, path: path)
      end

      def parse_yaml(text, label:, code:, path: nil)
        require "yaml"
        require "date"
        YAML.safe_load(text, permitted_classes: [Date, Time], aliases: true)
      rescue Psych::Exception => e
        location = path ? " (#{path})" : ""
        raise AgentError.new(
          "#{label}#{location}: invalid YAML/JSON: #{e.message}", code: code
        )
      end
    end
  end
end

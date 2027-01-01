# frozen_string_literal: true

require "json"
require "fileutils"

module NextGraph
  module Projection
    # The projection result cache (#17): one content-addressed entry per
    # evaluated projection, keyed by Evaluation#cache_key (the definition
    # hash, parameter bindings, resolved profiles and the selected/composed
    # node content hashes). A clean evaluation (no diagnostics) is stored as
    # its canonical report; on a later build with the same key the cached
    # OutputModel, lineage and summary are hydrated without re-running the
    # derive/label/present/emit stages. Evaluations that report diagnostics
    # are never cached and are re-evaluated on every build.
    #
    # Entries live under <build>/cache/projections/<key>.json. A corrupt,
    # truncated, mismatched or foreign entry is ignored — never deleted —
    # and counted in `invalid_reads`; the next build recomputes and rewrites
    # it from a fresh evaluation.
    class ResultCache
      SCHEMA_VERSION = "1"
      KEY_PATTERN = /\A[0-9a-f]{64}\z/.freeze

      attr_reader :dir, :enabled, :invalid_reads, :hits, :misses

      def initialize(dir, enabled: true)
        @dir = dir
        @enabled = enabled == true
        @invalid_reads = 0
        @hits = 0
        @misses = 0
      end

      def enabled?
        @enabled
      end

      def entry_path(key)
        File.join(@dir, "#{key}.json")
      end

      # read one cache entry for `key`; returns the hydrated Evaluation or
      # nil when absent, disabled, invalid or mismatched
      def read(key, declaration:, graph_id:)
        return nil unless enabled?

        key = key.to_s
        return nil unless KEY_PATTERN.match?(key)

        path = entry_path(key)
        unless File.file?(path)
          @misses += 1
          return nil
        end

        data = parse_entry(path)
        unless valid_entry?(data, key)
          @invalid_reads += 1
          @misses += 1
          return nil
        end

        evaluation = hydrate(data["report"], declaration, graph_id)
        unless evaluation.cache_key.to_s == key
          @invalid_reads += 1
          @misses += 1
          return nil
        end

        @hits += 1
        evaluation
      rescue ArgumentError, NoMethodError, TypeError, KeyError
        @invalid_reads += 1
        @misses += 1
        nil
      end

      # write one evaluation keyed by `key`; true when stored
      def write(key, evaluation)
        return false unless enabled?

        key = key.to_s
        return false unless KEY_PATTERN.match?(key)

        FileUtils.mkdir_p(@dir)
        payload = {
          "schema_version" => SCHEMA_VERSION,
          "key" => key,
          "report" => GraphCanonical.value(evaluation.report),
        }
        write_atomic(entry_path(key), JSON.pretty_generate(payload))
        true
      rescue SystemCallError
        false
      end

      # remove only entries this cache wrote (own schema/key/report)
      def clear
        return unless File.directory?(@dir)

        Dir.children(@dir).each do |name|
          next unless name.end_with?(".json")

          path = File.join(@dir, name)
          next unless File.file?(path)

          File.delete(path) if own_entry?(parse_entry(path))
        end
      end

      def stats
        {
          "enabled" => enabled?,
          "hits" => @hits,
          "misses" => @misses,
          "invalid" => @invalid_reads,
        }
      end

      private

      def write_atomic(path, content)
        temp = "#{path}.tmp-#{Process.pid}-#{Thread.current.object_id}"
        File.write(temp, content)
        File.rename(temp, path)
      end

      def own_entry?(data)
        data.is_a?(Hash) &&
          data["schema_version"] == SCHEMA_VERSION &&
          data["key"].is_a?(String) &&
          data["report"].is_a?(Hash)
      end

      def parse_entry(path)
        JSON.parse(File.read(path))
      rescue JSON::ParserError, SystemCallError
        nil
      end

      def valid_entry?(data, key)
        own_entry?(data) &&
          data["key"] == key &&
          data["report"]["output_model"].is_a?(Hash) &&
          data["report"]["lineage"].is_a?(Hash)
      end

      # hydrate the stored report back into an Evaluation over the live
      # OutputModel value objects; cached evaluations are clean (no
      # diagnostics) by construction
      def hydrate(report, declaration, graph_id)
        output_model = hydrate_output_model(report["output_model"])
        parameters = output_model.parameters || {}
        result = Result.new(
          output_model: output_model,
          diagnostics: [],
          lineage: report["lineage"] || {},
          parameters: parameters,
        )
        Evaluation.new(declaration: declaration, graph_id: graph_id,
                       result: result)
      end

      def hydrate_output_model(data)
        OutputModel.new(
          name: data["name"],
          schema_version: data["schema_version"],
          entries: Array(data["entries"]).map { |entry| hydrate_entry(entry) },
          emissions: Array(data["emissions"]).map do |emission|
            hydrate_emission(emission)
          end,
          label: data["label"],
          presentations: Array(data["presentations"]),
          parameters: data["parameters"] || {},
          fidelity: data["fidelity"],
          stages: Array(data["stages"]),
          amendments: data["amendments"],
          locale_variants: data["locale_variants"],
          formulas: data["formulas"],
        )
      end

      def hydrate_entry(data)
        entry = Entry.new(
          id: data["id"], kind: data["kind"], family: data["family"],
          address: data["address"], title: data["title"],
          variant: data["variant"] || {},
          aliases: Array(data["aliases"]),
          content_hash: data["content_hash"],
          attributes: data["attributes"] || {},
          ancestors: Array(data["ancestors"]),
          relations: Array(data["relations"]),
        )
        (data["derived"] || {}).each do |key, value|
          entry.set_derived(key, value)
        end
        entry
      end

      def hydrate_emission(data)
        Emission.new(
          kind: data["kind"], layout: data["layout"],
          destination: data["destination"], profile: data["profile"],
          path_template: data["path_template"],
          routes: Array(data["routes"]).map do |route|
            Route.new(entry_id: route["entry_id"], path: route["path"])
          end,
        )
      end
    end
  end
end

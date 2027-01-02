# frozen_string_literal: true

module NextGraph
  module Projection
    # One selected view entry of the OutputModel: the node's stable
    # identity/address, kind/family, title, variant, aliases, attributes,
    # derived context (ancestors) and typed relations, plus the derived
    # stage's additions.
    class Entry
      attr_reader :id, :kind, :family, :address, :title, :variant, :aliases,
                  :content_hash, :attributes, :ancestors, :relations, :derived

      def initialize(id:, kind:, family:, address:, title:, variant:,
                     aliases: [], content_hash: nil, attributes: {},
                     ancestors: [], relations: [])
        @id = id.to_s
        @kind = kind.to_s
        @family = family.to_s
        @address = address.to_s
        @title = title.to_s
        @variant = variant || {}
        @aliases = Array(aliases).map(&:to_s)
        @content_hash = content_hash
        @attributes = attributes || {}
        @ancestors = Array(ancestors)
        @relations = Array(relations)
        @derived = {}
      end

      def append_derived(key, item)
        list = (@derived[key.to_s] ||= [])
        list << item
        list
      end

      def set_derived(key, value)
        @derived[key.to_s] = value
      end

      def variant_value(field)
        @variant[field.to_s].to_s
      end

      def report
        {
          "id" => @id,
          "kind" => @kind,
          "family" => @family,
          "address" => @address,
          "title" => @title,
          "variant" => @variant,
          "aliases" => @aliases,
          "content_hash" => @content_hash,
          "attributes" => @attributes,
          "ancestors" => @ancestors,
          "relations" => @relations,
          "derived" => @derived,
        }.compact
      end
    end

    # One route of an emission: the entry id and the path the layout gives
    # it.
    class Route
      attr_reader :entry_id, :path

      def initialize(entry_id:, path:)
        @entry_id = entry_id.to_s
        @path = path.to_s
      end

      def report
        { "entry_id" => @entry_id, "path" => @path }
      end
    end

    # One emission of the projection (emit stage): an artifact kind, its
    # layout/destination/profile and the route assigned to every entry. One
    # projection definition emits several artifact kinds from the same
    # entries.
    class Emission
      attr_reader :kind, :layout, :destination, :profile, :path_template,
                  :routes

      def initialize(kind:, layout:, destination:, profile: nil,
                     path_template: nil, routes: [])
        @kind = kind.to_s
        @layout = layout.to_s
        @destination = destination
        @profile = profile
        @path_template = path_template
        @routes = Array(routes)
      end

      def entry_ids
        @routes.map(&:entry_id)
      end

      def report
        {
          "kind" => @kind,
          "layout" => @layout,
          "destination" => @destination,
          "profile" => @profile,
          "path_template" => @path_template,
          "routes" => @routes.map(&:report),
        }.compact
      end
    end

    # The canonical OutputModel the projection evaluates to: the selected
    # entries, the emissions, the label/presentation bindings, the bound
    # parameters, the fidelity contract and the stages applied. Serializers
    # are pure OutputModel → bytes and never read the graph.
    class OutputModel
      SCHEMA_VERSION = "1"

      attr_reader :name, :schema_version, :entries, :emissions, :label,
                  :presentations, :parameters, :fidelity, :stages,
                  :amendments, :locale_variants, :formulas

      def initialize(name:, entries: [], emissions: [], label: nil,
                     presentations: [], parameters: {}, fidelity: nil,
                     stages: [], schema_version: SCHEMA_VERSION,
                     amendments: nil, locale_variants: nil, formulas: nil)
        @name = name.to_s
        @schema_version = schema_version.to_s
        @entries = Array(entries)
        @emissions = Array(emissions)
        @label = label
        @presentations = Array(presentations)
        @parameters = parameters || {}
        @fidelity = fidelity
        @stages = Array(stages)
        @amendments = amendments
        @locale_variants = locale_variants
        @formulas = formulas
      end

      def entries_for(emission_kind)
        emission = @emissions.find { |item| item.kind == emission_kind.to_s }
        return [] unless emission

        ids = emission.entry_ids
        @entries.select { |entry| ids.include?(entry.id) }
      end

      # deterministic identity of the OutputModel (same inputs → identical
      # checksum)
      def checksum
        GraphCanonical.digest(report)
      end

      def report
        {
          "schema_version" => @schema_version,
          "name" => @name,
          "entries" => @entries.map(&:report),
          "emissions" => @emissions.map(&:report),
          "label" => @label,
          "presentations" => @presentations,
          "parameters" => @parameters,
          "fidelity" => @fidelity,
          "stages" => @stages,
          "amendments" => @amendments,
          "locale_variants" => @locale_variants,
          "formulas" => @formulas,
        }.compact
      end
    end

    # The evaluation result: the OutputModel, the diagnostics and the
    # lineage record (definition hash, parameters, profiles, node set,
    # emissions).
    class Result
      attr_reader :output_model, :diagnostics, :lineage, :parameters

      def initialize(output_model:, diagnostics: [], lineage: {},
                     parameters: {})
        @output_model = output_model
        @diagnostics = Array(diagnostics)
        @lineage = lineage
        @parameters = parameters
      end

      def valid?
        @diagnostics.none?(&:error?)
      end

      def passed?(strict: false)
        valid? && (!strict || @diagnostics.none?(&:warning?))
      end

      def report
        {
          "output_model" => @output_model.report,
          "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
          "lineage" => @lineage,
        }
      end
    end
  end
end

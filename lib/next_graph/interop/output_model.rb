# frozen_string_literal: true

module NextGraph
  module Interop
    # RDF term rendering helpers shared by the interop serializers: map an
    # expanded IRI to a CURIE when one of the mapping vocabularies covers it
    # (longest namespace wins, then prefix alphabetically), and collect the
    # prefixes actually used by a set of IRIs.
    module Terms
      module_function

      def prefix_for(iri, vocabularies)
        value = iri.to_s
        candidates = vocabularies.each_with_object([]) do |(prefix, namespace), list|
          prefix_value = prefix.to_s
          namespace_value = namespace.to_s
          next if prefix_value.empty? || namespace_value.empty?
          next unless value.start_with?(namespace_value)

          local = value.delete_prefix(namespace_value)
          next if local.empty? || local.match?(%r{[/#?\s:]})

          list << [prefix_value, namespace_value]
        end
        candidates.sort_by { |prefix, namespace| [-namespace.length, prefix] }.first
      end

      def curie(iri, vocabularies)
        match = prefix_for(iri, vocabularies)
        return iri.to_s unless match

        "#{match[0]}:#{iri.to_s.delete_prefix(match[1])}"
      end

      def used_prefixes(iris, vocabularies)
        Array(iris).compact.filter_map { |iri| prefix_for(iri, vocabularies)&.first }.uniq.sort
      end
    end

    # An IRI object term (an RDF resource reference).
    class IriTerm
      attr_reader :iri

      def initialize(iri:)
        @iri = iri.to_s
      end

      def iri?
        true
      end

      def literal?
        false
      end

      def sort_key
        [1, @iri]
      end

      def report
        { "type" => "iri", "value" => @iri }
      end
    end

    # A literal object term: its lexical value, optional datatype IRI and
    # optional language tag (mutually exclusive in RDF).
    class Literal
      attr_reader :value, :datatype, :language

      def initialize(value:, datatype: nil, language: nil)
        @value = value.to_s
        @datatype = datatype.to_s.empty? ? nil : datatype.to_s
        @language = language.to_s.empty? ? nil : language.to_s
        @datatype = nil if @language
      end

      def iri?
        false
      end

      def literal?
        true
      end

      def sort_key
        [0, @value, @datatype.to_s, @language.to_s]
      end

      def report
        {
          "type" => "literal",
          "value" => @value,
          "datatype" => @datatype,
          "language" => @language,
        }.compact
      end
    end

    # One RDF statement (subject IRI, predicate IRI, object term).
    class Triple
      attr_reader :subject, :predicate, :object

      def initialize(subject:, predicate:, object:)
        @subject = subject.to_s
        @predicate = predicate.to_s
        @object = object
      end

      def sort_key
        [@subject, @predicate, @object.sort_key]
      end

      def report
        {
          "subject" => @subject,
          "predicate" => @predicate,
          "object" => @object.report,
        }
      end
    end

    # One mapped resource of the interop OutputModel: its subject IRI, its
    # RDF types (in declaration order) and its property triples (sorted
    # deterministically), plus the projection entry ids it was mapped from
    # (locale/edition variants of the same address merge into one resource).
    class Resource
      attr_reader :iri, :types, :triples, :source_ids

      def initialize(iri:, types: [], triples: [], source_ids: [])
        @iri = iri.to_s
        @types = Array(types).map(&:to_s).reject(&:empty?).uniq
        @triples = Array(triples).sort_by(&:sort_key)
        @source_ids = Array(source_ids).map(&:to_s).uniq.sort
      end

      def report
        {
          "iri" => @iri,
          "types" => @types,
          "triples" => @triples.map(&:report),
          "source_ids" => @source_ids,
        }.compact
      end
    end

    # The interop OutputModel: deterministic resources (sorted by subject
    # IRI), the flat triple list and the resolved vocabulary prefixes. The
    # serializers are pure OutputModel → bytes.
    class OutputModel
      SCHEMA_VERSION = "1"

      attr_reader :name, :resources, :vocabularies, :schema_version, :definition

      def initialize(name: nil, resources: [], vocabularies: {},
                     schema_version: SCHEMA_VERSION, definition: nil)
        @name = name.to_s
        @schema_version = schema_version.to_s
        @resources = Array(resources).sort_by(&:iri)
        @vocabularies = vocabularies || {}
        @definition = definition
      end

      def triples
        @resources.flat_map(&:triples)
      end

      def resource_for(iri)
        @resources.find { |resource| resource.iri == iri.to_s }
      end

      def report
        {
          "schema_version" => @schema_version,
          "name" => @name,
          "vocabularies" => @vocabularies,
          "resources" => @resources.map(&:report),
        }.compact
      end

      def checksum
        GraphCanonical.digest(report)
      end
    end

    # The interop evaluation result: the OutputModel, the diagnostics and
    # the lineage record (mapping digest, counts).
    class Result
      attr_reader :output_model, :diagnostics, :lineage

      def initialize(output_model:, diagnostics: [], lineage: {})
        @output_model = output_model
        @diagnostics = Array(diagnostics)
        @lineage = lineage
      end

      def valid?
        @diagnostics.none?(&:error?)
      end

      def passed?(strict: false)
        valid? && (!strict || @diagnostics.none?(&:warning?))
      end

      def emit(format: "json-ld")
        Interop.emit(@output_model, format: format)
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

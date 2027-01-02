# frozen_string_literal: true

module NextGraph
  module Interop
    # One interop artifact emitted through the registered artifact kind: the
    # artifact kind name, its output format, the rendered bytes, the
    # evaluation diagnostics and the lineage record — the executor-facing
    # view of an interop output.
    class Emission
      attr_reader :kind, :format, :bytes, :diagnostics, :lineage

      def initialize(kind:, format:, bytes:, diagnostics: [], lineage: {})
        @kind = kind.to_s
        @format = format.to_s
        @bytes = bytes.to_s
        @diagnostics = Array(diagnostics)
        @lineage = lineage || {}
      end

      def valid?
        @diagnostics.none?(&:error?)
      end

      def checksum
        GraphCanonical.digest(@bytes)
      end

      def byte_length
        @bytes.bytesize
      end

      def report
        {
          "kind" => @kind,
          "format" => @format,
          "checksum" => checksum,
          "bytes" => byte_length,
          "valid" => valid?,
          "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
          "lineage" => @lineage,
        }
      end
    end

    # The interop emission pipeline API: evaluates an interop mapping over
    # a projection result/OutputModel (or entries) and emits it through the
    # registered interop artifact kinds (interop-jsonld, interop-turtle,
    # interop-ntriples). This is the callable surface for a pipeline step or
    # executor without editing the CLI: emit one kind or all kinds, getting
    # typed Emission results with bytes, checksum, diagnostics and lineage.
    class Emitter
      KINDS = {
        "interop-jsonld" => ["json-ld", JsonLdSerializer],
        "interop-turtle" => ["turtle", TurtleSerializer],
        "interop-ntriples" => ["ntriples", NTriplesSerializer],
      }.freeze

      ALIASES = {
        "json-ld" => "interop-jsonld",
        "jsonld" => "interop-jsonld",
        "json_ld" => "interop-jsonld",
        "turtle" => "interop-turtle",
        "ttl" => "interop-turtle",
        "ntriples" => "interop-ntriples",
        "n-triples" => "interop-ntriples",
        "nt" => "interop-ntriples",
      }.freeze

      attr_reader :result, :definition

      def initialize(projection: nil, definition:, entries: nil, output_model: nil)
        @definition = Definition.coerce(definition)
        @result = Interop.evaluate(
          projection: projection, definition: @definition, entries: entries,
          output_model: output_model
        )
      end

      def valid?
        @result.valid?
      end

      def diagnostics
        @result.diagnostics
      end

      # emit one interop artifact kind through its registered artifact kind
      def emit(kind: "interop-jsonld", asset_files: {})
        name = self.class.artifact_kind_name(kind)
        Interop.register!
        artifact_kind = ArtifactKinds.lookup(name)
        if artifact_kind.nil?
          raise ArgumentError, "no artifact kind registered for #{name.inspect}"
        end

        bytes = artifact_kind.emit(@result.output_model, asset_files: asset_files)
        Emission.new(
          kind: name, format: KINDS.fetch(name).first, bytes: bytes,
          diagnostics: @result.diagnostics, lineage: @result.lineage
        )
      end

      # emit every interop artifact kind (JSON-LD, Turtle, N-Triples)
      def emit_all(asset_files: {})
        KINDS.keys.map { |name| emit(kind: name, asset_files: asset_files) }
      end

      def self.artifact_kind_name(value)
        text = value.to_s.downcase
        return text if KINDS.key?(text)

        mapped = ALIASES[text]
        return mapped unless mapped.nil?

        raise ArgumentError,
              "unknown interop artifact kind #{value.inspect} " \
              "(supported: #{KINDS.keys.join(', ')})"
      end
    end
  end
end

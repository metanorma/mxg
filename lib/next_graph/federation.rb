# frozen_string_literal: true

require "digest"
require "json"
require "net/http"
require "time"
require "uri"
require "lutaml/model"

module NextGraph
  # Interop projections live and vocabulary federation (#56).
  #
  # `LiveSource` is a typed reference to an external vocabulary/registry
  # (Glossarist, QUDT, SKOS, JSON-LD/RDF/ODRL/cito, external identifier
  # schemes): its format kind, transport protocol, URI, vocabulary,
  # identifier prefix and edition. `Adapter` is the fetch protocol: an
  # adapter fetches records for a `FetchRequest` from a live source;
  # `StubAdapter` serves an in-memory registry for offline use and tests.
  # `VocabularyFederation` resolves a federated identifier across the
  # configured sources and vocabularies, returning a typed `Resolution`
  # and GraphDiagnostic findings.
  #
  # `InteropOutput` and its `InteropStatement`s carry the live interop
  # mappings (JSON-LD graph over SKOS / QUDT / ODRL / cito predicates);
  # `Federation.render_interop` emits the deterministic JSON-LD document
  # and `Federation.publish` records the per-release `Publication` with
  # the artifact checksum.
  module Federation
    SCHEMA_VERSION = "1"

    class Error < GraphError
      DEFAULT_CODE = "mxg:federation/error"
    end

    # A typed reference to a live external source/vocabulary registry.
    class LiveSource < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :kind, :string
      attribute :protocol, :string
      attribute :uri, :string
      attribute :media_type, :string
      attribute :vocabulary, :string
      attribute :prefix, :string
      attribute :identifier_pattern, :string
      attribute :edition, :string

      key_value do
        map "id", to: :id
        map "kind", to: :kind
        map "protocol", to: :protocol
        map "uri", to: :uri
        map "media_type", to: :media_type
        map "vocabulary", to: :vocabulary
        map "prefix", to: :prefix
        map "identifier_pattern", to: :identifier_pattern
        map "edition", to: :edition
      end

      def matches?(identifier)
        value = identifier.to_s
        pref = prefix.to_s
        return true if !pref.empty? && value.start_with?(pref)

        pattern = identifier_pattern.to_s
        return false if pattern.empty?

        Regexp.new(pattern).match?(value)
      rescue RegexpError
        false
      end

      def to_report
        {
          "id" => id,
          "kind" => kind,
          "protocol" => protocol,
          "uri" => uri,
          "media_type" => media_type,
          "vocabulary" => vocabulary,
          "prefix" => prefix,
          "identifier_pattern" => identifier_pattern,
          "edition" => edition,
        }.compact
      end
    end

    # A vocabulary/registry declaration: its identifiers, prefix and the
    # live sources that serve it.
    class Vocabulary < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :name, :string
      attribute :kind, :string
      attribute :uri, :string
      attribute :identifier_prefix, :string
      attribute :source_ids, :string, collection: true

      key_value do
        map "id", to: :id
        map "name", to: :name
        map "kind", to: :kind
        map "uri", to: :uri
        map "prefix", to: :identifier_prefix
        map "sources", to: :source_ids
      end

      def matches?(identifier)
        pref = identifier_prefix.to_s
        !pref.empty? && identifier.to_s.start_with?(pref)
      end

      def to_report
        {
          "id" => id,
          "name" => name,
          "kind" => kind,
          "uri" => uri,
          "prefix" => identifier_prefix,
          "sources" => Array(source_ids),
        }.compact
      end
    end

    # One fetched federated record: a concept/unit/external identifier.
    class Record < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :source_id, :string
      attribute :vocabulary, :string
      attribute :kind, :string
      attribute :label, :string
      attribute :notation, :string
      attribute :definition, :string
      attribute :uri, :string
      attribute :edition, :string
      attribute :deprecated, :boolean

      key_value do
        map "id", to: :id
        map "source", to: :source_id
        map "vocabulary", to: :vocabulary
        map "kind", to: :kind
        map "label", to: :label
        map "notation", to: :notation
        map "definition", to: :definition
        map "uri", to: :uri
        map "edition", to: :edition
        map "deprecated", to: :deprecated
      end

      def to_report
        {
          "id" => id,
          "source" => source_id,
          "vocabulary" => vocabulary,
          "kind" => kind,
          "label" => label,
          "notation" => notation,
          "definition" => definition,
          "uri" => uri,
          "edition" => edition,
          "deprecated" => deprecated,
        }.compact
      end
    end

    # The fetch request: the source, the identifier (blank = the source's
    # whole record set) and an optional edition.
    class FetchRequest < Lutaml::Model::Serializable
      attribute :source_id, :string
      attribute :identifier, :string
      attribute :edition, :string

      key_value do
        map "source", to: :source_id
        map "identifier", to: :identifier
        map "edition", to: :edition
      end
    end

    # The fetch result: the matching records for the request.
    class FetchResult < Lutaml::Model::Serializable
      attribute :source_id, :string
      attribute :identifier, :string
      attribute :records, Record, collection: true
      attribute :fetched_at, :string

      key_value do
        map "source", to: :source_id
        map "identifier", to: :identifier
        map "records", to: :records
        map "fetched_at", to: :fetched_at
      end
    end

    # The pluggable fetch protocol: an adapter fetches records from a
    # live source for a FetchRequest and returns a typed FetchResult.
    class Adapter
      def fetch(_source, _request)
        raise NotImplementedError, "#{self.class}#fetch is not implemented"
      end
    end

    # The offline stub adapter: serves records registered in memory,
    # matching the source id, identifier (when given) and edition.
    class StubAdapter < Adapter
      attr_reader :records

      def initialize(records: [], fetched_at: nil)
        @records = Array(records)
        @fetched_at = fetched_at
      end

      def add(record)
        unless record.is_a?(Record)
          raise ArgumentError, "stub adapter records must be Federation::Record, got #{record.class}"
        end

        @records << record
        record
      end

      def fetch(source, request)
        selected = @records.select do |record|
          record.source_id.to_s == source.id.to_s &&
            (request.identifier.to_s.empty? ||
              record.id.to_s == request.identifier.to_s) &&
            (request.edition.to_s.empty? ||
              record.edition.to_s.empty? ||
              record.edition.to_s == request.edition.to_s)
        end
        FetchResult.new(
          source_id: source.id,
          identifier: request.identifier,
          records: selected,
          fetched_at: @fetched_at || Time.now.utc.iso8601,
        )
      end
    end

    # The shared JSON-records fetch behavior of the file and HTTP adapters:
    # fetch loads the records from the source, matches source id, identifier
    # (when given) and edition (when the record declares one), and returns a
    # FetchResult.
    class JsonRecordsAdapter < Adapter
      attr_reader :fetched_at

      def initialize(fetched_at: nil)
        @fetched_at = fetched_at
      end

      def fetch(source, request)
        records = load_records(source)
        selected = records.select do |record|
          record.source_id.to_s == source.id.to_s &&
            (request.identifier.to_s.empty? ||
              record.id.to_s == request.identifier.to_s) &&
            (request.edition.to_s.empty? ||
              record.edition.to_s.empty? ||
              record.edition.to_s == request.edition.to_s)
        end
        FetchResult.new(
          source_id: source.id,
          identifier: request.identifier,
          records: selected,
          fetched_at: @fetched_at || Time.now.utc.iso8601,
        )
      end

      private

      def build_record(entry, source)
        record = Record.from_hash(entry)
        record.source_id = source.id if record.source_id.to_s.empty?
        record.vocabulary = source.vocabulary if record.vocabulary.to_s.empty?
        record
      end

      def parse_entries(content, location)
        parsed = JSON.parse(content)
        entries = parsed.is_a?(Hash) ? parsed["records"] : parsed
        unless entries.is_a?(Array)
          raise Error.new(
            "source #{location} must be a JSON array of records or " \
            "{\"records\": [...]}",
            code: "mxg:federation/malformed-source",
          )
        end

        entries
      rescue JSON::ParserError => e
        raise Error.new("source #{location} is malformed: #{e.message}",
                        code: "mxg:federation/malformed-source")
      end

      def malformed_error(location, error)
        Error.new("source #{location} is malformed: #{error.message}",
                  code: "mxg:federation/malformed-source")
      end
    end

    # A file-backed adapter for live sources published as a local JSON
    # document (protocol "file"). The source URI is a filesystem path or a
    # `file://` URI; the document is either a JSON array of
    # Federation::Record objects or `{"records": [...]}`. Records without a
    # source or vocabulary inherit the source's id and vocabulary, and
    # matching follows StubAdapter (identifier when given, edition when the
    # record declares one).
    class FileAdapter < JsonRecordsAdapter
      attr_reader :fetched_at

      def initialize(fetched_at: nil)
        @fetched_at = fetched_at
      end

      private

      def load_records(source)
        uri = source.uri.to_s.strip
        if uri.empty?
          raise Error.new("source #{source.id.inspect} has no file uri",
                          code: "mxg:federation/missing-uri")
        end

        path = uri.sub(%r{\Afile://}, "")
        unless File.file?(path)
          raise Error.new("source file #{path} does not exist",
                          code: "mxg:federation/source-unreadable")
        end

        entries = parse_entries(File.read(path), "file #{path}")
        entries.map { |entry| build_record(entry, source) }
      rescue Lutaml::Model::Error => e
        raise malformed_error("file #{path}", e)
      end
    end

    # A network adapter for live sources published as an HTTP(S) JSON
    # document (protocol "http" or "https"): the source URI is fetched with
    # Net::HTTP GET (optional headers, open/read timeouts), and the document
    # is the same JSON array or `{"records": [...]}` shape as the file
    # adapter. Non-2xx responses raise `mxg:federation/http-error`, network
    # failures `mxg:federation/source-unreadable`, and malformed documents
    # `mxg:federation/malformed-source`; a `VocabularyFederation#resolve`
    # reports any of them as `mxg:federation/fetch-failed`.
    class HttpAdapter < JsonRecordsAdapter
      attr_reader :fetched_at, :open_timeout, :read_timeout, :headers

      def initialize(open_timeout: 10, read_timeout: 30, headers: {},
                     fetched_at: nil)
        @open_timeout = open_timeout
        @read_timeout = read_timeout
        @headers = headers || {}
        @fetched_at = fetched_at
      end

      private

      def load_records(source)
        uri = parse_uri(source)
        response = request(uri, source)
        unless response.is_a?(Net::HTTPSuccess)
          raise Error.new(
            "source #{source.id.inspect} at #{uri} returned HTTP #{response.code}",
            code: "mxg:federation/http-error",
          )
        end

        entries = parse_entries(response.body.to_s, uri.to_s)
        entries.map { |entry| build_record(entry, source) }
      rescue Error
        raise
      rescue Lutaml::Model::Error => e
        raise malformed_error(uri.to_s, e)
      rescue StandardError => e
        raise Error.new(
          "source #{source.id.inspect} at #{uri} could not be fetched: #{e.message}",
          code: "mxg:federation/source-unreadable",
        )
      end

      def parse_uri(source)
        raw = source.uri.to_s.strip
        if raw.empty?
          raise Error.new("source #{source.id.inspect} has no http uri",
                          code: "mxg:federation/missing-uri")
        end

        uri = URI.parse(raw)
        unless uri.is_a?(URI::HTTP) && !uri.host.to_s.empty?
          raise Error.new(
            "source #{source.id.inspect} uri #{raw.inspect} is not an http(s) URL",
            code: "mxg:federation/invalid-uri",
          )
        end

        uri
      rescue URI::InvalidURIError => e
        raise Error.new(
          "source #{source.id.inspect} uri #{raw.inspect} is invalid: #{e.message}",
          code: "mxg:federation/invalid-uri",
        )
      end

      def request(uri, _source = nil)
        http = http_client(uri)
        get = Net::HTTP::Get.new(uri.request_uri)
        headers.each { |key, value| get[key.to_s] = value.to_s }
        get["Accept"] = "application/json" if get["Accept"].nil?
        http.request(get)
      end

      def http_client(uri)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = open_timeout
        http.read_timeout = read_timeout
        http
      end
    end

    # A SPARQL 1.1 network adapter for live vocabulary endpoints (protocol
    # "sparql"): posts the configured query to the source URI's endpoint
    # with `Accept: application/sparql-results+json` and maps each result
    # binding (`id`, `label`, `notation`, `definition`, `uri`, `kind`,
    # `edition`, `deprecated`, `source`, `vocabulary`) to a
    # Federation::Record. Matching/identifier/edition filtering is the same
    # as the other adapters. The query is a fixed string or a callable
    # receiving the source; `prefixes` are prepended as PREFIX declarations.
    class SparqlAdapter < HttpAdapter
      RECORD_VARIABLES = %w[
        id source vocabulary kind label notation definition uri edition
        deprecated
      ].freeze

      attr_reader :query, :prefixes

      def initialize(query:, prefixes: {}, **options)
        super(**options)
        @query = query
        @prefixes = prefixes || {}
      end

      private

      def request(uri, source = nil)
        text = query_text(source)
        if text.strip.empty?
          raise Error.new("source #{source&.id.inspect} has an empty SPARQL query",
                          code: "mxg:federation/invalid-query")
        end

        http = http_client(uri)
        post = Net::HTTP::Post.new(uri.request_uri)
        headers.each { |key, value| post[key.to_s] = value.to_s }
        post["Accept"] = "application/sparql-results+json" if post["Accept"].nil?
        post["Content-Type"] = "application/x-www-form-urlencoded"
        post.body = URI.encode_www_form(query: text)
        http.request(post)
      end

      def query_text(source)
        base = if @query.is_a?(Proc)
                 @query.call(source).to_s
               else
                 @query.to_s
               end
        lines = @prefixes.map do |prefix, iri|
          "PREFIX #{prefix}: <#{iri}>"
        end
        lines.empty? ? base : "#{lines.join("\n")}\n#{base}"
      end

      def parse_entries(content, location)
        parsed = JSON.parse(content)
        bindings = parsed.is_a?(Hash) &&
          parsed["results"].is_a?(Hash) &&
          parsed["results"]["bindings"]
        unless bindings.is_a?(Array)
          raise Error.new(
            "source #{location} is not a SPARQL JSON results document",
            code: "mxg:federation/malformed-source",
          )
        end

        bindings.filter_map { |binding| sparql_entry(binding) }
      rescue JSON::ParserError => e
        raise Error.new("source #{location} is malformed: #{e.message}",
                        code: "mxg:federation/malformed-source")
      end

      def sparql_entry(binding)
        return nil unless binding.is_a?(Hash)

        entry = {}
        RECORD_VARIABLES.each do |variable|
          cell = binding[variable]
          next unless cell.is_a?(Hash)

          value = cell["value"].to_s
          next if value.empty?

          entry[variable] = if variable == "deprecated"
                              %w[true 1].include?(value.downcase)
                            else
                              value
                            end
        end
        return nil if entry["id"].to_s.empty?

        entry
      end
    end

    # A JSON-LD / SKOS network adapter for live vocabulary documents
    # (protocol "json-ld"): fetches the JSON-LD document over HTTP and maps
    # each `@graph` node (or a single node document) to a
    # Federation::Record — `@id`, `@type` as kind, SKOS/RDFS/QUDT
    # prefLabel/rdfs:label as label, skos:notation/qudt:symbol as notation,
    # skos:definition/rdfs:comment as definition, owl:deprecated and optional
    # explicit source/vocabulary/edition/kind keys.
    class JsonLdAdapter < HttpAdapter
      SKOS = "http://www.w3.org/2004/02/skos/core#"
      RDFS = "http://www.w3.org/2000/01/rdf-schema#"
      QUDT = "http://qudt.org/schema/qudt/"
      OWL = "http://www.w3.org/2002/07/owl#"

      LABEL_KEYS = [
        "skos:prefLabel", "#{SKOS}prefLabel",
        "rdfs:label", "#{RDFS}label",
        "schema:name", "http://schema.org/name",
      ].freeze
      NOTATION_KEYS = [
        "skos:notation", "#{SKOS}notation",
        "qudt:symbol", "#{QUDT}symbol", "symbol",
      ].freeze
      DEFINITION_KEYS = [
        "skos:definition", "#{SKOS}definition",
        "rdfs:comment", "#{RDFS}comment",
        "description", "definition",
      ].freeze

      private

      def parse_entries(content, location)
        parsed = JSON.parse(content)
        nodes = jsonld_nodes(parsed, location)
        entries = nodes.filter_map { |node| jsonld_entry(node) }
        if entries.empty? && !nodes.empty?
          raise Error.new(
            "source #{location} has no JSON-LD nodes with an @id",
            code: "mxg:federation/malformed-source",
          )
        end

        entries
      rescue JSON::ParserError => e
        raise Error.new("source #{location} is malformed: #{e.message}",
                        code: "mxg:federation/malformed-source")
      end

      def jsonld_nodes(parsed, location)
        case parsed
        when Array
          parsed
        when Hash
          if parsed["@graph"].is_a?(Array)
            parsed["@graph"]
          elsif parsed["@id"]
            [parsed]
          else
            raise Error.new(
              "source #{location} is not a JSON-LD document (@graph/@id missing)",
              code: "mxg:federation/malformed-source",
            )
          end
        else
          raise Error.new("source #{location} is not a JSON-LD document",
                          code: "mxg:federation/malformed-source")
        end
      end

      def jsonld_entry(node)
        return nil unless node.is_a?(Hash)

        id = scalar_text(node["@id"]) || scalar_text(node["id"])
        return nil if id.to_s.empty?

        entry = { "id" => id.to_s, "uri" => id.to_s }
        label = first_text(node, LABEL_KEYS)
        entry["label"] = label if label
        notation = first_text(node, NOTATION_KEYS)
        entry["notation"] = notation if notation
        definition = first_text(node, DEFINITION_KEYS)
        entry["definition"] = definition if definition
        type = scalar_text(node["@type"]) || scalar_text(node["kind"])
        entry["kind"] = type if type
        deprecated = node["owl:deprecated"] || node["#{OWL}deprecated"] ||
          node["deprecated"]
        unless deprecated.nil?
          entry["deprecated"] =
            deprecated == true || deprecated.to_s == "true"
        end
        %w[source vocabulary edition kind].each do |key|
          value = scalar_text(node[key])
          entry[key] = value unless value.to_s.empty?
        end
        entry
      end

      def first_text(node, keys)
        keys.each do |key|
          text = scalar_text(node[key])
          return text unless text.to_s.empty?
        end
        nil
      end

      def scalar_text(value)
        case value
        when nil then nil
        when Array
          value.each do |item|
            text = scalar_text(item)
            return text unless text.to_s.empty?
          end
          nil
        when Hash
          scalar_text(value["@value"]) || scalar_text(value["@id"])
        else
          value.to_s
        end
      end
    end

    # The result of resolving a federated identifier: resolved (one
    # record), unresolved, ambiguous (several records) or error (fetch or
    # adapter failure), with the source and typed diagnostics.
    class Resolution
      STATUSES = %i[resolved unresolved ambiguous error].freeze

      attr_reader :identifier, :status, :records, :source, :vocabulary,
                  :diagnostics

      def initialize(identifier:, status:, records: [], source: nil,
                     vocabulary: nil, diagnostics: [])
        unless STATUSES.include?(status)
          raise ArgumentError, "unknown federation resolution status #{status.inspect}"
        end

        @identifier = identifier.to_s
        @status = status
        @records = Array(records)
        @source = source
        @vocabulary = vocabulary
        @diagnostics = Array(diagnostics)
      end

      def record
        records.first
      end

      def resolved?
        status == :resolved
      end

      def unresolved?
        status == :unresolved
      end

      def ambiguous?
        status == :ambiguous
      end

      def error?
        status == :error
      end

      def to_report
        {
          "identifier" => identifier,
          "status" => status.to_s,
          "source" => source&.id.to_s,
          "vocabulary" => vocabulary.to_s.empty? ? nil : vocabulary.to_s,
          "record" => record&.to_hash,
          "records" => records.map(&:to_hash),
          "diagnostics" => diagnostics.map do |diagnostic|
            {
              "severity" => diagnostic.severity,
              "code" => diagnostic.code,
              "message" => diagnostic.message,
            }
          end,
        }.compact
      end
    end

    # The vocabulary federation: resolves external identifiers across the
    # registered live sources (and declared vocabularies) using the
    # adapter registered for each source protocol.
    class VocabularyFederation
      attr_reader :sources, :vocabularies, :adapters

      def initialize(sources: [], vocabularies: [], adapters: {})
        @sources = Array(sources).dup
        @vocabularies = Array(vocabularies).dup
        @adapters = {}
        adapters.each do |protocol, adapter|
          @adapters[protocol.to_s] = adapter
        end
      end

      def add_source(source)
        unless source.is_a?(LiveSource)
          raise ArgumentError, "sources must be Federation::LiveSource, got #{source.class}"
        end

        @sources << source
        source
      end

      def add_vocabulary(vocabulary)
        unless vocabulary.is_a?(Vocabulary)
          raise ArgumentError, "vocabularies must be Federation::Vocabulary, got #{vocabulary.class}"
        end

        @vocabularies << vocabulary
        vocabulary
      end

      def register_adapter(protocol, adapter)
        unless adapter.is_a?(Adapter)
          raise ArgumentError, "adapters must be Federation::Adapter, got #{adapter.class}"
        end

        @adapters[protocol.to_s] = adapter
      end

      def adapter_for(source)
        unless source.is_a?(LiveSource)
          raise ArgumentError, "source must be Federation::LiveSource, got #{source.class}"
        end

        @adapters[source.protocol.to_s]
      end

      def find_source(source)
        return source if source.is_a?(LiveSource)

        if source.is_a?(String) || source.is_a?(Symbol)
          found = @sources.find { |item| item.id.to_s == source.to_s }
          return found if found
        end

        raise ArgumentError,
              "source must be a Federation::LiveSource or a known source id, got #{source.inspect}"
      end

      # fetch records from one live source; raises Error when the source
      # is unknown or has no registered adapter
      def fetch(source:, identifier:, edition: nil)
        resolved_source = find_source(source)
        adapter = adapter_for(resolved_source)
        unless adapter
          raise Error.new(
            "no adapter is registered for protocol #{resolved_source.protocol.inspect} " \
            "of source #{resolved_source.id.inspect}",
            code: "mxg:federation/no-adapter",
          )
        end

        request = FetchRequest.new(
          source_id: resolved_source.id,
          identifier: identifier.to_s,
          edition: (edition || resolved_source.edition).to_s,
        )
        adapter.fetch(resolved_source, request)
      end

      # resolve an identifier across the federated sources
      def resolve(identifier, vocabulary: nil, edition: nil)
        value = identifier.to_s
        vocab_id = vocabulary_to_id(vocabulary)
        matches = matching_sources(value, vocab_id)
        diagnostics = []
        if matches.empty?
          diagnostics << diagnostic(
            "no live source matches identifier #{value.inspect}",
            code: "mxg:federation/unresolved-identifier",
            params: { "identifier" => value },
          )
          return Resolution.new(identifier: value, status: :unresolved,
                                vocabulary: vocab_id, diagnostics: diagnostics)
        end

        found = []
        matches.each do |source|
          adapter = adapter_for(source)
          unless adapter
            diagnostics << diagnostic(
              "no adapter is registered for protocol #{source.protocol.inspect} " \
              "of source #{source.id.inspect}",
              code: "mxg:federation/no-adapter",
              params: { "source" => source.id.to_s, "protocol" => source.protocol.to_s },
            )
            next
          end
          request = FetchRequest.new(
            source_id: source.id,
            identifier: value,
            edition: (edition || source.edition).to_s,
          )
          begin
            result = adapter.fetch(source, request)
          rescue StandardError => e
            diagnostics << diagnostic(
              "fetch from source #{source.id.inspect} failed: #{e.message}",
              code: "mxg:federation/fetch-failed",
              params: { "source" => source.id.to_s, "identifier" => value },
            )
            next
          end
          Array(result.records).each { |record| found << [source, record] }
        end

        if found.empty?
          status = diagnostics.any?(&:error?) ? :error : :unresolved
          if status == :unresolved
            diagnostics << diagnostic(
              "identifier #{value.inspect} was not found in the federated sources",
              code: "mxg:federation/identifier-not-found",
              params: { "identifier" => value },
            )
          end
          return Resolution.new(identifier: value, status: status,
                                vocabulary: vocab_id, diagnostics: diagnostics)
        end

        if found.size > 1
          diagnostics << diagnostic(
            "identifier #{value.inspect} resolved to #{found.size} records",
            code: "mxg:federation/ambiguous-identifier",
            params: { "identifier" => value, "count" => found.size },
          )
          return Resolution.new(
            identifier: value,
            status: :ambiguous,
            records: found.map(&:last),
            vocabulary: vocab_id,
            diagnostics: diagnostics,
          )
        end

        source, record = found.first
        Resolution.new(
          identifier: value,
          status: :resolved,
          records: [record],
          source: source,
          vocabulary: vocab_id || record.vocabulary.to_s,
          diagnostics: diagnostics,
        )
      end

      private

      def vocabulary_to_id(vocabulary)
        return nil if vocabulary.nil?
        return vocabulary.id.to_s if vocabulary.is_a?(Vocabulary)

        vocabulary.to_s
      end

      def matching_sources(identifier, vocabulary_id)
        identifier_vocabularies = @vocabularies.select do |vocabulary|
          vocabulary.matches?(identifier)
        end
        allowed_ids = identifier_vocabularies.flat_map do |vocabulary|
          Array(vocabulary.source_ids).map(&:to_s)
        end
        selected = @sources.select do |source|
          source.matches?(identifier) || allowed_ids.include?(source.id.to_s)
        end
        if vocabulary_id
          known = @vocabularies.find { |vocabulary| vocabulary.id.to_s == vocabulary_id }
          if known
            ids = Array(known.source_ids).map(&:to_s)
            selected = selected.select do |source|
              ids.include?(source.id.to_s) ||
                source.vocabulary.to_s == known.id.to_s
            end
          else
            selected = selected.select do |source|
              source.vocabulary.to_s == vocabulary_id
            end
          end
        end
        selected.sort_by { |source| [-(source.prefix.to_s.length), source.id.to_s] }
      end

      def diagnostic(message, code:, params: nil, severity: GraphDiagnostic::ERROR,
                     remediation: nil)
        GraphDiagnostic.new(
          severity: severity, message: message, code: code,
          channel: "federation", params: params, remediation: remediation,
        )
      end
    end

    # One interop mapping statement of a live interop output: subject,
    # predicate, object (IRI or literal) with datatype/language.
    class InteropStatement < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :subject, :string
      attribute :predicate, :string
      attribute :object, :string
      attribute :object_type, :string
      attribute :datatype, :string
      attribute :language, :string

      key_value do
        map "id", to: :id
        map "subject", to: :subject
        map "predicate", to: :predicate
        map "object", to: :object
        map "object_type", to: :object_type
        map "datatype", to: :datatype
        map "language", to: :language
      end

      def to_report
        {
          "id" => id,
          "subject" => subject,
          "predicate" => predicate,
          "object" => object,
          "object_type" => object_type,
          "datatype" => datatype,
          "language" => language,
        }.compact
      end
    end

    # A live interop output (JSON-LD / RDF / SKOS / QUDT / ODRL / cito):
    # the vocabulary, version and mapped statements of a release.
    class InteropOutput < Lutaml::Model::Serializable
      FORMATS = %w[json-ld rdf skos qudt odrl cito].freeze
      DEFAULT_CONTEXTS = {
        "json-ld" => nil,
        "rdf" => "http://www.w3.org/1999/02/22-rdf-syntax-ns#",
        "skos" => "https://www.w3.org/2004/02/skos/core#",
        "qudt" => "http://qudt.org/schema/qudt/",
        "odrl" => "http://www.w3.org/ns/odrl/2/",
        "cito" => "http://purl.org/spar/cito/",
      }.freeze

      attribute :schema_version, :string
      attribute :id, :string
      attribute :format, :string
      attribute :vocabulary, :string
      attribute :version, :string
      attribute :context, :string, collection: true
      attribute :sources, :string, collection: true
      attribute :statements, InteropStatement, collection: true

      key_value do
        map "schema_version", to: :schema_version
        map "id", to: :id
        map "format", to: :format
        map "vocabulary", to: :vocabulary
        map "version", to: :version
        map "context", to: :context
        map "sources", to: :sources
        map "statements", to: :statements
      end

      def self.default_context(format)
        DEFAULT_CONTEXTS[format.to_s]
      end

      def to_report
        {
          "id" => id,
          "format" => format,
          "vocabulary" => vocabulary,
          "version" => version,
          "context" => Array(context),
          "sources" => Array(sources),
          "statements" => statements.map(&:to_report),
        }.compact
      end
    end

    # A published vocabulary/interop artifact of a release: the format,
    # vocabulary version and the SHA-256 of the rendered document.
    class Publication < Lutaml::Model::Serializable
      attribute :schema_version, :string
      attribute :id, :string
      attribute :vocabulary, :string
      attribute :version, :string
      attribute :format, :string
      attribute :sha256, :string
      attribute :published_at, :string
      attribute :source_ids, :string, collection: true

      key_value do
        map "schema_version", to: :schema_version
        map "id", to: :id
        map "vocabulary", to: :vocabulary
        map "version", to: :version
        map "format", to: :format
        map "sha256", to: :sha256
        map "published_at", to: :published_at
        map "sources", to: :source_ids
      end

      def to_report
        {
          "id" => id,
          "vocabulary" => vocabulary,
          "version" => version,
          "format" => format,
          "sha256" => sha256,
          "published_at" => published_at,
          "sources" => Array(source_ids),
        }.compact
      end
    end

    class << self
      # the JSON-LD document (canonical hash structure) of an interop
      # output: one node per subject, predicates as mapped, literals and
      # IRI references typed, sorted deterministically
      def interop_document(output)
        unless output.is_a?(InteropOutput)
          raise ArgumentError,
                "expected a Federation::InteropOutput, got #{output.class}"
        end
        unless InteropOutput::FORMATS.include?(output.format.to_s)
          raise ArgumentError, "unknown interop format #{output.format.inspect}"
        end

        context = Array(output.context).map(&:to_s).reject(&:empty?)
        if context.empty?
          default = InteropOutput.default_context(output.format)
          context = [default] if default
        end

        nodes = {}
        Array(output.statements).each do |statement|
          subject = statement.subject.to_s
          node = (nodes[subject] ||= { "@id" => subject })
          predicate = statement.predicate.to_s
          value = interop_value(statement)
          if node.key?(predicate)
            existing = node[predicate]
            node[predicate] = existing.is_a?(Array) ? existing + [value] : [existing, value]
          else
            node[predicate] = value
          end
        end

        document = {
          "@id" => output.id.to_s,
          "format" => output.format.to_s,
          "vocabulary" => output.vocabulary.to_s,
          "version" => output.version.to_s,
          "sources" => Array(output.sources).map(&:to_s),
          "@graph" => nodes.keys.sort.map { |key| nodes[key] },
        }
        unless context.empty?
          document["@context"] = context.size == 1 ? context.first : context
        end
        GraphCanonical.sorted(document)
      end

      # the deterministic (canonical JSON) rendered interop document
      def render_interop(output)
        "#{GraphCanonical.json(interop_document(output))}\n"
      end

      # the canonical digest of the interop document
      def interop_digest(output)
        GraphCanonical.digest(interop_document(output))
      end

      # publish an interop output as a release vocabulary artifact
      def publish(output:, published_at: nil, id: nil)
        unless output.is_a?(InteropOutput)
          raise ArgumentError,
                "expected a Federation::InteropOutput, got #{output.class}"
        end

        rendered = render_interop(output)
        time = published_at.is_a?(Time) ? published_at.getutc.iso8601 : published_at
        time ||= Time.now.utc.iso8601
        Publication.new(
          schema_version: SCHEMA_VERSION,
          id: id.to_s.empty? ? "#{output.vocabulary}@#{output.version}" : id.to_s,
          vocabulary: output.vocabulary.to_s,
          version: output.version.to_s,
          format: output.format.to_s,
          sha256: Digest::SHA256.hexdigest(rendered),
          published_at: time,
          source_ids: Array(output.sources).map(&:to_s),
        )
      end

      # whether a publication matches the rendered interop output
      def verify_publication(publication:, output:)
        publication.is_a?(Publication) &&
          output.is_a?(InteropOutput) &&
          publication.format.to_s == output.format.to_s &&
          publication.vocabulary.to_s == output.vocabulary.to_s &&
          publication.version.to_s == output.version.to_s &&
          publication.sha256.to_s == Digest::SHA256.hexdigest(render_interop(output))
      end

      def verify_rendered(publication:, rendered:)
        publication.is_a?(Publication) &&
          publication.sha256.to_s == Digest::SHA256.hexdigest(rendered.to_s)
      end

      private

      def interop_value(statement)
        object_type = statement.object_type.to_s
        if %w[iri id uri].include?(object_type)
          { "@id" => statement.object.to_s }
        else
          literal = { "@value" => statement.object.to_s }
          datatype = statement.datatype.to_s
          literal["@type"] = datatype unless datatype.empty?
          language = statement.language.to_s
          literal["@language"] = language unless language.empty?
          literal
        end
      end
    end
  end
end

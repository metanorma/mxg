# frozen_string_literal: true

require "spec_helper"
require "json"
require "socket"
require "tmpdir"

RSpec.describe NextGraph::Federation do
  def record(id:, source:, vocabulary:, kind: "unit", label:, notation: nil,
             definition: nil, uri: nil, edition: "2.1", deprecated: nil)
    described_class::Record.new(
      id: id, source_id: source, vocabulary: vocabulary, kind: kind,
      label: label, notation: notation, definition: definition, uri: uri,
      edition: edition, deprecated: deprecated,
    )
  end

  def source(id:, kind:, vocabulary:, prefix: nil, pattern: nil,
             protocol: "stub", uri: nil, edition: nil)
    described_class::LiveSource.new(
      id: id, kind: kind, protocol: protocol, uri: uri,
      media_type: "application/ld+json", vocabulary: vocabulary,
      prefix: prefix, identifier_pattern: pattern, edition: edition,
    )
  end

  def statement(id:, subject:, predicate:, object:, object_type: nil,
                datatype: nil, language: nil)
    described_class::InteropStatement.new(
      id: id, subject: subject, predicate: predicate, object: object,
      object_type: object_type, datatype: datatype, language: language,
    )
  end

  describe "typed federation value objects" do
    it "round-trips live sources, records, vocabularies and fetch results through lutaml-model" do
      live_source = source(id: "qudt-repo", kind: "qudt", vocabulary: "qudt",
                           prefix: "qudt:", uri: "https://qudt.org/vocab/unit/",
                           edition: "2.1")
      restored_source = described_class::LiveSource.from_hash(live_source.to_hash)
      expect(restored_source).to eq(live_source)
      expect(restored_source.matches?("qudt:unit:M")).to eq(true)
      expect(restored_source.matches?("glossarist:concept:M")).to eq(false)
      expect(restored_source.to_report["prefix"]).to eq("qudt:")

      stub_record = record(id: "qudt:unit:M", source: "qudt-repo", vocabulary: "qudt",
                           label: "metre", notation: "m", uri: "https://qudt.org/vocab/unit/M")
      restored_record = described_class::Record.from_hash(stub_record.to_hash)
      expect(restored_record).to eq(stub_record)
      expect(restored_record.source_id).to eq("qudt-repo")
      expect(restored_record.to_report["notation"]).to eq("m")

      vocabulary = described_class::Vocabulary.new(
        id: "qudt", name: "QUDT", kind: "qudt", uri: "http://qudt.org/",
        identifier_prefix: "qudt:", source_ids: ["qudt-repo"],
      )
      restored_vocabulary = described_class::Vocabulary.from_hash(vocabulary.to_hash)
      expect(restored_vocabulary).to eq(vocabulary)
      expect(restored_vocabulary.matches?("qudt:unit:M")).to eq(true)
      expect(restored_vocabulary.to_report["prefix"]).to eq("qudt:")

      result = described_class::FetchResult.new(
        source_id: "qudt-repo", identifier: "qudt:unit:M",
        records: [stub_record], fetched_at: "2026-12-30T00:00:00Z",
      )
      restored_result = described_class::FetchResult.from_hash(result.to_hash)
      expect(restored_result.records.map(&:id)).to eq(["qudt:unit:M"])
      expect(restored_result.records.first.label).to eq("metre")
    end
  end

  describe "vocabulary federation" do
    let(:qudt_source) do
      source(id: "qudt-repo", kind: "qudt", vocabulary: "qudt",
             prefix: "qudt:", uri: "https://qudt.org/vocab/unit/", edition: "2.1")
    end
    let(:glossarist_source) do
      source(id: "glossarist-local", kind: "skos", vocabulary: "glossarist",
             prefix: "glossarist:", edition: "2026")
    end
    let(:external_source) do
      source(id: "external-ids", kind: "json-ld", vocabulary: "external",
             pattern: '\Ahttps://example\.org/id/[0-9]+\z')
    end
    let(:stub_records) do
      [
        record(id: "qudt:unit:M", source: "qudt-repo", vocabulary: "qudt",
               label: "metre", notation: "m", definition: "SI base unit of length",
               uri: "https://qudt.org/vocab/unit/M"),
        record(id: "glossarist:concept:metre", source: "glossarist-local",
               vocabulary: "glossarist", kind: "concept", label: "metre",
               definition: "unit of length", edition: "2026"),
        record(id: "https://example.org/id/42", source: "external-ids",
               vocabulary: "external", kind: "identifier", label: "External 42",
               uri: "https://example.org/id/42"),
      ]
    end
    let(:federation) do
      described_class::VocabularyFederation.new(
        sources: [qudt_source, glossarist_source, external_source],
        vocabularies: [
          described_class::Vocabulary.new(
            id: "qudt", name: "QUDT", kind: "qudt",
            identifier_prefix: "qudt:", source_ids: ["qudt-repo"],
          ),
          described_class::Vocabulary.new(
            id: "glossarist", name: "Glossarist", kind: "glossarist",
            identifier_prefix: "glossarist:", source_ids: ["glossarist-local"],
          ),
        ],
        adapters: {
          "stub" => described_class::StubAdapter.new(
            records: stub_records, fetched_at: "2026-12-30T00:00:00Z",
          ),
        },
      )
    end

    it "resolves Glossarist, QUDT and external identifiers through the stub adapter" do
      qudt = federation.resolve("qudt:unit:M")
      expect(qudt).to be_resolved
      expect(qudt.source.id).to eq("qudt-repo")
      expect(qudt.vocabulary).to eq("qudt")
      expect(qudt.record.label).to eq("metre")
      expect(qudt.record.notation).to eq("m")
      expect(qudt.diagnostics).to be_empty
      expect(qudt.to_report["record"]["label"]).to eq("metre")

      glossarist = federation.resolve("glossarist:concept:metre")
      expect(glossarist).to be_resolved
      expect(glossarist.source.id).to eq("glossarist-local")
      expect(glossarist.record.label).to eq("metre")

      external = federation.resolve("https://example.org/id/42")
      expect(external).to be_resolved
      expect(external.record.uri).to eq("https://example.org/id/42")

      filtered = federation.resolve("qudt:unit:M", vocabulary: "qudt")
      expect(filtered).to be_resolved
      expect(federation.resolve("qudt:unit:M", vocabulary: "glossarist"))
        .to be_unresolved
    end

    it "reports unresolved identifiers, missing adapters, fetch failures and ambiguity" do
      missing_record = federation.resolve("qudt:unit:NOPE")
      expect(missing_record).to be_unresolved
      expect(missing_record.diagnostics.map(&:code))
        .to include("mxg:federation/identifier-not-found")

      unknown_source = federation.resolve("unknown:thing")
      expect(unknown_source).to be_unresolved
      expect(unknown_source.diagnostics.map(&:code))
        .to include("mxg:federation/unresolved-identifier")

      http_source = source(id: "qudt-http", kind: "qudt", vocabulary: "qudt",
                           prefix: "qudt2:", protocol: "http")
      no_adapter_federation = described_class::VocabularyFederation.new(
        sources: [http_source],
      )
      no_adapter = no_adapter_federation.resolve("qudt2:unit:M")
      expect(no_adapter).to be_error
      expect(no_adapter.diagnostics.map(&:code)).to include("mxg:federation/no-adapter")
      expect { no_adapter_federation.fetch(source: http_source, identifier: "qudt2:unit:M") }
        .to raise_error(NextGraph::Federation::Error) do |error|
          expect(error.code).to eq("mxg:federation/no-adapter")
        end

      failing_adapter_class = Class.new(NextGraph::Federation::Adapter) do
        def fetch(_source, _request)
          raise "upstream is down"
        end
      end
      failing_source = source(id: "failing", kind: "json-ld", vocabulary: "failing",
                              prefix: "fail:", protocol: "failing")
      failing_federation = described_class::VocabularyFederation.new(
        sources: [failing_source],
        adapters: { "failing" => failing_adapter_class.new },
      )
      failed = failing_federation.resolve("fail:thing")
      expect(failed).to be_error
      expect(failed.diagnostics.map(&:code)).to include("mxg:federation/fetch-failed")
      expect(failed.diagnostics.first.message).to include("upstream is down")

      duplicate_source = source(id: "qudt-mirror", kind: "qudt", vocabulary: "qudt",
                                prefix: "qudt:", protocol: "stub")
      ambiguous_federation = described_class::VocabularyFederation.new(
        sources: [qudt_source, duplicate_source],
        adapters: {
          "stub" => described_class::StubAdapter.new(
            records: [
              record(id: "qudt:unit:M", source: "qudt-repo", vocabulary: "qudt", label: "metre"),
              record(id: "qudt:unit:M", source: "qudt-mirror", vocabulary: "qudt", label: "meter"),
            ],
          ),
        },
      )
      ambiguous = ambiguous_federation.resolve("qudt:unit:M")
      expect(ambiguous).to be_ambiguous
      expect(ambiguous.records.size).to eq(2)
      expect(ambiguous.diagnostics.map(&:code)).to include("mxg:federation/ambiguous-identifier")
    end

    it "matches sources declared through a vocabulary registry and fetches directly" do
      vocabulary = described_class::Vocabulary.new(
        id: "glossarist", name: "Glossarist", kind: "glossarist",
        identifier_prefix: "gl:", source_ids: ["gloss-source"],
      )
      gloss_source = source(id: "gloss-source", kind: "skos",
                            vocabulary: "glossarist", prefix: "")
      record_value = record(id: "gl:concept:1", source: "gloss-source",
                            vocabulary: "glossarist", kind: "concept", label: "metre")
      registry_federation = described_class::VocabularyFederation.new(
        sources: [],
        vocabularies: [],
        adapters: {
          "stub" => described_class::StubAdapter.new(
            records: [record_value], fetched_at: "2026-12-30T00:00:00Z",
          ),
        },
      )
      registry_federation.add_source(gloss_source)
      registry_federation.add_vocabulary(vocabulary)
      expect(registry_federation.sources.size).to eq(1)
      expect(registry_federation.vocabularies.size).to eq(1)

      resolution = registry_federation.resolve("gl:concept:1")
      expect(resolution).to be_resolved
      expect(resolution.record.label).to eq("metre")

      result = registry_federation.fetch(source: "gloss-source", identifier: "gl:concept:1")
      expect(result.records.map(&:id)).to eq(["gl:concept:1"])
      expect(result.fetched_at).to eq("2026-12-30T00:00:00Z")
      expect(registry_federation.adapter_for(gloss_source))
        .to be_a(NextGraph::Federation::StubAdapter)
    end

    it "validates sources, adapters and vocabularies" do
      expect { federation.add_source("not a source") }
        .to raise_error(ArgumentError, /LiveSource/)
      expect { federation.add_vocabulary("not a vocabulary") }
        .to raise_error(ArgumentError, /Vocabulary/)
      expect { federation.register_adapter("stub", Object.new) }
        .to raise_error(ArgumentError, /Adapter/)
      expect { federation.fetch(source: "unknown-source", identifier: "x") }
        .to raise_error(ArgumentError, /known source id/)
      expect { federation.adapter_for(Object.new) }
        .to raise_error(ArgumentError, /LiveSource/)
    end
  end

  describe "live interop outputs" do
    def skos_output
      described_class::InteropOutput.new(
        schema_version: "1",
        id: "glossarist-2026",
        format: "skos",
        vocabulary: "glossarist",
        version: "2026",
        sources: ["glossarist-local"],
        statements: [
          statement(id: "s1", subject: "concept:metre", predicate: "skos:prefLabel",
                    object: "metre", object_type: "literal", language: "en"),
          statement(id: "s2", subject: "concept:metre", predicate: "skos:broader",
                    object: "concept:length", object_type: "iri"),
          statement(id: "s3", subject: "concept:metre", predicate: "skos:altLabel",
                    object: "meter", object_type: "literal", language: "en"),
          statement(id: "s4", subject: "concept:second", predicate: "skos:prefLabel",
                    object: "second", object_type: "literal", language: "en"),
        ],
      )
    end

    it "renders a deterministic JSON-LD graph document" do
      output = skos_output
      document = described_class.interop_document(output)
      expect(document["@context"]).to eq("https://www.w3.org/2004/02/skos/core#")
      expect(document["@id"]).to eq("glossarist-2026")
      expect(document["vocabulary"]).to eq("glossarist")
      expect(document["sources"]).to eq(["glossarist-local"])
      expect(document["@graph"].map { |node| node["@id"] })
        .to eq(["concept:metre", "concept:second"])

      metre = document["@graph"].first
      expect(metre["skos:prefLabel"]).to eq(
        { "@value" => "metre", "@language" => "en" },
      )
      expect(metre["skos:broader"]).to eq({ "@id" => "concept:length" })
      expect(metre["skos:altLabel"]).to eq(
        { "@value" => "meter", "@language" => "en" },
      )

      rendered = described_class.render_interop(output)
      expect(rendered).to end_with("\n")
      expect(JSON.parse(rendered)).to eq(document)
      expect(described_class.render_interop(output)).to eq(rendered)
      expect(described_class.interop_digest(output))
        .to eq(NextGraph::GraphCanonical.digest(document))
      expect(output.to_report["statements"].size).to eq(4)
    end

    it "merges repeated predicates, supports literal datatypes and per-format contexts" do
      output = described_class::InteropOutput.new(
        schema_version: "1", id: "qudt-2.1", format: "qudt",
        vocabulary: "qudt", version: "2.1",
        statements: [
          statement(id: "s1", subject: "unit:M", predicate: "qudt:symbol",
                    object: "m"),
          statement(id: "s2", subject: "unit:M", predicate: "qudt:symbol",
                    object: "metre", language: "en"),
          statement(id: "s3", subject: "unit:M", predicate: "qudt:conversionMultiplier",
                    object: "1.0", object_type: "literal", datatype: "xsd:decimal"),
        ],
      )
      document = described_class.interop_document(output)
      expect(document["@context"]).to eq("http://qudt.org/schema/qudt/")
      node = document["@graph"].first
      expect(node["qudt:symbol"]).to eq(
        [
          { "@value" => "m" },
          { "@value" => "metre", "@language" => "en" },
        ],
      )
      expect(node["qudt:conversionMultiplier"]).to eq(
        { "@value" => "1.0", "@type" => "xsd:decimal" },
      )

      formats = described_class::InteropOutput::FORMATS
      expect(formats).to include("json-ld", "rdf", "skos", "qudt", "odrl", "cito")
      expect(described_class::InteropOutput.default_context("odrl"))
        .to eq("http://www.w3.org/ns/odrl/2/")
      expect(described_class::InteropOutput.default_context("cito"))
        .to eq("http://purl.org/spar/cito/")
      expect(described_class::InteropOutput.default_context("rdf"))
        .to eq("http://www.w3.org/1999/02/22-rdf-syntax-ns#")
      expect(described_class::InteropOutput.default_context("json-ld")).to be_nil
      expect(described_class::InteropOutput.default_context("skos"))
        .to eq("https://www.w3.org/2004/02/skos/core#")

      jsonld = described_class::InteropOutput.new(
        schema_version: "1", id: "plain", format: "json-ld",
        vocabulary: "plain", version: "1",
        statements: [statement(id: "s", subject: "a", predicate: "b", object: "c")],
      )
      expect(described_class.interop_document(jsonld)).not_to have_key("@context")

      custom = described_class::InteropOutput.new(
        schema_version: "1", id: "custom", format: "odrl",
        vocabulary: "odrl", version: "1",
        context: ["https://example.org/odrl-context.jsonld"],
        statements: [statement(id: "s", subject: "a", predicate: "odrl:permission",
                               object: "c", object_type: "id")],
      )
      custom_doc = described_class.interop_document(custom)
      expect(custom_doc["@context"]).to eq("https://example.org/odrl-context.jsonld")
      expect(custom_doc["@graph"].first["odrl:permission"]).to eq({ "@id" => "c" })

      round_trip = described_class::InteropOutput.from_hash(output.to_hash)
      expect(round_trip.statements.size).to eq(3)
      expect(round_trip.format).to eq("qudt")
    end

    it "validates interop inputs and publishes release vocabulary artifacts" do
      output = skos_output
      invalid = described_class::InteropOutput.new(
        id: "bad", format: "unknown-format", vocabulary: "x", version: "1",
      )
      expect { described_class.interop_document(invalid) }
        .to raise_error(ArgumentError, /unknown interop format/)
      expect { described_class.interop_document("not an output") }
        .to raise_error(ArgumentError, /InteropOutput/)
      expect { described_class.render_interop("x") }
        .to raise_error(ArgumentError, /InteropOutput/)
      expect { described_class.publish(output: "x") }
        .to raise_error(ArgumentError, /InteropOutput/)

      publication = described_class.publish(
        output: output, published_at: Time.utc(2026, 12, 30, 12, 0, 0),
      )
      expect(publication.id).to eq("glossarist@2026")
      expect(publication.format).to eq("skos")
      expect(publication.version).to eq("2026")
      expect(publication.source_ids).to eq(["glossarist-local"])
      expect(publication.published_at).to eq("2026-12-30T12:00:00Z")
      expect(publication.sha256)
        .to eq(Digest::SHA256.hexdigest(described_class.render_interop(output)))

      expect(described_class.verify_publication(publication: publication, output: output))
        .to eq(true)
      expect(described_class.verify_rendered(
        publication: publication,
        rendered: described_class.render_interop(output),
      )).to eq(true)
      expect(described_class.verify_rendered(publication: publication, rendered: "{}")).to eq(false)
      expect(described_class.verify_publication(publication: publication, output: nil)).to eq(false)

      changed = described_class::InteropOutput.from_hash(output.to_hash)
      changed.statements.first.object = "metre-updated"
      expect(described_class.verify_publication(publication: publication, output: changed))
        .to eq(false)

      publication_round_trip = described_class::Publication.from_hash(publication.to_hash)
      expect(publication_round_trip.sha256).to eq(publication.sha256)
      expect(publication.to_report["format"]).to eq("skos")
    end
  end

  describe "file-backed live source adapter" do
    it "fetches records from a local JSON file and resolves across federated sources" do
      Dir.mktmpdir("mxg-federation") do |dir|
        path = File.join(dir, "qudt-units.json")
        File.write(path, JSON.pretty_generate([
          { "id" => "qudt:unit:M", "kind" => "unit", "label" => "metre",
            "notation" => "m", "uri" => "https://qudt.org/vocab/unit/M",
            "edition" => "2.1" },
          { "id" => "qudt:unit:KG", "kind" => "unit", "label" => "kilogram",
            "notation" => "kg", "edition" => "2.1" },
        ]))
        file_source = source(id: "qudt-file", kind: "qudt", vocabulary: "qudt",
                             prefix: "qudt:", protocol: "file",
                             uri: "file://#{path}", edition: "2.1")
        stub_source = source(id: "gloss-local", kind: "skos",
                             vocabulary: "glossarist", prefix: "glossarist:")
        federation = described_class::VocabularyFederation.new(
          sources: [file_source, stub_source],
          vocabularies: [
            described_class::Vocabulary.new(
              id: "qudt", name: "QUDT", kind: "qudt",
              identifier_prefix: "qudt:", source_ids: ["qudt-file"],
            ),
          ],
          adapters: {
            "file" => described_class::FileAdapter.new(
              fetched_at: "2026-12-30T00:00:00Z",
            ),
            "stub" => described_class::StubAdapter.new(
              records: [record(id: "glossarist:concept:metre", source: "gloss-local",
                               vocabulary: "glossarist", kind: "concept", label: "metre")],
            ),
          },
        )

        resolution = federation.resolve("qudt:unit:M")
        expect(resolution).to be_resolved
        expect(resolution.source.id).to eq("qudt-file")
        expect(resolution.vocabulary).to eq("qudt")
        expect(resolution.record.source_id).to eq("qudt-file")
        expect(resolution.record.vocabulary).to eq("qudt")
        expect(resolution.record.label).to eq("metre")
        expect(resolution.record.notation).to eq("m")

        result = federation.fetch(source: "qudt-file", identifier: "qudt:unit:KG")
        expect(result.fetched_at).to eq("2026-12-30T00:00:00Z")
        expect(result.records.map(&:label)).to eq(["kilogram"])

        edition_mismatch = federation.fetch(
          source: "qudt-file", identifier: "qudt:unit:M", edition: "3.0",
        )
        expect(edition_mismatch.records).to be_empty

        gloss = federation.resolve("glossarist:concept:metre")
        expect(gloss).to be_resolved
        expect(gloss.source.id).to eq("gloss-local")
      end
    end

    it "supports a records wrapper document and reports malformed or missing sources" do
      Dir.mktmpdir("mxg-federation") do |dir|
        wrapped = File.join(dir, "external.json")
        File.write(wrapped, JSON.generate("records" => [
          { "id" => "https://example.org/id/42", "kind" => "identifier",
            "label" => "External 42", "uri" => "https://example.org/id/42" },
        ]))
        external = source(id: "external-file", kind: "json-ld", vocabulary: "external",
                          pattern: '\Ahttps://example\.org/id/[0-9]+\z',
                          protocol: "file", uri: wrapped)
        federation = described_class::VocabularyFederation.new(
          sources: [external],
          adapters: { "file" => described_class::FileAdapter.new },
        )
        resolved = federation.resolve("https://example.org/id/42")
        expect(resolved).to be_resolved
        expect(resolved.record.vocabulary).to eq("external")

        missing = source(id: "missing-file", kind: "json-ld", vocabulary: "external",
                         prefix: "missing:", protocol: "file",
                         uri: File.join(dir, "missing.json"))
        malformed_path = File.join(dir, "malformed.json")
        File.write(malformed_path, "{not json")
        malformed = source(id: "malformed-file", kind: "json-ld", vocabulary: "external",
                           prefix: "bad:", protocol: "file", uri: malformed_path)
        broken = described_class::VocabularyFederation.new(
          sources: [missing, malformed],
          adapters: { "file" => described_class::FileAdapter.new },
        )
        missing_resolution = broken.resolve("missing:thing")
        expect(missing_resolution).to be_error
        expect(missing_resolution.diagnostics.map(&:code)).to include("mxg:federation/fetch-failed")
        expect(missing_resolution.diagnostics.first.message).to include("does not exist")

        malformed_resolution = broken.resolve("bad:thing")
        expect(malformed_resolution).to be_error
        expect(malformed_resolution.diagnostics.first.message).to include("malformed")

        expect do
          described_class::FileAdapter.new.fetch(
            described_class::LiveSource.new(id: "no-uri", protocol: "file"),
            described_class::FetchRequest.new(source_id: "no-uri", identifier: "x"),
          )
        end.to raise_error(NextGraph::Federation::Error) do |error|
          expect(error.code).to eq("mxg:federation/missing-uri")
        end
      end
    end
  end

  describe "HTTP live source adapter" do
    def with_http_server(routes)
      server = TCPServer.new("127.0.0.1", 0)
      port = server.addr[1]
      thread = Thread.new do
        loop do
          client = server.accept
          begin
            request_line = client.gets.to_s
            headers = {}
            while (line = client.gets) && line != "\r\n"
              name, value = line.split(":", 2)
              headers[name.to_s.downcase] = value.to_s.strip if name
            end
            length = headers["content-length"].to_i
            body = length.positive? ? client.read(length).to_s : ""
            method, path = request_line.split(" ")
            status, response_body = routes.call(method.to_s, path.to_s, body)
            client.write(
              "HTTP/1.1 #{status} X\r\n" \
              "Content-Type: application/json\r\n" \
              "Content-Length: #{response_body.bytesize}\r\n" \
              "Connection: close\r\n\r\n#{response_body}"
            )
          rescue IOError, SystemCallError
            nil
          ensure
            client.close unless client.closed?
          end
        end
      rescue IOError, SystemCallError
        nil
      end
      yield port
    ensure
      server&.close
      thread&.kill
      thread&.join
    end

    it "resolves and fetches records from an http live source" do
      records = JSON.generate([
        { "id" => "qudt:unit:M", "kind" => "unit", "label" => "metre",
          "notation" => "m", "edition" => "2.1" },
        { "id" => "qudt:unit:KG", "kind" => "unit", "label" => "kilogram",
          "notation" => "kg", "edition" => "2.1" },
      ])
      wrapped = JSON.generate("records" => [
        { "id" => "https://example.org/id/42", "kind" => "identifier",
          "label" => "External 42", "uri" => "https://example.org/id/42" },
      ])
      routes = lambda do |_method, path, _body|
        case path
        when "/qudt.json" then [200, records]
        when "/wrapped.json" then [200, wrapped]
        when "/malformed.json" then [200, "{bad json"]
        else [404, "{}"]
        end
      end
      with_http_server(routes) do |port|
        base = "http://127.0.0.1:#{port}"
        http_source = source(
          id: "qudt-http", kind: "qudt", vocabulary: "qudt", prefix: "qudt:",
          protocol: "http", uri: "#{base}/qudt.json", edition: "2.1",
        )
        federation = described_class::VocabularyFederation.new(
          sources: [http_source],
          vocabularies: [
            described_class::Vocabulary.new(
              id: "qudt", name: "QUDT", kind: "qudt",
              identifier_prefix: "qudt:", source_ids: ["qudt-http"],
            ),
          ],
          adapters: {
            "http" => described_class::HttpAdapter.new(
              fetched_at: "2026-12-30T00:00:00Z", headers: { "X-Test" => "1" },
            ),
          },
        )
        resolution = federation.resolve("qudt:unit:M")
        expect(resolution).to be_resolved
        expect(resolution.source.id).to eq("qudt-http")
        expect(resolution.vocabulary).to eq("qudt")
        expect(resolution.record.source_id).to eq("qudt-http")
        expect(resolution.record.vocabulary).to eq("qudt")
        expect(resolution.record.label).to eq("metre")
        expect(resolution.record.notation).to eq("m")

        fetched = federation.fetch(source: "qudt-http", identifier: "qudt:unit:KG")
        expect(fetched.fetched_at).to eq("2026-12-30T00:00:00Z")
        expect(fetched.records.map(&:label)).to eq(["kilogram"])
        mismatch = federation.fetch(
          source: "qudt-http", identifier: "qudt:unit:M", edition: "3.0",
        )
        expect(mismatch.records).to be_empty

        wrapped_source = source(
          id: "external-http", kind: "json-ld", vocabulary: "external",
          pattern: '\Ahttps://example\.org/id/[0-9]+\z', protocol: "http",
          uri: "#{base}/wrapped.json",
        )
        missing_source = source(
          id: "missing-http", kind: "json-ld", vocabulary: "external",
          prefix: "missing:", protocol: "http", uri: "#{base}/missing.json",
        )
        malformed_source = source(
          id: "bad-http", kind: "json-ld", vocabulary: "external",
          prefix: "bad:", protocol: "http", uri: "#{base}/malformed.json",
        )
        broken = described_class::VocabularyFederation.new(
          sources: [wrapped_source, missing_source, malformed_source],
          adapters: { "http" => described_class::HttpAdapter.new },
        )
        expect(broken.resolve("https://example.org/id/42")).to be_resolved
        missing = broken.resolve("missing:thing")
        expect(missing).to be_error
        expect(missing.diagnostics.map(&:code)).to include("mxg:federation/fetch-failed")
        expect(missing.diagnostics.first.message).to include("HTTP 404")
        malformed = broken.resolve("bad:thing")
        expect(malformed).to be_error
        expect(malformed.diagnostics.first.message).to include("malformed")

        fetch_request = described_class::FetchRequest.new(
          source_id: "missing-http", identifier: "missing:thing",
        )
        expect do
          described_class::HttpAdapter.new.fetch(missing_source, fetch_request)
        end.to raise_error(NextGraph::Federation::Error) do |error|
          expect(error.code).to eq("mxg:federation/http-error")
        end
        expect do
          described_class::HttpAdapter.new.fetch(malformed_source, fetch_request)
        end.to raise_error(NextGraph::Federation::Error) do |error|
          expect(error.code).to eq("mxg:federation/malformed-source")
        end
        expect do
          described_class::HttpAdapter.new.fetch(
            described_class::LiveSource.new(id: "no-uri", protocol: "http"),
            fetch_request,
          )
        end.to raise_error(NextGraph::Federation::Error) do |error|
          expect(error.code).to eq("mxg:federation/missing-uri")
        end
        invalid_source = described_class::LiveSource.new(
          id: "bad-uri", protocol: "http", uri: "ftp://example.test/x.json",
        )
        expect do
          described_class::HttpAdapter.new.fetch(invalid_source, fetch_request)
        end.to raise_error(NextGraph::Federation::Error) do |error|
          expect(error.code).to eq("mxg:federation/invalid-uri")
        end
      end
    end

    it "reports a network failure as a fetch-failed diagnostic" do
      port = begin
        probe = TCPServer.new("127.0.0.1", 0)
        probe.addr[1]
      ensure
        probe.close
      end
      source = source(id: "down-http", kind: "qudt", vocabulary: "qudt",
                      prefix: "down:", protocol: "http",
                      uri: "http://127.0.0.1:#{port}/qudt.json")
      federation = described_class::VocabularyFederation.new(
        sources: [source],
        adapters: { "http" => described_class::HttpAdapter.new(open_timeout: 1) },
      )
      resolution = federation.resolve("down:thing")
      expect(resolution).to be_error
      expect(resolution.diagnostics.map(&:code)).to include("mxg:federation/fetch-failed")
    end

    it "resolves and fetches records from a SPARQL endpoint" do
      sparql_body = JSON.generate(
        "head" => { "vars" => %w[id label notation definition kind edition] },
        "results" => {
          "bindings" => [
            {
              "id" => { "type" => "uri", "value" => "qudt:unit:M" },
              "label" => { "type" => "literal", "value" => "metre" },
              "notation" => { "type" => "literal", "value" => "m" },
              "definition" => { "type" => "literal", "value" => "SI base unit of length" },
              "kind" => { "type" => "literal", "value" => "unit" },
              "edition" => { "type" => "literal", "value" => "2.1" },
            },
            {
              "id" => { "type" => "uri", "value" => "qudt:unit:KG" },
              "label" => { "type" => "literal", "value" => "kilogram" },
              "notation" => { "type" => "literal", "value" => "kg" },
            },
          ],
        },
      )
      requests = []
      routes = lambda do |method, path, body|
        requests << [method, path, body]
        case path
        when "/sparql" then [200, sparql_body]
        when "/sparql-malformed" then [200, "{}"]
        when "/sparql-bad-json" then [200, "{bad"]
        when "/sparql-error" then [500, "{}"]
        else [404, "{}"]
        end
      end
      with_http_server(routes) do |port|
        base = "http://127.0.0.1:#{port}"
        sparql_source = source(
          id: "qudt-sparql", kind: "qudt", vocabulary: "qudt",
          prefix: "qudt:", protocol: "sparql", uri: "#{base}/sparql",
          edition: "2.1",
        )
        federation = described_class::VocabularyFederation.new(
          sources: [sparql_source],
          vocabularies: [
            described_class::Vocabulary.new(
              id: "qudt", name: "QUDT", kind: "qudt",
              identifier_prefix: "qudt:", source_ids: ["qudt-sparql"],
            ),
          ],
          adapters: {
            "sparql" => described_class::SparqlAdapter.new(
              query: "SELECT ?id ?label WHERE { ?s ?p ?o }",
              prefixes: { "skos" => described_class::JsonLdAdapter::SKOS },
              headers: { "X-Test" => "1" },
              fetched_at: "2026-12-30T00:00:00Z",
            ),
          },
        )
        resolution = federation.resolve("qudt:unit:M")
        expect(resolution).to be_resolved
        expect(resolution.source.id).to eq("qudt-sparql")
        expect(resolution.vocabulary).to eq("qudt")
        expect(resolution.record.label).to eq("metre")
        expect(resolution.record.notation).to eq("m")
        expect(resolution.record.definition).to include("SI base unit")
        expect(resolution.record.kind).to eq("unit")
        expect(resolution.record.edition).to eq("2.1")
        expect(requests.last[0]).to eq("POST")
        expect(requests.last[1]).to eq("/sparql")
        form = URI.decode_www_form(requests.last[2]).to_h
        expect(form["query"]).to include(
          "PREFIX skos: <http://www.w3.org/2004/02/skos/core#>"
        )
        expect(form["query"]).to include("SELECT ?id ?label")

        fetched = federation.fetch(source: "qudt-sparql", identifier: "qudt:unit:KG")
        expect(fetched.fetched_at).to eq("2026-12-30T00:00:00Z")
        expect(fetched.records.map(&:label)).to eq(["kilogram"])
        mismatch = federation.fetch(
          source: "qudt-sparql", identifier: "qudt:unit:M", edition: "3.0",
        )
        expect(mismatch.records).to be_empty

        malformed = source(id: "sparql-malformed", kind: "qudt",
                           vocabulary: "qudt", prefix: "bad:", protocol: "sparql",
                           uri: "#{base}/sparql-malformed")
        bad_json = source(id: "sparql-bad-json", kind: "qudt",
                          vocabulary: "qudt", prefix: "json:", protocol: "sparql",
                          uri: "#{base}/sparql-bad-json")
        error_source = source(id: "sparql-error", kind: "qudt",
                              vocabulary: "qudt", prefix: "err:", protocol: "sparql",
                              uri: "#{base}/sparql-error")
        broken = described_class::VocabularyFederation.new(
          sources: [malformed, bad_json, error_source],
          adapters: {
            "sparql" => described_class::SparqlAdapter.new(
              query: "SELECT * WHERE { ?s ?p ?o }",
            ),
          },
        )
        bad = broken.resolve("bad:thing")
        expect(bad).to be_error
        expect(bad.diagnostics.first.message).to include("not a SPARQL")
        expect(broken.resolve("json:thing")).to be_error
        expect(broken.resolve("json:thing").diagnostics.first.message)
          .to include("malformed")
        expect(broken.resolve("err:thing")).to be_error
        expect(broken.resolve("err:thing").diagnostics.first.message)
          .to include("HTTP 500")
        expect do
          described_class::SparqlAdapter.new(query: "").fetch(
            sparql_source,
            described_class::FetchRequest.new(
              source_id: "qudt-sparql", identifier: "qudt:unit:M",
            ),
          )
        end.to raise_error(NextGraph::Federation::Error) do |error|
          expect(error.code).to eq("mxg:federation/invalid-query")
        end
      end
    end

    it "resolves and fetches SKOS/JSON-LD records from a json-ld live source" do
      document = JSON.generate(
        "@context" => { "skos" => "http://www.w3.org/2004/02/skos/core#" },
        "@graph" => [
          {
            "@id" => "https://example.org/s4/vocab/concept/sounding",
            "@type" => "skos:Concept",
            "skos:prefLabel" => [
              { "@value" => "Sounding", "@language" => "en" },
            ],
            "skos:notation" => "SND",
            "skos:definition" => "The vertical distance from chart datum to the seabed.",
            "vocabulary" => "s4",
            "edition" => "2026",
          },
          {
            "@id" => "https://example.org/s4/vocab/concept/old",
            "@type" => ["skos:Concept"],
            "rdfs:label" => "Old concept",
            "owl:deprecated" => true,
          },
          { "@type" => "skos:Concept", "skos:prefLabel" => "No id" },
        ],
      )
      routes = lambda do |_method, path, _body|
        case path
        when "/vocab.jsonld" then [200, document]
        when "/bad.jsonld" then [200, JSON.generate("foo" => "bar")]
        else [404, "{}"]
        end
      end
      with_http_server(routes) do |port|
        base = "http://127.0.0.1:#{port}"
        jsonld_source = source(
          id: "s4-jsonld", kind: "skos", vocabulary: "s4",
          pattern: '\Ahttps://example\.org/s4/vocab/concept/.*\z',
          protocol: "json-ld", uri: "#{base}/vocab.jsonld",
        )
        federation = described_class::VocabularyFederation.new(
          sources: [jsonld_source],
          adapters: {
            "json-ld" => described_class::JsonLdAdapter.new(
              fetched_at: "2026-12-30T00:00:00Z",
            ),
          },
        )
        resolution = federation.resolve(
          "https://example.org/s4/vocab/concept/sounding"
        )
        expect(resolution).to be_resolved
        expect(resolution.record.label).to eq("Sounding")
        expect(resolution.record.notation).to eq("SND")
        expect(resolution.record.definition).to include("vertical distance")
        expect(resolution.record.kind).to eq("skos:Concept")
        expect(resolution.record.vocabulary).to eq("s4")
        expect(resolution.record.edition).to eq("2026")
        expect(resolution.record.uri)
          .to eq("https://example.org/s4/vocab/concept/sounding")

        old = federation.resolve("https://example.org/s4/vocab/concept/old")
        expect(old).to be_resolved
        expect(old.record.label).to eq("Old concept")
        expect(old.record.kind).to eq("skos:Concept")
        expect(old.record.deprecated).to eq(true)

        fetched = federation.fetch(
          source: "s4-jsonld",
          identifier: "https://example.org/s4/vocab/concept/sounding",
        )
        expect(fetched.fetched_at).to eq("2026-12-30T00:00:00Z")
        expect(fetched.records.map(&:label)).to eq(["Sounding"])

        bad_source = source(
          id: "bad-jsonld", kind: "skos", vocabulary: "s4", prefix: "bad:",
          protocol: "json-ld", uri: "#{base}/bad.jsonld",
        )
        broken = described_class::VocabularyFederation.new(
          sources: [bad_source],
          adapters: { "json-ld" => described_class::JsonLdAdapter.new },
        )
        bad = broken.resolve("bad:thing")
        expect(bad).to be_error
        expect(bad.diagnostics.first.message).to include("JSON-LD")
      end
    end
  end
end

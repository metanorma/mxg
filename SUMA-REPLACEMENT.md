# Suma and ISO 10303 SMOL/SRL replacement — requirements and parity matrix

Status: implementation status updated 2027-01-02 (mxg `feat/mxg-stack` at `0451aad`); original gap analysis 2026-12-30.

Tracking issue: #82. Gap issues: #70–#81.

## 1. Purpose

This document records what mxg (and the mxg stack) must provide to fully replace:

- the Suma tooling (`suma`) used by the STEP corpora; and
- the ISO 10303 SMOL and SRL collections and their delivery pipelines in
  `metanorma/iso-10303`, including the ISO 10303-2 concept dataset.

Each requirement names the Suma behaviour, the `iso-10303` artifact that
depends on it, what mxg has today, and the mxg issue that owns the gap.
The matrix is the acceptance reference for the replacement: an issue is
done when its row(s) pass the acceptance criteria of the linked issue and
the sign-off checklist in §7 holds.

## 2. Sources

- **Suma** `origin/main` at 0.5.90: CLI (`build`, `export`, `compare`,
  `reformat`, `generate-schemas`, `extract-terms`, `generate-register`,
  `ingest-translations`, `resolve`, `serve`, `package-gcr`, `query`,
  `mcp`, `validate`, `delivery`, `expressir`), and the modules behind them.
- **`metanorma/iso-10303`**: `.github/workflows/{build,validate_express,svgmap-gate,documentation-coverage,concept-browser,validate-iso-10303-2-concepts}.yml`,
  `Makefile`, `collection-resources.yml` (43 docrefs), `collection-smol-all.yml`
  (10 docrefs), `metanorma-*.yml`, `scripts/srl-build/*`, `scripts/suma2srl/*`,
  `docs/srl-stitcher-design.md`, `srl-expectations.yaml`,
  `part2-expectations.yaml`, `svgmap-baseline.yml`,
  `mapping-drift-baseline.yml`, `coverage-ignore-schemas-srl.yml`.
- **mxg** `feat/mxg-stack` at `0451aad` (original audit `8a89442`): `README.md`, `SPEC.md`,
  `COLLECTION-MODEL.md`, `processors.yml`, `models.yml`, `3-suma-iso-10303*/*`,
  `expectations/*.yaml`, and issues #1–#150.

## 3. Verdict

At the 2026-12-30 audit, the mxg issue set covered the projection
architecture (#13–#58), the SMOL sample gate (#60), the S-4/PDFA gates and
the Asciidoctor/IsoDoc removals (#65, #66), but did not include the
requirements needed to replace Suma or to run the ISO 10303 SMOL (all
parts) and SRL collections — those were filed as #70–#81:

- the full SRL corpus (43 parts) and its staged shard/reinflate build
  (#70), per-part bundle stitcher and publish layout (#71), and delivery
  verification / expectations gates (#72);
- the Suma validation gates: referential closure, documentation links,
  rendered-doc anchors, source svgmap baseline, mapping-drift baseline,
  Expressir validate/coverage (#73);
- the schema documentation contract: profiles, naming, anchors block,
  standalone templates (#74);
- schema-version comparison, typed change manifest, changelog, impact
  (#75); OWL/Turtle and JSON Schema 2020-12 projections (#76); corpus
  query and MCP (#77);
- the ISO 10303-2 concept dataset generation and gates (#78), and
  terminology distribution — translations, URN resolver/serve, GCR
  packaging (#79);
- build-engine parity — schema parse cache, dependency-aware incremental
  plan, site freshness, canonicalization, provenance/signing (#80) — and
  schema export / corpus utility parity (#81).

`#60` as written accepts the SMOL sample in `3-suma-iso-10303` (parts
41–43 documents, schema sets 44–47 and 49) and does not name the SRL
collection, the delivery gates, or the part2 dataset. `#64` names
"ISO 10303 SMOL/SRL" as a release-gate corpus, so #70–#72 are
gate-critical; see §6.

**Implementation status (2027-01-02).** The replacement requirements were
filed as #70–#81 and implemented in the runner. #70 (SRL 43-part build), #72
(delivery verification/expectations), #76 (OWL/JSON Schema exports), #79
(terminology distribution), #80 (build engine), #81 (export utilities) are
closed with evidence, as are #84, #86, #87, #88, #89, #91, #110 and #111.
#73–#75, #77 and #78 are implemented with fixture/golden specs; their
acceptance remains open pending corpus/Suma parity evidence and the
`iso-10303` workflow swap. #71 (stitcher) is implemented, pending the
43-bundle stitch/publish evidence (the collection-site pipeline now passes
the SRL expectations). #85 (43-part reinflate evidence), #90 (SMOL parity),
#92 (clean-pin gate rebuild) and #51 (fleet conversion rollout) remain open.

## 4. Requirement matrix

### 4.1 Collection build and schema documentation

| Requirement | Suma reference | iso-10303 reference | mxg today | Gap |
|---|---|---|---|---|
| Collection build from a site manifest: nested collections, schema-only entries, schema discovery, schema docs compile | `Processor`, `SiteConfig`, `CollectionConfig`, `ManifestTraverser`, `SchemaDiscovery`, `SchemaCollection`, `SchemaCompiler` | `metanorma-*.yml`, `collection*.yml`, `documents/*/collection.yml` | `metanorma.collection-graph/site/pdf`; SRL 43-part, SMOL all-parts, S-4 gates (#70/#60/#59) | Covered — #70 closed; SMOL complete-edition PDF/determinism #60; PDFA gate #12/#147 open |
| Schema docs: Plain (HTML+XML) / Document (XML-only) templates, tagged remarks, schema listing with `END_SCHEMA` | `SchemaTemplate::Plain`, `SchemaTemplate::Document` | `schema_docs/<schema>/doc_<schema>.{html,xml,err.html}`, `schema_<schema>.yaml` | `SchemaTemplate::Plain/Document`, `expressir.schema-documents`, anchor gate; 48/48 SMOL and 125/125 SRL schema docs rendered | Implemented — Suma anchor-set comparison pending #74/#98 |
| Schema profile, naming, category order | `SchemaProfile` (iso10303/generic/ifc), `SchemaNaming`, `SchemaCategory` | export directories, register sections | `SchemaProfile`, `SchemaNaming`, `SchemaCategory` (#97 closed) | Implemented — corpus export/register comparison pending #74 |
| Anchor block: schema-qualified + bare `entity.attribute` ids matching Expressir's two xref forms; live `formatted_hyperlinked_adoc` xrefs | `Anchors`, `formatted_hyperlinked_adoc` | `schema_docs` anchors; anchor expectations | `expressir_schema_anchors.rb`, `SchemaAnchorValidator`, hyperlinked adoc; SMOL/SRL anchor gate passes | Implemented — Suma anchor-set comparison pending #74/#73 |
| Plain `.exp` schema set export | `SchemaExporter`, `expressir.export` | `plain_schemas/`, collection docrefs | `expressir.export` / `mxg export --profile` category directories | Covered — #81 closed |
| Annotated/ZIP/standalone export and AP publication bundles (transitive USE-FROM/REFERENCE closure under `<output>/<lead_id>/`) | `export`, `Publication` | AP lead bundles | `mxg export --annotations --zip --publication --profile` | Covered — #81/#109 closed |
| Schema manifest generation from site manifest with path exclusions | `generate-schemas --exclude-paths` | `metanorma-smrl-all.yml` → `schemas-smrl-part-2.yml` | `mxg generate-schemas`, `Terminology::GenerateSchemas` | Implemented — workflow switch/real part2 manifest run pending #78/#104 |
| SMOL all parts: 10 documents (`collection-smol-all.yml`: 41–47, 49, 50, 51) and their schema sets | Suma build of `metanorma-smol-all.yml` | `collection-smol-all.yml`, `documents/iso-10303-{44..47,49,50,51}` | `3-suma-iso-10303-smol-all` tracked; 242-page static site and 48/48 schema docs verified | Implemented — SMOL complete-edition PDF/determinism pending #60/#90 |

### 4.2 Validation gates

| Requirement | Suma reference | iso-10303 reference | mxg today | Gap |
|---|---|---|---|---|
| Referential closure over the EXPRESS corpus (attributes, SELECT/aggregate branches, WHERE rules, subtype constraints, supertypes/subtypes, rule applies-to, interfaces); optional documentation merge | `validate closure`, `CorpusGraph`, `ClosureValidator` | SRL manifests | `mxg validate closure`, `ClosureValidator`, SARIF/JSON, fixture specs | Implemented — SRL corpus verdict pending #73/#93 |
| Documentation EXPRESS link validation against the schema index (citing-schema interfaces only) | `validate links`, `LinkValidator`, `SchemaIndex` | documents `<<express:...>>` xrefs | `mxg validate links`, interface-scoped `SchemaIndex`/`LinkValidator` | Implemented — SRL document run pending #73/#94 |
| Rendered schema-doc anchor validation (every xref and in-page `href="#..."` resolves; exit 1) | `validate anchors`, `AnchorValidator` | `schema_docs` | `mxg validate anchors`, `AnchorValidator` | Implemented — rendered SMOL/SRL schema_docs run pending #73/#94 |
| Source svgmap gate (`__expressg` `[.svgmap]` blocks; image exists; ordinal markers ↔ SVG anchor-wrapped shapes) with baseline ratchet | `validate svgmap`, `SvgmapValidator` | `svgmap-gate.yml`, `svgmap-baseline.yml` (362 floor) | `mxg validate svgmap`, `SvgmapValidator`, key baseline floor/write | Implemented — mn/main baseline consumption/CI swap pending #73/#95 |
| Module mapping drift (mapping.yaml links/refpaths vs module corpus) with baseline ratchet | `validate mappings`, `MappingDrift` | `mapping-drift-baseline.yml` | `mxg validate mappings`, `MappingDrift`, key baseline floor/write | Implemented — mn/main baseline consumption pending #73/#95 |
| Expressir load validation and documentation coverage with filters/ignore list and threshold gate | `expressir validate load`, `expressir coverage` | `validate_express.yml`, `documentation-coverage.yml`, `coverage-ignore-schemas-srl.yml`, `scripts/generate_coverage_comment.rb` | `mxg validate load/coverage`, exclusions, ignore patterns, threshold and PR comment | Implemented — SRL manifests/workflow swap pending #73/#96 |
| SARIF/JSON diagnostics for every gate | `--sarif`, S10 adapters | CI annotations/reports | typed diagnostics + JSON/SARIF/HTML channels | Covered — #37 closed; consumers wired in #72/#73 |

### 4.3 SRL delivery pipeline and verification

| Requirement | Suma reference | iso-10303 reference | mxg today | Gap |
|---|---|---|---|---|
| Full SRL corpus: 43 docrefs incl. 41–47, 49–59, 61, 62, 101, 104, 105, 107–113, 501–507, 510, 517, 518, 520, 523, iso-13584-20 | `build` over `metanorma-srl.yml` | `collection-resources.yml` | `3-suma-iso-10303-srl`; 43 parts / 786 pages built at 684d26b (566 targets, 3 artifacts, 5.49 GiB) | Covered — #70 closed |
| Plan inventory: per-part `iso_name`, doc id, year, inputs, `doc_hash`, `deps_hash` | `delivery plan` | `srl_plan.py` | `mxg delivery plan` (43 parts) | Covered — #70/#71 |
| Memory-bounded staged build: per-member isolation, workers, batch size, 8 shards into shared store, shard isolate/exclude, 4 reinflate shards, warm-store skip, store banking | `build --staged*` | `build.yml` matrix `srl-0`..`srl-7`, `assemble-srl-part` | `mxg build --staged*` (workers, batch, shard/isolate/exclude, reinflate slice); SRL warm store + SMOL 4-way reinflate verified | Covered — #70 closed; #85 43-part 8+4 evidence open |
| OOM/memory budget: the 46 GB semx duplicate-allocation regression and the ~4 GB single-container crash must not recur; memory/time reported | `WorkerPool`, staged processes | runner ceiling 16 GB; 2 workers/shard; shard 5 solo | GraphExecutor eviction, collection-graph fork isolation, mn2pdf `-Xmx5g`; SRL tree peak 5.49 GiB | Covered — #70/#110 closed |
| Per-part bundle `bundle.json` + `site/` (anchors, unresolved-eref spans, owned schema docs/plain schemas, metadata) | `delivery pack` | `srl_pack_bundle.py`, design §5 | `mxg delivery pack` + specs | Implemented — 43-bundle stitch evidence pending #71 |
| Stitch bundles: anchor/doc/attachment registries, cross-doc xref replacement, duplicate-anchor failure, index/collection-errors/build-info/reorganization log, rewrite table/broken audit | `delivery stitch` | `srl_stitch.py`, design §6 | `mxg delivery stitch` + specs | Implemented — 43-bundle stitch evidence pending #71 |
| Merged `_site/` layout contract (per-part `ISO_10303-NN_YYYY/` index/section/err pages, `schema_docs/`, `plain_schemas/`, `images/`, `sys/`, `srl_index.html`, `verify_report.json`) | `delivery stitch/frame-nav` | design §3.1, wg12-ci baseline | `mxg delivery stitch`/`frame-nav` + specs; collection-site layout supersedes retired per-part layout per #70 | Implemented — owner decision/layout parity pending #71 |
| Cross-page fragment resolution (`resolve-fragments`): remap same-page fragment hrefs whose target renders on exactly one other page; leave ambiguous | `delivery resolve-fragments` | `ship-srl` | `mxg delivery resolve-fragments` (byte-identical to Suma on sample) | Implemented — 43-bundle stitch evidence pending #71 |
| Assembly-time svgmap hotspot binding (`bind-svgmaps`) onto owning schema pages via presentation XML + anchor index | `delivery bind-svgmaps` | `Delivery::SvgmapBinder` | `mxg delivery bind-svgmaps` + specs | Implemented — 43-bundle stitch evidence pending #71 |
| Incremental single-part injection with invariants (identity, no unknown outgoing anchor, no lost consumed anchor) and atomic swap | `delivery stitch --inject` | `make srl-inject`, design §8 | `mxg delivery stitch --inject` + specs | Implemented — 43-bundle injection evidence pending #71 |
| Frame navigation + publish to wg12-ci (matching or orphan branch, commit, build-info) | `delivery frame-nav` + publish | `srl_publish.sh`, `frame_nav` | `mxg delivery frame-nav` + `publish` (refuses main/master) | Implemented — publish run pending #71 |
| Delivery verification over built site: links/fragments, diagnostics census (category+rule), inventory, site-shape census, hotspot census, page inventory, forbidden paths, JSON report | `delivery verify` | `ship-srl`, `verify-published` | `mxg delivery verify`, `SiteVerifier`, JSON/SARIF; SRL/SMOL/part2 baselines pass | Covered — #72 closed |
| Expectations manifests and ratchets (`srl-expectations.yaml`, `part2-expectations.yaml`, `smol-expectations.yaml`) | `delivery verify --expectations --no-fragments --inventory-baseline` | `verify-published`, `ship-srl`, part2 gates | `expectations/{srl,part2,smol}-expectations.yaml`, ratcheted to measured sites | Covered — #72/#88 closed |
| Verify published artifact when only expectations change (no rebuild) | `delivery verify` on downloaded artifact | `verify-published` job | `mxg delivery verify-published` (site dir or zip) | Covered — #72 closed |
| Per-clause/per-section site pages via fragment payloads (sectionsplit replacement) | Suma per-section site output | SMOL/SRL `*_section_K.html` | collection-site fragment payloads + schema attachments (#61/#91) | Covered — #61/#91 closed; legacy stitcher layout pending #71 |

### 4.4 EXPRESS analysis, exports, query

| Requirement | Suma reference | iso-10303 reference | mxg today | Gap |
|---|---|---|---|---|
| Schema version diff (eengine or native), `.changes.yaml`, typed change manifest, classification (additive/compatible/breaking/editorial), markdown changelog, corpus impact (affected schemas + AP publications) | `compare` (`--engine`, `--typed-output`, `--changelog`, `--impact`, `--manifest`) | `.changes.yaml` in part folders | `mxg compare`, `NativeSchemaDiffer`, `EengineConverter`, `SchemaChangeManifest`, `SchemaChangeImpact` | Implemented — Suma reference parity pending #75/#99 |
| OWL/Turtle projection (classes, subClassOf, unionOf, oneOf, Datatype, restrictions, annotations, URN IRIs, owl:imports, corpus ontology, validation, deterministic no blank nodes) | `export --format owl [--corpus] [--urn]`, `OwlProjection` | none in CI; part of Suma tooling | `mxg export --format owl`, `OwlProjection`, golden fixtures | Covered — #76/#100 closed |
| JSON Schema 2020-12 projection (per schema or corpus, `$defs`, entity objects/required/allOf/closed-world leaves, oneOf, enums, aliases, aggregates, `$id` cross-refs, canonical JSON, validation) | `export --format jsonschema [--corpus] [--urn]`, `JsonSchemaProjection` | none in CI; part of Suma tooling | `mxg export --format jsonschema`, `JsonSchemaProjection`, golden fixtures | Covered — #76/#101 closed |
| Corpus query: entity, usages, schema, path, search (terminal/json/yaml, exit codes) | `query` | corpus navigation/analysis | `mxg corpus` query CLI (`entity`, `usages`, `schema`, `path`, `search`) | Implemented — SRL manifest/Suma comparison pending #77/#102 |
| MCP stdio JSON-RPC server with 7 tools (`list_schemas`, `get_schema`, `get_entity`, `find_usages`, `search_elements`, `find_dependents`, `resolve_urn`) | `mcp` | corpus agent access | `mxg mcp`, seven tools/resources/URN resolver + specs | Implemented — SRL manifest/published package run pending #77/#103 |

### 4.5 Terminology and ISO 10303-2

| Requirement | Suma reference | iso-10303 reference | mxg today | Gap |
|---|---|---|---|---|
| Part2 schema manifest: `generate-schemas --exclude-paths '*_lf.exp'` | `generate-schemas` | `build.yml` part2 job, `concept-browser.yml` | `mxg generate-schemas` + Terminology pipeline | Implemented — workflow switch/real manifest run pending #78/#104 |
| Part2 concept extraction: Glossarist v3 with URN xrefs, remark→note processing, domain/section classification, provenance/sourced_from, UUIDv5, edition and linked language-codes localizations | `extract-terms` | `documents/iso-10303-2/dataset/concepts` (derived, never committed) | `mxg extract-terms`, `TermExtractor`, golden dataset | Implemented — real part2 dataset reproduction pending #78/#104 |
| Part2 register generation: hierarchical `register.yaml`, resources before modules, id/ref/urn metadata | `generate-register` | `documents/iso-10303-2/dataset/register.yaml` | `mxg generate-register`, `RegisterManifestGenerator` | Implemented — real part2 dataset reproduction pending #78/#104 |
| Part2 build consuming generated dataset; concept-browser builds from same dataset in place | `build`/glossarist plugin | part2 job, `concept-browser.yml` (`localPath`) | glossarist plugin consumes dataset; `5-iso-10303-2` pilot still uses pre-built roots | Partial — workflow switch pending #78/#104 |
| Part2 gates: dataset never committed; STANDOC_27 term-reference integrity (baseline 1, fail > 100); undefined xrefs via expectations | compile-log gate; `delivery verify --expectations` | `build.yml` part2 gates, `part2-expectations.yaml` | dataset gate, term-reference gate, part2 delivery gate | Implemented — workflow switch pending #78/#104 |
| Translation overlay: entry fields win, omitted keep source, new language via UUIDv5, persisted localization id preserved | `ingest-translations`, `TranslationIngester` | terminology workflow | `mxg terminology ingest-translations`, `TranslationIngester` | Covered — #79/#105 closed |
| URN resolver and artifact server: tech/term/dataset URNs → canonical JSON + static HTML at URN-derived paths; Accept negotiation | `resolve`, `serve`, `UrnResolver`, `ArtifactServer` | URN artifact tree | `mxg resolve`, `mxg serve`, `UrnResolver`, `ArtifactServer` | Covered — #79/#105 closed |
| GCR packaging: `metadata.yaml`, `register.yaml`, flat `concepts/`, deterministic archive | `package-gcr`, `GcrPackage` | concept-browser package | `mxg package-gcr`, `GcrPackage` | Covered — #79/#106 closed |

### 4.6 Build engine, caching, provenance, utilities

| Requirement | Suma reference | iso-10303 reference | mxg today | Gap |
|---|---|---|---|---|
| Content-addressed schema parse/output cache (`SUMA_SCHEMA_CACHE_DIR`); keys include source bytes + Expressir/engine versions; hit/miss counters; batch parse warming; null disabled mode | `SchemaCache`, `NullCache` | `.suma-cache` cache keys, `SUMA_SCHEMA_CACHE_DIR` | `SchemaCache`, `NullSchemaCache`, `SchemaBatchLoader` | Covered — #80/#107 closed |
| Dependency-aware incremental plan: state file (`plain_schemas/.suma-build-state.json`), changed schemas → transitive dependents via corpus graph | `BuildPlan`, `--incremental`, `--state-file` | CI cache of schema docs | `BuildPlan`, `CorpusGraph`, `mxg build --incremental` | Covered — #80/#107 closed |
| Per-schema render reuse key (adoc + config + source + toolchain) | `SchemaCompiler` render key (`.suma-render-key`) | `schema_docs` cache | `SchemaRenderKey` | Covered — #80/#107 closed |
| Site freshness key over source files + toolchain; skip render when unchanged; generated artifacts never inputs | `SiteBuild`, `_site/.suma-site-build.json` | build cache | `SiteBuild` | Covered — #80/#107 closed |
| Output canonicalization: position-derived UUIDv5s for id-less manifest nodes, fixed root type marker, preserve source UUIDs, byte-identical builds | `OutputCanonicalizer` | CI rerun determinism | `OutputCanonicalizer` | Covered — #80/#108 closed (corpus repeat-build determinism remains #60/#64) |
| Provenance manifest: sha256 inputs/outputs + toolchain, canonical JSON, verify recomputation and unrecorded-file reporting with exclusions, minisign/sigstore signing, release provenance signing | `Provenance`, `--provenance`, `--sign`, `--sign-key` | release provenance | `Provenance`, `mxg provenance verify/sign`, `release-provenance` workflow | Covered — #80/#108 closed |
| Parallel per-schema export worker pool (`--jobs`) | `WorkerPool` | `--jobs 4` | `mxg export --jobs` | Covered — #80/#108 closed |
| Build flags: compile/skip-compile, `--ext`, `-s/--schemas-all-path`, `--no-valid`, `--unresolved-eref-markers` | `build` options | CI invocations | `mxg build --compile/--no-compile`, `--ext`, `-s`, `--no-valid`, `--unresolved-eref-markers` | Covered — #80/#108 closed; unresolved-eref marker path #71 |
| Utilities: `reformat`, `convert-jsdai`, `check_svg_quality`, `expressir` passthrough | CLI subcommands | corpus maintenance | `mxg reformat`, `convert-jsdai`, `check_svg_quality`, `expressir` | Covered — #81/#109 closed |

## 5. Suma command parity map

| Suma command | What mxg must provide | Status / gap |
|---|---|---|
| `suma build` (+ `--staged*`, `--incremental`, `--provenance/--sign`, `--jobs`, flags) | Collection build through the projection/pipeline, staged shard/reinflate semantics, cache/freshness/provenance | Covered — #60/#61/#62/#70/#80 (PDFA gate #12/#147 open) |
| `suma export` (express plain/annotated/ZIP, `--publication`, `--format owl/jsonschema`) | Plain export covered by `expressir.export`; annotated/ZIP/publication #81; OWL/JSON Schema #76 | Covered — #81/#76 closed |
| `suma compare` | Typed schema diff + change manifest + changelog + impact | Implemented — Suma parity evidence pending #75 |
| `suma reformat` | EXP reformatting | Covered — #81 closed |
| `suma generate-schemas` | Site manifest → schema manifest with exclusions | Implemented — workflow switch pending #81/#78 |
| `suma extract-terms` | Concept extraction to Glossarist v3 | Implemented — workflow switch pending #78 |
| `suma generate-register` | Hierarchical register generation | Implemented — workflow switch pending #78 |
| `suma ingest-translations` | Translation overlay | Covered — #79 closed |
| `suma resolve` | URN → canonical JSON + static HTML | Covered — #79 closed |
| `suma serve` | Artifact server with Accept negotiation | Covered — #79 closed |
| `suma package-gcr` | GCR archive packaging | Covered — #79 closed |
| `suma query` (entity/usages/schema/path/search) | Corpus query surface | Implemented — SRL/Suma comparison pending #77 |
| `suma mcp` | MCP stdio server (7 tools) | Implemented — SRL/published package run pending #77 |
| `suma validate links` | Documentation EXPRESS link validation | Implemented — corpus/CI swap pending #73 |
| `suma validate closure` | Referential closure | Implemented — corpus verdict pending #73 |
| `suma validate mappings` | Mapping drift + baseline | Implemented — corpus/CI swap pending #73 |
| `suma validate anchors` | Rendered-doc anchor gate | Implemented — corpus/CI swap pending #73 |
| `suma validate svgmap` | Source svgmap gate + baseline | Implemented — corpus/CI swap pending #73 |
| `suma delivery plan` | Part plan inventory + hashes | Covered — #70/#71 |
| `suma delivery pack` | Per-part bundle capture | Implemented — 43-bundle evidence pending #71 |
| `suma delivery stitch` | Bundle stitch + xref resolution + inject | Implemented — 43-bundle evidence pending #71 |
| `suma delivery verify` | Site verification + expectations/gates | Covered — #72 closed |
| `suma delivery resolve-fragments` | Cross-page fragment repair | Implemented — 43-bundle evidence pending #71 |
| `suma delivery bind-svgmaps` | Assembly-time hotspot binding | Implemented — 43-bundle evidence pending #71 |
| `suma delivery frame-nav` | Frame navigation post-process | Implemented — publish run pending #71 |
| `suma expressir validate/coverage` | Expressir validate/coverage gates | Implemented — corpus/CI swap pending #73 |
| `suma convert-jsdai` | JSDAI XML + image → SVG/EXP | Covered — #81 closed |
| `suma check_svg_quality` | SVG quality scan | Covered — #81 closed |

## 6. iso-10303 CI and pipeline replacement map

| iso-10303 artifact | Current mechanism | Required mxg capability | Gap |
|---|---|---|---|
| `build.yml` matrix `smol-all`, `smol` | `suma build metanorma-smol*.yml` | SMOL all 10 parts (41–47, 49–51) descriptors + build + expectations verify | Implemented — static site verified #72/#86/#91; complete-edition PDF/determinism #60 |
| `build.yml` matrix `part2` | `generate-schemas` + `extract-terms` + `generate-register` + `metanorma` compile + term-ref flood gate + `delivery verify --expectations part2-expectations.yaml` | Concept dataset generation, build, gates | Implemented — iso-10303 workflow switch pending #78 |
| `build.yml` matrix `srl-0`..`srl-7` | `suma build metanorma-srl.yml --staged --staged-workers … --staged-shard N/8` | Staged shard render into shared store | Covered — #70 closed |
| `build.yml` `assemble-srl-part` | `suma build … --staged-reinflate-shard N/4` | Reinflate shard + per-part site artifact | Covered — #70 closed; #85 43-part 8+4 evidence open |
| `build.yml` `ship-srl` | union part sites → `delivery resolve-fragments` → `delivery verify --expectations srl-expectations.yaml --no-fragments` → zip | Stitch/union + fragment resolution + expectations verify | Partially covered — collection-site verify #72; stitcher workflow #71 open |
| `build.yml` `verify-published` (srl/part2/smol) | download last artifact → `delivery verify --expectations … --no-fragments` | Expectations verify on a published artifact without rebuild | Covered — #72 closed |
| `validate_express.yml` | `expressir validate load` over `schemas-srl.yml`, `schemas_module.yml`, `schemas_bom.yml` | Expressir load validation gate | Implemented — workflow swap pending #73 |
| `svgmap-gate.yml` | `suma validate svgmap schemas-srl.yml` | Source svgmap gate with baseline | Implemented — workflow swap pending #73 |
| `documentation-coverage.yml` | `expressir coverage … --ignore-files=coverage-ignore-schemas-srl.yml` + threshold/comment script | Coverage gate with ignore list and threshold | Implemented — workflow swap pending #73 |
| `concept-browser.yml` | generate dataset → `npm run build` from dataset in place | Generated dataset handoff to browser build | Implemented — workflow switch pending #78 |
| `validate-iso-10303-2-concepts.yml` | `suma extract-terms` smoke test / dataset generation | Concept extraction parity | Implemented — workflow switch pending #78 |
| `Makefile` `srl`, `srl-plan`, `srl-build-one`, `srl-build-all`, `srl-stitch`, `srl-verify`, `srl-inject`, `srl-publish` | Suma delivery + Python stitcher scripts | Plan/pack/stitch/inject/publish parity | Partially covered — verify #72; stitcher/publish #71; workflow switch pending |

## 7. Sign-off criteria

mxg replaces Suma and the ISO 10303 SMOL/SRL pipelines when:

- [x] Every Suma command in §5 has an mxg equivalent driven by
      declarative configuration and covered by specs (#76/#79/#80/#81 closed;
      #73–#75/#77/#78 implemented with fixture/golden specs).
- [ ] `iso-10303` SMOL all parts (`collection-smol-all.yml`, 10 docs),
      SRL (43 parts, `collection-resources.yml`) and part2 run through
      mxg with no `suma` (or `scripts/srl-build`/`scripts/suma2srl`) step
      remaining in the workflows or Makefile.
- [ ] SMOL/SRL/part2 build within the recorded memory/time budgets and
      pass the expectations manifests (`srl-expectations.yaml`,
      `part2-expectations.yaml`, `smol-expectations.yaml`) and corpus
      baselines (`svgmap-baseline.yml`, `mapping-drift-baseline.yml`,
      `coverage-ignore-schemas-srl.yml`).
- [ ] The stitched SRL `_site/` matches the wg12-ci baseline layout in
      `docs/srl-stitcher-design.md` §3.1 and resolves 100% of
      cross-document erefs.
- [ ] Validation gates (#73), schema documentation contract (#74),
      build-engine guarantees (#80) and terminology outputs (#78, #79)
      have parity fixtures against Suma outputs.
- [ ] #70–#81 are closed with their acceptance criteria met.

## 8. Priority against the 2026-12-30 gate

Gate-critical (the release gate #64 names SMOL/SRL; #60 as written covers
only the SMOL sample):

1. #70 — SRL 43-part corpus and staged shard/reinflate build — **closed completed**.
2. #71 — SRL bundle stitch, fragment/svgmap binding, inject, publish
   layout — **implemented; 43-bundle stitch/publish evidence open**.
3. #72 — delivery verification and expectations gates (also gates part2
   and SMOL) — **closed completed**.
4. #60 scope extension — SMOL all parts (10 descriptors) and
   `smol-expectations.yaml` — **static site verified; complete-edition PDF/determinism open**.

Post-gate (required for full Suma replacement): #73–#81.

## 9. Existing mxg issue coverage (no duplicate work)

| Existing issue | Covers | Relationship to this replacement |
|---|---|---|
| #13, #15, #16, #26, #29, #30, #31 | Projection language, composed config, generated JSON Schemas, CLI | Infrastructure; new issues define corpus-facing acceptance |
| #17, #18, #19, #36 | Incremental cache, lineage/lock, parity harness, build report | Generic mechanisms; #70, #72, #80 add corpus-specific guarantees |
| #20, #37 | Typed diagnostics, JSON/SARIF channels | Transport for #72, #73, #74 etc. |
| #27 | Node families incl. Expressir, Glossarist | Wiring exists; #74, #78 specify corpus contracts |
| #46, #55 | Agent operations and protocol | Foundation for #77 |
| #53 | Node-level change streams and impact over the document graph | Different from #75 schema-version diff/impact |
| #60, #61, #62 | SMOL sample gate, per-clause pages, content pipeline | #70–#72 extend to SRL and delivery |
| #64 | Release gate | Gate-critical list in §8 |
| #65, #66 | IsoDoc and Asciidoctor removal | Independent |

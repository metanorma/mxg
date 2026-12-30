# Suma and ISO 10303 SMOL/SRL replacement — requirements and parity matrix

Status: gap analysis, 2026-12-30.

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
- **mxg** `feat/mxg-stack` at `8a89442`: `README.md`, `SPEC.md`,
  `COLLECTION-MODEL.md`, `REVIEW.md`, `processors.yml`, `models.yml`,
  `3-suma-iso-10303/*`, and issues #1–#69.

## 3. Verdict

The mxg issue set receives the projection architecture (#13–#58), the
SMOL sample gate (#60), the S-4/PDFA gates and the Asciidoctor/IsoDoc
removals (#65, #66). It does **not** receive the requirements needed to
replace Suma or to run the ISO 10303 SMOL (all parts) and SRL collections:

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

## 4. Requirement matrix

### 4.1 Collection build and schema documentation

| Requirement | Suma reference | iso-10303 reference | mxg today | Gap |
|---|---|---|---|---|
| Collection build from a site manifest: nested collections, schema-only entries, schema discovery, schema docs compile | `Processor`, `SiteConfig`, `CollectionConfig`, `ManifestTraverser`, `SchemaDiscovery`, `SchemaCollection`, `SchemaCompiler` | `metanorma-*.yml`, `collection*.yml`, `documents/*/collection.yml` | `metanorma.collection-graph/site/pdf`, #60 (SMOL sample) | Partial — #70 (full SRL), #60 (SMOL all parts) |
| Schema docs: Plain (HTML+XML) / Document (XML-only) templates, tagged remarks, schema listing with `END_SCHEMA` | `SchemaTemplate::Plain`, `SchemaTemplate::Document` | `schema_docs/<schema>/doc_<schema>.{html,xml,err.html}`, `schema_<schema>.yaml` | `expressir.clause(s)`, `expressir.schema-documents` | Partial — #74 |
| Schema profile, naming, category order | `SchemaProfile` (iso10303/generic/ifc), `SchemaNaming`, `SchemaCategory` | export directories, register sections | none | Missing — #74 |
| Anchor block: schema-qualified + bare `entity.attribute` ids matching Expressir's two xref forms; live `formatted_hyperlinked_adoc` xrefs | `Anchors`, `formatted_hyperlinked_adoc` | `schema_docs` anchors; anchor expectations | expressir clause anchors exist; contract unspecified | Partial — #74, #73 |
| Plain `.exp` schema set export | `SchemaExporter`, `expressir.export` | `plain_schemas/`, collection docrefs | `expressir.export` | Covered (plain); annotations/ZIP/profile — #81 |
| Annotated/ZIP/standalone export and AP publication bundles (transitive USE-FROM/REFERENCE closure under `<output>/<lead_id>/`) | `export`, `Publication` | AP lead bundles | none | Missing — #81 |
| Schema manifest generation from site manifest with path exclusions | `generate-schemas --exclude-paths` | `metanorma-smrl-all.yml` → `schemas-smrl-part-2.yml` | none | Missing — #78 |
| SMOL all parts: 10 documents (`collection-smol-all.yml`: 41–47, 49, 50, 51) and their schema sets | Suma build of `metanorma-smol-all.yml` | `collection-smol-all.yml`, `documents/iso-10303-{44..47,49,50,51}` | sample covers docs 41–43 + schema sets 44, 45, 46, 47, 49; README notes descriptors 44–51 needed | Gap — #60 comment, #82 |

### 4.2 Validation gates

| Requirement | Suma reference | iso-10303 reference | mxg today | Gap |
|---|---|---|---|---|
| Referential closure over the EXPRESS corpus (attributes, SELECT/aggregate branches, WHERE rules, subtype constraints, supertypes/subtypes, rule applies-to, interfaces); optional documentation merge | `validate closure`, `CorpusGraph`, `ClosureValidator` | SRL manifests | none | Missing — #73 |
| Documentation EXPRESS link validation against the schema index (citing-schema interfaces only) | `validate links`, `LinkValidator`, `SchemaIndex` | documents `<<express:...>>` xrefs | generic needs/provides resolution only | Missing — #73 |
| Rendered schema-doc anchor validation (every xref and in-page `href="#..."` resolves; exit 1) | `validate anchors`, `AnchorValidator` | `schema_docs` | none | Missing — #73 |
| Source svgmap gate (`__expressg` `[.svgmap]` blocks; image exists; ordinal markers ↔ SVG anchor-wrapped shapes) with baseline ratchet | `validate svgmap`, `SvgmapValidator` | `svgmap-gate.yml`, `svgmap-baseline.yml` (362 floor) | none | Missing — #73 |
| Module mapping drift (mapping.yaml links/refpaths vs module corpus) with baseline ratchet | `validate mappings`, `MappingDrift` | `mapping-drift-baseline.yml` | none | Missing — #73 |
| Expressir load validation and documentation coverage with filters/ignore list and threshold gate | `expressir validate load`, `expressir coverage` | `validate_express.yml`, `documentation-coverage.yml`, `coverage-ignore-schemas-srl.yml`, `scripts/generate_coverage_comment.rb` | Expressir node family only (#27) | Missing — #73 |
| SARIF/JSON diagnostics for every gate | `--sarif`, S10 adapters | CI annotations/reports | diagnostics model (#20); SARIF channel open (#37) | Partial — #73, #37 |

### 4.3 SRL delivery pipeline and verification

| Requirement | Suma reference | iso-10303 reference | mxg today | Gap |
|---|---|---|---|---|
| Full SRL corpus: 43 docrefs incl. 41–47, 49–59, 61, 62, 101, 104, 105, 107–113, 501–507, 510, 517, 518, 520, 523, iso-13584-20 | `build` over `metanorma-srl.yml` | `collection-resources.yml` | none (sample only) | Missing — #70 |
| Plan inventory: per-part `iso_name`, doc id, year, inputs, `doc_hash`, `deps_hash` | `delivery plan` | `srl_plan.py` | none | Missing — #70, #71 |
| Memory-bounded staged build: per-member isolation, workers, batch size, 8 shards into shared store, shard isolate/exclude, 4 reinflate shards, warm-store skip, store banking | `build --staged*` | `build.yml` matrix `srl-0`..`srl-7`, `assemble-srl-part` | none | Missing — #70 |
| OOM/memory budget: the 46 GB semx duplicate-allocation regression and the ~4 GB single-container crash must not recur; memory/time reported | `WorkerPool`, staged processes | runner ceiling 16 GB; 2 workers/shard; shard 5 solo | #35/#36 generic budgets | Partial — #70 |
| Per-part bundle `bundle.json` + `site/` (anchors, unresolved-eref spans, owned schema docs/plain schemas, metadata) | `delivery pack` | `srl_pack_bundle.py`, design §5 | none | Missing — #71 |
| Stitch bundles: anchor/doc/attachment registries, cross-doc xref replacement, duplicate-anchor failure, index/collection-errors/build-info/reorganization log, rewrite table/broken audit | `delivery stitch` | `srl_stitch.py`, design §6 | none | Missing — #71 |
| Merged `_site/` layout contract (per-part `ISO_10303-NN_YYYY/` index/section/err pages, `schema_docs/`, `plain_schemas/`, `images/`, `sys/`, `srl_index.html`, `verify_report.json`) | `delivery stitch/frame-nav` | design §3.1, wg12-ci baseline | none | Missing — #71 |
| Cross-page fragment resolution (`resolve-fragments`): remap same-page fragment hrefs whose target renders on exactly one other page; leave ambiguous | `delivery resolve-fragments` | `ship-srl` | none | Missing — #71 |
| Assembly-time svgmap hotspot binding (`bind-svgmaps`) onto owning schema pages via presentation XML + anchor index | `delivery bind-svgmaps` | `Delivery::SvgmapBinder` | none | Missing — #71 |
| Incremental single-part injection with invariants (identity, no unknown outgoing anchor, no lost consumed anchor) and atomic swap | `delivery stitch --inject` | `make srl-inject`, design §8 | none | Missing — #71 |
| Frame navigation + publish to wg12-ci (matching or orphan branch, commit, build-info) | `delivery frame-nav` + publish | `srl_publish.sh`, `frame_nav` | none | Missing — #71 |
| Delivery verification over built site: links/fragments, diagnostics census (category+rule), inventory, site-shape census, hotspot census, page inventory, forbidden paths, JSON report | `delivery verify` | `ship-srl`, `verify-published` | parity harness #19 is different | Missing — #72 |
| Expectations manifests and ratchets (`srl-expectations.yaml`, `part2-expectations.yaml`, `smol-expectations.yaml`) | `delivery verify --expectations --no-fragments --inventory-baseline` | `verify-published`, `ship-srl`, part2 gates | none | Missing — #72 |
| Verify published artifact when only expectations change (no rebuild) | `delivery verify` on downloaded artifact | `verify-published` job | none | Missing — #72 |
| Per-clause/per-section site pages via fragment payloads (sectionsplit replacement) | Suma per-section site output | SMOL/SRL `*_section_K.html` | #61 (S-4/SMOL) | Partial — #61, #71 |

### 4.4 EXPRESS analysis, exports, query

| Requirement | Suma reference | iso-10303 reference | mxg today | Gap |
|---|---|---|---|---|
| Schema version diff (eengine or native), `.changes.yaml`, typed change manifest, classification (additive/compatible/breaking/editorial), markdown changelog, corpus impact (affected schemas + AP publications) | `compare` (`--engine`, `--typed-output`, `--changelog`, `--impact`, `--manifest`) | `.changes.yaml` in part folders | #53 node-level change streams; no schema diff | Missing — #75 |
| OWL/Turtle projection (classes, subClassOf, unionOf, oneOf, Datatype, restrictions, annotations, URN IRIs, owl:imports, corpus ontology, validation, deterministic no blank nodes) | `export --format owl [--corpus] [--urn]`, `OwlProjection` | none in CI; part of Suma tooling | none | Missing — #76 |
| JSON Schema 2020-12 projection (per schema or corpus, `$defs`, entity objects/required/allOf/closed-world leaves, oneOf, enums, aliases, aggregates, `$id` cross-refs, canonical JSON, validation) | `export --format jsonschema [--corpus] [--urn]`, `JsonSchemaProjection` | none in CI; part of Suma tooling | none | Missing — #76 |
| Corpus query: entity, usages, schema, path, search (terminal/json/yaml, exit codes) | `query` | corpus navigation/analysis | typed query model (#29) does not specify EXPRESS queries | Partial — #77 |
| MCP stdio JSON-RPC server with 7 tools (`list_schemas`, `get_schema`, `get_entity`, `find_usages`, `search_elements`, `find_dependents`, `resolve_urn`) | `mcp` | corpus agent access | agent operations/interface (#46, #55) generic | Partial — #77 |

### 4.5 Terminology and ISO 10303-2

| Requirement | Suma reference | iso-10303 reference | mxg today | Gap |
|---|---|---|---|---|
| Part2 schema manifest: `generate-schemas --exclude-paths '*_lf.exp'` | `generate-schemas` | `build.yml` part2 job, `concept-browser.yml` | none | Missing — #78 |
| Part2 concept extraction: Glossarist v3 with URN xrefs, remark→note processing, domain/section classification, provenance/sourced_from, UUIDv5, edition and linked language-codes localizations | `extract-terms` | `documents/iso-10303-2/dataset/concepts` (derived, never committed) | `glossarist.concepts` consumes existing roots; no extraction | Missing — #78 |
| Part2 register generation: hierarchical `register.yaml`, resources before modules, id/ref/urn metadata | `generate-register` | `documents/iso-10303-2/dataset/register.yaml` | none | Missing — #78 |
| Part2 build consuming generated dataset; concept-browser builds from same dataset in place | `build`/glossarist plugin | part2 job, `concept-browser.yml` (`localPath`) | `5-iso-10303-2` pilot uses external pre-built roots | Partial — #78 |
| Part2 gates: dataset never committed; STANDOC_27 term-reference integrity (baseline 1, fail > 100); undefined xrefs via expectations | compile-log gate; `delivery verify --expectations` | `build.yml` part2 gates, `part2-expectations.yaml` | none | Missing — #78, #72 |
| Translation overlay: entry fields win, omitted keep source, new language via UUIDv5, persisted localization id preserved | `ingest-translations`, `TranslationIngester` | terminology workflow | none | Missing — #79 |
| URN resolver and artifact server: tech/term/dataset URNs → canonical JSON + static HTML at URN-derived paths; Accept negotiation | `resolve`, `serve`, `UrnResolver`, `ArtifactServer` | URN artifact tree | #56 vocabulary federation is different | Missing — #79 |
| GCR packaging: `metadata.yaml`, `register.yaml`, flat `concepts/`, deterministic archive | `package-gcr`, `GcrPackage` | concept-browser package | #49/#50 packages/registry are different | Missing — #79 |

### 4.6 Build engine, caching, provenance, utilities

| Requirement | Suma reference | iso-10303 reference | mxg today | Gap |
|---|---|---|---|---|
| Content-addressed schema parse/output cache (`SUMA_SCHEMA_CACHE_DIR`); keys include source bytes + Expressir/engine versions; hit/miss counters; batch parse warming; null disabled mode | `SchemaCache`, `NullCache` | `.suma-cache` cache keys, `SUMA_SCHEMA_CACHE_DIR` | #17 generic cache | Partial — #80 |
| Dependency-aware incremental plan: state file (`plain_schemas/.suma-build-state.json`), changed schemas → transitive dependents via corpus graph | `BuildPlan`, `--incremental`, `--state-file` | CI cache of schema docs | #17 generic | Partial — #80 |
| Per-schema render reuse key (adoc + config + source + toolchain) | `SchemaCompiler` render key (`.suma-render-key`) | `schema_docs` cache | none | Missing — #80 |
| Site freshness key over source files + toolchain; skip render when unchanged; generated artifacts never inputs | `SiteBuild`, `_site/.suma-site-build.json` | build cache | none | Missing — #80 |
| Output canonicalization: position-derived UUIDv5s for id-less manifest nodes, fixed root type marker, preserve source UUIDs, byte-identical builds | `OutputCanonicalizer` | CI rerun determinism | #64 determinism bullet unspecific | Partial — #80 |
| Provenance manifest: sha256 inputs/outputs + toolchain, canonical JSON, verify recomputation and unrecorded-file reporting with exclusions, minisign/sigstore signing, release provenance signing | `Provenance`, `--provenance`, `--sign`, `--sign-key` | release provenance | #18 lineage/lock; #49 signed packages | Partial — #80 |
| Parallel per-schema export worker pool (`--jobs`) | `WorkerPool` | `--jobs 4` | #36 performance budgets | Partial — #80 |
| Build flags: compile/skip-compile, `--ext`, `-s/--schemas-all-path`, `--no-valid`, `--unresolved-eref-markers` | `build` options | CI invocations | `validate: false` arg exists; rest unspecified | Partial — #80, #71 |
| Utilities: `reformat`, `convert-jsdai`, `check_svg_quality`, `expressir` passthrough | CLI subcommands | corpus maintenance | none | Missing — #81 |

## 5. Suma command parity map

| Suma command | What mxg must provide | Status / gap |
|---|---|---|
| `suma build` (+ `--staged*`, `--incremental`, `--provenance/--sign`, `--jobs`, flags) | Collection build through the projection/pipeline, staged shard/reinflate semantics, cache/freshness/provenance | Partial — #60, #61, #62, #70, #80 |
| `suma export` (express plain/annotated/ZIP, `--publication`, `--format owl|jsonschema`) | Plain export covered by `expressir.export`; annotated/ZIP/publication #81; OWL/JSON Schema #76 | Partial — #81, #76 |
| `suma compare` | Typed schema diff + change manifest + changelog + impact | Missing — #75 |
| `suma reformat` | EXP reformatting | Missing — #81 |
| `suma generate-schemas` | Site manifest → schema manifest with exclusions | Missing — #81, #78 |
| `suma extract-terms` | Concept extraction to Glossarist v3 | Missing — #78 |
| `suma generate-register` | Hierarchical register generation | Missing — #78 |
| `suma ingest-translations` | Translation overlay | Missing — #79 |
| `suma resolve` | URN → canonical JSON + static HTML | Missing — #79 |
| `suma serve` | Artifact server with Accept negotiation | Missing — #79 |
| `suma package-gcr` | GCR archive packaging | Missing — #79 |
| `suma query` (entity/usages/schema/path/search) | Corpus query surface | Partial — #77 |
| `suma mcp` | MCP stdio server (7 tools) | Partial — #77 |
| `suma validate links` | Documentation EXPRESS link validation | Missing — #73 |
| `suma validate closure` | Referential closure | Missing — #73 |
| `suma validate mappings` | Mapping drift + baseline | Missing — #73 |
| `suma validate anchors` | Rendered-doc anchor gate | Missing — #73 |
| `suma validate svgmap` | Source svgmap gate + baseline | Missing — #73 |
| `suma delivery plan` | Part plan inventory + hashes | Missing — #70, #71 |
| `suma delivery pack` | Per-part bundle capture | Missing — #71 |
| `suma delivery stitch` | Bundle stitch + xref resolution + inject | Missing — #71 |
| `suma delivery verify` | Site verification + expectations/gates | Missing — #72 |
| `suma delivery resolve-fragments` | Cross-page fragment repair | Missing — #71 |
| `suma delivery bind-svgmaps` | Assembly-time hotspot binding | Missing — #71 |
| `suma delivery frame-nav` | Frame navigation post-process | Missing — #71 |
| `suma expressir validate/coverage` | Expressir validate/coverage gates | Missing — #73 |
| `suma convert-jsdai` | JSDAI XML + image → SVG/EXP | Missing — #81 |
| `suma check_svg_quality` | SVG quality scan | Missing — #81 |

## 6. iso-10303 CI and pipeline replacement map

| iso-10303 artifact | Current mechanism | Required mxg capability | Gap |
|---|---|---|---|
| `build.yml` matrix `smol-all`, `smol` | `suma build metanorma-smol*.yml` | SMOL all 10 parts (41–47, 49–51) descriptors + build + expectations verify | #60 comment, #70, #72 |
| `build.yml` matrix `part2` | `generate-schemas` + `extract-terms` + `generate-register` + `metanorma` compile + term-ref flood gate + `delivery verify --expectations part2-expectations.yaml` | Concept dataset generation, build, gates | #78, #72 |
| `build.yml` matrix `srl-0`..`srl-7` | `suma build metanorma-srl.yml --staged --staged-workers … --staged-shard N/8` | Staged shard render into shared store | #70 |
| `build.yml` `assemble-srl-part` | `suma build … --staged-reinflate-shard N/4` | Reinflate shard + per-part site artifact | #70 |
| `build.yml` `ship-srl` | union part sites → `delivery resolve-fragments` → `delivery verify --expectations srl-expectations.yaml --no-fragments` → zip | Stitch/union + fragment resolution + expectations verify | #71, #72 |
| `build.yml` `verify-published` (srl/part2/smol) | download last artifact → `delivery verify --expectations … --no-fragments` | Expectations verify on a published artifact without rebuild | #72 |
| `validate_express.yml` | `expressir validate load` over `schemas-srl.yml`, `schemas_module.yml`, `schemas_bom.yml` | Expressir load validation gate | #73 |
| `svgmap-gate.yml` | `suma validate svgmap schemas-srl.yml` | Source svgmap gate with baseline | #73 |
| `documentation-coverage.yml` | `expressir coverage … --ignore-files=coverage-ignore-schemas-srl.yml` + threshold/comment script | Coverage gate with ignore list and threshold | #73 |
| `concept-browser.yml` | generate dataset → `npm run build` from dataset in place | Generated dataset handoff to browser build | #78 |
| `validate-iso-10303-2-concepts.yml` | `suma extract-terms` smoke test / dataset generation | Concept extraction parity | #78 |
| `Makefile` `srl`, `srl-plan`, `srl-build-one`, `srl-build-all`, `srl-stitch`, `srl-verify`, `srl-inject`, `srl-publish` | Suma delivery + Python stitcher scripts | Plan/pack/stitch/inject/publish parity | #70, #71, #72 |

## 7. Sign-off criteria

mxg replaces Suma and the ISO 10303 SMOL/SRL pipelines when:

- [ ] Every Suma command in §5 has an mxg equivalent driven by
      declarative configuration and covered by specs.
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

1. #70 — SRL 43-part corpus and staged shard/reinflate build.
2. #71 — SRL bundle stitch, fragment/svgmap binding, inject, publish
   layout.
3. #72 — delivery verification and expectations gates (also gates part2
   and SMOL).
4. #60 scope extension — SMOL all parts (10 descriptors) and
   `smol-expectations.yaml`.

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

# Release readiness checklist — MXG (`feat/mxg-stack`)

Status snapshot: 2027-01-02, head `0451aad` (`origin/feat/mxg-stack`;
`main` base `cb908cb`). This tracks release gate #64 and integration PR #68.
It records verified evidence and open blockers — it is not an approval to
merge or release.

## 1. Current head and CI

- **Head:** `0451aad` (revert of the metanorma table-cell continuation pin).
- **Runner CI at `0451aad`** (run `53251796343`): `cla/ribose` pass;
  `rspec` **failure** — 1,954 examples, 9 failures, 34 pending.
  - 5 Ractor fallback-mode examples (`graph_executor_parallel_spec.rb:152`,
    `ractor_pool_spec.rb:105,145,174,198`): CI environment reports
    "Ractors unavailable" / mode `:sequential`, while specs expect
    `:fallback` and the env/worker-budget paths.
  - 4 model/edition examples (`node_adapters_spec.rb:246`,
    `node_tree_spec.rb:189`, `edition_envelope_spec.rb:102,138`): pinned
    core/model changes expose empty title/bibdata shape and bibliography
    anchor qualification differences.
  - Fixes are in progress elsewhere; do not treat #68 as merge-ready until
    the rspec job is green on the final head.
- **Pilot validation / parity leg** in `.github/workflows/rspec.yml` uses
  `metanorma/mxg-pilot-data` `feat/mxg-stack`.

## 2. Pins and clean-pin audit

- `Gemfile` / `Gemfile.lock` pin the 35 mxg stack repositories at
  `feat/mxg-stack` (see `MXG-STACK.md` for repo → branch → PR) plus
  `ceradoc 3.0.66`.
- Current render/model pins in `Gemfile.lock`: metanorma `3.6.17`
  (`323d2459295d`), metanorma-iso `3.5.76` (`21169abe253b`), metanorma-iho
  `1.4.24` (`8cb8877a7d4f`), html2doc `1.12.7`, lutaml `0.12.84`, moxml
  `0.6.97`, leptris `1.10.32.0`.
- Gate builds must start with:
  ```sh
  bundle exec ruby script/check_clean_pins.rb --root .
  ```
  with no active `BUNDLE_LOCAL__*` overrides and a clean tracked worktree.

## 3. Corpus gates

| Gate | Latest verified evidence | Remaining blockers |
|---|---|---|
| **IHO S-4** (#59) | Clean-pin full build on `e045f36` passed (`--no-cache`, 33 targets, 3 artifacts, 0 diagnostics, 24m27s, peak 3.55 GiB); re-verified PASS at `8dd391b` (SPA/static byte-identical, PDF text layout identical). | 4.9.0 edition entry still not declared in the pilot (`s4-views.yaml` is 4.10.0 only); corpus repeat-build determinism; re-run at final release pin. |
| **ISO 10303 SMOL/SRL** (#60/#70/#90) | 43-part SRL build at `684d26b` (clean invocation, staged workers 1/batch 1): `build: ok`, 566 targets, 3 artifacts / 2,478 files, wall 1248.5 s, tree peak 5.49 GiB; `mxg parity` pass 0 diagnostics; `mxg delivery verify` 345,821 links / 0 broken, 61,382 fragments / 0 broken, 13,616 hotspots / 0 broken, 125/125 schema docs/attachments; 3,311-page PDF. SMOL all-parts static site verify at `524d19f`: 51,548 links / 0 broken, 30,192 fragments / 0 broken, 6,588 hotspots / 0 broken, 242 HTML pages, 48/48 schema docs. | SMOL all-parts complete-edition PDF evidence; SMOL parity confirmation (#90); corpus repeat-build determinism; #85 43-part 8-shard + 4-way reinflate run evidence; #78 part2 workflow switch. |
| **PDFA site** (#12, child #1–#11) | Config/validate, both PDF documents compile, and `mxg parity` passes (0 errors, 8 a11y warnings) on the tracked `mxg-pilot-data` config; #1–#11 closed. | Blocked at `pdfa-pdf` by #147 (multi-row `headerrows=2` table headers in a `yaml2text` block of an included file produce an empty `fo:table-row`, FOP validation failure). Full clean-pin gate build + parity/verify at final pin after #147. |

## 4. Verification wave and stack release

- #63 verification wave: flavor follow-up commits are pushed to the stack
  branches; latest CI across all stack PRs still needs a green re-run.
- **Stack release cut (#25/#64/#92): owner decision.** Choose release
  versions, merge the stack PRs, publish gems, then pin `metanorma/mxg` and
  `metanorma/iho-s-4` Gemfiles to the released versions (no local
  overrides) and re-run the three gate builds plus `mxg delivery verify`.

## 5. M0–M6 status

| Milestone | State | Remaining / evidence |
|---|---|---|
| **M0** #25 | Open | Stack PR set + `MXG-STACK.md` done; #63 green run, release cut, pinned-only post-release builds remain. |
| **M1** #26 | Open | Node contract/projection/CLI/config delivered; #13/#15 projection emits do not yet drive the corpus builds; #19 corpus parity CI leg is fixture-only on the three gate corpora. |
| **M2** #31 | Open | Flavor package v1, declarations-as-data and LML SSOT delivered; #34 remaining package-only gaps (PDF profiles still `xsl:import` gem XSL assets; ISO DOCX data under `data/iso-dis/`; Ruby shims remain). |
| **M3** #35 | Open | Cache/lineage/diagnostics/site output delivered; #19 real-corpus parity in CI, #36 synthetic-corpus budgets (2.0 s cold / 200 ms edit not yet met), #90/ determinism remain. |
| **M4** #38 | Closed | Children #39–#46 delivered; targeted M4 specs 206 examples / 0 failures at `0451aad`. |
| **M5** #47 | Open | #48–#50 delivered; #51 fleet conversion rollout remains (roster 1 reference + 2 in_progress + 33 planned; signed conversion supported, fleet conversion + retirement of code-bearing flavor gems pending). |
| **M6** #52 | Closed | Children #53–#57 delivered; targeted M6 specs 80 examples / 0 failures at `0451aad`. |

Newer open follow-ons: #120/#148/#149/#150 (model-native presentation
pipeline; Level 1 in LutaML#2177 + metanorma#2210), #121 (fail-nicely
diagnostics/execution profiles), #126/#130/#133/#138/#141 (performance,
duplicate parse, Ractor work), #128/#129 + PR #127 (Selagraph sources/config),
#134 (staged build shared batch files), #142 (Ceradoc listing fence
workaround), #147 (PDFA table header blocker).

## 6. PR readiness

- **PR #68** (`feat/mxg-stack` → `main`): mergeable, CLA pass; `rspec`
  failing 9 tests at `0451aad`; review not approved. Not merge-ready until
  CI is green and the owner decides the release cut/merge. PR description
  updated to this state.
- **PR #127** (`feat/selagraph-input` → `feat/mxg-stack`): head `90b1689`
  (behind `feat/mxg-stack` `0451aad`), mergeable, CLA pass; `rspec` failing
  with the inherited base model/model-adaptation failures; Selagraph pilot
  spec skips pending `metanorma/metanorma#2199` in `feat/mxg-stack`. Next:
  rebase after base CI is fixed, land metanorma#2199 on `feat/mxg-stack`,
  refresh the lock, unskip/run the pilot parity spec. Do not merge here.

## 7. Release order (owner)

1. Fix the 9 runner CI failures on `feat/mxg-stack`; confirm green rspec +
   CLA on the final head.
2. Confirm #147 fix and run the PDFA full clean-pin gate build; re-run
   S-4/SRL/SMOL gates at the final commit with `check_clean_pins.rb`.
3. Owner merges the stack PRs and PR #68 (`main`).
4. Owner chooses versions, cuts the stack release, updates `metanorma/mxg`
   and `metanorma/iho-s-4` pins to released versions.
5. Re-verify the gate outputs/delivery manifests from the released pins;
   close #64/#25/#92 when evidence is recorded.

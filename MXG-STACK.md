# MXG stack manifest

The mxg stack is carried as one branch, `feat/mxg-stack`, in each metanorma
repository — the same branch name everywhere. This repository's `Gemfile`
pins the whole stack: core (`metanorma`, `metanorma-cli`, `html2doc`), the
`metanorma-plugin-*` repos, the 26 flavor/taste gems and `ceradoc`. `MXG-STACK.md` records the repository → branch → PR map; the
`feat/mxg-stack` branches are the integration record for
metanorma/mxg#24 and release gate metanorma/mxg#64 — they are pinned as-is
by the runner and rebased on main; the PRs below are cross-linked for review
and CI. PR numbers are open PRs verified on 2027-01-02; `—` means the branch
is pinned but has no open PR (the branch sits on/equal to main head).

## Repository → branch → PR

| Repository | Branch | PR |
|---|---|---|
| metanorma/metanorma | `feat/mxg-stack` | #2077 |
| metanorma/html2doc | `feat/mxg-stack` | #136 |
| metanorma/metanorma-iso | `feat/mxg-stack` | #2152 |
| metanorma/metanorma-iho | `feat/mxg-stack` | #666 |
| metanorma/metanorma-ribose | `feat/mxg-stack` | #620 |
| metanorma/metanorma-cli | `feat/mxg-stack` | #587 |
| metanorma/metanorma-taste | `feat/mxg-stack` | #460 |
| metanorma/metanorma-bipm | `feat/mxg-stack` | #807 |
| metanorma/metanorma-bsi | `feat/mxg-stack` | #695 |
| metanorma/metanorma-bsh | `feat/mxg-stack` | #62 |
| metanorma/metanorma-cc | `feat/mxg-stack` | #641 |
| metanorma/metanorma-cie | `feat/mxg-stack` | #34 |
| metanorma/metanorma-en | `feat/mxg-stack` | #26 |
| metanorma/metanorma-evs | `feat/mxg-stack` | #102 |
| metanorma/metanorma-gb | `feat/mxg-stack` | #430 |
| metanorma/metanorma-iala | `feat/mxg-stack` | #3 |
| metanorma/metanorma-iec | `feat/mxg-stack` | #698 |
| metanorma/metanorma-ieee | `feat/mxg-stack` | #927 |
| metanorma/metanorma-ietf | `feat/mxg-stack` | #438 |
| metanorma/metanorma-itu | `feat/mxg-stack` | #964 |
| metanorma/metanorma-jcgm | `feat/mxg-stack` | — (pinned; no open PR) |
| metanorma/metanorma-jis | `feat/mxg-stack` | #680 |
| metanorma/metanorma-m3aawg | `feat/mxg-stack` | #317 |
| metanorma/metanorma-nist | `feat/mxg-stack` | #577 |
| metanorma/metanorma-ogc | `feat/mxg-stack` | #1110 |
| metanorma/metanorma-oiml | `feat/mxg-stack` | #136 |
| metanorma/metanorma-pdfa | `feat/mxg-stack` | — (pinned; no open PR) |
| metanorma/metanorma-plateau | `feat/mxg-stack` | #480 |
| metanorma/metanorma-un | `feat/mxg-stack` | #368 |
| metanorma/metanorma-plugin-plantuml | `feat/mxg-stack` | #83 |
| metanorma/metanorma-plugin-datastruct | `feat/mxg-stack` | #103 |
| metanorma/metanorma-plugin-lutaml | `feat/mxg-stack` | #518 |
| metanorma/metanorma-plugin-glossarist | `feat/mxg-stack` | #133 |
| metanorma/metanorma-plugin-openapi | `feat/mxg-stack` | #43 |
| metanorma/metanorma-plugin-etassia | `feat/mxg-stack` | #24 |
| metanorma/mxg (this runner) | `feat/mxg-stack` | #68 (stack → main) |

`metanorma/mxg#127` (`feat/selagraph-input` → `feat/mxg-stack`) is the
Selagraph source/config follow-up; it is not part of the pinned stack until
merged.

## What the stack brings

- **The document model front end** (`metanorma` core): Ceradoc CoreModel →
  `Metanorma::Document::Builder` + `Metanorma::<Flavor>::Document::Builder`
  → the flavor's document root model, serialized by lutaml-model. The
  ISO builder (`metanorma-iso`) builds the ISO document vocabulary and the
  Relaton ISO bibliography; the semantic XML is verified against the legacy
  Asciidoctor front end (`script/ceradoc_parity.rb`).
- **Relaton SSOT**: every flavor reads its bibdata off the
  `Relaton::<Flavor>` models; the metadata mirrors are deleted.
- **Declarative clause types and bibliography sort**
  (`data/clause_types.yml`, `data/bibliography_sort.yml`) with per-flavor
  criteria and per-document overrides.
- **mxg pins**: this repository's `Gemfile`/`Gemfile.lock` and the
  iho-s-4 Gemfile pin the branches.

## Refreshing the pins

```sh
bundle update --conservative metanorma html2doc metanorma-cli \
  metanorma-iso metanorma-iho metanorma-pdfa metanorma-ribose \
  metanorma-bipm metanorma-bsi metanorma-bsh metanorma-cc metanorma-cie \
  metanorma-en metanorma-evs metanorma-gb metanorma-iala metanorma-iec \
  metanorma-ieee metanorma-ietf metanorma-itu metanorma-jcgm \
  metanorma-jis metanorma-m3aawg metanorma-nist metanorma-ogc \
  metanorma-oiml metanorma-plateau metanorma-taste metanorma-un \
  metanorma-plugin-plantuml metanorma-plugin-datastruct \
  metanorma-plugin-lutaml metanorma-plugin-glossarist \
  metanorma-plugin-openapi metanorma-plugin-etassia
bundle install
```

## Clean-pin audit (#92)

Gate builds (S-4 #59, PDFA #12, SMOL/SRL #60/#70) must build from the
committed `Gemfile`/`Gemfile.lock` pins alone. Before running a gate build,
check that no local overrides are active:

```sh
bundle exec ruby script/check_clean_pins.rb --root .
```

The audit fails on any active `BUNDLE_LOCAL__*` environment variable, any
`.bundle/config` local `BUNDLE_LOCAL__*`/`BUNDLE_PATH` override, a missing or
untracked `Gemfile.lock`, or uncommitted changes to `Gemfile`/`Gemfile.lock`.
It prints the resolved stack git pins (repository, branch, revision) to
record in the gate evidence. Run `bundle install` from the committed lock
and keep `git status` clean during the build.

Release readiness, gate evidence and open owner decisions are tracked in
`RELEASE-CHECKLIST.md`.

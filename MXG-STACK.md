# MXG stack manifest

The mxg stack is carried as one branch, `feat/mxg-stack`, in each metanorma
repository — the same branch name everywhere. This repository's `Gemfile`
pins the whole stack (`metanorma`, `metanorma-iso`, `metanorma-iho`,
`metanorma-pdfa`, `metanorma-ribose`, `metanorma-bipm`, `metanorma-bsh`,
`metanorma-cli`, `metanorma-evs`, `metanorma-iec`, `metanorma-ietf`,
`metanorma-itu`, `metanorma-jis`, `metanorma-nist`, `metanorma-ogc`,
`metanorma-oiml`, `metanorma-plateau`, `metanorma-taste`); the corpus
Gemfiles pin the same branches.

The branches are the integration record for the stack
(metanorma/mxg#24, release gate metanorma/mxg#64): they are pinned as-is by
the runner and rebased on main; the PRs below are cross-linked for review
and CI.

## Repository → branch → PR

| Repository | Branch | PR |
|---|---|---|
| metanorma/metanorma | `feat/mxg-stack` | #2077 |
| metanorma/metanorma-iso | `feat/mxg-stack` | #2152 |
| metanorma/metanorma-iho | `feat/mxg-stack` | #666 |
| metanorma/metanorma-ribose | `feat/mxg-stack` | #620 |
| metanorma/metanorma-cli | `feat/mxg-stack` | #587 |
| metanorma/metanorma-taste | `feat/mxg-stack` | #460 |
| metanorma/metanorma-bipm | `feat/mxg-stack` | #807 |
| metanorma/metanorma-bsh | `feat/mxg-stack` | #62 |
| metanorma/metanorma-evs | `feat/mxg-stack` | #102 |
| metanorma/metanorma-iec | `feat/mxg-stack` | #698 |
| metanorma/metanorma-ietf | `feat/mxg-stack` | #438 |
| metanorma/metanorma-itu | `feat/mxg-stack` | #964 |
| metanorma/metanorma-jis | `feat/mxg-stack` | #680 |
| metanorma/metanorma-nist | `feat/mxg-stack` | #577 |
| metanorma/metanorma-ogc | `feat/mxg-stack` | #1110 |
| metanorma/metanorma-oiml | `feat/mxg-stack` | #136 |
| metanorma/metanorma-pdfa | `feat/mxg-stack` | — (the branch sits on main head: the PDFA document class is already on main) |
| metanorma/metanorma-plateau | `feat/mxg-stack` | — (the branch sits on main head) |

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
bundle update --conservative metanorma metanorma-iso metanorma-iho \
  metanorma-pdfa metanorma-ribose metanorma-bipm metanorma-bsh \
  metanorma-cli metanorma-evs metanorma-iec metanorma-ietf metanorma-itu \
  metanorma-jis metanorma-nist metanorma-ogc metanorma-oiml \
  metanorma-plateau metanorma-taste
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

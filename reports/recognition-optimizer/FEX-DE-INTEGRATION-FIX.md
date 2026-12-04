# FEX-DE integration fix (REC-OPT-INTEGRATION-FIX)

| Field | Value |
|---|---|
| Task | `REC-OPT-INTEGRATION-FIX` (PyMaintainer v8.0.0) |
| Date | 2026-12-04 |
| Worktree | `worktrees/rec-opt-integration` |
| Branch | `rec-opt-integration` |
| Code head before this report commit | `2cee371` |
| Model | `deepseek/deepseek-v4-flash` only; ZAI not used |
| Scope | Python research lab, GT-audit wording and lab reports only; no product Dart/Kotlin, no GT file, no threshold change |

## 1. Verdict

**PASS for the two P1 findings.**

1. The Benchmark-B export at the integration head now satisfies the benchmark loader:
   `engine` is an object, `score` is always numeric, `textSource` is present, and a shared
   group-header observation is representable because `assignmentId` is the unique row key.
   The regenerated Wohngeld B/AB/ABC artifacts load and score (`B: RUN`, not `NOT_RUN`).
2. One normalizer is pinned for the B headline: the official
   `tools/metrics/field_metrics.dart` `_normalizeLabel` plus the claim contract, identical to
   variant A. The assignment lab's `canonical_text` result is reported only as a diagnostic.
   138 / 148 / 159 / 161 are reconciled below by definition.
3. The GT-audit P3 wording is corrected in `FEX-DE-GT-AUDIT.md` and `.json`.

The full lab suite passes: **225 tests, OK** with the shared venv and the run reports root.

## 2. P1-1 — export and loader schema

| Contract point | Broken head (`9c89fc6`) | Fixed head (`2cee371`) |
|---|---|---|
| `engine` | string `recognition-optimizer-assignment/1` | object `{name: "recognition-optimizer-assignment", version: "1"}` |
| `score` | `null` on 41 ambiguous/unresolved entries | number on every entry (`0.0` when the field has no cost) |
| shared observation | 24 `observationId` values repeated by up to 12 fields; loader rejected them | repeated `observationId` allowed with distinct `fieldId`; `assignmentId` is unique |
| `fieldId` | unique | unique (unchanged) |
| `textSource` | absent | `pdf-text-layer` |
| `assignmentId` | absent | stable unique row key `<fieldId>:<slot>` |

The loader now requires the engine object, requires numeric scores, allows repeated
`observationId`, and rejects duplicate `assignmentId` or duplicate `fieldId`. The writer and
validator use the same rules. A one-to-many caption therefore exports as several rows that
share one observation but keep distinct fields and row ids.

Regenerated Wohngeld artifact
`reports/recognition-optimizer/benchmark-B/export/wohngeld-bayern-mietzuschuss.assignments.json`:

| Property | Value |
|---|---|
| Form | `wohngeld-bayern-mietzuschuss` |
| Source sha256 | `35a760c0c3b4a6ab5b97e6e1a93310b01e0400c21c23af45f243e24c6970cfb2` |
| Assignments | 333 |
| Status | assigned 277, ambiguous 27, unresolved 29 |
| Duplicate `fieldId` / `assignmentId` | 0 / 0 |
| Repeated `observationId` groups | 24 |
| Repeat solve | byte-identical |
| File sha256 | `5bec13fbbed5cb4e59a9c9ae6b309a2950a44c241906f0b729fefd2f0de30f90` |

Benchmark result at this head (official normalization + claim semantics):

| Variant | Status | Forms run | Label accuracy | Coverage | E2E recall | F1 | Fully correct |
|---|---|---:|---|---|---|---|---|
| A | RUN | 1/6 | 0.4907 (106/216) | 0.9598 (215/224) | 0.2753 (106/385) | 0.318318 | 94/385 |
| B | **RUN** | 1/6 | **0.6852 (148/216)** | 0.9330 (209/224) | 0.3844 (148/385) | 0.447130 | 132/385 |
| AB | RUN | 1/6 | 0.6852 (148/216) | 0.9330 (209/224) | 0.3844 (148/385) | 0.447130 | 132/385 |
| ABC | RUN | 1/6 | 0.6852 (148/216) (+C proxy) | 0.9330 (209/224) | 0.3844 (148/385) | 0.447130 | 132/385 |

AB and ABC equal B for field metrics by construction: C is proxy-only and never changes a
label. The benchmark's official `field_metrics` reproduction check still reports `MATCH`.

## 3. P1-2 — one pinned B normalizer

Pinned metric for B and A:

- Normalizer: `tools/metrics/field_metrics.dart` `_normalizeLabel` (whitespace collapse,
  lowercase, umlaut folding, keep letters and numbers, other characters become spaces).
- Semantics: claim contract. Only `status == "assigned"` carries `labelText`; `ambiguous`
  and `unresolved` clear it.
- Field set: same-page IoU >= 0.5 one-to-one matching, 224 matched production fields, 216
  with a GT label. This is the benchmark/A field set.

`canonical_text` (NFKC, soft-hyphen removal and word rejoin, punctuation collapse) remains a
diagnostic only. It is not a Benchmark-B headline.

### Reconciled counts

| Count | Artifact | Engine | Normalizer | Semantics | Correct |
|---|---|---|---:|---|---|
| 138 | predecessor export, `artifacts/assignments/…` | `d3d1bc0` | official `_normalizeLabel` | claim | 138/216 = 0.6389 |
| 148 | head export, `benchmark-B/export/…` | `recognition-optimizer-assignment@1` (`2cee371`) | official `_normalizeLabel` | claim | **148/216 = 0.6852** |
| 159 | head solver, claim rows | `recognition-optimizer-assignment@1` (`2cee371`) | `canonical_text` | claim | 159/216 = 0.7361 |
| 161 | head solver, all labels | `recognition-optimizer-assignment@1` (`2cee371`) | `canonical_text` | all solver labels, ambiguous retained | 161/216 = 0.7454 |

Why the numbers differ:

- **138 → 148**: the head solver improves the official-normalization claim count by 10 fields
  over the frozen `d3d1bc0` export. This is the real engine delta.
- **148 → 159**: 11 GT labels contain a soft hyphen. The official normalizer turns the soft
  hyphen into a space and does not rejoin the word; `canonical_text` removes it and rejoins
  the word. Examples: `Staatsange␣hörigkeit`,
  `Verhältnis zur␣antragstellen␣den Person`, `Verwandt␣schaftsverhältnis`,
  `Monatlicher Be␣trag`.
- **159 → 161**: two `ambiguous` solver labels would match GT, but the export claim contract
  clears them. They are not part of the B headline.

The 138 count reproduces with the predecessor artifact and the benchmark's official
normalizer. The 148 count reproduces with the regenerated head export. The 159 and 161
counts are the assignment lab's canonical diagnostics. No row mixes a normalizer with a
different semantic contract.

## 4. GT-audit P3 corrections

Updated in `reports/recognition-optimizer/FEX-DE-GT-AUDIT.md` and `.json`:

- `p02-text-006` is now `propose`, with evidence marked inferential. It is not one of the 42
  findings; the printed column header is plausible but no adjacent caption on that field
  alone proves the reassignment.
- The Tier-1 arithmetic is fixed: **8 real GT corrections + 6 additional provable
  corrections (`p02-check-001/006/010/014/018`, `p02-text-010`) + 1 proposal
  (`p02-text-006`) = 15 Tier-1 rows** (14 apply + 1 propose). The old sentence listed all 15
  rows in the "7 additional" parenthetical.
- `p06-text-009` now reads "diagnostic rule artifact; GT label is also missing". The rule
  classification and the Tier-2 label-completeness finding no longer conflict.

## 5. Tests

Shared venv:
`worktrees/rec-opt-core/tools/research/recognition_optimizer/.venv/bin/python`.

```sh
cd tools/research/recognition_optimizer
REC_OPT_REPORTS_ROOT=<run>/reports \
  <shared-venv>/bin/python -m unittest discover -s tests
```

Result: **225 tests, OK (0 skipped)**. Breakdown:

| Suite | Tests |
|---|---:|
| assignment (blocks, cost, export, solver) | 36 |
| benchmark (`tests/benchmark`) | 59 |
| textnorm (rules, smoke) | 67 |
| preprocess (smoke, transforms) | 22 |
| core (schema/io, diagnostics) | 40 |

New regression coverage:

- export: engine object, numeric score, `textSource`, unique `assignmentId`, one-to-many
  group header with a repeated `observationId`, and rejection of a string engine or null score;
- loader: repeated `observationId` with distinct fields is accepted; duplicate
  `assignmentId` and duplicate `fieldId` are rejected;
- normalization: `normalize_label` is the pinned module function; the official normalizer
  does not rejoin a soft-hyphen word while `canonical_text` does.

## 6. Reproduce

```sh
VENV=<run>/worktrees/rec-opt-core/tools/research/recognition_optimizer/.venv
LAB=<run>/worktrees/rec-opt-integration/tools/research/recognition_optimizer
R=<run>/reports/recognition-optimizer

# regenerate the export and the assignment-lab metrics
cd "$LAB" && "$VENV/bin/python" -m recognition_optimizer.assignment.benchmark_b \
  --pdf <corpus>/fex-de/wohngeld/wohngeld-bayern-mietzuschuss-antrag.pdf \
  --gt <gt>/wohngeld/wohngeld-bayern-mietzuschuss.json \
  --predictions <run>/fex-de/corpus/2026-12-04-smoke-2forms-r2/forms/wohngeld-bayern-mietzuschuss.json \
  --form-id wohngeld-bayern-mietzuschuss \
  --out "$R/benchmark-B" --export-dir "$R/benchmark-B/export"

# B / AB / ABC at the head export
cd "$LAB" && "$VENV/bin/python" -m recognition_optimizer.benchmark.cli \
  --gt-manifest <gt>/manifest.json --gt-root <gt> \
  --run-index "$R/run-index.json" \
  --assignment-dir "$R/benchmark-B/export" \
  --preprocess-dir "$R/artifacts/preprocess" \
  --variant A --variant B --variant C --variant AB --variant ABC \
  --reference-metrics <run>/fex-de/corpus/2026-12-04-wg-corpus-metrics/metrics.json \
  --task REC-OPT-INTEGRATION-FIX \
  --out-json "$R/FEX-DE-BENCHMARK-INTEGRATION-FIX.json" \
  --out-md "$R/FEX-DE-BENCHMARK-INTEGRATION-FIX.md"
```

The previously reviewed benchmark report `FEX-DE-BENCHMARK-CONT.json/.md` was regenerated
at this head with the same export, so its B/AB/ABC rows now read 148/216. The pre-fix files
are preserved under `reports/recognition-optimizer/archive/2026-12-04-pre-integration-fix/`.

## 7. Files changed

```
recognition_optimizer/normalization.py                    (new, pinned official normalizer)
recognition_optimizer/assignment/export.py                 engine object, numeric score,
                                                           assignmentId, textSource, validation
recognition_optimizer/assignment/evaluate.py               normalizer parameter and label
recognition_optimizer/assignment/cli.py                    official claim metric
recognition_optimizer/assignment/benchmark_b.py            official claim in the report
recognition_optimizer/benchmark/metrics.py                 imports the pinned normalizer
recognition_optimizer/benchmark/variants.py                loader accepts repeated observationId
tests/test_assignment_export.py                            export contract regression tests
tests/benchmark/test_variants.py                           loader regression tests
tests/benchmark/test_metrics.py                            normalization pin tests
README.md, recognition_optimizer/benchmark/README.md       contract documentation
reports/recognition-optimizer/FEX-DE-GT-AUDIT.md/.json     P3 wording corrections
reports/recognition-optimizer/FEX-DE-INTEGRATION-FIX.md/.json  this report
```

## 8. Blockers and limits

- Only Wohngeld has a variant-A production run, so B/AB/ABC cover 1/6 registry forms. This is
  a data limit, not a schema or normalizer blocker.
- AB and ABC equal B for field metrics because C is proxy-only; C still covers 6/6 forms.
- The B numbers are lab results on PDF text-layer observations, not device OCR field metrics.
- No product Dart/Kotlin, no GT file, and no threshold was changed. The worktree is not pushed.

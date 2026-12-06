# T403 recall reconstruction from production OCR words (2026-12-06)

Lab evidence only. No product runtime, scorer, threshold or ground truth changed.

Branch `fex-de-recall-ocr`. The table-cell recall lab can now build its
caption/field text evidence from the production `ocrDiagnostics` lines instead
of the PDF text layer. The same gated fusion is measured on run
`run-20261206-main-e2e`, and a text-role gate over the OCR lines is measured
against the four false additions.

## 1. Inputs and provenance

| Input | Value |
|---|---|
| Product run | `run-tscn02hu/reports/t403/run-20261206-main-e2e/wohngeld-run.json` |
| Run sha256 | `796f53c98e5b45e76fde4c2e392ca0a8219b2b993f93e6a250de582f076e1d4c` |
| PDF | `.../run-20261206-main-e2e/Wohngeldantrag.pdf` |
| PDF sha256 | `57f4f3f98671a3c659f131cfd6d58abf5eb80a0a2c585ddd575761fe60c21463` |
| v3 GT | `fex-de-t403-gt-full:specs/001-scanned-form-workflow/reports/artifacts/2026-12-05-t403-gt-full-v3/field-gt-v3.json` |
| v3 GT sha256 | `2411a3b775320a17eb5ef289fccef95cc6f37ad9a05ceb6edd7f93fa8fce0994` |
| v3 GT fields | 388 |
| OCR control | `ocrDiagnostics`, 200 dpi, 8 pages, 633 lines |
| OCR source | `production-raster-port+production-mlkit-control` |

The GT file was read from branch `fex-de-t403-gt-full` (artifact directory
`2026-12-05-t403-gt-full-v3`). Its sha256 equals the lab copy
`reports/t403/lab-fex-de-textmissing/field-gt-v3.json`, so the prior lab result
and this run use the same reference. No GT was reconstructed.

Page index 3 (page 4) control OCR contains the complete printed Euro header:
`Höhe der (Brutto-)`, `Einnahmen bzw.`, `(erhöhte Werbungs-`,
`betreuungskosten`, `ggf. bitte auf geson-`, `dertem Blatt)`, `- in Euro -`.

## 2. Method

`tools/research/recognition_optimizer/tools/table_recall_lab.py` gained
`--words-source {pdf,ocr}` (default `pdf`). With `ocr`, `Word` boxes are built
from `ocrDiagnostics.pages[*].lines` (text plus display-point rect) and passed
to the existing raster prototype. Rules and ink still come from the rendered
PDF; only caption/text evidence changes. The run also detects both sources and
reports the delta, so the text-layer result stays reproducible.

The gated fusion is unchanged: `table_cell` bands with blank-band height / cell
height >= 0.55, `multiline` bands >= 0.50, drop candidates overlapping a
production prediction at IoU >= 0.5, match to v3 at IoU >= 0.5.

## 3. Production baseline

| | Predictions | TP | FP | FN | Recall | Precision | F1 |
|---|---:|---:|---:|---:|---:|---:|---:|
| Production | 323 | 317 | 6 | 71 | 81.70 % | 98.14 % | 89.17 % |

## 4. Text layer vs production OCR words

| Word source | Candidates | Additions | TP | FP | Recall | Precision | F1 |
|---|---:|---:|---:|---:|---:|---:|---:|
| PDF text layer | 395 | 40 | 36 | 4 | 90.98 % | 97.25 % | 94.01 % |
| Production OCR | 319 | 40 | 36 | 4 | 90.98 % | 97.25 % | 94.01 % |
| Delta (OCR - text layer) | -76 | 0 | 0 | 0 | 0.00 pp | 0.00 pp | 0.00 pp |

The candidate pool shrinks because PDF-only whitespace candidates do not
survive OCR line geometry, but the gated reconstruction set is identical. This
reproduces the prior lab-only result
(`reports/fex-de/2026-12-06-t403-recall-reconstruction.json`: 40 candidates,
36 TP, 4 FP, R 90.98, P 97.25, F1 94.01). Replacing the PDF text layer with
production OCR words changes the measured fusion by exactly zero.

## 5. Fused result on production OCR words

| | Predictions | TP | FP | FN | Recall | Precision | F1 |
|---|---:|---:|---:|---:|---:|---:|---:|
| Production | 323 | 317 | 6 | 71 | 81.70 % | 98.14 % | 89.17 % |
| + OCR reconstruction (no role gate) | 363 | 353 | 10 | 35 | **90.98 %** | **97.25 %** | **94.01 %** |

The 40 candidates (32 `table_cell`, 8 `multiline`) recover 36 of the 71
production false negatives. Recovered IDs are in the evidence JSON.

## 6. The four false additions and text roles

Caption blocks are built from the OCR lines with the assignment lab's
deterministic block grouping. Roles: `unit` (pure Euro/€ annotation),
`instruction` (>= 8 words or >= 90 chars with >= 5 words), `header`
(heading-like, <= 4 words), `caption` (everything else).

| # | Page | Surface | Rect (pt) | Blank | Role | Block text | Band / line height | Nearest v3 | IoU | Conservative gate |
|---:|---:|---|---|---:|---|---|---:|---|---:|---|
| 1 | 1 | multiline | 362.52, 141.84, 182.52 x 84.24 | 0.863 | header | `Eingangsstempel` | 9.00 | none | 0.000 | **reject** |
| 2 | 4 | table_cell | 59.76, 130.68, 93.24 x 116.28 | 0.748 | header | `Haushaltsmitglieder` | 15.38 | none | 0.000 | **reject** |
| 3 | 6 | table_cell | 469.44, 666.72, 74.16 x 11.52 | 0.552 | unit | `Euro` | 2.00 | `p06-numb-012` | 0.456 | keep |
| 4 | 6 | table_cell | 469.44, 709.20, 74.16 x 11.52 | 0.561 | unit | `Euro` | 2.00 | `p06-numb-014` | 0.457 | keep |

Role distribution over the 40 additions: caption 8, header 26, instruction 2,
unit 4.

The conservative gate rejects a **single-word header over a band at least
8 caption line heights tall** as a box/column label, not a field caption. It
removes additions 1 and 2 and leaves all other roles untouched.

## 7. Text-role gate effect

| Variant | Kept | Removed additions | False removed | True lost | Predictions | TP | FP | FN | Recall | Precision | F1 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Off | 40 | 0 | 0 | 0 | 363 | 353 | 10 | 35 | 90.98 % | 97.25 % | 94.01 % |
| Conservative | 38 | 2 | **2** | **0** | 361 | 353 | 8 | 35 | 90.98 % | **97.78 %** | **94.26 %** |
| Strict unit | 34 | 6 | **4** | **2** | 357 | 351 | 6 | 37 | 90.46 % | 98.32 % | 94.23 % |

- **Conservative** removes 2 of 4 false additions with **zero** lost true
  reconstructions. Precision rises 0.54 pp and F1 0.25 pp; recall is unchanged.
- **Strict unit** (reject every unit-only candidate) removes all 4 false
  additions but loses the true reconstructions `p06-numb-002` and
  `p06-text-003`. Recall drops 0.52 pp; it is reported as a cost measurement and
  is not recommended.
- The two remaining false additions are not a role failure: their only adjacent
  text is the trustworthy unit `Euro`, and their nearest v3 numbers overlap at
  IoU 0.456/0.457. They are short lower blank runs inside a Euro cell whose
  printed unit occupies the cell top. The fix is row-aware cell-band geometry
  (snap the band to the full row/cell), not a text-role rejection.

The gate never hides a lost true reconstruction: lost IDs are listed in
`textRoleGate.variants.*.removedTrue`, and the conservative variant is empty.

## 8. Port spec

A precise post-OCR Dart stage specification (input, geometry, text-role gate,
candidate schema, ID/coordinate contracts, conflict checks, RED/GREEN and
negative tests, and the exact E2E comparison plan) is at:

`reports/fex-de/2026-12-06-t403-recall-ocr-words-port-spec.md`

Nothing was activated. The graph solver remains off. No product code, scorer,
GT or threshold changed.

## 9. Reproduction and tests

```
tools/research/recognition_optimizer/.venv/bin/python   tools/research/recognition_optimizer/tools/table_recall_lab.py   --pdf <Wohngeldantrag.pdf> --gt <field-gt-v3.json>   --run <wohngeld-run.json> --out /tmp/recall-ocr.json --words-source ocr
```

- Lab unit tests: `tests.test_table_recall_lab` 9/9.
- Full lab suite: 276 tests, 2 skipped, OK.
- Evidence JSON: `reports/fex-de/2026-12-06-t403-recall-ocr-words.json`.

## 10. Files

- `tools/research/recognition_optimizer/tools/table_recall_lab.py`
- `tools/research/recognition_optimizer/tests/test_table_recall_lab.py`
- `reports/fex-de/2026-12-06-t403-recall-ocr-words.json`
- `reports/fex-de/2026-12-06-t403-recall-ocr-words.md`
- `reports/fex-de/2026-12-06-t403-recall-ocr-words-port-spec.md`

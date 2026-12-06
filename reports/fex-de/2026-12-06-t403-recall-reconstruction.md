# T403 recall reconstruction and next quality gap (2026-12-06)

Lab-only. Branch `fex-de-textmissing`, base `c68b613`. No product code, scorer or
ground truth changed in this step.

## 1. Starting state validated against stored artifacts

The reported detector state is consistent with
`reports/fex-de/2026-12-05-t403-detector-false-candidates.{md,json}`, the v3
artifact `2026-12-05-t403-gt-full-v3`, and run
`run-20261205-textmissing-product`:

| Metric | Value |
|---|---:|
| Field precision / recall / F1 | 98.14 % / 81.70 % / 89.17 % |
| False candidates | 6 |
| v2 label accuracy / coverage | 82.96 % / 96.28 % |
| v3 full-form label accuracy / coverage | 69.72 % / 96.21 % |
| v3 non-checkbox label accuracy | 50.43 % |
| Fully correct logical fields | 186 / 388 |
| Field type accuracy | 77.60 % |
| Recognition / targeted tests | 638 / 638, 25 / 25 |
| Independent review | PASS |

## 2. The 71 false negatives

All 71 unmatched v3 fields are non-checkbox fields (the 202 checkboxes are
matched 202/202):

| Property | Distribution |
|---|---|
| Type | text 33, number 24, date 7, multiline 7 |
| Container | enclosing cell 69, one-side-open cell 2 |
| Sides | LRTB 69, RTB 1, LTB 1 |
| Table context | table-cell 60, unresolved 11 |
| Cause | **in-cell printed caption 67**, blank cell 4 |

69 of 71 false negatives have **zero IoU** with any production prediction. The
cells are not segmented into a writable band at all. The dominant cause is a
printed caption inside a framed cell: the caption ink splits or rejects the white
interior, and the large-field text filter rejects the whole cell. The blank
writing area below the caption is never emitted.

## 3. Lab reconstruction

The existing raster research prototype (`recognition_optimizer.geometry.raster`)
already models a framed cell as *blank writing band below its printed caption*.
A gated fusion was measured:

- take prototype `table_cell` bands with blank-band height / cell height ≥ 0.55
  and `multiline` bands with ratio ≥ 0.50;
- drop any candidate overlapping a production prediction at IoU ≥ 0.5;
- match the rest against the v3 reference at IoU ≥ 0.5.

Reproduce with:

```
tools/research/recognition_optimizer/.venv/bin/python   tools/research/recognition_optimizer/tools/table_recall_lab.py   --pdf <Wohngeldantrag.pdf> --gt <field-gt-v3.json>   --run <wohngeld-analysis.json> --out /tmp/table-recall.json [--graph]
```

## 4. Measured fusion (strict IoU, v3 reference)

| | Predictions | TP | FP | Recall | Precision | F1 |
|---|---:|---:|---:|---:|---:|---:|
| Production | 323 | 317 | 6 | 81.70 % | 98.14 % | 89.17 % |
| + reconstruction | 363 | 353 | 10 | **90.98 %** | **97.25 %** | **94.01 %** |

The 40 reconstructed candidates (32 table_cell, 8 multiline) recover **36 of the
71** false negatives and add **4** false candidates. Precision remains 97.25 %;
recall rises by 9.28 pp and F1 by 4.84 pp.

### Graph label diagnostic (separate normalizer, not the official metric)

Using `canonical_text` only as a lab diagnostic: production labels 309 assigned /
259 correct; fused labels 345 assigned / 291 correct. That is +32 correct primary
claims and +36 coverage, with 13 wrong claims (the 4 false additions plus 4
wrong labels and 5 unit/heading fragments). The graph solver stays off by
default.

## 5. False additions (4)

| Page | Surface | Rect (pt) | Blank ratio |
|---:|---|---|---:|
| 1 | multiline | 362.5, 141.8, 182.5 × 84.2 | 0.863 |
| 4 | table_cell | 59.8, 130.7, 93.2 × 116.3 | 0.748 |
| 6 | table_cell | 469.4, 666.7, 74.2 × 11.5 | 0.552 |
| 6 | table_cell | 469.4, 709.2, 74.2 × 11.5 | 0.561 |

These are large blank areas or narrow strips without a trustworthy field
caption. A text-role gate (caption vs header/instruction/unit) is the next
constraint.

## 6. Port plan

1. Re-run the reconstruction with **OCR-control words** instead of the PDF text
   layer, so the result is evidence from the production OCR path.
2. Add text-role gating for captions, headers, instructions and units.
3. Design an explicit post-OCR reconstruction stage that adds evidence-backed
   candidates before typing/assembly; review required.
4. Measure on Bafoeg and Buergergeld development families before activation.
5. Keep the graph solver disabled until it shows a product gain.

No recall is claimed as a product improvement yet. The lab fusion is a
reproducible candidate, not a release.

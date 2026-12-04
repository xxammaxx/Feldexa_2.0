# FEX-DE field geometry (REC-OPT-GEOMETRY)

| Field | Value |
|---|---|
| Task | `REC-OPT-GEOMETRY` (PyMaintainer v8.0.0) |
| Date | 2026-12-04 |
| Worktree | `worktrees/rec-opt-geometry` |
| Branch | `rec-opt-geometry` |
| Base | `origin/main` `61cc882` |
| Model | `deepseek/deepseek-v4-flash` only; ZAI not used |
| Scope | Python/OpenCV research prototype, structural classification, tests, report. No product Dart edit in this slice. |

## 1. Verdict

The dominant Wohngeld error class is **field geometry**, and it is not one cause. The 161 missing
GT fields split into three big general layouts:

1. **Drawn option squares inside ruled rows** (68 fields: 65 `checkbox_option_group`,
   3 `checkbox_standalone_square`). The printed square exists in every one (stroke IoU
   0.45-0.93), but the AcroForm widget is smaller or offset from it and the product misses
   the square.
2. **Ruled table cells with a printed caption and a blank writing band** (63
   `table_cell_caption_band` + 13 `table_cell_writing_line` = 76 fields). The writable
   band is the blank part of the cell, not the whole cell.
3. **Open or borderless writing areas** (11 `table_cell_open_frame`, 5 `multiline_area`,
   1 `borderless_whitespace` = 17 fields). A fourth side is missing or the band has no
   rule at all.

The raster prototype measures **P 0.9077 / R 0.9195 / F1 0.9135** on all 385 Wohngeld GT
fields (390 candidates, 354 matched, mean IoU 0.8151). The same rules run unchanged on six
GT forms (1,066 fields, aggregate P 0.7607 / R 0.7008 / F1 0.7295), so the result is not a
Wohngeld-only lookup.

This is a **detection** result. It is not an end-to-end label metric and it does not claim the
Benchmark-B label number. The prototype uses the PDF text layer only as a research stand-in
for OCR text anchors; it never reads a product prediction as ground truth.

## 2. Inputs and independence

| Role | Path |
|---|---|
| Corpus PDF | `corpus/fex-de/wohngeld/wohngeld-bayern-mietzuschuss-antrag.pdf` (sha256 `35a760c0c3b4...`) |
| Independent GT | `specs/001-scanned-form-workflow/reports/artifacts/2026-12-04-fex-de-gt/wohngeld/wohngeld-bayern-mietzuschuss.json` (schema 1.1.0, 385 fields) |
| Product diagnostics | `reports/recognition-optimizer/diagnostics/report.json` (397 findings) |
| Product run | `reports/fex-de/corpus/2026-12-04-smoke-2forms-r2/forms/wohngeld-bayern-mietzuschuss.json` (333 suggestions) |

GT is binding-checked: the PDF sha256 equals `source.sourceBinding.sourcePdfSha256`. The
product run is used only to classify the 109 unmatched predictions in section 4; it is never a
GT source.

## 3. The 161 missing GT fields by structural cause

Measured from the GT field rectangle plus the PDF's printed rules and words. A field is
"missing" when no product suggestion reaches IoU >= 0.5 (the diagnostics `unmatched_gt`
set). The cause is assigned by printed structure only; no form id or page coordinate is used.

| Cause | Count | What is printed around the field |
| --- | ---: | --- |
| `checkbox_option_group` | 65 | A small drawn option square in a dense option row or table cell |
| `table_cell_caption_band` | 63 | A ruled cell with a caption at the top and a blank band below |
| `table_cell_writing_line` | 13 | A cell whose only bottom edge is a writing rule |
| `table_cell_open_frame` | 11 | A three-sided cell or a cell with one broken side |
| `multiline_area` | 5 | A tall blank area (IBAN/BIC, large address block) |
| `checkbox_standalone_square` | 3 | An isolated small option square at the left margin |
| `borderless_whitespace` | 1 | A caption with a blank signing band and no rule |
| **Total** | **161** | |

Ids (full list, grouped):

```
checkbox_option_group (65)
p01-check-006, p01-check-019, p02-check-001, p02-check-002, p02-check-003, p02-check-004,
p02-check-005, p02-check-006, p02-check-007, p02-check-008, p02-check-009, p02-check-010,
p02-check-011, p02-check-012, p02-check-013, p02-check-014, p02-check-015, p02-check-016,
p02-check-017, p02-check-018, p02-check-019, p02-check-020, p03-check-033, p04-check-001,
p04-check-002, p04-check-003, p04-check-004, p04-check-005, p04-check-006, p04-check-007,
p04-check-008, p04-check-009, p04-check-010, p04-check-011, p04-check-012, p04-check-013,
p04-check-014, p04-check-015, p04-check-016, p04-check-017, p04-check-018, p04-check-019,
p04-check-020, p04-check-021, p04-check-022, p04-check-023, p04-check-024, p04-check-025,
p04-check-026, p04-check-027, p04-check-028, p04-check-029, p04-check-030, p04-check-031,
p04-check-032, p04-check-033, p04-check-034, p04-check-035, p04-check-036, p05-check-006,
p05-check-007, p05-check-008, p05-check-009, p05-check-012, p06-check-019

table_cell_caption_band (63)
p01-text-003 .. p01-text-015, p02-text-036 .. p02-text-049, p02-text-053,
p03-text-001 .. p03-text-006, p04-text-031/032/035/036, p05-text-001 .. p05-text-009,
p06-text-001/010/011/012/013/014/016/017/018, p07-text-001/002/006/008/009,
p08-text-002/003

table_cell_writing_line (13)
p01-text-001, p02-text-050, p02-text-051, p04-text-013, p04-text-018, p04-text-023,
p04-text-028, p05-text-010, p06-text-004, p06-text-005, p06-text-006, p06-text-007,
p06-text-009

table_cell_open_frame (11)
p02-text-052, p04-text-003, p04-text-008, p04-text-033, p04-text-034, p04-text-037,
p04-text-038, p06-text-003, p06-text-015, p07-text-003, p07-text-004

multiline_area (5)
p01-text-002, p01-text-016, p07-text-007, p07-text-010, p07-text-011

checkbox_standalone_square (3)
p01-check-003, p01-check-004, p01-check-005

borderless_whitespace (1)
p08-text-001
```

The GT itself labels 12 of the 161 as `gt_reference_defect` or `ambiguous_assignment`, not
`field_geometry`; their printed structure is still in the table above. The geometry findings
proper are 149 of the 161.

## 4. The 258 geometry mismatches by direction and cause

`field_geometry` is 258 diagnostics findings: 149 missing GT fields and 109 unmatched
predictions. The two directions have different remedies and must not be summed as one count.

| Direction | Cause | Count | Meaning |
| --- | --- | ---: | --- |
| GT | `checkbox_option_group` | 65 | No product box at the option square |
| GT | `table_cell_caption_band` | 52 | No product box at the cell's writing band |
| GT | `table_cell_writing_line` | 12 | No product box at the ruled writing band |
| GT | `table_cell_open_frame` | 11 | No product box at the open/three-sided cell |
| GT | `multiline_area` | 5 | No product box at the tall writing area |
| GT | `checkbox_standalone_square` | 3 | No product box at the isolated square |
| GT | `borderless_whitespace` | 1 | No product box at the borderless signing band |
| | **GT subtotal** | **149** | |
| Prediction | `box_inset_smaller_than_field` | 56 | A product box inside the GT box; median GT coverage 0.44, prediction fully inside GT |
| Prediction | `spurious_whitespace_region` | 48 | A product box in a label/paragraph gap with no field |
| Prediction | `box_offset` | 3 | Same field, shifted box |
| Prediction | `spurious_glyph_like_square` | 1 | A small near-square printed artifact |
| Prediction | `spurious_line_fragment` | 1 | A thin rule fragment |
| | **Prediction subtotal** | **109** | |
| | **Total** | **258** | |

The 56 `box_inset` predictions are not a separate missing-field class: they are the same
phenomenon as the missing table cells. The product finds the inner text area while GT records
the larger cell/widget envelope (mean IoU 0.42-0.49, prediction covered by GT). Fixing the
cell-band geometry fixes both directions.

Representative ids (full rows are in the `.json`):

```
unmatched GT caption band: p01-text-003, p01-text-004, p01-text-007, p01-text-009, ...
unmatched predictions inset: s_p1_0008, s_p1_0009, s_p1_0019, s_p1_0030, ...
unmatched predictions spurious: s_p0_0001, s_p0_0002, s_p1_0060, s_p2_0007, ...
```

## 5. Raster prototype

Python package `tools/research/recognition_optimizer/recognition_optimizer/geometry/`:

| Module | Role |
| --- | --- |
| `pdf_geometry.py` | MuPDF trace rules + poppler word boxes, display points |
| `structure.py` | Structural cause classifier and box helpers |
| `raster.py` | OpenCV surface detectors (rendered page + word anchors) |
| `evaluate.py` | Strict IoU and envelope matching, P/R/F1 |
| `cli.py` | One-form measurement, diagnostics join |
| `suite.py` | Six-form run and aggregate report |

The prototype detects five general surfaces without a form id or page coordinate:

1. **Drawn option square**: an enclosed thin near-square hole whose nominal drawn side
   (white interior plus measured stroke) is 4-14 pt, with a uniform stroke on all four
   mid-rays and a word-containment rejection for glyph counters.
2. **Table cell writing band**: an enclosed cell's largest maximal blank row run. Thin
   internal ticks (segmented digit boxes) do not break the run because the row-density
   threshold is 8 %.
3. **Writing-line band**: the blank band above a standalone horizontal rule that is not a
   cell border.
4. **Open/three-sided cell**: frame completion from two vertical rules plus an aligned
   top or bottom rule, followed by the same caption-band split.
5. **Shaded writing band** (cross-form): a long run of uniform light-grey pixels, split
   like a cell. This is what Bafög uses instead of frames.

Precision guards: print-margin exclusion, minimum band ink fraction, blank-run requirement,
word-box rejection for checkbox counters, and one-to-one kind-compatible matching.

## 6. Measured detection results

Strict matching: same page, compatible kind (text candidate -> text/multiline; checkbox ->
checkbox/radio), one-to-one, IoU >= 0.5.

| Form | GT fields | Candidates | TP | Precision | Recall | F1 | Mean IoU |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| wohngeld-bayern-mietzuschuss | 385 | 390 | 354 | 0.9077 | 0.9195 | 0.9135 | 0.8151 |
| bafoeg-formblatt-1 | 235 | 117 | 78 | 0.6667 | 0.3319 | 0.4432 | 0.7591 |
| buergergeld-anlage-uh1 | 44 | 43 | 38 | 0.8837 | 0.8636 | 0.8736 | 0.6624 |
| auslaender-aa-nationales-visum | 154 | 163 | 119 | 0.7301 | 0.7727 | 0.7508 | 0.8307 |
| kindergeld-kg1-antrag | 92 | 126 | 75 | 0.5952 | 0.8152 | 0.6881 | 0.8594 |
| rente-v0100-kontenklaerung | 156 | 143 | 83 | 0.5804 | 0.5321 | 0.5552 | 0.7391 |
| **All six** | **1,066** | **982** | **747** | **0.7607** | **0.7008** | **0.7295** | |

The cross-form run is a generalization check, not a tuned result. Bafög remains the weakest
form: its fields are grey shaded bands with segmented number ticks, and the simple grey-run
detector only recovers part of that layout. Wohngeld is the target form and the only form
whose causes are classified in sections 3-4.

### Wohngeld by type and cause

| Slice | Matched | Total | Recall |
| --- | ---: | ---: | ---: |
| checkbox | 188 | 188 | 1.000 |
| radio | 12 | 14 | 0.857 |
| text | 154 | 181 | 0.851 |
| multiline | 0 | 2 | 0.000 |
| `checkbox_option_group` | 185 | 187 | 0.989 |
| `checkbox_standalone_square` | 15 | 15 | 1.000 |
| `table_cell_caption_band` | 133 | 150 | 0.887 |
| `table_cell_open_frame` | 9 | 11 | 0.818 |
| `multiline_area` | 4 | 6 | 0.667 |
| `table_cell_writing_line` | 8 | 15 | 0.533 |
| `borderless_whitespace` | 0 | 1 | 0.000 |

False positives are 36: 27 table cells, 7 multiline, 2 shaded bands. They are mostly printed
header cells or instruction bands, not invented handwriting areas.

### Product versus prototype (detection only)

The same diagnostics and GT give the product run 333 suggestions with 224 IoU >= 0.5 matches
(P 0.673, R 0.582). The prototype reaches 390 candidates with 354 matches (P 0.908, R 0.920).
The delta is **+130 matched GT fields, +0.235 precision, +0.338 recall** on the same matching
rule. This is a detection delta; it does not include OCR, typing or label assignment, and it
does not replace the Benchmark-B label metric.

## 7. Smallest general Dart port plan

No product Dart was edited in this slice. The port is coordinated by the parent.

### P1 - generalise the cell caption band (`form_field_mask.dart`)

`_bottomCaptionBand` already keeps a signature cell whose caption is at the **bottom** edge.
The dominant missing layout is the **top-captioned** cell. Replace its bottom-only search with
one general `_captionBand`:

- scan the cell interior for maximal blank row runs;
- keep runs of at least `bottomCaptionMinBlankHeightPt` (24 pt) and at least
  `bottomCaptionMinBlankHeightFraction` of the cell height;
- accept the largest run, bottom-most on a tie;
- require the run's width to be at least `bottomCaptionMinInkWidthFraction` of the cell
  (the existing 0.3 is fine);
- keep the existing bottom-caption result first so signature typing does not regress.

The current `gridCellInkMinFraction` drop remains the gate; the band replaces the whole cell,
not the ink test. This one function covers `table_cell_caption_band` (63) and most
`table_cell_writing_line` (13) fields.

### P2 - open frames remain default-off (`form_field_mask.dart`)

**Do not enable `openFrameReconstruction`.** The FEX-DE-02 §8.3 precision gate on FEX-DE-06 is not
met; the flag stays false in production. The prototype's U-frame handling is research evidence only
and invents a 22.3 pt open-frame band on a U-frame containing dense printed text; it must not be
ported as-is.

- Keep the flag false. If a guarded structural path is added later, it must carry a negative test for
  dense printed content inside a U-frame and must pass the §8.3 gate first.
- In an experimental accepted-frame path (tests only), run `_captionBand` on the interior. If a valid band exists,
  emit the band and skip the frame's `openFrameMaxInteriorInkFraction` rejection (raise the
  gate only for the band's residual ink, not the caption's ink).
- The existing `openFrameMinSideCoverage = 0.8` and gap tolerance already match the
  three-sided and dropout cases.

This covers `table_cell_open_frame` (11) and the tall `multiline_area` bands (5), and stops
the 48 spurious whitespace predictions whose band is not bounded by a cell.

### P3 - nominal area for small checkbox holes (`form_field_mask.dart`)

The mask drops enclosed holes below `minEnclosedHoleAreaPt2 = 9` before the detector can
apply its 4-6 pt calibration. The missing squares on page 2 have a 2.9-3.2 pt white interior
(about 8.5 pt2) with a 1.4-1.8 pt stroke, so they fall under the gate.

- In the small-hole gate, measure the enclosing thin ink ring (the mask already has
  `_singleFrameAround` and stroke-thickness helpers);
- use the **nominal drawn area** (interior plus 2 x stroke) for the gate when the ring is a
  thin, closed frame;
- keep the existing rectangularity guard (`_spansBoundingBox`) for glyph counters.

This covers `checkbox_option_group` (65) and `checkbox_standalone_square` (3).

### P4 - one precision guard (`form_field_detector.dart`)

The prototype's strongest negative filter is "a checkbox is not inside a printed word box".
The detector has no OCR by contract, so the production equivalent belongs in the mask's glyph
shape test, not the detector: keep the current `_spansBoundingBox` + stroke-uniformity test
(the prototype uses the same four-mid-ray spread <= 0.8 pt). No new detector threshold is
recommended in this slice.

### RED/GREEN test ideas

| Test file | RED case | GREEN assertion |
| --- | --- | --- |
| `form_field_signature_cell_test.dart` | A cell with one caption line at the **top** and a 35-40 pt blank band below | One field, height 25-45 pt, `inkFraction == 0`, caption outside |
| `open_frame_reconstruction_test.dart` | A U-frame with a top caption inside and a blank band below | Reconstructed field equals the blank band; no field from the caption |
| `checkbox_calibration_test.dart` | A 6.5 pt drawn square with 1.4-1.8 pt stroke (interior < 9 pt2) on a ruled row | The square is a checkbox with nominal side ~6.5 pt |
| `form_field_mask_test.dart` | A page of printed text only | No checkbox candidates |
| `form_field_hole_content_test.dart` | A top-captioned cell whose band is under 10 pt | Cell is rejected, no invented band |

Expected recovery: prototype cause recall applied to the 161 missing fields suggests
120-140 recoverable: 63 caption + 13 writing + 11 open + 5 multiline at 0.53-0.89 recall,
plus 68 checkbox squares at 0.99-1.00 recall.

## 8. Tests

New lab tests (deterministic, no host PDF):

```sh
cd tools/research/recognition_optimizer
<shared-venv>/bin/python -m unittest discover -s tests -p 'test_geometry_*.py'
```

Result: **31 tests, OK** (`test_geometry_pdf`, `_structure`, `_raster`, `_evaluate`, `_cli`).
Coverage: trace/text parsing, all cause classes, blank-page and all-ink negatives, glyph
counter rejection, determinism, degenerate image, strict/envelope matching, kind/page
isolation, diagnostics direction split, nested prediction schema.

Full lab suite: **256 tests, OK** with the shared venv.

## 8.1 Word-source caveat (review P2)

The prototype's headline precision depends on PDF text-layer words: with `words=[]` precision drops
from 0.9077 to 0.599 and 201 glyph-counter checkboxes appear. The Dart port must not rely on PDF word
boxes; it must use mask/stroke/glyph-shape guards only. Committed tests for text-only, dense-table,
U-frame-with-printed-content, small-checkbox and no-text-layer cases are still required.

## 9. Limits and blockers

- Cause classification is measured on Wohngeld only. The same classifier runs on the other
  five forms but their cause labels are not part of this claim.
- The prototype uses the **PDF text layer** as a research anchor for borderless bands.
  Production supplies those anchors through OCR; the band geometry itself is OCR-free.
- Rendered at 200 dpi on born-digital PDFs. Scan noise, skew and colour forms are covered
  only by the cross-form smoke run, not by a dedicated robustness study.
- Bafög's segmented grey bands are only partly recovered (R 0.332). The general lesson is
  the shaded-band surface, not a form-specific threshold.
- No product Dart was edited; the port and its RED/GREEN tests are the next slice.

## 10. Reproduce

```sh
VENV=<run>/worktrees/rec-opt-core/tools/research/recognition_optimizer/.venv
LAB=<run>/worktrees/rec-opt-geometry/tools/research/recognition_optimizer
R=<run>/reports/recognition-optimizer

cd "$LAB" && "$VENV/bin/python" -m recognition_optimizer.geometry.suite \
  --corpus-root <run>/corpus/fex-de \
  --gt-root <run>/repo/specs/001-scanned-form-workflow/reports/artifacts/2026-12-04-fex-de-gt \
  --render-root /tmp/geom_render \
  --diagnostics <run>/reports/recognition-optimizer/diagnostics/report.json \
  --predictions <run>/reports/fex-de/corpus/2026-12-04-smoke-2forms-r2/forms/wohngeld-bayern-mietzuschuss.json \
  --out-json "$R/FEX-DE-GEOMETRY.json"
```

Aggregate: 6 forms, 1,066 GT fields, 982 candidates, 747 TP, P 0.7607 / R 0.7008 / F1 0.7295.
Wohngeld: 385 GT, 390 candidates, 354 TP, P 0.9077 / R 0.9195 / F1 0.9135.

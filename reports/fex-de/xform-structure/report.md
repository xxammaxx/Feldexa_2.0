# Cross-form structure: native field inventory and column-family ownership

| Field | Value |
|---|---|
| Task | `xform-structure` |
| Base | `main` `3f87ecd` |
| Branch | `fex-de-xform-struct` |
| GT | `run-tscn02hu/worktrees/fex-de-crossform-bench/reports/fex-de/crossform-gt-2026-12-07` (38 forms, 5,349 fields) |
| Current predictions | dev `run-20261206-crossform-fix-on` (`f0685e8`), validation `run-20261207-crossform-gt-validation` (`3a8b4a0`) |
| Scorer | `tools/metrics/field_metrics.dart` definition, reproduced exactly in `metric.py`; `metric-validation.json` reports 0 mismatches across all 38 forms |
| Evidence | this directory: scripts, `native-path.json`, `page0.json`, `summary.json`, `native-widgets.json`, `metric-validation.json`, `fixtures.json` |

The retained prediction runs are the measurement basis because the fresh
39-form `3f87ecd` run failed at VM-service connect (environmental), not at
recognition. The `3f87ecd` labelport change (`cad6a72`, OCR glyph and option
label hygiene) is newer than the retained runs; it can only reduce the
`ocr_variant` bucket below, not the ownership or detection findings.

## 1. Headline

1. **Detection recall is the dominant cross-form gap.** Mask-only detection is
   P 77.3 % / R 58.9 % / F1 66.9 %; 2,196 of 5,349 GT fields are unmatched.
2. **The digital PDF already contains the field inventory.** The production
   analysis receives **no** native PDF fields: `DocumentAnalysisPage.fromGeometry`
   (`apps/feldexa_app/lib/features/editor/editor_screen.dart`) passes geometry
   only, and the DTO comment in `analyze_document.dart` says "Production
   currently supplies none". The detector already appends non-overlapping
   `nativePdfFields` and never drops them.
3. **Wiring native rectangles is a general detection win.** Merged
   native+mask (mask wins IoU >= 0.5, native appended otherwise, exactly the
   detector rule) raises detection to P 85.2 % / R 99.9 % / F1 92.0 % on all
   five families. No existing mask prediction is removed.
4. **Labels remain the bottleneck.** Native rectangles carry no label, so
   merged E2E label recall stays 33.6 % until the ownership stage fills them.
5. **A fill-only ownership fallback is a pure gain.** On page 0 of all 38 GT
   forms (the exact production ML Kit control OCR), filling only the
   newly-added native fields raises fully correct fields from 365 to 529
   (+164, +17.0 points of 966 GT fields) and E2E from 44.2 % to 61.3 %, with
   **zero** correct label lost. Every family improves.
6. **Do not re-rank existing labels.** The same model used as a guard or full
   re-labeler loses more correct mask labels than it fixes (guard: 60
   correct->wrong vs 5 wrong->correct, net -55). The port must be fill-only.

## 2. Mask-only baseline (official metrics)

| family | GT | pred | matched | unmatched GT | false pred | P | R | F1 | label acc. | E2E | fully correct |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| bafoeg | 822 | 405 | 251 | 571 | 154 | 62.0 % | 30.5 % | 40.9 % | 63.7 % | 19.5 % | 160/822 |
| buergergeld | 1230 | 1022 | 820 | 410 | 202 | 80.2 % | 66.7 % | 72.8 % | 74.3 % | 48.9 % | 518/1230 |
| justiz | 837 | 723 | 526 | 311 | 197 | 72.8 % | 62.8 % | 67.4 % | 48.7 % | 29.6 % | 205/837 |
| rente | 1031 | 582 | 536 | 495 | 46 | 92.1 % | 52.0 % | 66.5 % | 24.6 % | 12.8 % | 101/1031 |
| wohngeld | 1429 | 1349 | 1020 | 409 | 329 | 75.6 % | 71.4 % | 73.4 % | 67.3 % | 45.9 % | 583/1429 |
| **total** | 5349 | 4081 | 3153 | 2196 | 928 | 77.3 % | 58.9 % | 66.9 % | 58.3 % | 33.6 % | 1567/5349 |

`label acc.` is the official matched-pair label accuracy; `E2E` is
end-to-end label recall over all label-required GT fields.

## 3. Native / mask / merged inventory

`native` means the PDF's own AcroForm widget rectangles, extracted from each
corpus PDF with qpdf and filtered by general paper-field rules only:
pushbutton (`/FT /Btn` without radio/checkbox/signature), hidden or invisible
annotation flag, calculation action (`/AA` with `/C`), zero or negative size,
out of page. The filter removes exactly 21 widgets (3 pushbuttons, 8 hidden,
10 calculation helpers) and leaves 5,349 rectangles, one per GT field.

`merged` is the detector's documented rule: keep every mask prediction and
append a native rectangle only when no mask prediction overlaps it at
IoU >= 0.5.

| family | P | R | F1 | same-type matches | label acc. | E2E | fully correct |
|---|---:|---:|---:|---:|---:|---:|---:|
| bafoeg | 84.2 % | 100.0 % | 91.4 % | 820 | 20.8 % | 19.5 % | 160/822 |
| buergergeld | 85.9 % | 100.0 % | 92.4 % | 1124 | 49.3 % | 48.9 % | 518/1230 |
| justiz | 80.8 % | 99.3 % | 89.1 % | 747 | 31.3 % | 29.6 % | 205/837 |
| rente | 95.7 % | 100.0 % | 97.8 % | 987 | 12.8 % | 12.8 % | 101/1031 |
| wohngeld | 81.3 % | 100.0 % | 89.7 % | 1311 | 48.4 % | 45.9 % | 583/1429 |
| **total** | 85.2 % | 99.9 % | 92.0 % | 4989 | 34.8 % | 33.6 % | 1567/5349 |

Native-only is P/R/F1 = 1.000 on every family **by construction**: the GT was
built from the same AcroForm widgets, so this is an identity/ceiling check,
not an independent prediction. The meaningful result is the merged row: the
document's own structure closes 2,190 of the 2,196 unmatched GT fields
(recall 58.9 % -> 99.9 %; 6 remain as one-to-one matching artifacts where a
mask prediction overlaps a native rectangle) while preserving every mask
prediction.

Same-type accuracy is lower (4,989/5,349) because `nativePdfFields` carries
rectangles only; `_nativeMeasurement` guesses text vs checkbox by shape. A
port should pass the widget type with the rectangle.

## 4. Current label failure causes

1,283 matched GT fields with label text are not normalized-correct in the
mask-only runs. They split into:

| cause | bafoeg | buergergeld | justiz | rente | wohngeld | total |
|---|---|---|---|---|---|---|
| `missing` | 4 | 60 | 38 | 1 | 77 | 180 |
| `ocr_variant` | 14 | 30 | 67 | 4 | 54 | 169 |
| `partial_caption` | 18 | 55 | 41 | 21 | 76 | 211 |
| `other_label_right_near` | 0 | 0 | 0 | 81 | 0 | 81 |
| `other_label_diagonal_far` | 3 | 5 | 12 | 89 | 7 | 116 |
| `other_label_above_far` | 0 | 11 | 4 | 6 | 15 | 36 |
| `other_label_diagonal_near` | 3 | 1 | 12 | 7 | 4 | 27 |
| `other_label_above_mid` | 0 | 2 | 5 | 4 | 3 | 14 |
| `other_label_above_near` | 0 | 0 | 3 | 5 | 0 | 8 |
| `other_label_diagonal_mid` | 1 | 0 | 3 | 3 | 0 | 7 |
| `other_label_below_far` | 0 | 0 | 0 | 0 | 3 | 3 |
| `other_label_below_near` | 0 | 0 | 2 | 0 | 0 | 2 |
| `other_label_left_near` | 0 | 0 | 1 | 0 | 1 | 2 |
| `other_label_right_far` | 0 | 0 | 1 | 0 | 0 | 1 |
| `other_label_left_far` | 0 | 0 | 1 | 0 | 0 | 1 |
| `other_label_below_mid` | 0 | 0 | 0 | 0 | 1 | 1 |
| `fragment_other_label` | 8 | 11 | 37 | 57 | 33 | 146 |
| `single_token` | 21 | 1 | 5 | 47 | 21 | 95 |
| `prose` | 7 | 11 | 4 | 5 | 5 | 32 |
| `other` | 12 | 21 | 25 | 74 | 19 | 151 |

Definitions: `missing` = no claim; `ocr_variant` = normalized edit distance
<= max(2, 12 %) or a <= 4-character prefix/suffix; `partial_caption` = claim
and GT label are prefixes/suffixes or one contains the other (stacked or
merged caption); `other_label_*` = claim exactly equals another GT field's
label, with the donor's label geometry relative to the field; `fragment_*` =
claim is a fragment of a neighbouring caption; `single_token` = one-token
claim; `prose` = >= 8-token claim.

Dominant general causes:

* **Sibling/column theft (299).** The field takes the caption of a different
  field: an option word of the next square (Rente 81 right-near), a far
  table cell (128 diagonal-far), or a header above a different column.
* **Stacked or merged captions (211).** A multi-line caption is split, or the
  product joins a fragment of another column/row into the label.
* **OCR text variants (169).** Same caption, glyph-level difference. This is
  the `3f87ecd` labelport target, not an ownership error.
* **Missing labels (180)** and **fragments of other captions (146).**
* **Option/value words (95), prose/instruction (32).**

Rente is the clearest structural case: 81 `other_label_right_near` and 89
`other_label_diagonal_far` of 404 wrong labels are checkbox option-row shifts.

## 5. Ownership prototype

### 5.1 Inputs and model

Inputs are only production-available signals: OCR line text, rectangle and
confidence (plus word boxes when the capture provides them) and frozen field
rectangles. No GT, no PDF text layer, no form id, page id or vocabulary.

The model (`model.py`):

1. **Caption blocks.** Merge adjacent OCR lines when the vertical gap is
   <= max(2 pt, 0.55 x body line height), horizontal overlap >= 0.45 of the
   narrower line, and height ratio <= 1.9.
2. **Relations.** `left` (vertical overlap >= 0.5, reach 15 x line height),
   `above` (horizontal overlap >= 0.5, reach 6 x line height, block centre
   inside the field column band +/- 0.5 line height), `right` for small
   squares (reach 4 x line height), `below` only for an inline signature/date
   caption (reach 2 x line height). A block inside the field is never a
   caption.
3. **Score.** Base 0.60 (left), 0.58 (above), 0.52 (right), 0.40 (below);
   +0.18 x projection overlap; +0.12 x (1 - gap/reach); +0.05 x OCR
   confidence; +0.04 edge alignment; -0.20 off-column/off-row; -0.15 when
   another field's top edge is a barrier between caption and field; role
   penalty (prose >= 8 tokens -0.18, "bitte"/"sie" -0.08, single token on a
   non-checkbox -0.10, line height > 1.9 x -0.10, < 0.55 x -0.08, sentence
   ending -0.06; cap 0.35).
4. **Assignment.** Greedy by score. A shared header (width >= max(1.5 x
   median field width, 0.22 x page width) and >= 2 tokens) may label up to
   its covered field count (<= 20); every other block has capacity 1.
5. **Checkbox option zone.** The option label is the words whose centre lies
   between this square's right edge and the next square on the same row (or
   +2.5 x line height when there is none), at most 6 words. It outranks the
   general candidates for a small square.
6. **Fill-only.** Assign a label only when the field has no label and the
   winning score is >= 0.60, or an option-zone word exists. Never rewrite an
   existing label.

### 5.2 Evaluation

Page 0 of all 38 GT forms has a retained production ML Kit control
recognition (`ocrControl.lines`): text, rectangle and confidence for every
line. The control export has no word boxes, so the checkbox zone uses a
proportional word split inside the line rectangle, the product's documented
fallback. This is the exact production OCR signal, not a host OCR and not the
PDF text layer.

Page-0 GT: 966 fields, 637 matched by the current mask inventory.

Current mask inventory (no fallback):

| family | GT | matched | fully correct | label acc. | coverage | E2E | label precision |
|---|---:|---:|---:|---:|---:|---:|---:|
| bafoeg | 282 | 97 | 79 | 81.4 % | 100.0 % | 28.0 % | 49.4 % |
| buergergeld | 227 | 205 | 145 | 87.7 % | 95.6 % | 78.4 % | 65.4 % |
| justiz | 190 | 110 | 42 | 47.2 % | 96.4 % | 26.8 % | 33.6 % |
| rente | 44 | 31 | 12 | 71.0 % | 100.0 % | 50.0 % | 68.8 % |
| wohngeld | 223 | 194 | 87 | 56.4 % | 80.4 % | 43.5 % | 55.7 % |
| **total** | 966 | 637 | 365 | 69.9 % | 92.0 % | 44.2 % | 54.1 % |

Fill-only on the merged inventory, existing labels kept:

| family | GT | matched | fully correct | label acc. | coverage | E2E | label precision |
|---|---:|---:|---:|---:|---:|---:|---:|
| bafoeg | 282 | 282 | 174 | 61.7 % | 87.6 % | 61.7 % | 55.4 % |
| buergergeld | 227 | 227 | 162 | 87.1 % | 99.6 % | 86.3 % | 60.7 % |
| justiz | 190 | 185 | 77 | 47.5 % | 91.4 % | 45.3 % | 37.7 % |
| rente | 44 | 44 | 18 | 63.6 % | 93.2 % | 63.6 % | 63.6 % |
| wohngeld | 223 | 223 | 98 | 54.0 % | 83.4 % | 48.4 % | 51.4 % |
| **total** | 966 | 961 | 529 | 63.5 % | 90.4 % | 61.3 % | 52.9 % |

Coverage is the official matched-field coverage (matched label-required
fields with a claim / matched label-required fields). It is slightly lower
for the merged inventory because native fields enter the matched set and 57
of them stay unlabelled. The absolute measure is E2E, which rises.

Transition counts against the current mask-only state on the same GT:

| scenario | correct->correct | missing->correct | missing->wrong | correct->wrong | wrong->correct |
|---|---:|---:|---:|---:|---:|
| fill-only (merged) | 365 | 164 | 160 | 0 | 0 |
| guard (mask only) | 305 | 0 | 0 | 60 | 5 |

Per family fill-only gain in fully correct fields:
BAföG +95, Bürgergeld +17, Justiz +35, Rente +6, Wohngeld +11.
All positive; no family loses a correct label.

The 324 native-added page-0 fields split: 267 got a fallback label, 57 stayed
unlabelled; of the labelled, 164 are correct and 103 wrong. The 160 residual
wrong fills are 56 unlabelled, 37 other, 20 partial caption, 18 other-field
label, 14 prose and 12 single token. Bürgergeld has only 5 residual wrong
fills; BAföG carries 35 unlabelled and 11 prose fills (dense checkbox rows).

### 5.3 Leave-one-family-out threshold check

The only tunable parameter is the fill threshold. For each held-out family the
threshold was chosen on the other four by net correct fills
(`correct fills - wrong fills`) and then applied unchanged to the held-out
family. Every fold chose **0.60**.

| held-out family | chosen threshold | fully correct | E2E | current mask fully correct |
|---|---:|---:|---:|---:|
| BAföG | 0.60 | 174/282 | 61.7 % | 79 |
| Bürgergeld | 0.60 | 162/227 | 86.3 % | 145 |
| Justiz | 0.60 | 77/190 | 45.3 % | 42 |
| Rente | 0.60 | 18/44 | 63.6 % | 12 |
| Wohngeld | 0.60 | 98/223 | 48.4 % | 87 |

Every held-out family improves over the current mask inventory, so the gain is
not a threshold tuned on one family.

### 5.4 Negative result

Re-ranking existing labels is harmful. On page 0 the guard mode changes 65
existing labels: 5 fixes, 60 losses. Full re-labelling (`all`) is worse
(365 -> 242 fully correct). The product's current ownership model is stronger
than this prototype on fields it already labels. Port the fill-only path; do
not replace the existing ownership.

## 6. Port spec

### 6.1 Native field evidence (detection)

1. At import, read the terminal AcroForm widgets from the PDF (PDFBox is
   already a dependency of the export path). For each widget take `/Rect` and
   the page index, map through the existing display transform, and carry the
   widget type (`text`, `multiline`, `checkbox`, `radio`, `choice`,
   `signature`).
2. Apply the general paper-field filter before use:
   * pushbutton: `/FT /Btn` and not radio/checkbox/signature;
   * annotation flags Hidden (2) or Invisible (1);
   * calculation action: `/AA` containing `/C`;
   * zero or negative width/height; rectangle outside the page.
3. Extend `DocumentAnalysisPage.nativePdfFields` from `List<DisplayRect>` to a
   small records list `(rect, type)`. The detector already appends a
   non-overlapping native measurement and never removes a mask candidate; the
   only required detector change is to take the type from the record instead
   of guessing it from the shape.
4. No change to `FieldAssembly`: an unlabelled native text candidate is
   already offered as `text` with the ordinary lower confidence.

Expected effect: detection recall 58.9 % -> 99.9 %, F1 66.9 % -> 92.0 %,
fully-correct unchanged until labels are filled. The 21 non-paper widgets
must be filtered or they become 21 false positives.

### 6.2 Fill-only ownership fallback (labels)

Run only for candidates whose `labelText` is null after the existing
ownership pass. Use the thresholds in 5.1 unchanged; they were set on the
development families (BAföG, Bürgergeld) and applied unchanged to validation
(Rente, Justiz, Wohngeld). No per-family, per-form or per-page tuning.

Expected effect on page 0: E2E 44.2 % -> 61.3 %, fully correct 365 -> 529,
matched-field coverage 92.0 % -> 90.4 % (native adds unmatched fields), zero
existing-label loss.

### 6.3 RED/GREEN fixtures

`fixtures.json` + `test_fixtures.py` (8 fixtures, all PASS):

| fixture | kind | rule |
|---|---|---|
| `checkbox_option_row` | RED | option zone between two squares, not the right neighbour |
| `far_column_header` | RED | above caption must project onto the field's column |
| `stacked_header_own_column` | RED | own multi-line column header, not the adjacent column |
| `prose_above` | RED | reject an 11-token instruction, use the left row label |
| `correct_kept` | GREEN | an existing correct label is never changed |
| `shared_column_header` | GREEN | a wide header may label several fields |
| `barrier_row` | RED | a field between caption and target is a barrier |
| `option_word_for_text_field` | RED | a one-token option word is not a text-field caption |

Run: `python3 test_fixtures.py` -> `{"status": "PASS", "fixtures": 8}`.
`evaluate_page0.py` reproduces the page-0 table;
`native_eval.py` reproduces the native/merged table; `validate_metrics.py`
reports 0 metric mismatches across all 38 forms.

## 7. Limits

* Native-only detection is an identity check, not a learned predictor: the GT
  is built from the same widgets. Its value is that the document already
  contains the structure; it is not a claim that the detector learned it.
* The merged inventory's precision (85.2 %) includes the 928 mask false
  positives. The detector rule never removes a mask candidate; removing them
  is a separate detector-precision task.
* The page-0 label evaluation uses the control line rectangles and a
  proportional word split for the checkbox zone. Production carries element
  word boxes, so the checkbox result can differ slightly; the other rules use
  only line geometry and are unaffected.
* The retained prediction runs predate `3f87ecd`; the `ocr_variant` bucket
  (169) is expected to shrink with the labelport change. The ownership and
  detection findings do not depend on it.
* No product code, scorer, GT or threshold was changed. `native-widgets.json`
  is document-bound AcroForm structure (rectangles, type, name), not GT labels.
* This work did not run a fresh full emulator corpus pass: the sibling
  `fex-de-native-fields` drive held the emulator lock and the earlier full run
  failed at VM-service connect. The page-0 control OCR and the retained
  full-corpus predictions are the evidence basis.
* `harness/ocr-capture.patch` is an optional, default-off test-only patch that
  would capture the production observations for every page of a selected
  corpus run. It was not used for the committed numbers; the patch is kept so
  a later full-corpus pass can reuse it without touching product code.

## 8. Reproduce

```bash
cd run-tscn02hu/worktrees/fex-de-xform-struct/reports/fex-de/xform-structure
python3 validate_metrics.py --gt-root <GT> --dev-run <DEV> \
  --validation-run <VAL> --out metric-validation.json
python3 native_eval.py --gt-root <GT> --native native-widgets.json \
  --dev-run <DEV> --validation-run <VAL> --out native-path.json
python3 evaluate_page0.py --gt-root <GT> --dev-run <DEV> \
  --validation-run <VAL> --native native-widgets.json --out page0.json
python3 loo.py --gt-root <GT> --dev-run <DEV> --validation-run <VAL> \
  --native native-widgets.json --out loo.json
python3 test_fixtures.py
```

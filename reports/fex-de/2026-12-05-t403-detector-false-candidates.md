# T403 detector-level false candidates and product E2E (2026-12-05)

Branch `fex-de-textmissing`, base `c68b613`. Lab uses the production mask/detector
through `tools/research/info_loss/bridge/mask_bridge.dart`; PDF/vector/text-layer
evidence supplies reference context; the v3 reference supplies evaluation only.

## Rule (generic, evidence-only)

A non-checkbox structural candidate is printed matter, not a fillable area, when:

- width / height < 0.90,
- white fill ratio < 0.99,
- interior ink fraction > 0.02,
- area < 3000 pt2,
- and its surface is not `gridCell`, `bottomCaption` or `native`.

Checkbox-shaped components and native PDF fields are never filtered. Framed table
cells and caption bands are preserved because a printed date/number mask may sit
inside them. No Unicode code point, page position, form id or fixture constant is
used, and a margin position alone never rejects a field.

## Lab evidence

| Form | Candidates | Rejected | Matched genuine fields | Genuine rejected |
|---|---:|---:|---:|---:|
| T403 Wohngeld | 365 | 37 | 117 text + 202 checkbox | 0 |
| Bafoeg Formblatt 1 | 88 | 2 | 43 | 0 |
| Buergergeld Hauptantrag | 97 | 0 | 85 | 0 |

The two Bafoeg rejects are unmatched printed logo text and an arrow glyph.
Genuine non-checkbox fields are wider than tall in all three forms
(min aspect 1.05 / 1.83 / 4.17; min width 39.25 / 25.8 / 75 pt). The filtered
T403 candidates are 0.32-0.40 aspect, 89.5-93.8 % white and carry 3.1-7.7 %
printed ink; every one is a v3 non-field.

## Product E2E (emulator-5554, T025 Pixel7 API 35)

Run: `reports/t403/run-20261205-textmissing-product`.

| Metric | Before | After | Delta |
|---|---:|---:|---:|
| Suggestions | 361 | **323** | -38 |
| Labeled | 310 | 311 | +1 |
| Correct labels | 256 | **258** | +2 |
| Mismatched | 54 | 53 | -1 |
| Label accuracy | 82.58 % | **82.96 %** | +0.38 pp |
| Label coverage | 85.87 % | **96.28 %** | +10.41 pp |
| Checkboxes TP/FN/FP | 202/0/0 | 202/0/0 | unchanged |
| OCR CER | 1.387 % | 1.387 % | unchanged |

All 38 removed candidates are in the v3 `nonfields.json`. The 38th is
`s_p2_0033` (v3 glyph-or-icon), which carried a wrong label; removing it raises
accuracy beyond the writing-stack gain. The page-5 writing stack now labels all
three rows `An wen? (Name, Vorname der kindergeldberechtigten Person)`.

The user hypothesis was 324 / 312 / 258 / 96.30 % / 82.69 %. Actual is
323 / 311 / 258 / 96.28 % / 82.96 % because the filter also removed that small
instruction glyph.

## Verification

- Python lab tests 8/8; Dart filter tests 4/4 (narrow empty field, empty
  tall/rotated field, checkbox, printed counter; filter-disabled control).
- Detector/mask/geometry tests 45/45; full recognition suite 637/637.
- The 90 % accuracy gate is unchanged; the run still FAILs at 82.96 %.

## Residual risk

A genuinely rotated preprinted field with aspect < 0.9, interior ink and no
framed surface would be filtered. Native fields and framed table cells are
exempt; this is the boundary to watch on holdout families. No review or scorer
change is claimed here; independent review is still required.


## Graph-assignment isolation (lab)

The Python global solver was run twice on the PDF text layer: current geometry
(361 fields) and cleaned geometry (323 fields), evaluated against the v3 primary
labels of the 117 covered true fields.

| Arm | Fields | True assigned | True primary correct | False-candidate claims |
|---|---:|---:|---:|---:|
| Current geometry | 361 | 111 | 64 | 8 |
| Cleaned geometry | 323 | 111 | 64 | 0 |

The 38 false candidates took 8 labels but did not reduce true-field assignment or
primary correctness. Cleaning removes those 8 false claims with no true-label
change. The graph solver shows no primary-label gain on this form (64/111), so it
stays off by default; the detector filter is the effective fix.


## Independent review and post-review hardening

Reviewer `fex-det-review` (DeepSeek V4 Flash) returned **PASS**: it reproduced
24/24 targeted Dart tests and 8/8 Python tests, re-proved the RED/GREEN cycle on
base `c68b613`, mapped all 38 removed candidates to v3 non-fields, and confirmed
the scorer/GT were untouched. Findings:

- Medium: the documented residual risk (narrow rotated/preprinted field on a
  non-framed surface) remains a holdout question, not a code change.
- Medium: cross-form lab evidence was not reproducible from the commit. Fixed
  with `tools/research/recognition_optimizer/tools/false_candidate_lab.py`,
  which drives the production bridge and evaluator; the bridge keeps raw
  candidates when `MASK_BRIDGE_KEEP_PRINTED_GRAPHICS=1`.
- Low: native/gridCell/bottomCaption exemptions lacked a Dart case; a native
  field test was added.
- Low: the stacked rule could in principle chain to a row immediately above the
  head; the row gap is now forward-only.
- Low: no intervening-caption band test; the code path stays covered
  indirectly and is accepted.

Verified again after the fixes: 25/25 targeted Dart tests (5 filter, 3 stacked,
17 detector), Python 8/8, `dart analyze` clean on the changed product files.


## v3 official-metric confirmation (independent reference)

Official `field_metrics` parity on the v3 reference, before/after the same run
series:

| Metric | Before | After |
|---|---:|---:|
| Predictions | 361 | 323 |
| False field candidates | 44 | **6** |
| Field precision (type-agnostic) | 87.81 % | **98.14 %** |
| Field recall (type-agnostic) | 81.70 % | 81.70 % |
| Label accuracy (full form) | 69.09 % (219/317) | **69.72 % (221/317)** |
| Label coverage (full form) | 95.58 % | **96.21 %** |
| E2E recall (full form) | 56.44 % | **56.96 %** |
| Fully correct logical fields | 184/388 | **186/388** |
| Type accuracy | 77.60 % | 77.60 % |
| Non-checkbox label accuracy | 48.70 % (56/115) | **50.43 % (58/115)** |
| Non-checkbox label coverage | 95.65 % | **97.39 %** |

The honest non-checkbox reference gains the same +2 writing-stack labels and
loses nothing from the 38 removed candidates; field precision rises by 10.3 pp
with unchanged recall.

# T403 multiline label repair (24 wrong)

| Field | Value |
|---|---|
| Task | multiline label repair |
| Date | 2026-12-05 |
| Branch | `fex-de-multiline` |
| Base | `c68b61325279144fee6e9fcfe98e04f4fff544ed` |
| Run | `reports/t403/run-20261205-mask-textnorm` |
| Model | `deepseek/deepseek-v4-flash` only; ZAI not used |
| Product E2E | 361 suggestions, 310 labeled, 256 correct v2 |
| Reference | `2026-12-05-t403-gt-full-v2` (independent; evaluation only) |
| Code | `tools/research/recognition_optimizer/recognition_optimizer/repair/` |
| Tests | `tools/research/recognition_optimizer/tests/test_multiline_repair.py` |

## 1. Result

The repair pass changes 13 multiline labels. It raises T403 scorer-v2 multiline
matches from **37/61 to 49/61 (+12)** and overall matches from **256/310 to
268/310 (+12)**. Coverage is unchanged at **310/361 = 0.8587**; accuracy rises
from **0.8258 to 0.8645**. The 0.90 gate still fails; the gap is 3.55 pp.

| Metric | Before | After | Delta |
|---|---:|---:|---:|
| Suggestions | 361 | 361 | 0 |
| Labeled | 310 | 310 | 0 |
| Coverage | 0.8587 | 0.8587 | 0.0000 |
| Matched | 256 | 268 | **+12** |
| Mismatched | 54 | 42 | -12 |
| Accuracy | 0.8258 | 0.8645 | **+3.87 pp** |
| Multiline matched | 37 / 61 | 49 / 61 | **+12** |

No other type changed: checkbox 177/193, text 26/79, date 9/11, number 4/5,
signature 3/3 stay identical.

## 2. The 24 multiline mismatches

The 24 split into three causes: 13 wrong row/column headers, 9 text
segmentation / incomplete caption blocks, and 2 hint-vs-label cases. The
repair pass recovers 12 of 24 (5 + 5 + 2).

| Field | Cause | Product label (old) | Reference label | Repair | Scorer | Reference agree |
|---|---|---|---|---|---|---|
| `s_p0_0024` | wrong row/column header | Rentner/in oder Pensionär/in Jarbeitslos … | Derzeit ausgeübte Tätigkeit | local_above_caption | mismatched → matched | no → yes |
| `s_p1_0034` | wrong row/column header | erhöhen oder verringern? | Name, Vorname, / ggf. Geburtsname | column_header | mismatched → matched | no → yes |
| `s_p1_0039` | wrong row/column header | nein | Derzeit ausgeübte / Tätigkeit | column_header | mismatched → matched | no → yes |
| `s_p1_0045` | wrong row/column header; shared header >140 pt | erhöhen oder verringern? | Name, Vorname, | not recovered | mismatched → mismatched | no → no |
| `s_p1_0050` | wrong row/column header; shared header >140 pt | nein | Derzeit ausgeübte | not recovered | mismatched → mismatched | no → no |
| `s_p1_0073` | wrong row/column header | Welche Kinder? | Name Vorname Geburtsdatum | local_above_caption | mismatched → matched | no → yes |
| `s_p1_0075` | wrong row/column header | Anderer betreuender | Name, Vorname, Anschrift | local_above_caption | mismatched → matched | no → yes |
| `s_p3_0002` | wrong row/column header; list block candidate | (Name, Vorname) | 13-1- | not recovered | mismatched → mismatched | no → no |
| `s_p3_0003` | text segmentation / incomplete caption block | rpositiven Ein- (erhöhte Werbungskosten u… | 13-1- | unit_annotation | mismatched → matched | no → no |
| `s_p3_0008` | wrong row/column header; list item candidate | Sachleistungen | 13-1- | not recovered | mismatched → mismatched | no → no |
| `s_p3_0009` | text segmentation / incomplete caption block | rpositiven Ein- (erhöhte Werbungskosten u… | 13-1- | unit_annotation | mismatched → matched | no → no |
| `s_p3_0014` | text segmentation / incomplete caption block | rpositiven Ein- (erhöhte Werbungskosten u… | 13-2- | unit_annotation | mismatched → matched | no → no |
| `s_p3_0019` | wrong row/column header; list item candidate | Sachleistungen | 13-2- | not recovered | mismatched → mismatched | no → no |
| `s_p3_0020` | text segmentation / incomplete caption block | rpositiven Ein- (erhöhte Werbungskosten u… | 13-2- | unit_annotation | mismatched → matched | no → no |
| `s_p3_0025` | text segmentation / incomplete caption block | rpositiven Ein- (erhöhte Werbungskosten u… | 13-3- | unit_annotation | mismatched → matched | no → no |
| `s_p3_0030` | wrong row/column header; list item candidate | Sachleistungen | 13-3- | not recovered | mismatched → mismatched | no → no |
| `s_p3_0031` | text segmentation / incomplete caption block; unit >140 pt | rpositiven Ein- (erhöhte Werbungskosten u… | 13-3- | not recovered | mismatched → mismatched | no → no |
| `s_p3_0036` | text segmentation / incomplete caption block; unit >140 pt | rpositiven Ein- (erhöhte Werbungskosten u… | 13-4- | not recovered | mismatched → mismatched | no → no |
| `s_p3_0041` | wrong row/column header; list item candidate | Sachleistungen | 13-4- | not recovered | mismatched → mismatched | no → no |
| `s_p3_0042` | text segmentation / incomplete caption block; unit >140 pt | rpositiven Ein- (erhöhte Werbungskosten u… | 13-4- | not recovered | mismatched → mismatched | no → no |
| `s_p3_0047` | text segmentation / incomplete caption block; unit >140 pt | rpositiven Ein- (erhöhte Werbungskosten u… | 13-5- | not recovered | mismatched → mismatched | no → no |
| `s_p3_0052` | wrong row/column header; prose question | Haben Sie oder ein anderes Haushaltsmitgl… | 13-5- | not recovered | mismatched → mismatched | no → no |
| `s_p7_0002` | hint vs label / group boundaries | Änderungen oder Ergänzungen unter Nummer(… | Ort, Datum | inline_caption | mismatched → matched | no → yes |
| `s_p7_0005` | hint vs label | Die Fragen, die Hinweise und die Erklärun… | Ort, Datum | inline_caption | mismatched → matched | no → yes |

**Remaining 12.** Eight are wrong-header cases where the only candidate is a
list item, a prose question, or a shared column header more than 140 pt above
the field (`s_p1_0045`, `s_p1_0050`, `s_p3_0002`, `s_p3_0008`, `s_p3_0019`,
`s_p3_0030`, `s_p3_0041`, `s_p3_0052`). Four are text-segmentation cases whose
unit annotation is more than 140 pt above (`s_p3_0031`, `s_p3_0036`,
`s_p3_0042`, `s_p3_0047`). Promoting a list item or a distant unit fragment
would be unsafe, and the scorer would not accept a header beyond its 140 pt
association reach.

## 3. Repair rules (general, no form ids / coords / vocabulary)

The module reads only the production run boxes/labels and the PDF text layer.
It never reads reference labels or ground truth for a decision.

1. **Local above caption.** If the current label is not supported by an inline
   or above caption, and a short caption sits within 6 pt above the box, use it.
   Recovers side-row option labels and left row labels.
2. **Column header.** If the current label sits below the field (a row heading of
   a different row), and an above-aligned heading-like block is within 140 pt,
   use the full block. Recovers wrapped two-line column headers.
3. **Inline caption.** For a tall multiline box, an inline short caption wins
   over a section heading that sits above with a gap > 6 pt. Recovers
   `Ort, Datum` in the two page-8 blocks.
4. **Unit annotation.** For a numeric table column, a local measurement-unit
   annotation may replace a long garbled header fragment. The only lexical rule
   is a general measurement-unit regex (`euro`, `cent`, `m2`, `m²`, `qm`,
   `quadratmeter`), not form vocabulary.

Guards: a supported label is never changed; list blocks, value-like text,
prose sentences and group headings are never promoted; the column-header rule
only fires when the current label is geometrically below the field.

Ablation (each rule alone, same scorer):

| Rules | Multiline matched | Overall matched | Delta |
|---|---:|---:|---:|
| Baseline | 37 | 256 | - |
| Local above caption | 40 | 259 | +3 |
| Column header | 39 | 258 | +2 |
| Unit annotation | 42 | 261 | +5 |
| Inline caption | 39 | 258 | +2 |
| **All** | **49** | **268** | **+12** |

The inline rule also changes one already-correct field (`s_p6_0009`, page 7):
`D für einen anderen Wohnraum (bitte Anschrift angeben)` becomes the column
caption `Anschrift`. The scorer stays `matched`; the independent reference
labels the field `Anschrift`. This is the 13th label change and is reported
separately.

## 4. Independent-reference cross-check

Reference agreement is measured after the fact only; it is never used to set a
label.

- All 61 multiline fields: **30 → 37** reference-agreeing labels.
- The 24 original mismatches: **0 → 7** reference-agreeing labels.
- Confirmed gains: `s_p0_0024`, `s_p1_0034`, `s_p1_0039`, `s_p1_0073`,
  `s_p1_0075`, `s_p7_0002`, `s_p7_0005`.
- The five unit repairs (`s_p3_0003`, `s_p3_0009`, `s_p3_0014`, `s_p3_0020`,
  `s_p3_0025`) are scorer-confirmed but **not** reference-confirmed: the
  independent reference carries row markers (`13-1-`, `13-2-`, `13-3-`) as the
  labels of that table column. This is a documented reference limitation, not a
  product label.

## 5. Duplicates and risks

- Overall duplicate groups: **37 → 39**; extra duplicate labels: **181 → 183**.
- Multiline duplicate groups: **13 → 14**; extra duplicate labels: **36 → 38**.
- Five repaired labels share an existing column caption:
  `Derzeit ausgeübte Tätigkeit` (`s_p0_0024`, `s_p1_0039`),
  `Name, Vorname, ggf. Geburtsname` (`s_p1_0034`),
  `Name, Vorname, Geburtsdatum` (`s_p1_0073`), and
  `Name, Vorname, Anschrift` (`s_p1_0075`). This is expected for shared column
  headers, but the product UI needs row/column context to disambiguate them.
- The five unit repairs set an incomplete caption (`- in Euro -`) instead of a
  full column header. It is real printed text and the correct unit, but it is
  not a complete semantic label. Port only with the full column-header context,
  or keep the unit as a secondary label.
- No coverage loss; all 13 changed fields remain labeled.

## 6. Benchmark-B ablation

Benchmark-B official assignment metric is unchanged:

| B metric | Before | After |
|---|---:|---:|
| Official claims (normalizeLabel) | 148 / 216 = 0.6852 | 148 / 216 = 0.6852 |
| Coverage | 216 / 224 | 216 / 224 |
| Duplicate labels | 65 | 65 |

Two assignment labels change (`s_p7_0002`, `s_p7_0005`, both `Ort, Datum`), but
both detections are outside B's GT match set, so the official metric does not
move. A direct product-label probe improves from 106/216 to 108/216 and reduces
duplicates 90 → 86, with unchanged coverage 215/224. B has only two GT
multiline fields, so it cannot validate multiline repair depth.

## 7. Tests and reproduction

RED/GREEN evidence is in
`reports/fex-de/2026-12-05-t403-multiline-repair-tests-red.log` and
`reports/fex-de/2026-12-05-t403-multiline-repair-tests-green.log`.

- RED: repair disabled (`_repair_for_field -> None`), 14 tests, **6 failures,
  1 error**.
- GREEN: real module, 14 tests, **0 failures, 0 errors**.
- Leakage test scans the module for `reference.json`, `ground_truth`, `s_p0_`,
  `s_p1_` and `wohngeld`; none are present.

Commands:

```bash
cd tools/research/recognition_optimizer
PYTHONPATH=. python -m unittest tests.test_multiline_repair -v
PYTHONPATH=. python -m recognition_optimizer.repair.cli \
  --run <run>/wohngeld-run.json --pdf <run>/Wohngeldantrag.pdf \
  --out repair-audit.json --apply-run run-repaired.json
```

Test ids:

`test_local_above_caption_replaces_side_row_label`,
`test_short_above_caption_beats_far_column_header`,
`test_inline_caption_wins_for_tall_field_over_section_heading`,
`test_column_header_above_replaces_below_row_heading`,
`test_column_header_not_used_when_current_label_is_a_left_row_label`,
`test_unit_annotation_replaces_garbled_long_label`,
`test_supported_label_is_kept`, `test_list_block_is_not_a_caption`,
`test_prose_section_heading_is_not_promoted`,
`test_group_heading_is_not_a_caption`,
`test_non_multiline_fields_are_not_repaired`, `test_repair_is_idempotent`,
`test_apply_repairs_only_changes_target_labels`,
`test_repair_module_contains_no_form_specific_evidence`.

## 8. Product-port plan

1. **Placement.** Port the four rules into the Dart recognition pipeline as a
   post-pass after `GraphAssignment` label choice and before `FieldTyping` /
   suggestion emission. The product has OCR label observations and blocks in
   `graph_assignment.dart`; use those, not the PDF text layer.
2. **Roles.** Reuse the existing block/relation roles: inline, above-local,
   above-column, below-row, left-row. Add the four guards (supported label,
   list block, prose, group heading) and the measurement-unit regex.
3. **Evidence.** Add `labelRepairReason`, `labelRepairBlockId`,
   `labelRepairGapPt` and `labelRepairSupport` to the suggestion evidence. Do
   not overwrite the raw OCR label; keep `rawLabelText`.
4. **Tests.** Port the 14 Python tests as Dart unit tests with synthetic
   `LabelObservation` blocks; add a T403 integration assertion for the 12
   recovered fields and a no-change assertion for `s_p6_0009`-like fields.
5. **Gate.** T403 v2 moves to 268/310 = 86.45%, still below 0.90. Do not merge
   as a gate pass. Next error classes after this task: text +42 unlabeled and
   11 wrong (largest), checkbox 16 wrong, date 2, number 1.
6. **Risks.** OCR-block text differs from the PDF text layer; run the port on
   the emulator and compare OCR blocks before enabling. Shared column headers
   create duplicate captions; the UI must retain row/column context. The unit
   annotation is an incomplete caption; prefer the full column header when the
   product already has it.

## 9. Blockers

- The 0.90 gate remains unmet (86.45%).
- 12 original multiline mismatches remain; 6 need a shared header beyond the
  scorer's 140 pt reach, and 6 have only list/prose candidates.
- Independent reference page-4 labels are row markers, so the 5 unit repairs
  are scorer-confirmed only.
- Benchmark-B has only 2 GT multiline fields; it is a regression check, not a
  multiline benchmark.

## 10. Files

- `tools/research/recognition_optimizer/recognition_optimizer/repair/multiline_labels.py`
- `tools/research/recognition_optimizer/recognition_optimizer/repair/cli.py`
- `tools/research/recognition_optimizer/tests/test_multiline_repair.py`
- `reports/fex-de/2026-12-05-t403-multiline-label-repair.json`
- `reports/fex-de/2026-12-05-t403-multiline-label-repair.md`
- `reports/fex-de/2026-12-05-t403-multiline-repair-audit.json`
- `reports/fex-de/2026-12-05-t403-multiline-repair-tests-red.log`
- `reports/fex-de/2026-12-05-t403-multiline-repair-tests-green.log`

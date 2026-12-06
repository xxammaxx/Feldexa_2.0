# T403 multiline label repair — merged production port and E2E

| Field | Value |
|---|---|
| Task | `multiline-label-repair-port` |
| Base | merged `origin/main` = `76bb8c1` (PR #499 page-4 header fix) |
| Candidate | `90ca821` implementation HEAD (this report is a follow-up commit) |
| Branch | `fex-de-labelrepair` |
| Gate | `FieldTypingConfig.labelRepairEnabled` = **ON** in `production` |
| Disable | `FieldTypingConfig(labelRepairEnabled: false)` |
| Scorer / GT / thresholds | unchanged |
| E2E run | `/tmp/t403-labelrepair-final-90ca821`, evidence `reports/t403-labelrepair-final/` |
| Baseline | `run-20261206-main-e2e-499` (post-#499): 323/311/263 |

## 1. Port

The repair is the last pass in `FieldTyping.assign`, after `_resolveOwnership`,
`_shareColumnHeaders` and `_joinTypographicContinuation`, before
`_buildAssignment`. It only replaces an already-owned multiline label and never
creates a label.

1. `local_above_caption`: a short credible block at most 6 pt above the field
   replaces an unsupported side/below row label.
2. `column_header`: an above heading-like block within the calibrated header
   reach replaces a label whose current relation is `below`; never a `left`
   row label. Reach = `lineHeightPt × 19` with the 140 pt fallback.
3. `unit_annotation`: **disabled** for this PR. The unit is value evidence, not
   a safe semantic caption, and #499 already has its own unit fallback for a
   repaired header.
4. Support guard: a label is supported by **its own** `_CaptionBlock` when that
   block is inline/above and the label is exact or has token similarity 1.0
   with the block. The repair header reach is not used for support, so a shared
   header more than 140 pt above a lower cell still supports its label.
5. `inline_caption`: only when the block exists in `LabelObservation`, the
   field is at least 2× the caption height, and the current above caption is
   at least 2.5 line heights away. A supported above caption must also be far
   and prose/heading-like; a near exact caption wins.

Never promoted: bullet-led or bullet-less vertical list rows (three short
same-column rows within three line heights, block-height ratio ≤ 2.5), values,
prose, group headings or units. `rawLabelText` keeps the pre-repair label;
`labelRepairReason`, `labelRepairBlockId`, `labelRepairGapPt`,
`labelRepairSupport` and `labelRepairRelation` are added to the assignment and
its JSON. No document content is logged.

The #499 page-4 header fix (`unitFallback`, `repairedHeader`,
`_hasInterveningHeaderBlock`, `_splitLeadingHeadingFromHelpChain`) is preserved;
the merge conflict in `form_field_detector.dart` kept both the main diagnostic
constructor and the test synthetic constructor.

## 2. RED / GREEN and static gates at `90ca821`

Package `packages/feldexa_recognition`:

```bash
flutter test --no-pub --dart-define=FELDEXA_LABEL_REPAIR_TEST=false \
  test/field_typing_label_repair_test.dart   # RED
flutter test --no-pub test/field_typing_label_repair_test.dart  # GREEN
```

| Run | Result |
|---|---|
| RED (gate off) | **14 passed, 6 failed** — local above ×2, inline, column header, idempotence, raw/evidence |
| GREEN (gate on) | **20/20 passed** |
| Full recognition suite, production flag ON | **668 passed** |
| `flutter analyze --no-pub` (repo root) | exit 0 — no issues |
| `dart format --output=none --set-exit-if-changed` | exit 0 — no changes |

Logs: `reports/fex-de/2026-12-06-t403-multiline-repair-dart-red.log` /
`-green.log`.

Regression tests added for the review findings: unit never owns a shared column
cell, help continuation yields to the shared header, bullet-less vertical list
(with and without a wrapped sibling), near supported caption vs inline block,
and the masked/low-confidence inline no-op.

## 3. E2E at `90ca821` (emulator-5554, T403 Wohngeld)

`T403_RUN_DIR=/tmp/t403-labelrepair-final-90ca821`,
`T403_EVIDENCE_DIR=reports/t403-labelrepair-final`, `T403_LABEL_REPAIR=1`,
AVD `T025_Pixel7_API35_KVM_20261115`, API 35. PDF verified
(`57f4f3f9…`, 525339 bytes, 8 pages). Analysis, fill, export, placement and
privacy checks passed.

| Metric | Post-#499 baseline | Repaired | Delta |
|---|---:|---:|---:|
| Suggestions | 323 | 323 | 0 |
| Labeled | 311 | 311 | 0 |
| Coverage | 96.28 % | 96.28 % | 0 |
| Matched | 263 | **268** | **+5** |
| Mismatched | 48 | 43 | −5 |
| Label accuracy | 84.57 % | **86.17 %** | +1.61 pp |
| Multiline matched | 42 / 61 | **47 / 61** | **+5** |
| Checkbox TP/FN/FP | 202 / 0 / 0 | 202 / 0 / 0 | 0 |
| Checkbox recall / precision | 100 % / 100 % | 100 % / 100 % | 0 |
| ML Kit control CER | 1.387 % | 1.387 % | 0 |
| Export verified | yes | yes | unchanged |
| Strong type mismatches | 6 / 145 (4.14 %) | 6 / 145 (4.14 %) | 0 |

Per class (matched / mismatched): multiline 42/19 → **47/14**; text 28/10,
checkbox 177/16, date 9/2, number 4/1, signature 3/0 are unchanged.

### The five label changes — all semantic, each +1

| Field | Old label | New label | Rule |
|---|---|---|---|
| `s_p0_0023` | Rentner/in oder Pensionär/in … | Derzeit ausgeübte Tätigkeit | local_above_caption |
| `s_p1_0034` | erhöhen oder verringern? | Name, Vorname, ggf. Geburtsname | column_header |
| `s_p1_0039` | nein | Derzeit ausgeübte Tätigkeit | column_header |
| `s_p1_0071` | Welche Kinder? | Name, Vorname, Geburtsdatum | local_above_caption |
| `s_p1_0073` | Anderer betreuender | Name, Vorname, Anschrift | local_above_caption |

Revert-one-at-a-time scorer runs: each change contributes exactly +1; no field
loses a match.

## 4. Residual cases

- Unit rule disabled: the page-4 unit cells keep their column-cell labels.
- `s_p3_0001`: the bullet-less list item `Sachleistungen` is kept as a list
  row; the previous `(Name, Vorname)` row label stays.
- `s_p7_0002`: the near exact above caption wins over the inline `Ort, Datum`;
  no inline repair fires on this run.
- The remaining 14 multiline mismatches are list rows, prose questions or
  captions outside the calibrated reach; promoting them is unsafe.
- No coverage, checkbox, CER or export regression.

**Flag decision: ON.** The full suite is green with the production flag on, and
the E2E shows a +5 semantic gain with no regression. Disable with
`FieldTypingConfig(labelRepairEnabled: false)`; the T403 driver keeps the
compile-time `T403_LABEL_REPAIR=1` parity switch.

## 5. Files

- `packages/feldexa_recognition/lib/src/field_typing.dart`
- `packages/feldexa_recognition/lib/src/document_typography.dart`
- `packages/feldexa_recognition/lib/src/form_field_detector.dart`
- `packages/feldexa_recognition/test/field_typing_label_repair_test.dart`
- `packages/feldexa_application/lib/src/recognition/raster_page_stage.dart`
- `tools/android/t403_drive_wohngeld_qualification.sh`
- `reports/fex-de/2026-12-06-t403-multiline-repair-dart-red.log`
- `reports/fex-de/2026-12-06-t403-multiline-repair-dart-green.log`
- `reports/t403-labelrepair-final/` (E2E evidence)

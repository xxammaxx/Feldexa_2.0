# T403 multiline label repair — production port and E2E

| Field | Value |
|---|---|
| Task | `multiline-label-repair-port` |
| Base | `5221c8e09430029cc8ba02eeae197b6afc0075d0` |
| Candidate | `54c65d20d70f0364ba7203831ad9473ef5f86210` (implementation commit; this report is a follow-up commit) |
| Branch | `fex-de-labelrepair` |
| Port source | `run-tscn02hu/worktrees/fex-de-multiline/reports/fex-de/2026-12-06-t403-multiline-label-repair.md` §8 |
| Product change | `packages/feldexa_recognition/lib/src/field_typing.dart` |
| Gate | `FieldTypingConfig.labelRepairEnabled`, production default **ON** (disable with `FieldTypingConfig(labelRepairEnabled: false)`) |
| Driver gate | `--dart-define=FELDEXA_LABEL_REPAIR=true` (T403 parity build only) |
| Scorer / GT / thresholds | unchanged |
| E2E run | `/tmp/t403-labelrepair-20261206` (`T403_RUN_DIR`), evidence copied to `reports/t403-labelrepair/` |

## 1. Port

The repair is a last pass in `FieldTyping.assign`, after `_resolveOwnership`,
`_shareColumnHeaders` and `_joinTypographicContinuation`, before
`_buildAssignment`. It re-reads the existing `_CaptionBlock` list and replaces
an already-owned multiline label only. It never creates a label.

Rules:

1. `local_above_caption`: a short credible block at most 6 pt above the field
   replaces an unsupported side or below row label.
2. `column_header`: an above, heading-like block within the calibrated header
   reach replaces a label whose current relation is `below`; never a `left`
   row label. The reach is `DocumentTypography.lineHeightPt × 19`
   (`labelRepairHeaderReachFactor`), with the 140 pt lab value as the
   uncalibrated fallback.
3. `unit_annotation`: a local measurement-unit block replaces a long garbled
   header fragment.
4. Support guard: a label supported by an inline or above caption (canonical
   exact, or token similarity >= 0.75) is never changed.
5. `inline_caption`: only when the block exists in `LabelObservation`, the
   field is at least 2x the caption height, and the current owner is an above
   section heading further than 6 pt away. A masked interior or a line below
   the confidence gate is a no-op.

Safety: a block at least 0.4 page widths wide is never a caption; list blocks
(bullet-led), value-like text and prose are never promoted. `rawLabelText`
keeps the pre-repair label; `labelRepairReason`, `labelRepairBlockId`,
`labelRepairGapPt`, `labelRepairSupport` and `labelRepairRelation` are added
to the assignment and its JSON. No document content is logged.

## 2. RED / GREEN

Command (package `packages/feldexa_recognition`):

```bash
flutter test --no-pub --dart-define=FELDEXA_LABEL_REPAIR_TEST=false \
  test/field_typing_label_repair_test.dart   # RED
flutter test --no-pub test/field_typing_label_repair_test.dart  # GREEN
```

| Run | Result |
|---|---|
| RED (gate off) | 8 passed, **7 failed** — the seven repair-expected tests (`local above` x2, `inline`, `column header`, `unit`, idempotence, raw/evidence) |
| GREEN (gate on) | **15/15 passed** (the 14 spec tests plus the default-off assertion) |

Logs: `reports/fex-de/2026-12-06-t403-multiline-repair-dart-red.log`,
`reports/fex-de/2026-12-06-t403-multiline-repair-dart-green.log`.

Static gates:

| Command | Exit |
|---|---:|
| `flutter test --no-pub` (full `feldexa_recognition` suite) | 0 — **656 tests passed** |
| `flutter analyze --no-pub` (repo root) | 0 — no issues |
| `dart format --output=none --set-exit-if-changed` (changed files) | 0 — no changes |

## 3. E2E (emulator-5554, T403 Wohngeld, `T403_LABEL_REPAIR=1`)

Run: `T403_RUN_DIR=/tmp/t403-labelrepair-20261206`,
`T403_EVIDENCE_DIR=reports/t403-labelrepair`, AVD
`T025_Pixel7_API35_KVM_20261115`, API 35. The driver admitted the compute slot,
verified the PDF (`57f4f3f9...`, 525339 bytes, 8 pages), ran the production
analysis, filled 4 fields, exported and verified the PDF.

| Metric | Baseline `5221c8e` | Repaired | Delta |
|---|---:|---:|---:|
| Suggestions | 323 | 323 | 0 |
| Labeled | 311 | 311 | 0 |
| Coverage | 96.28 % | 96.28 % | 0 |
| Matched | 258 | **267** | **+9** |
| Mismatched | 53 | 44 | -9 |
| Label accuracy | 82.96 % | **85.85 %** | +2.90 pp |
| Multiline matched | 37 / 61 | **46 / 61** | **+9** |
| Checkbox TP/FN/FP | 202 / 0 / 0 | 202 / 0 / 0 | 0 |
| Checkbox recall / precision | 100 % / 100 % | 100 % / 100 % | 0 |
| ML Kit control CER | 1.387 % | 1.387 % | 0 |
| Export verified | yes | yes | unchanged |
| Strong type mismatches | 6 / 145 (4.14 %) | 7 / 146 (4.79 %) | +1 (gate still passes: < 5 %) |

Per class (matched / mismatched):

| Class | Baseline | Repaired |
|---|---|---|
| multiline | 37 / 24 | **46 / 15** |
| text | 28 / 10 | 28 / 10 |
| checkbox | 177 / 16 | 177 / 16 |
| date | 9 / 2 | 9 / 2 |
| number | 4 / 1 | 4 / 1 |
| signature | 3 / 0 | 3 / 0 |

### Changed labels and scorer effect

The pass changed 12 labels. A revert-one-at-a-time scorer run gives the
per-field effect:

| Field | Old label | New label | Rule | Scorer |
|---|---|---|---|---|
| `s_p0_0023` | Rentner/in oder Pensionär/in ... | Derzeit ausgeübte Tätigkeit | local_above_caption | +1 |
| `s_p1_0034` | erhöhen oder verringern? | Name, Vorname, ggf. Geburtsname | column_header | +1 |
| `s_p1_0039` | nein | Derzeit ausgeübte Tätigkeit | column_header | +1 |
| `s_p1_0045` | erhöhen oder verringern? | Name, Vorname, ggf. Geburtsname | column_header | 0 |
| `s_p1_0050` | nein | Derzeit ausgeübte Tätigkeit | column_header | 0 |
| `s_p1_0071` | Welche Kinder? | Name, Vorname, Geburtsdatum | local_above_caption | +1 |
| `s_p1_0073` | Anderer betreuender | Name, Vorname, Anschrift | local_above_caption | +1 |
| `s_p3_0001` | (Name, Vorname) | Sachleistungen | local_above_caption | +1 |
| `s_p3_0017` | rpositiven Ein- (erhöhte Werbungskosten ... | - in Euro - | unit_annotation | +1 |
| `s_p3_0022` | rpositiven Ein- (erhöhte Werbungskosten ... | - in Euro - | unit_annotation | +1 |
| `s_p7_0002` | Änderungen oder Ergänzungen unter Nummer(n) | Ort, Datum | inline_caption | +1 |
| `s_p7_0005` | Die Fragen, die Hinweise und die Erklärung ... | Ort. Datum | inline_caption | 0 |

No changed field loses a scorer match. Coverage, checkbox, CER and export are
unchanged.

## 4. Residual cases and flag decision

The measured gain is **+9**, not the lab's +12, on the fresh main E2E run:

- **Only 2 of 5 unit repairs fired** (`s_p3_0017`, `s_p3_0022`; `s_p3_0002`,
  `s_p3_0007`, `s_p3_0012` not). In production the current garbled label is
  itself an above `_CaptionBlock` inside the calibrated header reach, so the
  support guard keeps it. The lab treated the label as input separate from the
  blocks, so its self-block never supported it. Changing this would change the
  specified support guard and is not done here.
- **`s_p3_0001` is a scorer gain but a spec risk**: production OCR delivered the
  list item `Sachleistungen` as a bullet-less short block, so the general
  "list blocks are not captions" guard did not see a leading bullet. The field
  now carries a list item instead of the row marker. This is recorded, not
  papered over with form vocabulary.
- **3 changes are scorer-neutral**: `s_p1_0045`, `s_p1_0050` (header reach now
  reaches them; both are the same header repairs as the matching gain fields)
  and `s_p7_0005` (OCR read `Ort. Datum`; the scorer accepts neither spelling
  more than the old label).
- **Strong type mismatch**: `Name, Vorname, Geburtsdatum` and `Ort, Datum`
  create date expectations while the geometry type stays `multiline`, raising
  the strong-type mismatch count from 6/145 to 7/146 (4.79 %, still below the
  5 % gate). The port intentionally does not re-type the field.

**Flag decision: ON (follow-up).** The reviewed E2E reproduces a real +9 gain
with no regression in coverage, checkbox recall/precision, CER or export. The
residuals above are recorded for follow-up; `FieldTypingConfig.production` now
enables the pass, and a caller can disable it with
`FieldTypingConfig(labelRepairEnabled: false)`. Rollback is the flag.

## 5. Files

- `packages/feldexa_recognition/lib/src/field_typing.dart`
- `packages/feldexa_recognition/lib/src/document_typography.dart`
- `packages/feldexa_recognition/lib/src/form_field_detector.dart` (synthetic test constructor)
- `packages/feldexa_recognition/test/field_typing_label_repair_test.dart`
- `packages/feldexa_application/lib/src/recognition/raster_page_stage.dart` (compile-time gate)
- `tools/android/t403_drive_wohngeld_qualification.sh` (`T403_LABEL_REPAIR=1`)
- `reports/fex-de/2026-12-06-t403-multiline-repair-dart-red.log`
- `reports/fex-de/2026-12-06-t403-multiline-repair-dart-green.log`
- `reports/t403-labelrepair/` (E2E evidence)

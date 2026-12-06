# T403 multiline label repair — independent verification (merged HEAD)

| Field | Value |
|---|---|
| Task | `labelrepair-verify` |
| Base | merged `origin/main` = `76bb8c1` (PR #499) |
| Implementation HEAD (E2E-bound) | `90ca8213286a66c1469f3a72335a3902ccbe4d2a` |
| Evidence HEAD | `01a496d86a2140f282ad0e2c728c21516fe51225` (report/evidence only) |
| Branch | `fex-de-labelrepair` (pushed; PR #498, OPEN, not merged) |
| Baseline | `run-20261206-main-e2e-499` (`76bb8c1`) |
| E2E | `/tmp/t403-labelrepair-final-90ca821`, evidence `reports/t403-labelrepair-final/` |
| Flag decision | **ON** in `FieldTypingConfig.production`; disable with `FieldTypingConfig(labelRepairEnabled: false)` |

This verification re-ran the gates and re-scored the committed E2E run
independently. It did not change the scorer, GT or thresholds.

## 1. Static gates (own runs)

| Command | Result |
|---|---|
| `flutter test --no-pub` in `packages/feldexa_recognition` at `05b8d97` | exit 0 — **667 passed** |
| `flutter test --no-pub` at final code `90ca821`/`01a496d`, production flag ON | exit 0 — **668 passed** |
| `flutter analyze --no-pub` (repo root) | exit 0 — no issues |
| `dart format --output=none --set-exit-if-changed` (5 changed Dart files) | exit 0 — 0 changed |
| RED gate `--dart-define=FELDEXA_LABEL_REPAIR_TEST=false` (committed log) | 14 passed, 6 failed (repair expectations) |
| GREEN gate (committed log) | 20/20 passed |

## 2. E2E provenance

`device-binding.txt` of the final run:

```text
device_serial=emulator-5554
avd=T025_Pixel7_API35_KVM_20261115
api=35
source_pdf_sha256=57f4f3f98671a3c659f131cfd6d58abf5eb80a0a2c585ddd575761fe60c21463
source_pdf_bytes=525339
git_head=90ca8213286a66c1469f3a72335a3902ccbe4d2a
git_tree=018e93d021254975922f32cfc0c5f42124305451
```

`git rev-parse 90ca821^{tree}` = `018e93d021254975922f32cfc0c5f42124305451`
(match). The driver ran with `T403_LABEL_REPAIR=1` and the build was the
committed implementation HEAD. The later commits (`01a496d`, this verifier
commit) change only reports/evidence and one doc comment.

## 3. Metrics (independent re-score of the committed run)

The scorer was re-run on `reports/t403-labelrepair-final/wohngeld-run.json` with
the same PDF and checkbox GT. It reproduces the committed qualification exactly.

| Metric | Post-#499 baseline | Repaired `90ca821` | Delta |
|---|---:|---:|---:|
| Suggestions / labeled | 323 / 311 | 323 / 311 | 0 |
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

Per page matched: page1 32→33, page2 49→53, page3 41→41, page4 58→58,
page5 46→46, page6 19→19, page7 14→14, page8 4→4.

## 4. Label changes — every change is semantic and +1

Revert-one-at-a-time scorer runs on the committed run: each reverted field
lowers `matched` by exactly 1, so each change contributes +1 and no field loses
a match. The printed PDF text layer confirms each new label.

| Field | Page | Old label | New label | Rule | Printed caption |
|---|---:|---|---|---|---|
| `s_p0_0023` | 1 | Rentner/in oder Pensionär/in … (adjacent option row) | Derzeit ausgeübte Tätigkeit | local_above_caption | printed directly above the field (y 510.2) |
| `s_p1_0034` | 2 | erhöhen oder verringern? (far below question) | Name, Vorname, ggf. Geburtsname | column_header | printed column header above ("Name, Vorname, Geburtsdatum, ggf. Geburtsname") |
| `s_p1_0039` | 2 | nein (option word) | Derzeit ausgeübte Tätigkeit | column_header | printed second-column header ("Derzeit ausgeübte Tätigkeit") above the field |
| `s_p1_0071` | 2 | Welche Kinder? (row question) | Name, Vorname, Geburtsdatum | local_above_caption | printed directly above the field (y 648.4) |
| `s_p1_0073` | 2 | Anderer betreuender (left fragment) | Name, Vorname, Anschrift | local_above_caption | printed directly above the field (y 697.8) |

Type stays `multiline` for all five; the repair never re-types a field.

## 5. Regressions

None observed:

- coverage unchanged (96.28 %);
- checkbox recall/precision unchanged (202/202);
- ML Kit control CER unchanged (1.387 %);
- export verified, unchanged;
- strong type mismatches unchanged (6/145 = 4.14 %, below the 5 % gate);
- no changed field loses a label match (revert-one-at-a-time).

## 6. Guard fixes that shaped the final result

The first merged-HEAD run at `05b8d97` (667 tests green) gave +7 but also
changed two semantically wrong fields. `dfff744` hardened the guards and
removed them:

- `s_p3_0001`: the bullet-less page-4 list row `Sachleistungen` is not a
  caption; the previous row label stays. Lost metric gain: none relative to the
  baseline.
- `s_p7_0002`: the near exact above caption ("Änderungen oder Ergänzungen unter
  Nummer(n)") wins over the inline `Ort, Datum`; no inline repair fires.
- The `unit_annotation` rule is disabled; unit cells keep their column-cell
  labels.
- Bullet-led and bullet-less vertical lists (three short same-column rows
  within three line heights, height ratio ≤ 2.5) are never promoted.

## 7. Residual notes

- The remaining 14 multiline mismatches are list rows, prose questions or
  captions outside the calibrated reach; promoting them would be unsafe.
- `reports/t403-labelrepair/` holds the superseded pre-rebase run (base
  `5221c8e`). The authoritative evidence is `reports/t403-labelrepair-final/`.
- The compile-time `FELDEXA_LABEL_REPAIR` const is now an explicit parity
  override; production already enables the repair. Its doc comment was
  corrected to match.

## 8. Decision

**Flag ON.** The full suite is green with the production flag on (668 tests),
and the fresh merged-HEAD E2E shows a +5 semantic gain with no coverage,
checkbox, CER, export or type-mismatch regression. PR #498 is updated and open;
it is not merged.

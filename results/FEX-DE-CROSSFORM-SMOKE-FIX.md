# FEX-DE-CROSSFORM-SMOKE-FIX

Status: PASS
Branch: `fex-de-crossform-harness`
Base head at run: `0db8d9c`
Test device: `emulator-5554` (API 35, AVD `T025_Pixel7_API35_KVM_20261115`)

## Failure

The 2-form smoke failed in the harness, not in the product. After the Justiz
form finished (103 suggestions, 70 OCR control lines), the test called
`WidgetTester.pageBack()`. That helper looks for an English `Back` tooltip or a
`CupertinoNavigationBarBackButton`. The app runs in German, so the implicit
AppBar leading is a Material `BackButton` with the localized tooltip
`Zurück`. The helper found no button and the test stopped before the second
form.

## Fix

Only `apps/feldexa_app/integration_test/android_corpus_recognition_test.dart`
changed (+38/-3). The driver is unchanged.

1. The editor is closed by tapping the production control
   `find.byType(BackButton)`, the same path used by
   `android_recognition_test.dart` and the US1/US2 journeys. The test asserts
   exactly one such control, taps it and pumps.
2. The start surface is waited for with a new regression condition:
   `StoredItemsView.documents.length == index + 1`, where `index` is the form
   being processed. A per-form marker
   `CORPUS_BACK_TO_START:<id>:DOCUMENTS=<n>` is emitted.
3. After the loop the test asserts `documents.length == forms.length` and emits
   `CORPUS_START_FORMS:<n>`.
4. No unsaved-changes dialog exists on the editor route: it has no `PopScope`
   or confirmation flow, and the verified analysis autosave completes before
   `FORM_READY`. The pop therefore discards no data. If a blocking surface ever
   appeared, the bounded wait fails instead of silently tearing down.

## Verification

- Python contract tests (driver, selector, predictions):
  `python3 -m unittest tools/corpus/fex-de/test_driver_contract.py
  tools/corpus/fex-de/test_select_corpus.py
  tools/corpus/fex-de/test_corpus_predictions.py`
  -> `Ran 38 tests ... OK`
- `bash -n tools/android/fex_corpus_drive.sh` -> exit 0
- `dart format --output=none --set-exit-if-changed
  apps/feldexa_app/integration_test/android_corpus_recognition_test.dart`
  -> 0 changed, exit 0
- `git status` before commit: only the integration test modified.

## Smoke run (2 forms, one serialized run)

Command:

```
FEX_DE_CORPUS_DIR=/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/corpus/fex-de \
  tools/android/fex_corpus_drive.sh \
  --form justiz-beratungshilfe \
  --form wohngeld-bayern-mietzuschuss \
  --evidence-dir /home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/reports/fex-de/corpus/2026-12-04-smoke-2forms-r2
```

Driver result: `RESULT:PASS`, exit 0, `MARKERS_COMPLETE:forms=2`,
`predictions_ok forms=2 pages=18 suggestions=436 labeled=370 ocrUsed=436`.
Privacy checks: `PRIVACY_LOG_CHECK:PASS`, `PRIVACY_SOURCE_CHECK:PASS`.

Integration markers (from `integration.log`):

```
CORPUS_RUN_START:FORMS=2
CORPUS_FORM_READY:justiz-beratungshilfe:PAGES=10:SUGGESTIONS=103:MS=129735
CORPUS_BACK_TO_START:justiz-beratungshilfe:DOCUMENTS=1
CORPUS_FORM_READY:wohngeld-bayern-mietzuschuss:PAGES=8:SUGGESTIONS=333:MS=140206
CORPUS_BACK_TO_START:wohngeld-bayern-mietzuschuss:DOCUMENTS=2
CORPUS_START_FORMS:2
```

| Form | Pages | Suggestions | Labeled | OCR control lines | Production analysis | Total |
|---|---|---|---|---|---|---|
| justiz-beratungshilfe | 10 | 103 | 89 | 70 | 115131 ms | 129735 ms |
| wohngeld-bayern-mietzuschuss | 8 | 333 | 281 | 72 | 122466 ms | 140206 ms |
| total | 18 | 436 | 370 | 142 | 237597 ms | 269941 ms |

All 18 pages reached `analysis: complete`.

## Evidence

- Evidence directory: `/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/reports/fex-de/corpus/2026-12-04-smoke-2forms-r2`
- Per-form predictions: `/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/reports/fex-de/corpus/2026-12-04-smoke-2forms-r2/forms/<form-id>.json`
- Aggregated predictions: `/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/reports/fex-de/corpus/2026-12-04-smoke-2forms-r2/predictions.json`
- Summary: `/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/reports/fex-de/corpus/2026-12-04-smoke-2forms-r2/summary.json`
- Driver evidence: `/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/reports/fex-de/corpus/2026-12-04-smoke-2forms-r2/evidence.json` (`status: PASS`)
- Integration log: `/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/reports/fex-de/corpus/2026-12-04-smoke-2forms-r2/integration.log`

## Blockers

None.

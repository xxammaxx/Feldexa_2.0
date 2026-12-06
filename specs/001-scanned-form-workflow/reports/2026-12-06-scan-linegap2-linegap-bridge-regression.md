# T403 lineGapBridgePx 4 px trial: regression, not shipped

- Date: 2026-12-06
- Task: `scan-linegap2`
- Base: `d719e17` (test-only FEX-DE-SCAN-QUALITY robustness port, red on main)
- Trial commit: `53d4193` (product change, **not merged**; removed from the branch)
- Device: `emulator-5554`, AVD `T025_Pixel7_API35_KVM_20261115`, API 35
- E2E run: `run-tscn02hu/reports/t403/run-20261206-linegap2`
- Baseline: `run-tscn02hu/reports/t403/run-20261206-main-e2e`

## What was tried

Only `FormFieldMaskConfig.lineGapBridgePx` changed from 2 to 4, with the
doc comment from `b91363d`. The border-ink exclusion from that branch was not
ported; the reviewed `8d7d3c7` border-sliver guard stayed unchanged. No
scorer, ground-truth, threshold or form-specific change.

Two reviewed tests pin the 2 px bridge through the production default
(`scan_sliver_narrow_test.dart`, and the U-frame case in
`form_field_geometry_port_test.dart`). On the trial they passed
`lineGapBridgePx: 2` explicitly; their assertions were unchanged.

## RED on main (`d719e17`)

`flutter test packages/feldexa_recognition/test/scan_quality_robustness_test.dart`
gave 14 passed / 3 failed (exit 1):

- `8 % raster dropout keeps every structural field`: 6 new fields appeared.
- `12 % dropout keeps rules and the framed box; 8 pt checkbox is lost`:
  2 declared fields were lost.
- `3-4 px centre dropout keeps the underline field`: 2 candidates, expected 1.

## GREEN on the trial (`53d4193`, local)

- Robustness suite: 17/17.
- `scan_sliver_narrow_test.dart` and `form_field_geometry_port_test.dart`: 13/13.
- Full `flutter test` in `packages/feldexa_recognition`: 658 passed.
- `flutter analyze --no-pub`: clean.
- `dart format --output=none --set-exit-if-changed .`: 0 changed.

These local gates pass, but they do not override the product E2E.

## T403 E2E deltas

The integration test passed (`TEST_EXIT:0`); the 90 % label gate still fails
on both runs, as expected. Export, placement and filled values pass on both.

| Metric | Baseline | Trial | Delta |
| --- | ---: | ---: | ---: |
| Suggestions | 323 | 328 | +5 |
| With label | 311 | 313 | +2 |
| Correct (matched) | 258 | 259 | +1 |
| Mismatched | 53 | 54 | +1 |
| Label coverage | 96.28 % | 95.43 % | -0.86 pp |
| Label accuracy | 82.96 % | 82.75 % | -0.21 pp |
| Type mismatch rate | 4.14 % | 4.79 % | +0.66 pp |
| Checkbox TP / FN / FP | 202 / 0 / 0 | 202 / 0 / 1 | FP +1 |
| Checkbox precision | 100.00 % | 99.51 % | -0.49 pp |
| CER (70 lines) | 1.387 % | 1.387 % | 0 |
| Export verified / pages | yes / 8 | yes / 8 | 0 |
| Placement | PROVEN | PROVEN | 0 |
| Verdict | FAIL (label accuracy) | FAIL (label accuracy) | unchanged |

Type counts: text 41 -> 45 (+4), checkbox 202 -> 203 (+1); multiline, date,
number and signature unchanged.

The five new candidates (verified against the baseline by rectangle IoU < 0.5;
no baseline candidate disappeared):

- page 1: two unlabeled `text` candidates, 11.9 x 9.0 pt each.
- page 3: two labeled `text` candidates (11.9 x 15.1 pt and 9.4 x 10.8 pt).
- page 6: one unlabeled `checkbox`, 7.5 x 7.5 pt.

Of the two newly labeled text fields, one matches and one mismatches the
ground truth. The new page-6 checkbox is a false positive.

## Decision

The trial is **not shipped**. The production default stays at 2 px. The
acceptance rule treats a checkbox precision or label-accuracy regression as a
failure: correct labels rose by one, but coverage and accuracy fell and a false
positive checkbox appeared.

Future path: make the bridge conditional instead of global. Widen only when
the raster shows a dropout pattern (for example a symmetric collinear void of
3-4 px between two fragments of the same rule, or repeated gaps in one run),
and keep the narrow bridge for clean rules. Validate that path against this E2E
and the 17 robustness cases.

## Evidence

- Red log: robustness suite on `d719e17`, 14/3 as listed above.
- Trial E2E: `run-tscn02hu/reports/t403/run-20261206-linegap2`
  (`marker-sequence.txt`, `wohngeld-qualification.json`, `device-binding.txt`,
  `git_head=53d41931502b33515dab75fadb932c1eddb0ea67`).
- Baseline: `run-tscn02hu/reports/t403/run-20261206-main-e2e`.
- Trial artifact SHA-256: `60a058ae51da2b5354714631ce3b95f0ca9459df5c89c30418db6013f2af43c3` (8 pages, no /AcroForm).

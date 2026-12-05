# FEX-DE-10F2 independent review

- Reviewed candidate: `fex-de-graph-port` @ `c2fe241`, base `1baae77`
- Review date: 2026-12-05
- Model route: DeepSeek Flash only; ZAI not used
- Read-only: this review added only `FEX-DE-10F2-REVIEW.md` / `.json`; no product, fixture, GT or scorer file was modified.

## Verdict: PARTIAL

The graph decision module is a faithful, exact port: independent goldens from
`rec-opt-graph@9131357` match 670/670 boxes on status, label, graph type and
claim, and the gated geometry fill matches 12 accepted / 9 rejected when it is
given the reference's assigned-only label input. The flag defaults off and the
pre-existing recognition suite is unchanged.

The opt-in product bridge is not yet parity-complete. It drops the raw field
types before solving, and it passes ambiguous labels to the geometry fill where
the reference passes assigned-only labels. The resulting flag-on path differs
from the validated lab decision model on 13/333 and 13/337 boxes and misses 3 of
12 real geometry fills. Those two defects are small and fixable, but they must
be fixed before an emulator A/B is treated as a test of the validated model.

## 1. Candidate integrity

`c2fe241` changes only:

- `packages/feldexa_recognition/lib/src/graph_assignment.dart` (new, 3819 lines);
- `packages/feldexa_recognition/lib/src/field_typing.dart` (opt-in bridge);
- `packages/feldexa_recognition/pubspec.yaml` (`crypto: 3.0.8`, already in the
  workspace lock);
- parity fixtures and `graph_assignment_parity_test.dart`;
- this task's report files.

No app/application call site is switched on. No GT, scorer, threshold, OCR
adapter or export file is touched. `11687cb` was amended to `c2fe241`; the
review basis is `c2fe241`.

## 2. Independent parity check

I generated my own semantic goldens from `rec-opt-graph@9131357` (333 corpus
boxes and 337 T403 boxes, `pdftotext -bbox-layout`, corrected GT
`24967b46...`, T403 run `fa340244...`) and re-ran the committed module.

| case | boxes | status/label/graph-type/claim | assigned/ambiguous/unresolved |
| --- | ---: | ---: | --- |
| T403 337 | 337 | 337/337 | 265 / 38 / 34 |
| Corpus B 333 | 333 | 333/333 | 258 / 39 / 36 |

The module also matches the reference page counts (observations, candidates,
shared labels) and the stable SHA-256 rank is used only as the secondary
tie-break. This is a real port, not a reimplementation with a new objective.

Geometry: with 424 reconstructed cells (`measuredSides >= 3`), the committed
fill matches the reference exactly when its input carries assigned-only labels
and the original source type: 12 accepted, 9 rejected, same field ids and
rejection reasons. With no cells the pass is a no-op.

The goldens are PDF-text-layer semantics. They are not an ML Kit OCR transfer
claim and do not validate Poppler-vs-ML-Kit drift.

## 3. Gates

| Gate | Result |
| --- | --- |
| Targeted parity/geometry test | 6/6 pass |
| Full recognition suite (`flutter test --no-pub`) | 614/614 pass, exit 0 |
| `dart analyze` (module, field_typing, parity test) | clean, exit 0 |
| `dart format --set-exit-if-changed` (same files) | clean, 0 changed |
| Default-off behavior | pre-existing 608 tests unchanged |
| Application/export analyze | clean, exit 0 |

RED credibility is only partial. The committed test file imports the new module
and therefore cannot pass at base `1baae77`, which is a genuine RED. But the
recorded RED in the task report is "cost precision on first run" after the
module already existed, not a product-behavior RED, and no RED log is committed.
There is no test that exercises `FieldTyping.assign` with
`graphAssignment: true`; the bridge is untested.

## 4. Findings

| id | severity | finding |
| --- | --- | --- |
| F1 | high | The bridge maps every non-checkbox candidate to graph type `text` (`field_typing.dart:683-690`). The reference keeps `multiline` and feeds `date`, `number`, `signature` (the module normalises those to control internally). On the frozen inputs this changes 13/333 and 13/337 status/label decisions. The parity fixtures pass raw types, so the exact module test does not cover the bridge. Fix: pass `original.proposedType ?? (checkbox ? 'checkbox' : 'text')` as `GraphField.fieldType`. |
| F2 | high | The bridge passes the engine assignments, including ambiguous labels, to `GraphGeometryHeaderFill.fill` (`field_typing.dart:723`). The reference builds its label map from `status == "assigned"` only. Independent run: 9/12 accepted on corpus B and 8/12 on T403 instead of 12/12; `s_p7_0005` gets `Ort, Datum` instead of `Bei nachträglichen Änderungen: Änderungen oder Ergänzungen unter Nummer(n)`. Fix: pass assigned-only labels to the fill and merge only its `changes` back onto the original assignments. |
| F3 | medium | `_graphFieldAssignment` keeps the legacy `proposedType` and `addedCues` while replacing `labelText` with the graph label (`field_typing.dart:777-790`). Label and type/cues can disagree; e.g. a `date` field can receive a prose question header. `assignmentConfidence` is fixed at 0.5/0.25/0 and `labelScore` is set to the graph cost (lower is better), inverting the documented ranking-score meaning. The suggestion export shape is unchanged, but these report semantics change in the flag-on path. |
| F4 | medium | There is no test for the product bridge: no `FieldTyping.assign(graphAssignment: true)` case and no geometry-bridge case. The report's "wired and tested" claim is not supported by the committed tests. |
| F5 | low | Provenance is otherwise complete (run/PDF/corrected-GT/module hashes, Python/NumPy/SciPy/Poppler/MuPDF, commit), but the generation scripts live in `/tmp` and are not committed; fixtures cannot be regenerated from the repository without them. |
| F6 | low | No Dart performance measurement. The flag-on path runs the legacy typing pass first and then the graph solve, so the emulator budget is higher than either alone. Measure before enabling. |
| F7 | info | The native PDF/MuPDF vector-cell adapter is not part of this slice, so the geometry fill is dormant unless a caller supplies cells. This is disclosed in the task report. |

## 5. What is safe today

- The module is pure Dart, deterministic, form-independent and free of form
  ids, page numbers, coordinates and vocabulary. No second OCR pipeline.
- The feature is opt-in only: `FieldTypingConfig.graphAssignment` defaults to
  `false`, and the pre-existing 608 recognition tests pass unchanged.
- The public `FieldAssignment` / `FieldTypingResult` / suggestion export shape
  is preserved; the added `graphCellsByPage` parameter is optional.
- The frozen 333/337 parity is exact for the module, including cost, anchor,
  block, header and window evidence.

## 6. Required before the emulator A/B

1. Fix F1 and F2 in `field_typing.dart`.
2. Add one bridge test: `FieldTyping.assign` with the flag on, including a
   geometry cell case, and assert the reference label/status and the
   assigned-only fill behavior.
3. Re-run the targeted parity test and the recognition suite.
4. Measure the flag-on page budget and state it beside the legacy budget.

Until F1/F2 are fixed, an A/B measures a variant of the lab decision model, not
the validated model that produced the 154/217, 158/217 and T403 240/294 figures.

## Evidence commands

```bash
# independent module parity, 333 + 337
dart --packages=<repo>/.dart_tool/package_config.json run /tmp/verify_module.dart
# -> module parity: 670/670 matched, 0 mismatches

# independent geometry parity with assigned-only input
dart --packages=<repo>/.dart_tool/package_config.json run /tmp/verify_geometry2.dart
# -> accepted 12/12 exact=true; rejected 9/9 exact=true (labels after fill match)

# integration mapping simulation (Python, same 9131357 solver)
# -> corpus 13/333 and t403 13/337 status/label diffs vs the validated mapping

flutter test --no-pub test/graph_assignment_parity_test.dart   # 6/6
flutter test --no-pub                                         # 614/614
dart analyze ...; dart format --set-exit-if-changed ...        # clean
```

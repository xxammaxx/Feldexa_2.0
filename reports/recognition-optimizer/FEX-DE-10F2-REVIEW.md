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

## 7. Independent verification (second reviewer, 2026-12-05)

A second reviewer re-ran the candidate read-only. The review started on the
briefed head `c2fe241` with a clean tree; the report commit `8c1780f` landed
during the long gates and adds only this review file. `git diff c2fe241..8c1780f`
touches no product, fixture or test file, so the gate results below apply to the
same code content.

### 7.1 Gates re-run

| Gate | Independent result |
| --- | --- |
| Targeted parity/geometry test | 6/6 pass |
| Full recognition suite (`flutter test --no-pub`) | 614/614 pass, exit 0 |
| `dart format --set-exit-if-changed` (module, bridge, test) | 0 changed, exit 0 |
| `dart analyze` (module, bridge, test) | clean, exit 0 (fresh analysis-server HOME) |

The first analyze attempt crashed and the second hung on a shared analysis
server under parallel-agent load; a fresh `HOME`/`XDG_CONFIG_HOME` completed
with exit 0 and no diagnostics. This is an environment issue, not a source
diagnostic.

### 7.2 Independent golden regeneration

Goldens were regenerated from `rec-opt-graph@9131357` with Python 3.11.17,
NumPy 2.4.6 and SciPy 1.17.1:

- T403: 337 fields, 727 lines, 265/38/34, 337/337 semantic fields, max cost
  delta `1.11e-16`;
- Corpus B: 333 fields, 730 lines, 258/39/36, 333/333 semantic fields, max cost
  delta `1.11e-16`;
- page observation/candidate/shared-label counts identical; all semantic
  fields (status, label, observation, block, header, window) identical.

The committed goldens therefore do come from `9131357`, not from a rounded or
re-labelled run. Cost differences are floating-environment noise, 7 orders of
magnitude inside the `1e-9` assertion.

### 7.3 Bridge probes (F1/F2)

A Dart probe solved each frozen corpus twice: once with the fixture field types
and once with the bridge's exact mapping (every non-checkbox candidate to
`text`). Results:

| Corpus | Affected fields | status diffs | label diffs | cost diffs | status-or-label |
| --- | ---: | ---: | ---: | ---: | ---: |
| T403 | 59 | 12 | 5 | 53 | 14/337 |
| Corpus B | 61 | 12 | 4 | 54 | 13/333 |

This independently confirms **F1**: the bridge does not feed the validated
`multiline`/`date`/`number`/`signature` types, so its decision differs from the
parity-tested module on a material minority of boxes. The committed parity test
cannot see this because it passes raw fixture types.

A second Dart probe fed `GraphGeometryHeaderFill` the corpus B cells with
assigned-only labels and then with all engine labels (what the bridge currently
passes):

```text
assigned-only      applied=true accepted=12 s_p1_0007,s_p1_0018,s_p1_0029,s_p1_0040,s_p1_0051,s_p4_0014,s_p4_0015,s_p4_0023,s_p4_0046,s_p7_0003,s_p7_0005,s_p7_0006
all-engine-labels  applied=true accepted=9  s_p1_0007,s_p1_0018,s_p1_0029,s_p1_0040,s_p1_0051,s_p4_0014,s_p4_0015,s_p4_0023,s_p4_0046
```

This independently confirms **F2**: ambiguous labels suppress three valid
header fills (`s_p7_0003`, `s_p7_0005`, `s_p7_0006`); the reference label map is
assigned-only.

### 7.4 Provenance audit — correction to F5

Verified by SHA-256 in the run tree:

- T403 run `fa340244...` and PDF `57f4f3...` match;
- corpus PDF `35a760...` matches;
- checkbox GT `01cd134d...` matches.

Two provenance defects remain, one of which the primary review did not list:

- **F8 (medium) — module hash/commit mismatch.** The fixtures record
  `graph_assignment.py` = `f5b465ae...`, which is the file at
  `rec-opt-combined2@879db69`; at the stated `rec-opt-graph@9131357` the same
  file is `56cb1777...`. Regeneration from `9131357` reproduces the goldens, so
  the recorded hash is from the wrong repository/commit. Both versions happen
  to produce the same semantic decisions on these two corpora, so this is a
  provenance-integrity defect, not a parity failure.
- **F5 is confirmed and slightly broader.** The generator scripts exist only in
  `/tmp`; they are not committed. `generationCommand` names
  `rec-opt-graph@9131357/.venv/bin/python` and
  `rec-opt-combined2@879db69/.venv/bin/python`, but neither `.venv` exists.
- **F11 (low).** `correctedGtSha256` (`24967b46...`) and
  `t403ReferenceSha256` (`64e85745...`) are recorded without an artifact path;
  neither hash was resolvable to a file in the run tree by this reviewer.

The Dart module is 3,819 lines total (3,523 non-comment); the brief's "3529
lines" matches the effective-code figure, not the file length.

### 7.5 Additional low findings

- **F9 (low) — dead flag.** `graphAssignmentEnabled` and
  `FELDEXA_GRAPH_ASSIGNMENT` are read nowhere except the test that asserts the
  default. Setting the dart-define does not enable the feature; the only switch
  is `FieldTypingConfig.graphAssignment`.
- **F10 (low) — cell term is stubbed.** The graph `cell` hierarchy term is
  hardcoded to `0.0` (`graph_assignment.dart:2377-2385`) because the reference
  solve is called with `structures=None`. The code comment points at a "TODO in
  the report", but the report has no such item and §2 broadly claims hierarchy
  terms. Document it with the native vector-cell adapter gap.
- **F3/F4 stand as written.** The bridge keeps legacy `proposedType`/cues while
  replacing the label, hardcodes `assignmentConfidence` and stores a
  lower-is-better graph cost in `labelScore`; no test exercises
  `FieldTyping.assign(graphAssignment: true)`.

### 7.6 Second-reviewer verdict and merge recommendation

**PARTIAL**, agreeing with the primary review. F1 and F2 are independently
reproduced and are the blocking defects for any flag-on use.

**Merge recommendation: CONDITIONAL GO.** The default-off module is safe to
merge: it is pure Dart, deterministic, form-independent, has exact 670/670
module parity, and changes no default-off behavior. Do **not** enable
`graphAssignment`, run the emulator A/B as a test of the validated model, or
expose the flag until F1, F2 and F4 are fixed. Fixing them is local to
`field_typing.dart` plus one bridge test.

Remaining gates: bridge fix (F1/F2) and flag-on test (F4); targeted parity +
614-test rerun; emulator A/B on the validated bridge; ML Kit OCR parity
(goldens are Poppler text-layer, not ML Kit); native PDF/MuPDF vector-cell
adapter; flag-on page-budget measurement.

### 7.7 Contract, leakage and dependency checks

- **No second OCR path / no leakage.** `graph_assignment.dart` imports only
  `dart:convert`, `dart:math` and `package:crypto`; it performs no OCR, no
  subprocess, no network, no file or fixture access. Production `lib/` has no
  reference to the parity fixtures, run paths, form ids, GT labels or form
  vocabulary. The only lexical constants are generic German function words and
  value/date regexes used by the structural rules, not a form-label table.
- **No default-on path.** `FieldTypingConfig.production` and the app call site
  in `raster_page_stage.dart` keep the flag off; `graphCellsByPage` is optional
  and has no effect when the flag is false.
- **Contract.** `FieldAssignment`, `FieldTypingResult` and the suggestion/export
  shape are unchanged. The new `graphCellsByPage` parameter is a source-
  compatible named optional; `FieldTypingConfig.calibrated` propagates the flag.
- **Crypto.** `crypto: 3.0.8` was already resolved in the workspace
  `pubspec.lock` (transitive, same version); adding the direct dependency left
  the lockfile unchanged and the 614-test suite green.
- **ML Kit / Poppler.** The module is OCR-agnostic and uses caller-supplied
  lines. The goldens are Poppler `pdftotext -bbox-layout` text-layer semantics
  (Poppler 26.10.0, MuPDF 1.28.5 match the host); they are not an ML Kit line-box
  claim, so ML Kit parity remains a separate gate.

### 7.8 RED credibility

The committed parity test cannot compile at base `1baae77` because the module is
absent, which is a genuine RED; a stub or empty engine fails
`actual.length == 337/333` and the per-field assertions. The recorded
"cost precision only" RED (goldens rounded to six decimals, now full float) is
plausible and matches the fixture data, but no RED log is committed. The bridge
itself has no RED/GREEN test, which is F4.

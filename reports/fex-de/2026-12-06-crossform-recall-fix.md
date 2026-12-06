# Cross-form recall fix — signature typing, caption spans, activation evidence

| Field | Value |
|---|---|
| Task | `FEX-DE-CROSSFORM-RECALL` fix (task `crossform-fix`) |
| Branch | `fex-de-crossform-recall` |
| Base | `main` `10ebb5d` (recall reconstruction default OFF) |
| Fix commit | `f0685e8` (`fix(recognition): gate signature typing and split merged caption spans`) |
| Default flip | this commit: the recall stage is now ON by default; `--dart-define=FEX_DE_RECALL_RECONSTRUCTION=0` disables it |
| Flag used in the OFF/ON evidence | `FEX_DE_RECALL_RECONSTRUCTION=0` vs `=1` (both still accepted) |
| Device | `emulator-5554`, AVD `T025_Pixel7_API35_KVM_20261115`, API 35 |
| Corpus | `fex-de-0.1-pilot-2026-12-03`, development split, 26 forms / 99 pages |
| OFF run | `reports/fex-de/corpus/run-20261206-crossform-fix-off` — PASS |
| ON run | `reports/fex-de/corpus/run-20261206-crossform-fix-on` — PASS |
| Structural/GT diff | `reports/fex-de/corpus/run-20261206-crossform-fix-diff.json` |
| Wohngeld E2E ON | `reports/t403/run-20261206-crossform-fix-wohngeld-on` |
| Prior finding | `reports/fex-de/2026-12-06-crossform-recall.md` |

The production default is now ON (this commit). An explicit
`--dart-define=FEX_DE_RECALL_RECONSTRUCTION=0` is the only disable path; an
absent define or any other value keeps the stage enabled. This branch is not
merged.

## 1. General fixes

1. **Signature/date type gate.** A reconstructed band whose local caption
   contains a generic signature noun (`Unterschrift`, `Unterschriften`,
   `unterschrieben`, `Namensangabe`) now types as `text`, never `date`, even
   when the same caption also contains `Datum`. Genuine date captions without a
   signature noun (`Datum`, `Ort, Datum`, `Wann?`, `Seit wann?`) stay `date`.
   The heuristic is broader than a pure signing line: any caption that carries
   both a signature noun and a date noun types `text`. No regression was
   observed on the 26-form harness; the only such bands are signing lines.
2. **Caption span split.** A single OCR caption line that merges two
   side-by-side printed captions is split at word gaps larger than
   `max(6 pt, 1.5 x line height)`; the span with the largest horizontal overlap
   with the writing band becomes the label. Multi-line caption blocks are
   unchanged. This removes the BAföG 7 p0 long-label merge.
3. **Wide, tall header band typing.** A reconstructed band under a short header
   caption (`role = header`) that spans at least 40 % of the page width and is
   more than 2.5 printed lines tall types `multiline`. This restores the
   `Förderungsnummer` box (GT `multiline`) without changing a narrow table row.
4. **OCR slash-join label repair.** Reconstructed labels repair the generic
   `Unterschrift/Namensangabe` slash loss (`UnterschriftUNamensangabe`,
   `UnterschriftU/Namensangabe`, `UnterschrifUNamensangabe`) and the
   feminine/masculine agent-noun join only when the recovered `V` plus the
   remainder equals the first noun's stem plus its ending
   (`VertreterinNertreters` -> `Vertreterin/Vertreters`). The repair is
   label-only; field, rectangle, id, order and type are untouched.

Tests: 2 new test blocks in `recall_reconstruction_test.dart` and 3 in
`recall_append_only_test.dart` (reviewer-counted totals 13 and 7). They cover
signature text vs genuine date,
multiline-surface fallback, wide/narrow header typing, merged-span selection,
the normal (unsplit) caption negative case and the slash repair with an
unrelated-compound negative case.

## 2. Cross-form harness OFF -> ON

| Metric | OFF | ON |
|---|---:|---:|
| Forms / pages | 26 / 99 | 26 / 99 |
| Suggestions | 1408 | 1427 |
| Additions (all labeled) | — | 19 |
| Append-only forms | — | 26 / 26 |
| Addition flags (long-label etc.) | — | **0** |
| GT true-new / duplicate / false additions | — | **3 / 0 / 0** |
| GT added-field type correct | — | **3 / 3** |
| GT added-field label correct | — | **3 / 3** |
| GT aggregate type accuracy (BaföG 1 + Bürgergeld uh1) | 0.8765 | **0.8809** |
| GT aggregate label accuracy | 0.6049 | **0.6190** |
| BAföG 1 type accuracy | 1.0000 | **1.0000** |
| BAföG 1 label accuracy | 0.5116 | **0.5435** (25 / 46) |
| BAföG 1 fully correct | 22 | **25** |

The 16 Bürgergeld forms are still byte-identical field-for-field (1022
suggestions, 0 additions, 0 id shifts).

GT coverage is 2 of 26 forms (BAföG 1 and Bürgergeld uh1) and 3 of 19
additions. One GT label ends with `*`; label correctness uses punctuation
normalization, so the strict exact-text count for the additions is 2 / 3.

### BAföG 1 additions (all GT type- and label-correct)

| Page | Type | Label |
|---|---|---|
| p0 | multiline | Förderungsnummer (falls vorhanden) |
| p5 | text | Datum, Unterschrift/Namensangabe durch die auszubildende Person |
| p5 | text | Datum, Unterschrift/Namensangabe der/des gesetzlichen Vertreterin/Vertreters (bei Minderjährigen) |

### BAföG 7 long-label fix

The p0 addition is now labelled with its own left column caption only:
`Datum, Unterschrift/Namensangabe durch die auszubildende Person` (6 words,
no `long-label` flag). The right column caption is no longer borrowed.

## 3. Wohngeld E2E with the flag ON

Source PDF SHA-256 `57f4f3f9...21463`, 8 pages, emulator evidence.

| Metric | Result | Target |
|---|---:|---:|
| Label coverage | 0.96765 | unchanged |
| Label accuracy (qualification scorer) | **0.88022 (316 / 359)** | >= 0.8802 |
| Checkbox recall / precision | 1.0 / 1.0 (202 / 202) | unchanged |
| ML Kit control CER | 0.013867 | unchanged |
| Export | verified, 8 pages, no AcroForm, values present | unchanged |
| v3 type-agnostic precision / recall / F1 | 0.9838 / **0.9407** / **0.9618** | R >= 0.90, F1 >= 0.94 |
| v3 field type accuracy | **0.78082 (285 / 365)** | >= 0.7760 |
| v3 label coverage | 0.96712 | — |

The driver still reports `RESULT:FAIL_LABEL_GATE` because its unchanged suite
threshold is 0.90; the pre-existing main run failed the same gate at 0.8617.
All metric floors named for this task pass. The full driver ran every stage:
`TEST_EXIT:0`, `MARKERS_COMPLETE`, export artifact verified, `PLACEMENT:PROVEN`,
`EXPORT_VALUES:PASS`, `STATIC_GATES:analyze=0:format=0`, privacy checks PASS.

## 4. Gates

| Gate | Result |
|---|---|
| `flutter analyze --no-pub` | PASS, no issues |
| `dart format --set-exit-if-changed .` | PASS, 448 files, 0 changed |
| Targeted recall/default tests after the default flip | 27 passed |
| Corpus driver contract tests | 8 passed |
| Driver evidence writers | both success `inputs.json` and failure `evidence.json` record the resolved `default-on`/`0`/`1` value |
| `flutter test` recognition (fix commit) | 699 passed |
| `flutter test` application | 227 passed |
| Corpus OFF / ON integration | PASS, 26 / 26 forms, 99 / 99 pages |
| Privacy checks | PASS both runs |

## 5. Activation recommendation

**Activate (`FEX_DE_RECALL_RECONSTRUCTION` default ON).** Every stated activation target
passes: the three BAföG 1 additions are type- and label-correct, aggregate type
and label accuracy are restored above the OFF values, the long-label flag is
gone, all 26 forms are append-only with zero false, duplicate, checkbox,
printed-text or unlabeled additions, and the Wohngeld field recall/F1, type,
label and coverage/checkbox/CER/export gates hold or improve.

Disable path: pass `--dart-define=FEX_DE_RECALL_RECONSTRUCTION=0` to the build,
or export `FEX_DE_RECALL_RECONSTRUCTION=0` to the corpus/T403 drivers. The
production flag fails open: only the exact trimmed value `0` disables it.
An absent define and every other spelling (`false`, `off`, empty) keep the
stage ON.

Caveat for the owner: the Wohngeld qualification driver keeps its pre-existing
strict 0.90 label gate, which no recent main or recall run has met. If that
suite exit code is treated as a hard release gate independent of the 88.02 %
floor, keep the flag OFF; otherwise the evidence supports activation.

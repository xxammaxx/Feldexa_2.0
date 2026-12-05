# FEX-DE-10H combined mask + textnorm T403 E2E — independent review

| Field | Value |
|---|---|
| Task | independent review of the combined mask + textnorm T403 E2E |
| Worktree | `worktrees/fex-de-mask-ocr-port` |
| Branch | `fex-de-mask-ocr-port` |
| Head | `e6b0c297c15a41019b2526ad0fce23fc5283d2c8` (merge of `origin/main` `2cbbd4a`) |
| Product commit | `b6bb79a56b66d4438f88072c2da67cc19b860ec4` (PR #494) |
| Run | `reports/t403/run-20261205-mask-textnorm` |
| Fixture | `Wohngeldantrag.pdf`, sha256 `57f4f3f98671a3c659f131cfd6d58abf5eb80a0a2c585ddd575761fe60c21463`, 525339 B, 8 pages |
| Device | `emulator-5554`, API 35, AVD `T025_Pixel7_API35_KVM_20261115` |
| Model | `deepseek/deepseek-v4-flash` only; ZAI not used |
| Date | 2026-12-05 |
| Scope | read-only review; no product, GT, threshold or scorer edit |

## 1. Verdict

**PARTIAL.** The run is real and its reported numbers reproduce byte-for-byte from the
run JSON, PDF and checkbox ground truth. The remaining problems are in comparison and
label ownership, not in the run itself:

1. **The headline mask delta is not a mask delta.** The textnorm-only run and the frozen
   baseline were scored with the legacy nearest-line metric. The combined run was scored
   with scorer v2 (caption-block fallback), which landed on the branch in the merge
   `e6b0c29`. Under the same scorer the mask gain is **+13 matches / +3.17 pp label
   accuracy** (v2) or **+4 matches / +0.43 pp** (legacy), not +53 matches / +16.24 pp.
2. **Five new type mismatches are duplicate labels, not a typing defect.** All five are
   84.625 pt wide table cells, typed `text`/`multiline`. Their labels (`divers`, `nein`)
   are option lines that are already owned by a tiny checkbox square in an adjacent row.
   The product proposal types are identical in both runs; only labels changed.
3. **The overall gate still FAILs on label accuracy** (0.825806 < 0.90). That is the same
   failure as before and not a new regression from this run.

Merge recommendation: **merge the PR #494 code after the report/PR body is corrected to
the same-scorer comparison and the five-case residual is recorded with a follow-up.** The
type gate passes (4.14 % < 5 %), so the type regression alone does not block. Do not call
it "no type regression"; if the owner requires zero type regression, fix label ownership
first.

## 2. Reproduction and provenance

Exact reproduction (from the worktree root):

```sh
RUN=/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/reports/t403/run-20261205-mask-textnorm
~/flutter/bin/dart run tools/metrics/wohngeld_qualification.dart \
  --run $RUN/wohngeld-run.json --pdf $RUN/Wohngeldantrag.pdf \
  --checkbox-gt $RUN/checkbox-gt.json --output /tmp/t403-A.json
```

The output is **byte-identical** to `$RUN/wohngeld-qualification.json`
(sha256 `df3b93d7797af9f353fbefb58fbf75684008d255e23fe008ab34d094ee190c4f`).
The scorer prints:

```text
T403 verdict=FAIL suggestions=361 labels=0.826 checkboxes=1.000 cer=0.014
```

That is the same line as `scoring.log`. The numbers are therefore derived from this run's
JSON/PDF/checkbox GT, not copied from an earlier report.

Run-integrity checks:

| Item | Value |
|---|---|
| `marker-sequence.txt` | `DEVICE_BOUND:serial=emulator-5554:api=35:avd=T025_Pixel7_API35_KVM_20261115`; `FIXTURE_VERIFIED` with the pinned sha; `TEST_EXIT:0`; `MARKERS_COMPLETE`; `SCORING_EXIT:1` |
| `integration-android-t403.log` | `T403_FIXTURE_VERIFIED:PAGES=8:SHA256_MATCH=1`, `T403_ANALYSIS_READY:PAGES=8:SUGGESTIONS=361:LABELED=310`, `T403_EXPORT_VERIFIED`, `T403_ARTIFACT_STORED:BYTES=830878:SHA256=06b76de4...`, `All tests passed!` |
| `wohngeld-run.json` | `generatedAtUtc 2026-12-05T08:57:22.516119Z`; `source.sourceSha256` = fixture sha; 8 pages; runner `android-integration-test` |
| Counts from run JSON | 361 suggestions; 310 labeled; 361 `ocrUsed`; types `checkbox 202, text 79, multiline 61, date 11, number 5, signature 3` |
| Checkbox GT | 202 squares; TP 202, FN 0, FP 0 |
| Export | 8 pages, 830878 B, sha256 `06b76de44016afdb23c7a2b93a054225b70df623705799d6371e5263887d88ad`; matches the run JSON and the log |

No file in the run directory is hand-edited: the qualification is exactly the scorer
output, and the run JSON's suggestion count and export hash match the test log. There are
no screenshots in the run directory; the visual evidence is the exported PDF, which was
rendered and inspected (section 5).

## 3. Baseline and the true mask delta

The scorer has two label metrics:

- **legacy** (`--legacy-label-match`): nearest-line/containment only;
- **v2** (default): legacy plus the caption-block fallback.

The scorer v2 commit `c1af98b` reached this branch only in the merge `e6b0c29`. The
textnorm-only run `run-20261205-textnorm3` (09:43 local, before that merge) and the frozen
T403 baseline were scored with **legacy**. The combined run (09:57 local, after the merge)
was scored with **v2**. Re-scoring all runs with both settings gives:

| Run | Scorer | Suggestions | Labeled | Matched | Mismatched | Accuracy | Types strong / mismatches |
|---|---|---:|---:|---:|---:|---:|---:|
| frozen baseline `run-20261204-label-words-r2` | legacy (official) | 337 | 289 | 185 | 104 | 0.640138 | 142 / 1 |
| frozen baseline, re-scored | v2 | 337 | 289 | 202 | 87 | 0.698962 | 142 / 1 |
| textnorm-only `run-20261205-textnorm3` | legacy (official) | 361 | 306 | 203 | 103 | 0.663399 | 142 / 1 |
| textnorm-only, re-scored | v2 | 361 | 306 | 243 | 63 | 0.794118 | 142 / 1 |
| combined mask+textnorm `run-20261205-mask-textnorm` | v2 (official) | 361 | 310 | 256 | 54 | 0.825806 | 145 / 6 |

Same-scorer deltas (combined minus textnorm-only):

| Scorer | Matched | Mismatched | Labeled | Accuracy | Coverage |
|---|---:|---:|---:|---:|---:|
| v2 (current default, apples-to-apples) | **+13** | **-9** | +4 | **+0.031689** | +0.011080 |
| legacy | +4 | 0 (net) | +4 | +0.004343 | +0.011080 |
| headline comparison (legacy baseline vs v2 combined) | +53 | -49 | +4 | +0.162408 | +0.011080 |

Under v2, on the 301 suggestions labeled in both runs, matched goes 239 -> 250 (+11) and
mismatched 62 -> 51. The remaining +2 matched and +2 mismatched come from label churn:
9 labels gained (6 matched, 3 mismatched) and 5 lost (4 matched, 1 mismatched).

Interpretation: the mask improves OCR label text enough that more labels match the PDF
text layer. Under the legacy nearest-line rule the gain is only +4 matches. Under v2 the
cleaner labels let the stricter caption-block comparison succeed 9 more times than on the
textnorm-only run. The +53 headline includes **+40 matches that scorer v2 adds to the
unchanged textnorm-only run**; it is a scorer-version change, not a mask effect.

The type metric is not affected by the scorer version: `_expectedType` is unchanged in
`c1af98b`. The strong count moves 142 -> 145 only because the mask labels 12 more
suggestions (and loses 9), net +3 strong label expectations. The mismatch count moves
1 -> 6 because five of the new labels are option words on wide table cells (section 4).

## 4. The five new checkbox type mismatches

| Id | Page | Rect (x, y, w × h) | Product type | Product label | Label owner already | Label source line |
|---|---|---:|---|---|---|---|
| `s_p1_0025` | 2 | 255.500, 180.750, 84.625 × 14.750 | text | `divers` | checkbox `s_p1_0021` (4.750 × 4.375 at 261.250, 172.750) | OCR line `divers` at y ≈ 171.10 |
| `s_p1_0036` | 2 | 255.500, 218.875, 84.625 × 15.125 | text | `divers` | checkbox `s_p1_0032` (4.750 × 4.750 at 261.250, 210.875) | OCR line `divers` at y ≈ 209.38 |
| `s_p1_0047` | 2 | 255.500, 257.375, 84.625 × 14.750 | text | `divers` | checkbox `s_p1_0044` (4.750 × 4.250 at 261.250, 249.500) | OCR line `divers` at y ≈ 247.31 |
| `s_p1_0039` | 2 | 462.875, 218.875, 84.625 × 37.750 | multiline | `nein` | checkbox `s_p1_0057` (8.625 × 8.250 at 511.875, 313.500) | OCR line `nein` at y ≈ 315.52 |
| `s_p1_0050` | 2 | 462.875, 257.375, 84.625 × 37.375 | multiline | `nein` | checkbox `s_p1_0057` (same square) | OCR line `nein` at y ≈ 315.52 |

The pre-existing sixth mismatch is `s_p0_0033` (`Ab wann?`, expected date, actual text);
it is present in the textnorm-only run too and is documented.

What the evidence shows:

- **They are not 84-pt option cells.** They are 84.625 pt wide **table cells**: the empty
  top band of each person row in the `Geschlecht` column, and the empty
  `Derzeit ausgeübte Tätigkeit` cell. The real gender options are 4.4-4.8 pt squares at
  x ≈ 261/294 in the row below each wide cell. The rendered page confirms this: the wide
  cell is blank; the option row with `weiblich`, `männlich`, `divers`, `k.A.` sits below
  it. The actual checkbox squares are typed `checkbox` (202 / 0 / 0).
- **The label did not override checkbox typing.** A field only becomes `checkbox` when the
  geometry detector says it is checkbox-kind. These boxes are not checkbox-kind, so the
  typing path correctly reaches the geometry rule and types the 84.6 × 14.75 box `text`,
  and the 84.6 × 37.75 box `multiline`. Product `proposedType` is identical in both runs:
  **0 type changes and 0 rect changes** across all 361 suggestions; only 51 labels and
  9 confidences changed.
- **The root cause is duplicate label ownership.** Each of the five labels is already the
  selected label of a checkbox square in the adjacent option row. The wide cell claims the
  same OCR line. The documented rule is that a label belongs to exactly one field, with an
  exception only for checkboxes that share one label on the same axis. A wide non-checkbox
  table cell is not in that group.
- **The scorer behaves as designed.** It derives the strong type expectation from the
  product label. `divers`/`nein` are in `_checkboxLabels`, so it expects `checkbox`; the
  product typed the wide cell `text`/`multiline`. This is a label-derived expectation, not
  independent field GT. The scorer is not wrong; the label is wrong.

**Is this a general typing bug?** No. The type classifier is correct for the geometry. It
is a **label-ownership bug** in `FieldTyping`, exposed by better OCR: the mask run recovers
the option words cleanly, and the ownership pass does not stop a checkbox option label from
also attaching to a nearby non-checkbox table cell.

### Recommended general fix (not applied in this review)

1. In `FieldTyping` label ownership, add a cross-kind guard: a label observation already
   owned by a checkbox-kind field must not be selected by a non-checkbox field. Keep the
   existing same-axis checkbox-group exception only between checkbox fields.
2. Hardening: a non-inline `below` label must stay inside the field's row band (or within a
   small gap). The `nein` cases are 20-59 pt below the wide cell, in a later question row.
3. Regression tests: pin the five ids on the pinned fixture; assert the wide cells keep no
   checkbox label and the checkbox squares keep their labels.
4. Optional scorer follow-up, as a new metric version only: a strong checkbox expectation
   should require checkbox-like geometry or a label line on the field's own row. Do not
   change the scorer silently; the v2/v1 break in section 3 shows why version labelling
   matters.

### Acceptable residual?

The five cases are a **metric regression** (1/142 = 0.70 % -> 6/145 = 4.14 %) but still
below the 5 % gate. They are acceptable as a documented residual for this merge **only if**
the report does not claim "no type regression" and a follow-up task fixes label ownership.
If the owner's acceptance bar is zero type regression, the ownership guard is required
before merge.

## 5. Export, checkbox, CER, and manipulation checks

| Check | Result |
|---|---|
| Export | 8 pages, 830878 B, sha256 `06b76de4...`; `allChecksPassed` true; no `/AcroForm`; rendered page 1 shows `X` in the `ja` box and the `nein` box empty; `pdftotext` shows `Müller`, `24.12.2025`, `1234,56` at the filled legs |
| Checkbox | GT 202; TP 202; FN 0; FP 0; recall 1.0; precision 1.0; unchanged from baseline and textnorm-only |
| CER | 70 lines; 1 substitution, 16 deletions, 19 insertions; CER 0.013867; identical to the textnorm-only run and the frozen baseline |
| Thresholds | unchanged: 8 pages, 60 suggestions, 0.80 coverage, 0.90 label accuracy, 0.95 checkbox recall/precision, 0.05 type mismatch, 0.12 CER |
| Verdict | FAIL, `label accuracy 0.826 below 0.9`; scoring log and qualification Markdown agree |
| Scorer output | byte-identical to the committed qualification; no manual edit |
| Metric manipulation | none found in the combined run. The only problem is the **comparison**: legacy baselines were compared with a v2 result |

The exported PDF is the only visual artifact in the run directory; no screenshot set exists
for this run. The rendered export page was inspected directly and the fill/checkbox overlay
is correct. Provenance is carried by the marker sequence, the pinned fixture hash, the run
JSON `generatedAtUtc`/`sourceSha256`, and the export hash.

## 6. Merge recommendation for PR #494

PR #494 is the mask port only (`b6bb79a` plus the corrected report/contract docs); it is
`OPEN`, `MERGEABLE`, and its file list contains no threshold, GT, vocabulary or detector
change.

- **Code:** PASS. The product typing and detection are unchanged in the E2E (0 type
  changes, 0 rect changes). The mask changes OCR input only. The earlier FEX-DE-10H code
  review stands.
- **E2E evidence:** PASS for execution and reproducibility; FAIL for the overall benchmark
  gate on label accuracy, which is pre-existing and outside this PR's claim.
- **Report/comparison:** required correction before the PR body is used as acceptance
  evidence. State the same-scorer deltas (+13 / +3.17 pp under v2; +4 / +0.43 pp under
  legacy) and do not compare the legacy textnorm baseline with the v2 combined result.
- **Type regression:** does **not block** the PR gate because 4.14 % < 5 %, but it is a
  real metric regression. Record the five ids, open the label-ownership follow-up, and do
  not claim "no type regression".

Recommended merge order:

1. correct the PR #494 body / run report to the apples-to-apples numbers and mark the
   scorer-version break;
2. record the five-case residual and the follow-up for cross-kind label ownership;
3. merge `b6bb79a` plus the docs corrections.

If the owner requires zero type regression, hold the merge until the ownership guard is
implemented and re-run the E2E; that guard is a separate change and should not be improvised
inside this port.

## 7. Assumptions and limits

- Read-only review. No product, GT, threshold, scorer or fixture file was changed. The only
  writes are this review report and its JSON, plus a temporary instrumented scorer copy in
  `/tmp` used to print per-id match/type rows.
- No physical device was used; the run is emulator-only as required.
- The type metric is label-derived, not an independent field GT. The five mismatches are
  therefore a label-quality signal as much as a type signal.
- No full screenshot set exists for this run; the exported PDF was rendered and inspected
  for the checkbox and filled values.
- The frozen T403 baseline and the corpus GT are different editions; the corpus row
  (`35a760...`) is not mixed into these numbers.

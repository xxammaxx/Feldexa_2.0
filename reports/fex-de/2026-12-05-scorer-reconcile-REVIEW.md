# FEX-DE-09D scorer reconciliation — independent review

| Field | Value |
|---|---|
| Task | independent review of FEX-DE-09D scorer reconciliation |
| Worktree | `worktrees/fex-de-scorer-reconcile` |
| Head | `e88c3bcda49ba510f2b99d545b7264c48756af95` (docs) on code `c1af98bbd30d8b6a3854a45384de0cc3166299dc` |
| Base | `1baae77` |
| Initial review | `346d428` (review of `5ad8c4a`) |
| Scope | read-only review; no product, GT or threshold edit; review files updated and committed after the fixes |
| Model | `deepseek/deepseek-v4-flash` only; ZAI not used |
| Date | 2026-12-05 |

## 1. Verdict

**ACCEPT AS SCORER v2.** The caption-block fallback is a legitimate scorer
label-association bug fix (case **a**), not a new reference source (case **b**) and
not invalid for acceptance (case **c**). It reads no GT, selects the caption block
from geometry and the PDF text layer only, and compares exactly after normalization.
The +39 is a metric correction, not a product improvement.

The two conditions from the initial review are now satisfied:

1. `c1af98b` applies `_isGroupHeading` and `_isNonOptionValueLine` to the checkbox
   same-row-right and left branches and re-checks both filters in the inline and
   left stacks. The two new tests are RED on `5ad8c4a` (both failed with a false
   accept) and GREEN on `c1af98b` (7/7 association tests pass).
2. `e88c3bc` corrects the residual 66 split to **56 product / 8 reference_gt /
   2 detector / 0 scorer**. `s_p5_0010` is product; `s_p2_0033` and `s_p5_0027`
   are detector.

The gate verdict is unchanged: **FAIL**. The owner-facing metric is specified in
section 9.

## 2. Exact reproduction

Commands (from the worktree root):

```sh
RUN=/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/reports/t403/run-20261204-combined-typefix2
~/flutter/bin/dart run tools/metrics/wohngeld_qualification.dart \
  --run $RUN/wohngeld-run.json --pdf $RUN/Wohngeldantrag.pdf \
  --checkbox-gt $RUN/checkbox-gt.json --output /tmp/new.json
~/flutter/bin/dart run tools/metrics/wohngeld_qualification.dart \
  --run $RUN/wohngeld-run.json --pdf $RUN/Wohngeldantrag.pdf \
  --checkbox-gt $RUN/checkbox-gt.json --output /tmp/old.json --legacy-label-match
```

| Metric | Legacy (`--legacy-label-match`) | New (default) |
|---|---:|---:|
| suggestions | 361 | 361 |
| labeled | 306 | 306 |
| label coverage | 0.8476454293628809 | 0.8476454293628809 |
| matched | 201 | **240** |
| mismatched | 105 | **66** |
| noSource | 0 | 0 |
| label accuracy | 0.6568627450980392 | **0.7843137254901961** |
| verdict | FAIL | FAIL |

Byte checks:

- legacy output is byte-identical to the committed
  `reports/fex-de/2026-12-05-t403-scorer-label-reconcile-old.json`;
- legacy output is byte-identical to the official
  `$RUN/wohngeld-qualification.json`;
- new output is byte-identical to the committed
  `reports/fex-de/2026-12-05-t403-scorer-label-reconcile-new.json`;
- only `labels` and the derived extended label breakdown change. Thresholds,
  types, checkboxes, OCR control, export and the non-label failure strings are
  identical. The only failure string that changes is
  `label accuracy 0.657 below 0.9` -> `label accuracy 0.784 below 0.9`.

Per-page new matched / mismatched: 29/8, 40/27, 40/6, 53/15, 44/0, 16/6, 14/2,
4/2. This matches the report table exactly.

## 2a. Post-fix verification (`c1af98b`, `e88c3bc`)

The fixes were verified independently on the current head:

| Check | Result |
|---|---|
| Official v2 | **240 / 306 = 0.784314**, coverage 306/361 = 0.847645, verdict FAIL |
| Strict v2 | **238 / 306 = 0.777778** (2 matched detector false positives removed from the numerator only) |
| Legacy | **201 / 306 = 0.656863**, byte-identical to the committed old report and the official run JSON |
| New report | byte-identical to the committed new report; the 39-match set is unchanged by the filters |
| Residual 66 | **56 product / 8 reference_gt / 2 detector / 0 scorer** |
| `s_p5_0010` | product (partial caption; stays mismatched) |
| `s_p2_0033`, `s_p5_0027` | detector (spurious candidates; stay mismatched) |
| RED on `5ad8c4a` | 2 new tests failed (wide heading and `21` false-accepted: matched 1, mismatched 0) |
| GREEN on `c1af98b` | 7/7 `test_wohngeld_label_association` tests pass |
| Analysis | `dart analyze tools/metrics/wohngeld_qualification.dart` -> no issues |

The code diff applies the same filters to checkbox-right, checkbox-left, and the
inline/left stacks. `_isNonOptionValueLine` excludes numeric-only lines and
`m 2`/`m2`/`euro`/`cent`, while keeping `ja`, `nein` and `k.A.` as valid option
words. The report's split and strict metric are corrected in `e88c3bc`.

## 3. The +39

The new scorer adds exactly 39 matches. The 39 are exactly the two report lists:

- 29 inventory `scorer_nearest_line` records;
- 10 inventory `reference_gt` records.

Set check: the 29 + 10 IDs equal the 39 IDs that the instrumented scorer prints as
`CAPTION_MATCH`, with no extra and no missing ID. The 29 are exactly the inventory's
`defect_owner = scorer` set; the 10 are the recovered subset of the inventory's 18
`defect_owner = reference_gt` records. The other 8 reference_gt records remain
mismatched and are the 8 GT records in the report's section 5.

The report's field tables (page, product type, product label, printed caption) were
checked against the run JSON and the instrumented scorer output for all 40 rows
(30 + 10): every page, type, product label and new caption matches. The only
intentional exception is `s_p5_0010`, which is not a `CAPTION_MATCH`.

## 4. Is the fallback independent?

**No GT is read.** `_matchLabel` takes only the suggestion, the product label and
the text layer. The checkbox ground truth is used only in the separate checkbox
metrics. The 388-field reference is not read by the scorer at all.

**The product label is not used to select its own evidence.** `_captionBlock`
selects from the field box, page index, proposed type and PDF text lines. The
product label is compared after the block is chosen; it does not steer the choice.
The block comparison is exact after `_normalizeCaption` (case folding, umlaut
folding, soft-hyphen removal, private-use glyph and bullet removal, whitespace
collapse). The legacy substring/containment rule is not used by the fallback; the
fallback is stricter.

**Every recovered label is OCR-derived.** All 306 labeled suggestions have
`evidence.ocrUsed = true`, including all 39 recovered records. The PDF text layer is
an independent extraction (`pdftotext -bbox-layout`) from the same pinned fixture.

**Wide headings and value tokens are excluded after `c1af98b`.** The text
inline/above/left branches and both checkbox branches apply `_isGroupHeading`
(a line wider than `0.4 * pageWidth`). The checkbox branches apply
`_isNonOptionValueLine`, which excludes numeric-only lines and `m 2`/`m2`/`euro`/
`cent`, while keeping `ja`, `nein` and `k.A.` as valid option words. The inline
and left stacks re-check both filters; the above stack already did.

Synthetic counterexamples (real scorer, one-page Helvetica PDF, helper
`test_wohngeld_extended_metrics`):

| Case | Legacy | `5ad8c4a` | `c1af98b` |
|---|---|---|---|
| checkbox at (100,300,9,9); left `weiblich` at x=60; right 82-char wide heading at x=120; product label = heading | mismatched | **matched (false accept)** | mismatched |
| same, right line `21`; product label = `21` | mismatched | **matched (false accept)** | mismatched |

The two cases are now regression tests. They are RED on `5ad8c4a`
(`(1, 0, 0) != (0, 1, 0)`) and GREEN on `c1af98b` (7/7 association tests pass).
This does not change the 39 recovered records (none is a checkbox whose label is a
wide heading or a numeric/unit token), but it closes the latent false-accept path
on other layouts.

**Answer to the (a)/(b)/(c) question:** **(a) legitimate scorer label-association
bug fix.** The reference source is unchanged (same PDF, same text layer, same
fixture hash); what changes is the association rule, which is a new metric version
and must be labeled as scorer v2. It is not a new reference source that needs a
separate frozen artifact, and it is not invalid for acceptance, subject to the
checkbox-right condition above.

## 5. `s_p5_0010` refutation

| Item | Value |
|---|---|
| Product label | `(Falls Sie in Untermiete wohnen, geben Sie bitte nur die Quadratmeter der Räume an, die Sie gemietet haben.)` |
| Old nearest line | `m 2` |
| Selected caption block | `Gesamtfläche des Wohnraums` |
| New result | mismatched (not in the 39) |
| Reference | `p06-numb-001`, label `Gesamtfläche des Wohnraums`, IoU 0.609217 |
| Inventory owner | product, cause `multiline_caption_join` |

The product label is a printed wide instruction line to the left of the field. The
field's primary printed caption is the stacked line above it,
`Gesamtfläche des Wohnraums`. The instruction line is wider than `0.4 * pageWidth`
and is excluded as a group heading; the primary caption is selected. The product
emitted only the secondary instruction line. The inventory's corrected GT copied
that product label, which is the defect. The refutation is correct: this is a
product partial-label defect, not a scorer artifact.

## 6. The 66 residual split — initial report error, corrected in `e88c3bc`

The initial report's section 5 table said:

| Reported owner | Count |
|---|---:|
| product / OCR | 56 |
| reference GT | 8 |
| detector / spurious | 1 |
| scorer / nearest line (`s_p5_0010`) | 1 |
| total | 66 |

The inventory's adjusted records give:

| Actual owner | Count | IDs |
|---|---:|---|
| product | **56** | 56 IDs including `s_p5_0010` |
| reference_gt | **8** | `s_p1_0020`, `s_p1_0040`, `s_p1_0042`, `s_p1_0046`, `s_p1_0048`, `s_p1_0051`, `s_p1_0073`, `s_p6_0019` |
| detector | **2** | `s_p2_0033`, `s_p5_0027` |
| scorer | **0** | — |
| total | 66 | |

The 66 total and the 8 GT IDs are correct. The initial ownership table was not:
it moved `s_p5_0010` (inventory owner product) into the scorer bucket and
`s_p2_0033` (inventory owner detector) into the product bucket. `e88c3bc` corrects
this to 56 / 8 / 2 / 0. The exact set difference confirms the original swap:

- reported product set minus inventory product set = `{s_p2_0033}`;
- inventory product set minus reported product set = `{s_p5_0010}`.

This mattered for the owner-facing diagnosis: the initial report pointed one
product defect at the scorer and hid one detector false positive in the product
bucket. The product count 56 was numerically unchanged, but the IDs were not.

The initial product-cause breakdown (21 OCR / 11 multiline / 8 cross-field /
6 checkbox / 6 table header / 4 group heading) likewise differed from the
inventory's remaining product causes (21 / 12 / 8 / 6 / 6 / 3) because
`s_p2_0033` is a detector false positive, not a product group-heading error.
`e88c3bc` aligns the report with the inventory split.

## 7. Generalization

The constants introduced are form-derived: `0.4 * pageWidth` for a group heading;
140 pt for the above-caption search; 12 pt above-stack gap; 8 pt left-stack gap;
6 pt inline-stack gap; 4/2 pt alignment tolerances; and a small value-token set
including `ja`, `nein`, `m 2`, `m2`, `euro`, `cent`, `k.A.`, `21`. Exact block
equality is the main guard, but the geometry and token rules can cause both false
negatives and (in the checkbox-right branch) false accepts.

Reviewer-side cross-form checks (not committed; label metrics only; checkbox GT
empty or absent because checkbox metrics do not feed label accuracy):

| Form | Pages | Suggestions | Labeled | Legacy matched/mismatched | New matched/mismatched | Accuracy old -> new |
|---|---:|---:|---:|---|---|---|
| Wohngeld Bayern Mietzuschuss (same family, different edition) | 8 | 333 | 281 | 173 / 108 | **190 / 91** | 0.615658 -> 0.676157 (+6.05 pp) |
| Justiz Beratungshilfe (different family) | 10 | 103 | 89 | 20 / 65 (4 noSource) | **31 / 54 (4 noSource)** | 0.224719 -> 0.348315 (+12.36 pp) |

The 17 Bayern matches and 11 Justiz matches were inspected: they are the same
short option/caption classes (`männlich`, `ja`, `Verwendungszweck:`,
`Raten laufen bis:`, `allein /`, full stacked captions), and their selected text
lines are local to the field box (same row, above within 48 pt, or stacked). No
cross-field or distant-heading accept was observed. The Justiz run required a
patched run JSON because the scorer hardcodes `_expectedPageCount = 8` and that
form has 10 pages; the label metrics still compute, but the page-count failure
means the scorer is not yet a general cross-form gate.

This is evidence that the association rule generalizes beyond the 8-page T403
fixture, but it is not proof: the Wohngeld Bayern form is the same family, the
Justiz form has no independent field GT in this workspace, and the checkbox-right
gap remains.

## 8. Findings

| ID | Severity | Finding | Status |
|---|---|---|---|
| F1 | high | Residual 66 split was wrong: 56 product / 8 GT / 2 detector / 0 scorer; the report had 56 / 8 / 1 / 1. `s_p5_0010` is product, `s_p2_0033` is detector. | **Resolved** in `e88c3bc`. |
| F2 | high | Checkbox same-row-right branch applied neither `_isGroupHeading` nor a non-option value filter. Synthetic wide-heading and `21` cases passed only with the fallback; the initial test covered only a text field. | **Resolved** in `c1af98b`; RED/GREEN tests added. |
| F3 | medium | The official 240/306 includes 2 known detector false positives (`s_p4_0016`, `s_p7_0004`) that the scorer counts as matched. Strict label accuracy is 238/306 = 0.777778. The initial report did not disclose this. | **Documented** in `e88c3bc`; keep the strict number alongside the official one. |
| F4 | medium | "10 GT-defect records" is inventory-GT terminology. Against the 388 reference v2, several reference labels equal the product after normalization (`s_p0_0009`, `s_p1_0015`, `s_p1_0031`, `s_p2_0018`, `s_p2_0027`); `s_p1_0053` was fixed by reference v2. The recovered count is still 10. | **Qualified** in the updated report; no metric change. |
| F5 | medium | Generalization constants are form-derived. Cross-form results are positive but limited; the scorer hardcodes 8 pages. | **Residual note**, not blocking for the pinned fixture; cross-form gate still needs a page-count parameter and more external GT. |
| F6 | low | `_buildInlineStack` and `_buildLeftStack` did not re-check value/heading filters on stacked additions. | **Resolved** in `c1af98b`. |
| F7 | info | Per-page/type tables, +39 composition, byte-identical legacy claim and `s_p5_0010` refutation are correct. `s_p4_0027`'s 388 reference label is truncated; the product matches the full printed caption. | No action. |

## 9. Owner-facing metric

The final owner-facing metric is the **scorer v2 label accuracy**, explicitly
labeled as a metric correction, not as a product improvement:

- **v2 official:** 240 / 306 = **0.784314** (78.4314%), coverage 306 / 361 =
  0.847645 (84.7645%), verdict **FAIL** against the unchanged 90% threshold.
- **v2 strict:** 238 / 306 = **0.777778** (77.7778%) after removing the 2 matched
  detector false positives (`s_p4_0016`, `s_p7_0004`) from the numerator only;
  the denominator stays 306, following the inventory review's convention. If both
  are also removed from the denominator, 238 / 304 = 0.782895 (78.2895%). The
  conservative 90% gap is 12.22 pp.
- **Legacy series:** 201 / 306 = 0.656863 (65.6863%), reproducible with
  `--legacy-label-match`. Do not mix the two series without naming the version.
- **Correction size:** +39 matched / +0.127451 (12.7451 pp), all from the 29 scorer
  records and 10 inventory-GT records. No product or OCR label changed.
- **Residual work:** 56 product, 8 reference_gt, 2 detector, 0 scorer. The next
  product work should target the 56 product records; the 8 GT records need GT fixes;
  the 2 detector records are spurious candidates.

The checkbox-right fix is verified, so no diagnostic downgrade is needed. Report
**240 / 306 = 0.784314** as the official v2 number and **238 / 306 = 0.777778** as
the conservative strict bound; the gate remains **FAIL** against 0.90. Do not gate
on 240/306 alone without the strict disclosure.

## 10. Test and analysis evidence

- `DART=$HOME/flutter/bin/dart python3 -m unittest tools.metrics.test_wohngeld_label_association -v` -> 7 tests OK on `c1af98b`.
- RED on `5ad8c4a`: the two new checkbox-right tests fail with
  `(1, 0, 0) != (0, 1, 0)` (the pre-fix branch false-accepts the 82-char heading
  and `21`). Command: `WOHNGELD_SCORER=/tmp/scorer_5ad8c4a.dart ... -k checkbox_right`.
- `DART=$HOME/flutter/bin/dart python3 -m unittest tools.metrics.test_wohngeld_extended_metrics tools.metrics.test_wohngeld_expected_type -v` -> 7 tests OK.
- `~/flutter/bin/dart analyze tools/metrics/wohngeld_qualification.dart` -> no issues.
- The test file now covers a text caption above, a checkbox same-row option, a
  wrong label, a wide heading to the left of a text field, a checkbox with a
  same-row-right wide heading, a checkbox with a same-row-right numeric token, and
  the legacy flag.

Review artifacts: this file and `2026-12-05-scorer-reconcile-REVIEW.json`.

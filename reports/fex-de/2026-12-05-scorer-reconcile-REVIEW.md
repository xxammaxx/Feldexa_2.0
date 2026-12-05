# FEX-DE-09D scorer reconciliation — independent review

| Field | Value |
|---|---|
| Task | independent review of FEX-DE-09D scorer reconciliation |
| Worktree | `worktrees/fex-de-scorer-reconcile` |
| Head | `5ad8c4a28844e602c207297943aa7c84cd18288a` (`fix(metrics): associate T403 labels by caption block`) |
| Base | `1baae77` |
| Scope | read-only; no product, GT, threshold or report edit |
| Model | `deepseek/deepseek-v4-flash` only; ZAI not used |
| Date | 2026-12-05 |

## 1. Verdict

**ACCEPT AS SCORER v2 (conditional).** The caption-block fallback is a legitimate
scorer label-association bug fix (case **a**), not a new reference source (case **b**)
and not invalid for acceptance (case **c**). It reads no GT, selects the caption block
from geometry and the PDF text layer only, and compares exactly after normalization.
The +39 is a metric correction, not a product improvement.

Two conditions are required before the v2 number is used as the sole owner-facing
acceptance metric on forms other than the pinned T403 fixture:

1. The checkbox branch must apply the same wide-heading and non-option value-token
   exclusions as the text branches. Today the same-row-right branch does not, and a
   synthetic case shows it can accept a wide group heading or `21` as a checkbox
   label after a legacy mismatch. This path is not exercised by the 39 recovered
   records, but it is a latent false-accept path.
2. The residual 66 split in the report must be corrected. The inventory gives
   **56 product / 8 reference_gt / 2 detector / 0 scorer**, not 56 / 8 / 1 / 1.
   `s_p5_0010` is a product record and `s_p2_0033` is a detector record; the report
   swaps both to keep the pre-fix "scorer 1" bucket.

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

**Wide headings and value tokens are only partly excluded.** They are excluded in
the text inline/above/left branches and in the checkbox-left branch. They are
**not** excluded in the checkbox same-row-right branch:

- `_isGroupHeading` (line wider than `0.4 * pageWidth`) and `_isValueLine` are
  applied to inline, above and left candidates;
- checkbox-left applies `_isGroupHeading` but not `_isValueLine`;
- checkbox-right applies neither.

Synthetic counterexamples (real scorer, one-page Helvetica PDF, helper
`test_wohngeld_extended_metrics`):

| Case | Legacy | New |
|---|---|---|
| checkbox at (100,300,9,9); left `weiblich` at x=60; right 82-char wide heading at x=120; product label = heading | mismatched | **matched** |
| same, right line `21`; product label = `21` | mismatched | **matched** |

So the report's statement "wide group headings and value tokens are not captions"
is true for the text branches but not for the checkbox-right branch. This does not
affect the 39 recovered records (none is a checkbox whose label is a wide heading
or a numeric/unit token), but it is a latent false-accept path on other layouts.

`_buildInlineStack` and `_buildLeftStack` also do not re-check
`_isValueLine`/`_isGroupHeading` for subsequent stacked lines, while
`_buildStackUp` does. Exact full-block equality limits the impact, but the
inconsistency should be removed.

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

## 6. The 66 residual split — report error

The report's section 5 table says:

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

The 66 total and the 8 GT IDs are correct. The ownership table is not: the report
moves `s_p5_0010` (inventory owner product) into the scorer bucket and
`s_p2_0033` (inventory owner detector) into the product bucket. The exact set
difference confirms the swap:

- reported product set minus inventory product set = `{s_p2_0033}`;
- inventory product set minus reported product set = `{s_p5_0010}`.

This matters for the owner-facing diagnosis: the report points one product defect
at the scorer and hides one detector false positive in the product bucket. The
product count 56 is numerically unchanged, but the IDs are not.

The report's product-cause breakdown (21 OCR / 11 multiline / 8 cross-field /
6 checkbox / 6 table header / 4 group heading) likewise differs from the
inventory's remaining product causes (21 / 12 / 8 / 6 / 6 / 3) because
`s_p2_0033` is a detector false positive, not a product group-heading error.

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

| ID | Severity | Finding |
|---|---|---|
| F1 | high | Residual 66 split is wrong: actual 56 product / 8 GT / 2 detector / 0 scorer; reported 56 / 8 / 1 / 1. `s_p5_0010` is product, `s_p2_0033` is detector. |
| F2 | high | Checkbox same-row-right branch applies neither `_isGroupHeading` nor `_isValueLine`. Synthetic wide-heading and `21` cases pass only with the fallback. The added test covers a text field, not a checkbox-right heading. |
| F3 | medium | The official 240/306 includes 2 known detector false positives (`s_p4_0016`, `s_p7_0004`) that the scorer counts as matched. Strict label accuracy is 238/306 = 0.777778. The report does not disclose this. |
| F4 | medium | "10 GT-defect records" is inventory-GT terminology. Against the 388 reference v2, several reference labels equal the product after normalization (`s_p0_0009`, `s_p1_0015`, `s_p1_0031`, `s_p2_0018`, `s_p2_0027`), and `s_p1_0053` was fixed by reference v2. The recovered count is still 10; the wording should be qualified. |
| F5 | medium | Generalization constants are form-derived. Cross-form results are positive but limited; the scorer hardcodes 8 pages, and the checkbox-right gap is a latent false accept. |
| F6 | low | `_buildInlineStack` and `_buildLeftStack` do not re-check value/heading filters on stacked additions; `_buildStackUp` does. |
| F7 | info | The per-page/type tables, +39 composition, byte-identical legacy claim and `s_p5_0010` refutation are correct. `s_p4_0027`'s 388 reference label is truncated; the product matches the full printed caption. |

## 9. Owner-facing metric

The owner-facing metric must be the **scorer v2 label accuracy**, explicitly labeled
as a metric correction, not as a product improvement:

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

If the owner requires one risk-free acceptance number before the checkbox-right fix,
use **ACCEPT AS DIAGNOSTIC** and report 238/306 = 77.78% as the conservative
bound; do not gate on 240/306.

## 10. Test and analysis evidence

- `DART=$HOME/flutter/bin/dart python3 -m unittest tools.metrics.test_wohngeld_label_association -v` -> 5 tests OK.
- `DART=$HOME/flutter/bin/dart python3 -m unittest tools.metrics.test_wohngeld_extended_metrics tools.metrics.test_wohngeld_expected_type -v` -> 7 tests OK.
- `~/flutter/bin/dart analyze tools/metrics/wohngeld_qualification.dart` -> no issues.
- The added test file covers a text caption above, a checkbox same-row option,
  a wrong label, a wide heading to the left of a text field, and the legacy flag.
  It does not cover a checkbox with a wide heading or a value token to its right.

Review artifacts: this file and `2026-12-05-scorer-reconcile-REVIEW.json`.

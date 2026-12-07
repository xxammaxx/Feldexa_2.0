# Cross-form Python optimization harness

| Field | Value |
|---|---|
| Task | `xform-optimizer` |
| Role | worker |
| Base | `main` `3f87ecd67dd6d903f6a7cff9be6d78e77593a97f` |
| Workspace | `run-tscn02hu/worktrees/fex-de-xform-opt` |
| Scope | evidence only: harness, baseline, validation; no product code, scorer, GT or threshold change |
| GT artifact | `reports/fex-de/crossform-gt-2026-12-07` (38 forms, 5,349 fields) |
| Baseline ID | `main-3f87ecd-retained-crossform-evidence` |
| Baseline fingerprint | `6bbe8afacc68103a7e2104214a9734e8923d37fa8c10b2469db986b1b734d67f` |
| Validation | `PASS`: 0 mismatches over 1784 integer values |

## 1. Result

A deterministic evaluator now scores a production predictions set against the
frozen 38-form GT artifact. It computes every official field metric per form
and family, exact weighted aggregates, unweighted macro averages over forms and
families, worst family and worst form for every metric, fully-correct end-to-end
fields, label coverage, and explicit field, label and type gaps. A frozen
baseline and a comparison CLI are committed. The evaluator reproduces the
existing official `field_metrics` output exactly: **0 semantic mismatches**
over 38 per-form files, 38 summary forms, 5 families and the all-form block.

The harness never reads GT while predictions are produced. It receives a
finished predictions directory, loads GT afterwards, and applies only the
official matcher and normalizer. No GT label, text layer or GT geometry is used
as recognition input.

## 2. Artifacts and commands

Package: `tools/research/recognition_optimizer/recognition_optimizer/crossform/`.

```bash
cd tools/research/recognition_optimizer

# Score a predictions set.
.venv/bin/python -m recognition_optimizer.crossform.cli evaluate \
  --gt-root <crossform-gt-2026-12-07> \
  --predictions <run-dir-or-forms-dir> [--predictions <second-run>] \
  --out-json /tmp/evaluation.json --out-md /tmp/evaluation.md

# Freeze the current baseline.
.venv/bin/python -m recognition_optimizer.crossform.cli freeze \
  --gt-root <crossform-gt-2026-12-07> \
  --predictions <development-run> --predictions <validation-run> \
  --baseline-id <id> --base-commit <sha> \
  --out-json reports/fex-de/crossform-optimizer/baseline.json

# Compare a candidate against the frozen baseline.
.venv/bin/python -m recognition_optimizer.crossform.cli compare \
  --baseline reports/fex-de/crossform-optimizer/baseline.json \
  --gt-root <crossform-gt-2026-12-07> \
  --predictions <candidate-run> \
  --out-json /tmp/comparison.json --out-md /tmp/comparison.md

# Validate the evaluator against official metrics output.
.venv/bin/python -m recognition_optimizer.crossform.cli validate \
  --gt-root <crossform-gt-2026-12-07> \
  --predictions <development-run> --predictions <validation-run> \
  --reference-metrics <gt>/metrics \
  --reference-summary <gt>/metrics-summary.json \
  --out-json reports/fex-de/crossform-optimizer/validation.json
```

A predictions argument may be a run directory with `forms/<id>.json`, a
directory of `<id>.json` records, or an index JSON whose `sources` entries point
at such directories. The evaluator rejects missing GT forms, duplicate form
records, wrong source SHA-256 and wrong form ids. Extra prediction forms without
GT are recorded but never scored.

Exit codes: `0` success, `1` regression or validation mismatch, `2` invalid
input.

## 3. Frozen baseline

The baseline is `reports/fex-de/crossform-optimizer/baseline.json`. At freeze
time no complete `3f87ecd` prediction run existed, so the baseline uses the two
retained, content-addressed evidence sets:

| Source | Forms | Head | Evidence class |
|---|---:|---|---|
| `run-20261206-crossform-fix-on` | 26 development | `f0685e86243eff8064139372026555756ff75010` | EMULATOR |
| `run-20261207-crossform-gt-validation` | 13 validation (12 with GT) | `3a8b4a08ada8102b3bf31be19bba4f3d1748f00d` | EMULATOR |

`justiz-insolvenzantrag` has no field GT and is recorded as an extra form.
The development run's equivalence to `3a8b4a0` is documented in the GT
artifact's `metrics-summary.json`; the fresh `3f87ecd` run can be compared as a
candidate when it is complete.

## 4. Baseline metrics

Official semantics: IoU >= 0.5 on the same page, greedy matching by IoU, official
label normalizer. `P`/`R` are type-agnostic detection precision and recall;
`Same P`/`Same R` require the same field type. Fully correct requires a matched
field, the same type and, when the GT field requires a label, a
normalized-correct label.

| Family | Fields | Pred. | Matched | P | R | Same P | Same R | Label acc. | Label cov. | E2E recall | Type acc. | Fully correct |
|---|---:|---:|---:|---|---|---|---|---|---|---|---|---|
| bafoeg | 822 | 405 | 251 | 251/405 = 0.6198 | 251/822 = 0.3054 | 249/405 = 0.6148 | 249/822 = 0.3029 | 160/251 = 0.6374 | 247/251 = 0.9841 | 160/822 = 0.1946 | 249/251 = 0.9920 | 160/822 = 0.1946 |
| buergergeld | 1230 | 1022 | 820 | 820/1022 = 0.8023 | 820/1230 = 0.6667 | 714/1022 = 0.6986 | 714/1230 = 0.5805 | 601/809 = 0.7429 | 753/820 = 0.9183 | 601/1230 = 0.4886 | 714/820 = 0.8707 | 518/1230 = 0.4211 |
| justiz | 837 | 723 | 526 | 526/723 = 0.7275 | 526/837 = 0.6284 | 442/723 = 0.6113 | 442/837 = 0.5281 | 248/509 = 0.4872 | 482/526 = 0.9163 | 248/837 = 0.2963 | 442/526 = 0.8403 | 205/837 = 0.2449 |
| rente | 1031 | 582 | 536 | 536/582 = 0.9210 | 536/1031 = 0.5199 | 492/582 = 0.8454 | 492/1031 = 0.4772 | 132/536 = 0.2463 | 535/536 = 0.9981 | 132/1031 = 0.1280 | 492/536 = 0.9179 | 101/1031 = 0.0980 |
| wohngeld | 1429 | 1349 | 1020 | 1020/1349 = 0.7561 | 1020/1429 = 0.7138 | 902/1349 = 0.6686 | 902/1429 = 0.6312 | 656/975 = 0.6728 | 914/1020 = 0.8961 | 656/1429 = 0.4591 | 902/1020 = 0.8843 | 583/1429 = 0.4080 |
| **All 38** | 5349 | 4081 | 3153 | 3153/4081 = 0.7726 | 3153/5349 = 0.5895 | 2799/4081 = 0.6859 | 2799/5349 = 0.5233 | 1797/3080 = 0.5834 | 2931/3153 = 0.9296 | 1797/5349 = 0.3360 | 2799/3153 = 0.8877 | 1567/5349 = 0.2930 |

Macro label accuracy: **0.6453** over
38 forms; **0.5573**
over 5 families. Weighted all-form label accuracy is
1797/3080 = 0.5834.

Worst by fully-correct E2E rate:

- Worst family: **rente** at **0.0980**.
- Worst form: **justiz-mahnbescheid-nur** at **0.0208**.

The lowest fully-correct forms are `justiz-mahnbescheid-nur` (1/48), 
`bafoeg-formblatt-7` (3/83) and `rente-v0100-kontenklaerung` (9/156). The
family spread is real: Bürgergeld has the strongest detection precision
(0.8023) and label accuracy (0.7429); Rente has the strongest detection
precision (0.9210) but the lowest label accuracy (0.2463) and fully-correct rate
(0.0980); BAföG has 0.9920 type accuracy on matched pairs but only 0.3054
detection recall.

## 5. Field, label and type gaps

The two labeled-gap columns are disjoint and sum to the label-accuracy gap
(matched GT fields with labels minus correct normalized claims). The
label-required column uses the coverage denominator and is reported separately.

| Family | Unmatched GT | False predictions | Labeled no claim | Wrong normalized claim | Labeled gap total | Label-required no claim | Wrong type |
|---|---:|---:|---:|---:|---:|---:|---:|
| bafoeg | 571 | 154 | 4 | 87 | 91 | 4 | 2 |
| buergergeld | 410 | 202 | 60 | 148 | 208 | 67 | 106 |
| justiz | 311 | 197 | 38 | 223 | 261 | 44 | 84 |
| rente | 495 | 46 | 1 | 403 | 404 | 1 | 44 |
| wohngeld | 409 | 329 | 77 | 242 | 319 | 106 | 118 |
| **All** | 2196 | 928 | 180 | 1103 | 1283 | 222 | 354 |

Global gaps: 2196 GT fields are unmatched, 928 predictions match no GT field,
180 matched fields with GT labels carry no claim, 1103 carry a wrong normalized
claim, and 354 matched pairs have a wrong type. The 180 + 1103 = 1283 labeled
gap equals the label-accuracy denominator 3080 minus its numerator 1797.
The separate 222 count is matched label-required fields without any claim; it
uses the coverage denominator and includes label-required fields whose GT label
text is absent or ambiguous, so it is not added to the 1283.

The largest gap per family locates the first cause to attack:

| Family | Largest gap | Count | Share of GT fields |
|---|---|---:|---:|
| bafoeg | unmatched GT | 571 | 0.6946 |
| buergergeld | unmatched GT | 410 | 0.3333 |
| justiz | unmatched GT | 311 | 0.3716 |
| rente | unmatched GT | 495 | 0.4801 |
| wohngeld | unmatched GT | 409 | 0.2862 |

Unmatched GT is the largest single gap in every family. It is the binding
constraint in BAföG (571/822 = 0.6946 of GT fields) and Rente
(495/1031 = 0.4801). In Justiz wrong normalized claims are the second-largest
gap (223 against 311 unmatched). In Bürgergeld and Wohngeld false predictions
are second (202 and 329) with wrong normalized claims third (148 and 242).
Type errors are secondary in BAföG (2/822) and larger in Bürgergeld (106/1230)
and Wohngeld (118/1429).

## 6. Validation against official output

Command result: **PASS**. Checked:

- 38 per-form `metrics/<id>.metrics.json` files;
- 38 per-form entries, 5 family blocks and the `allGtForms` block from `metrics-summary.json`;
- 1784 integer numerators/denominators;
- 0 mismatches.

Presentation-only differences, not semantic mismatches:

| Kind | Count | Explanation |
|---|---:|---|
| `suiteIdConvention` | 38 | Official files use `fex-de-corpus-gt-<id>`; the evaluator keys by form id. |
| `rateValuePrecision` | 313 | Official output keeps full float precision; the baseline stores six decimals. Exact fractions are compared. |
| `noteFields` | 38 | Official files repeat a corpus conversion note per form. |

The earlier spot check also matched every per-form value for BAföG Formblatt 1;
the full run above extends that to all 38 forms, every family and the global
aggregate.

## 7. Comparison and regression detection

`compare` evaluates a candidate predictions set and compares it with the frozen
baseline. It reports per-form deltas for all 19 metrics (exact numerator and
denominator deltas plus rate delta), per-form status, missing and extra forms,
GT hash changes and a global summary.

Default tracked regression metrics:

`fullyCorrectRate`, `endToEndLabelRecall`, `labelAccuracy`, `labelCoverage`,
`typeAccuracy`, `detectionTypeAgnosticPrecision`,
`detectionTypeAgnosticRecall`, `detectionSameTypeRecall`.

A tracked metric is a regression when its candidate exact rate is lower than the
baseline rate by more than `--tolerance` (default `0.0`, so any decrease fails).
Missing forms are regressions. A changed GT manifest or GT file hash yields
`DATASET_MISMATCH` unless `--allow-dataset-change` is passed. A frozen-baseline
self-comparison is included as `compare-self.json` and returns `PASS` with zero
regressions.

## 8. Determinism

- Output JSON has sorted keys, one-space indent and no timestamps or host paths.
- Dataset fingerprint: `6bbe8afacc68103a7e2104214a9734e8923d37fa8c10b2469db986b1b734d67f` (form id, family,
  split, GT SHA-256, source PDF SHA-256).
- Predictions fingerprint: `e34d049e8c61be2b158a45abcc6209592d047b4849ecd01af6d65141f095d276`.
- Every form block records the GT SHA-256, source PDF SHA-256 and prediction
  record SHA-256.
- Ties in worst-case selection are broken by id. Metric fractions carry the
  exact numerator and denominator; the displayed `value` is rounded to six
  decimals.

## 9. Tests

`python -m unittest discover -s tests -p test_crossform.py -v`:
16 tests pass. They cover metric computation, family and global aggregation,
macro averages, worst selection, gaps, identical comparison, label regression,
missing form, GT hash mismatch, duplicate records, extra forms, Markdown
determinism and validation mismatch reporting.

`python -m unittest discover -s tests/benchmark -t .`: 59 tests pass
(2 skipped), confirming the existing benchmark package is unchanged.

## 10. Committed evidence

| File | SHA-256 |
|---|---|
| `baseline.json` | `30f71072eec0ea224036ebb09af85009dd727fe0b5192035e45e07ce4a04c75a` |
| `validation.json` | `f3c52953aa68268124fcfbf13b27487b741d5c77821612ea42715852ae3d627c` |
| `compare-self.json` | `9ee7180e22356a643ae123dbc8c22f0e7e42fa05e143315eb74e33f54d28a1a0` |
| `baseline.md` | `7ed75765619b89de5fe24893a1a1be5f48907f44e414a1b54b357af5554bfab7` |
| `validation.md` | `8529571e54a130cb51f4f33e9442d3942de0a05cf01e12e833bcc768cbf75c3e` |
| `compare-self.md` | `eda76cc4598b3ff950a16547e53becdc2cb595d025a2be22b5e1d725ab26e7b8` |

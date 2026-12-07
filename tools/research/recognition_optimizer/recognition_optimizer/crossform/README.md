# Cross-form optimizer harness

Deterministic evaluator, frozen baseline and comparison CLI for the 38-form
FEX-DE cross-form ground truth. This package is research/evidence tooling; it is
not a second production OCR pipeline and it never feeds ground truth into
recognition.

## Inputs

- GT root: a `fex-de-gt-artifact-manifest` artifact with corpus GT 1.1.0
  documents (`manifest.json`, optional `coverage.json`).
- Predictions: one or more run directories (`forms/<id>.json`), directories of
  `<id>.json` records, or an index JSON with a `sources` list.

Missing GT forms, duplicate form records, wrong form ids and wrong source
SHA-256 fail closed. Extra prediction forms without GT are recorded and never
scored.

## CLI

```bash
python -m recognition_optimizer.crossform.cli evaluate \
  --gt-root <artifact> --predictions <run> --out-json evaluation.json
python -m recognition_optimizer.crossform.cli freeze \
  --gt-root <artifact> --predictions <run> --predictions <run2> \
  --baseline-id <id> --out-json baseline.json
python -m recognition_optimizer.crossform.cli compare \
  --baseline baseline.json --gt-root <artifact> --predictions <candidate> \
  --out-json comparison.json
python -m recognition_optimizer.crossform.cli validate \
  --gt-root <artifact> --predictions <run> \
  --reference-metrics <artifact>/metrics \
  --reference-summary <artifact>/metrics-summary.json \
  --out-json validation.json
```

Exit codes: `0` success, `1` regression or validation mismatch, `2` invalid
input.

## Metrics

Scoring delegates to `recognition_optimizer.benchmark.metrics`, the pinned
reference implementation of `tools/metrics/field_metrics.dart`:

- matching: same page, IoU >= 0.5, greedy by IoU;
- label comparison: official `_normalizeLabel`;
- detection: type-agnostic and same-type precision/recall/F1;
- labels: accuracy, coverage, end-to-end recall, precision, F1, exact and
  normalized match;
- types: same-type accuracy and confusion matrix;
- fully correct: matched, same type and, when required, a normalized-correct
  label, divided by all GT fields.

Every headline metric carries an exact numerator and denominator. Family and
global values are weighted sums of the per-form counters. Macro averages are
unweighted means over forms and over families.

Gaps are explicit counters:

- field: unmatched GT fields, false predictions, field match rate;
- label: label-required fields without a correct E2E label; among matched
  fields with a GT label, disjoint counts of no claim and wrong normalized
  claim; separately matched label-required fields without any claim (coverage
  denominator);
- type: matched pairs with a wrong type.

## Regression gate

`compare` tracks `fullyCorrectRate`, `endToEndLabelRecall`, `labelAccuracy`,
`labelCoverage`, `typeAccuracy`, `detectionTypeAgnosticPrecision`,
`detectionTypeAgnosticRecall` and `detectionSameTypeRecall` by default. Any
tracked exact rate decrease beyond `--tolerance` is a regression. Missing forms
are regressions. A changed GT manifest or GT hash yields `DATASET_MISMATCH`
unless `--allow-dataset-change` is used.

## Determinism

JSON is sorted, one-space indented and carries no timestamps or host paths. The
dataset fingerprint covers form id, family, split, GT SHA-256 and source PDF
SHA-256. The predictions fingerprint covers form id and prediction record
SHA-256. Worst-case ties break by id.

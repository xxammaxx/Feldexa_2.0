# Separated field metrics (FEX-DE-METRICS)

`tools/metrics/field_metrics.dart` scores one recognition run against one
explicit ground-truth file. It is **additive**: the T403 Wohngeld scorer
(`wohngeld_qualification.dart`), its verdict keys, its thresholds and its
output bytes are untouched.

The tool is host-only. It runs no OCR, uses no product prediction as ground
truth, and produces no `SIMULATED`, `EMULATOR` or `DEVICE` evidence.

## CLI

```sh
dart run tools/metrics/field_metrics.dart \
  --run <run.json> \
  --gt <field-gt.json> \
  --output <metrics.json> \
  [--baseline <baseline-run.json>] \
  [--gt-format auto|field-gt|checkbox-gt-v2] \
  [--suite <id> --family <name> --split <name> --source-sha256 <hex>]
```

Exit codes: `0` metrics written, `2` usage or unreadable/invalid input. The
tool writes no output file when an input is invalid (fail closed).

`--run` accepts two shapes:

* the existing Wohngeld run JSON (`content.suggestions` plus optional
  `ocrControl`), and
* a flat document with `suggestions` plus optional `ocrControl`.

`--gt-format auto` (default) treats a JSON object as field GT v1 and a JSON
array as the T403 checkbox GT v2 array. `checkbox-gt-v2` adapts the array
(`{page, bbox}` entries, 1-based page) to detection-only GT: one checkbox
field per square, `labelRequired = false`, provenance `vector`. The array
carries no page extents, so the adapter derives each page's width/height from
the largest bbox maximum; this is stated in the report's provenance note. The
source hash is copied from `--source-sha256` or, when absent, from the run's
`fixtureSha256`; the adapter never invents one.

## GT schema v1

Committed JSON Schema: `tools/metrics/gt/field-gt.v1.schema.json`
(draft 2020-12). Rectangles are **page display points**, origin top-left, the
same frame as the run's `rect` values.

```json
{
  "schemaVersion": 1,
  "suiteId": "synthetic-field-metrics-v1",
  "document": {
    "family": "synthetic-form",
    "split": "test",
    "sourceSha256": "<64 lowercase hex>",
    "fixtureSha256": "<optional 64 lowercase hex>"
  },
  "provenance": {"kind": "synthetic", "note": "hand-built"},
  "pages": [{"index": 0, "width": 612.0, "height": 792.0}],
  "fields": [
    {
      "id": "f1",
      "pageIndex": 0,
      "rect": {"x": 10, "y": 10, "width": 100, "height": 12},
      "type": "text",
      "labelRequired": true,
      "label": "Miete",
      "labelRect": {"x": 10, "y": 28, "width": 40, "height": 10},
      "labelSpans": [
        {"text": "Miete", "rect": {"x": 10, "y": 28, "width": 40, "height": 10}}
      ],
      "rowGroup": "row-1",
      "verification": {"state": "verified", "method": "manual"}
    }
  ],
  "textLines": [
    {
      "pageIndex": 0,
      "rect": {"x": 10, "y": 10, "width": 100, "height": 12},
      "text": "Miete 500"
    }
  ]
}
```

Contract:

| Key | Meaning |
| --- | --- |
| `schemaVersion` | must be `1`; a different value is rejected |
| `suiteId` | non-empty suite name |
| `document.family`, `document.split` | non-empty; a corpus GT names its family and split |
| `document.sourceSha256` | 64 lowercase hex of the source document |
| `document.fixtureSha256` | optional second hash |
| `provenance.kind` | `manual`, `vector` or `synthetic`; anything else fails |
| `pages[]` | unique non-negative `index`, positive `width`/`height` |
| `fields[].id` | unique in the file |
| `fields[].rect` | positive area, inside its page |
| `fields[].type` | `text`, `number`, `date`, `checkbox`, `multiline`, `signature` |
| `fields[].labelRequired` | when true, `label` must be non-empty after whitespace collapse |
| `fields[].label` | exact label text (never normalized in the GT) |
| `fields[].labelRect`, `labelSpans` | optional label geometry; validated when present |
| `fields[].rowGroup` | optional explicit row-group id; otherwise derived (below) |
| `fields[].verification.state` | `verified` or `unverified`; `rejected` is an error |
| `fields[].verification.method` | `manual`, `vector` or `synthetic` |
| `textLines[]` | optional page text lines for OCR CER/WER |

Every GT object is closed exactly like the committed schema
(`additionalProperties: false`): the root, `document`, `provenance`, each
`pages[]` entry, each `textLines[]` entry, each `fields[]` entry, each label
rect/span, each `verification` object and each rect object reject unknown
keys. An unknown key anywhere exits 2 and writes no output file. In
particular `fields[].prediction`, `document.run`, `provenance.productRun` and
`pages[].productPredictions` are rejected even though none of them is a root
key.

Fail-closed validation also rejects: an unknown schema version, a root
`suggestions`/`predictions`/`run` key (a GT must not embed product output),
duplicate ids, undeclared page indexes, rectangles outside their page,
`labelRequired` without `label`, unknown types and unknown verification states
or methods.

## Matching (deterministic)

1. Candidate pairs are same-page GT/prediction pairs with box IoU >= 0.5,
   **type-agnostic**.
2. Candidates are sorted by IoU descending, then GT-file order, then
   run-file order.
3. Greedy one-to-one assignment; a GT field and a prediction are used at most
   once.
4. The result is sorted by GT order for stable output.

The same procedure associates a baseline run with the same GT for the
transition matrix. No type, label or id influences matching.

## Metric definitions

`M` = matched pairs. `C` = matched pairs where the prediction makes a label
claim (non-empty after whitespace collapse). `A` = matched pairs whose GT
field has label text (whether or not the prediction claims anything).
`V` = claims in `C` whose GT field has label text (the verifiable claims,
`V ⊆ A`). `L` = GT fields with `labelRequired = true`. All rates print
`value`, `numerator`, `denominator`; a zero denominator reports `0.0`.

1. **Label Accuracy** = normalized-correct claims / `A`. A matched GT field
   with label text whose prediction makes no claim counts as a wrong label
   assignment, so accuracy cannot be raised by staying silent.
2. **Label Coverage** = matched `labelRequired` GT fields with a claim /
   matched `labelRequired` GT fields (both counts emitted).
3. **End-to-End Label Recall** = normalized-correct matched `labelRequired`
   GT fields / `L`.
4. **Label Precision** = normalized-correct claims / every prediction with a
   claim, including false detections.
5. **Label F1** = harmonic mean of Label Precision and End-to-End Label
   Recall.
6. **Exact Label Match** = claims in `V` equal to the GT label after
   whitespace collapse (case-sensitive) / `V`.
7. **Normalized Label Match** = claims in `V` equal after the normalization
   below / `V`.
8. **Detection**: type-agnostic `TP = |M|`, `FP = predictions - TP`,
   `FN = GT fields - TP`. Same-type `TP = pairs with equal type`,
   `FP = predictions - TP`, `FN = GT fields - TP`. Precision, recall and F1
   are emitted for both variants.
9. **Geometry** on `M`: mean and median IoU, `dx`/`dy` (absolute center
   offset in points), `cornerDistance` (largest Euclidean distance over the
   four corresponding corners), `widthDeviation`/`heightDeviation` (absolute
   size difference in points).
10. **Type accuracy** = same-type pairs / `M`, plus a confusion matrix keyed
    by `(gtType, predictedType)` in fixed type order.
11. **Counts**: missing GT fields and missing label-required GT fields with
    rates; false predictions with rate; duplicate associations (a GT field
    with >1 candidate prediction, a prediction with >1 candidate GT) with the
    id lists; ambiguous label claims described below.
12. **OCR CER/WER**: see below.
13. **Fully correct fields** = matched + same type + (if `labelRequired`,
    a normalized-correct label claim). Count, denominator (all GT fields) and
    rate.

A label claim with a different normalized text is wrong. A claim on a GT
field without label text is not verifiable and only lowers Label Precision;
it does not enter `A`, `V`, Exact Match or Normalized Match. On the committed
synthetic fixtures every matched labeled GT field carries a claim, so Label
Accuracy and Normalized Label Match print the same number; the definitions
diverge only when a matched labeled field has no claim (accuracy counts that
as wrong, normalized match excludes it). The dedicated regression test
`test_label_accuracy_counts_matched_label_without_claim` pins that
difference.

### Row groups and ambiguous claims

A field's row group is its explicit `rowGroup`, else the connected component
of same-page fields whose vertical extents overlap by at least half of the
shorter height (`auto:p<page>:g<lowest field index>`). Ambiguous label claims
count matched GT fields (label-required or not) in the same page and row
group that receive the same normalized label. `count` is the number of extra
claims (claims beyond the first in each group); the group's field ids are
listed. Its rate uses every matched claim as the denominator.

An unmatched prediction has no GT field and therefore no GT row group, so it
is not counted as an ambiguous claim even when its label repeats a matched
field's label. That exclusion is deliberate: a row group is a GT-derived
grouping and guessing one for a false positive would mix detection and label
evidence. Unmatched predictions stay visible in
`counts.falsePredictions` and `matching.unmatchedPredictions`.

### Label normalization (exact)

1. collapse every Unicode whitespace run to one space and trim;
2. lowercase;
3. fold `ä→ae`, `ö→oe`, `ü→ue`, `ß→ss`;
4. replace every run of characters that are not Unicode letters or digits
   with one space (this folds punctuation, slashes, dashes, underscores and
   symbols);
5. collapse whitespace runs again and trim.

Exact match uses only step 1.

## OCR CER and WER

The run's `ocrControl.pageIndex`/`lines[]` are paired with the GT's
`textLines[]` on that page by geometry, exactly like the T403 scorer: a GT
line and an OCR line join one component when they share a row (vertical
overlap >= half the shorter height) and a column (any horizontal overlap).
Components are aligned as joined text.

* **CER** keeps the existing definition: Unicode-codepoint Levenshtein edits
  (substitutions + deletions + insertions) divided by the GT codepoint count.
* **WER** uses the same component pairing. Tokenization: split the raw line
  text on Unicode whitespace runs and drop empty tokens; no case folding and
  no punctuation stripping. Word-level Levenshtein edits divided by the GT
  token count.

Missing OCR components count all their GT codepoints/tokens as deletions;
OCR-only components count all their codepoints/tokens as insertions. Without
GT text or without `ocrControl`, OCR metrics report `NOT_RUN` and the missing
input key.

## Transition matrix

With `--baseline`, each GT field receives a state in the baseline run and in
the current run: `correct` (fully correct), `wrong` (matched but not fully
correct) or `missing` (unmatched). Both runs are matched with the same
deterministic algorithm above. The report emits all nine cells:

`correct->correct`, `correct->wrong`, `correct->missing`,
`wrong->correct`, `wrong->wrong`, `wrong->missing`,
`missing->correct`, `missing->wrong`, `missing->missing`.

The report also lists every GT field with its `before`/`after` state in
`fields[]` (`id`, `pageIndex`, `before`, `after`), in GT file order.

The `unmatched` bucket is reported separately as a count and rate: baseline
predictions that match no GT field. It is not a transition cell because a GT
field always falls into one of the nine cells.

## Determinism

Rates are computed from integers; geometry is summed in GT order. Maps are
inserted in the documented order, arrays are sorted deterministically, and no
timestamps or input paths are written. Identical input produces
byte-identical output (covered by
`test_output_is_byte_identical_for_identical_input`).

## Fixtures and tests

Committed synthetic fixtures live in `tools/metrics/testdata/field_metrics/`:
perfect, empty, all-wrong, duplicates/ambiguity, transition (all nine cells
plus an unmatched baseline prediction), OCR, geometry, exact-vs-normalized
labels, the checkbox GT v2 adapter, an optional-label ambiguity case and
nineteen malformed GT files (including embedded field/document/provenance/page
product keys and unknown keys on rect, label span and verification objects). No corpus
PDF and no personal data are used.

```sh
python3 -m unittest tools.metrics.test_field_metrics -v
```

Output key order is pinned by the same test.

## Still needed from the real corpus (FEX-DE-CORPUS-GT)

`tools/metrics/field_metrics.dart` consumes the field GT v1 file; it does not
create it. Until FEX-DE-CORPUS-GT publishes that file, only synthetic
fixtures exercise the tool. A corpus GT needs, per source page:

* page display-point rectangles, types and `labelRequired` flags for every
  field,
* exact printed label text plus label rectangles or spans,
* family and split names and the source/fixture hashes,
* a per-field verification state and method,
* the page text lines needed for OCR CER/WER,
* provenance that is manual or vector — never a product prediction.

Until then the Wohngeld scorer verdict and thresholds remain the only
acceptance signal; these metrics are additive evidence.

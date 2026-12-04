# Benchmark: reproducible A/B/C/D comparison

Deterministic, host-only comparison of recognition variants on the FEX-DE
corpus. It never runs OCR, never edits GT or thresholds, and never treats a
product prediction as ground truth.

## Variants

| Variant | Input | Output |
|---|---|---|
| A | frozen production run (`content.suggestions` or flat `suggestions`) | field metrics |
| B | A detections + Python global assignment (`*.assignments.json` or `recognition_optimizer.assignment.benchmark_api`) | field metrics with replaced labels |
| C | `*.preprocess.json` proxy report (`evidenceClass: "PROXY"`) | geometric proxy metrics only |
| D | A, plus B/C only if they improved on **development** forms | field metrics (B or A), C proxy if selected |
| AB | explicit composition: A detections + B labels | field metrics, equivalent to B |
| AC | explicit composition: A field metrics + C proxy | field metrics, equivalent to A, plus C proxy |
| ABC | explicit composition: B labels + C proxy | field metrics, equivalent to B, plus C proxy |

`B` is the isolated assignment improvement measured on the A detection set;
`AB` is the same composition recorded as an explicit arm. `C` is proxy-only,
so `AC`/`ABC` cannot change field labels; the report records their
`equivalentTo` variant. `D` may select B and/or C from development results
only.

Variant selection reads development results only. `validation` is report-only
for variant wiring checks and `holdout` is report-only; the registry rejects a
family that crosses splits and a GT file outside its split directory.

## Run index

```json
{
  "schemaVersion": 1,
  "runs": {
    "wohngeld-bayern-mietzuschuss": {
      "A": {
        "path": "forms/wohngeld-bayern-mietzuschuss.json",
        "pathLabel": "wohngeld-bayern-mietzuschuss.json",
        "sourceSha256": "35a760...",
        "evidenceClass": "EMULATOR"
      }
    }
  },
  "excluded": [
    {
      "formId": "wohngeld-bayern-mietzuschuss",
      "variant": "A",
      "pathLabel": "run-20261204-label-words-r2/wohngeld-run.json",
      "sourceSha256": "57f4f3...",
      "reason": "edition-mismatch",
      "note": "T403 print fixture, not the corpus AcroForm edition"
    }
  ]
}
```

Relative paths resolve against the index file. A run whose declared or
embedded source sha differs from the GT source is excluded with a reason and
is never scored.

## Assignment contract (variant B)

```json
{
  "schemaVersion": 1,
  "kind": "rec-opt-assignment-output",
  "engine": {"name": "global-hungarian", "version": "1"},
  "formId": "wohngeld-bayern-mietzuschuss",
  "sourceSha256": "<64 hex>",
  "textSource": "pdf-text-layer",
  "assignments": [
    {
      "assignmentId": "p01-text-001:0",
      "observationId": "line-17",
      "fieldId": "p01-text-001",
      "labelText": "Wohngeldnummer",
      "status": "assigned",
      "score": 0.93,
      "evidence": {"cost": 0.07}
    }
  ]
}
```

`engine` is an object with non-empty `name` and `version`. `score` is always a
number; an unresolved field carries `0.0`. `status` is `assigned`,
`unresolved` or `ambiguous`; the last two clear the production label claim, so
variant B cannot raise accuracy by staying silent. Each `fieldId` may appear
once and must exist in the A run. `assignmentId` is the unique row key;
`observationId` may repeat because a column header or same-row group header can
label several fields. An optional engine module exposes
`benchmark_api.assign_document(request) -> payload`; the request is the
`*.observations.json` object (`kind: "rec-opt-observation-set"`).

## Preprocess contract (variant C)

```json
{
  "schemaVersion": 1,
  "kind": "rec-opt-preprocess-report",
  "evidenceClass": "PROXY",
  "formId": "...",
  "sourceSha256": "<64 hex>",
  "pages": [
    {
      "pageIndex": 0,
      "transforms": [
        {"id": "identity", "metrics": {"lineF1": 0.71, "boxIoU": 0.80}},
        {"id": "flatten", "metrics": {"lineF1": 0.79, "boxIoU": 0.86},
         "selected": true}
      ]
    }
  ]
}
```

`evidenceClass` must be `PROXY`; metric keys starting with `android`,
`emulator` or `ocr` are rejected so C cannot claim Android OCR results.

## Command

```sh
tools/research/recognition_optimizer/.venv/bin/python -m \
  recognition_optimizer.benchmark.cli \
  --gt-manifest <gt-root>/manifest.json \
  --run-index <run-index.json> \
  --variant A --variant B --variant C --variant D \
  --variant AB --variant AC --variant ABC \
  --reference-metrics <official-field-metrics.json> \
  --out-json <report.json> --out-md <report.md>
```

Exit code 2 and no output file on invalid input. Identical inputs produce
byte-identical JSON; timing and memory come from the immutable run artifacts,
not from a live clock.

## Metric parity

`metrics.py` follows `tools/metrics/field_metrics.dart`: IoU >= 0.5 greedy
matching, the same label denominators, exact/normalized match, type matrix,
duplicate and ambiguity counts, OCR pairing and the nine transition cells.
Rates additionally carry a six-decimal `value` for stable reports. Tests use
the committed synthetic fixtures plus the published corpus Wohngeld metrics.

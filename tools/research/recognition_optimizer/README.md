# Recognition Optimizer (Python reference lab)

Independent, offline reference implementation for form-field label assignment, image
pre-processing experiments, text normalization and error diagnosis.

- It is **not** a second production OCR pipeline. The production path stays
  `DocumentImport -> mask -> detector -> OCR -> FieldTyping -> FieldAssembly -> export`.
- Successful algorithms are transferred to the existing Dart/Kotlin components; Python
  remains a benchmark and research tool.
- Ground truth is loaded from the FEX-DE corpus artifacts; product predictions are never
  used as ground truth.
- Dependencies: NumPy, SciPy, OpenCV (headless), scikit-image, RapidFuzz. They are
  research/test-only. License review: BSD-3 (NumPy/SciPy/OpenCV/scikit-image) and MIT
  (RapidFuzz); no cloud, no telemetry.

## Layout

- `recognition_optimizer/schema.py` — shared dataclasses and box/IoU helpers.
- `recognition_optimizer/io.py` — loaders for production run JSON, FEX-DE corpus GT and
  metrics GT.
- `assignment/` — global label assignment across one page: stacked text lines are
  grouped into deterministic caption blocks; a pair-cost model (geometry, ruled
  cells/columns, caption shape, OCR confidence, row-option ownership) feeds a
  capacitated SciPy assignment with dummy nodes. Column headers from a table
  geometry check and side-by-side group headers may label several fields; every
  other block labels at most one field. Bench-B export:
  `python -m recognition_optimizer.assignment.benchmark_b --pdf <form> --gt <gt.json>
  --predictions <run.json> --form-id <id> --out <dir> --export-dir <dir>` writes
  `<form_id>.assignments.json` (schemaVersion 1, `kind: rec-opt-assignment-output`;
  `engine` object, numeric `score`, unique `assignmentId`/`fieldId`, and repeatable
  `observationId` for one-to-many group headers)
  and per-mode metrics. `python -m recognition_optimizer.assignment.cli ...
  [--fields production --export-dir <dir>]` is the single-form entry point.
- `preprocess/` — scan/photo experiments against the existing mask/text pipeline.
- `textnorm/` — deterministic OCR post-processing with raw-evidence preservation.
- `geometry/` — field-geometry research: structural cause classification from PDF rules
  and words, plus an OpenCV raster prototype for option squares, table-cell writing
  bands, writing lines, open frames, multiline areas and shaded bands.
- `diagnostics/` — error classification.
- `benchmark/` — reproducible A/B/C/D comparison and reports.
- `crossform/` — deterministic 38-form cross-form evaluator, frozen baseline,
  per-form regression comparison and official field-metrics validation.

## Environment

```bash
uv venv .venv
uv pip install --python .venv/bin/python -r requirements.txt
.venv/bin/python -m unittest discover -s tests
```

Real corpus PDFs stay host-local; no document content is committed.

## Measured pre-processing comparison

`preprocess/compare.py` renders host-local PDF pages at 150/200/300 dpi, applies a
fixed set of transform variants and writes deterministic JSON plus a Markdown table.
All metrics are **PROXY** (Python masks and printed-frame geometry); the command does
not run Android OCR and does not use product predictions.

```bash
.venv/bin/python -m recognition_optimizer.preprocess.compare \
  --config /tmp/preprocess-cases.json \
  --dpi 150 --dpi 200 --dpi 300 --repeat 3 \
  --output-json reports/recognition-optimizer/FEX-DE-PREPROCESS-CONT.json \
  --output-markdown reports/recognition-optimizer/FEX-DE-PREPROCESS-CONT.md
```

The case file lists host-local PDFs, zero-based page indices and optional GT paths:

```json
{"cases": [
  {"id": "t403", "pdf": "/host/Wohngeldantrag.pdf", "pages": [0, 1, 4],
   "gt": "/host/checkbox-gt.json"},
  {"id": "bafoeg-formblatt-1", "pdf": "/host/bafoeg-formblatt-1.pdf",
   "pages": [0, 4], "gt": "/host/development/bafoeg-formblatt-1.json"}
]}
```

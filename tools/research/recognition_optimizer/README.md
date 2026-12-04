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
  `<form_id>.assignments.json` (schemaVersion 1, `kind: rec-opt-assignment-output`)
  and per-mode metrics. `python -m recognition_optimizer.assignment.cli ...
  [--fields production --export-dir <dir>]` is the single-form entry point.
- `preprocess/` — scan/photo experiments against the existing mask/text pipeline.
- `textnorm/` — deterministic OCR post-processing with raw-evidence preservation.
- `diagnostics/` — error classification.
- `benchmark/` — reproducible A/B/C/D comparison and reports.

## Environment

```bash
uv venv .venv
uv pip install --python .venv/bin/python -r requirements.txt
.venv/bin/python -m pytest tests
```

Real corpus PDFs stay host-local; no document content is committed.

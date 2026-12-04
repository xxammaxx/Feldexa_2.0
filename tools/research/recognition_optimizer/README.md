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
- `assignment/` — global label assignment across one page: pair-cost model
  (geometry, ruled cells/columns, caption shape, OCR confidence, FEX-DE soft
  tolerances) and a capacitated SciPy assignment with dummy nodes. Group/column
  headers may label several fields; every other line labels at most one field.
  `python -m recognition_optimizer.assignment.cli --pdf <form> --gt <gt.json>
  --out <dir> [--reference <extract.json>]` writes assignments and metrics.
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

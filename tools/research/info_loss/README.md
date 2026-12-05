# info_loss lab

Controlled information-loss experiment for the Wohngeld form (FEX-DE-10A).

The lab compares three rasters of the same page under one fixed OCR setup:

* `orig` - the plain 200/300 DPI render;
* `mask` - the existing production text mask from
  `bridge/mask_bridge.dart` (unchanged production detector and mask code);
* `clean` - a control raster with long, thin ruling lines removed from ink
  geometry only.

Reference evidence is the producer PDF text layer (MuPDF characters and
baselines, Poppler word boxes). OCR is Tesseract 5.5.4 with the `eng` model
only, so absolute CER is diagnostic; the result is the relative comparison.

## Run

```bash
uv venv .venv --python 3.11
uv pip install --python .venv/bin/python -r requirements.txt

python -m info_loss.prepare --pdf <form.pdf> --artifacts artifacts/wohngeld --dpi 200 --dpi 300
python -m info_loss.experiment --pdf <form.pdf> --gt <labels.json> --artifacts artifacts/wohngeld   --dpi 200 --dpi 300 --out-json raw.json --out-md raw.md
python -m info_loss.report --input raw.json --out-md report.md --out-json report.json
```

`prepare` writes `artifacts/<dpi>/{render,mask,fieldmask,fields,lineclean,ocr}`
and the shared PDF evidence under `artifacts/pdf/`. It runs `pdftoppm`, the
Dart mask bridge, line cleaning and Tesseract.

Tesseract must run with `OMP_THREAD_LIMIT=1`. Its default OpenMP team spins at
barriers under host load and turns a 5 s page into minutes; parallel pages come
from separate processes.

`experiment` refuses any TSV without OCR word rows and records the row counts
in `ocrIntegrity`. Artifacts are not committed.

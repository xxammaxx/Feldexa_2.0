# T403 checkbox ground truth — v2 correction

Date: 2026-12-03
Suite: `wohngeld-mz-2023` · source PDF sha256
`57f4f3f98671a3c659f131cfd6d58abf5eb80a0a2c585ddd575761fe60c21463`

This directory versions the vector checkbox ground truth. The PDF is the
evidence; product detections are not used to derive any square.

## Versions

| Version | File | Squares | sha256 |
|---|---|---:|---|
| v1 original | `checkbox-gt-v1-original.json` | 153 | `a4a21bb1fbbd53baed0174d71ea98aa650c85c842cf72e64c182cb7721f937a6` |
| v2 corrected | `checkbox-gt-v2-corrected.json` | 202 | `01cd134d0628cee159b2e6ec1ea8e15536c5f1a5bdd628343f5d30f4c5642b86` |

v1 is byte-identical to the published `checkbox-gt.json` and is retained
unchanged for reproducibility. v2 is the verified proposal of the independent
GT verification: 49 additions, 0 removals, sorted by page and bbox.

## Why v2

The extractor kept a closed `.72`/`.75 pt square only if its single nearest
text line contained one of 26 hard-coded option words (`ja`, `nein`,
`weiblich`, `rentner`, …). Real printed option labels such as `Rente`,
`Unterhaltsvorschuss`, `Hauptmieter(in)` and `Kosten für Heizung und
Warmwasser` are not in that vocabulary, so 49 real squares were dropped
(38 product detections reported as false positives plus 11 squares neither GT
nor product had). The verification confirmed all 202 squares are closed thin
vector squares in option/answer rows; the `☒` example glyph in the printed
instructions is text, not a vector square.

## General rule (no form-specific identifiers)

`tools/metrics/pdf_vector_boxes.py` now keeps a path when all of the following
hold:

1. it is a closed `stroke_path` (filled glyphs and open paths are excluded),
2. linewidth is `.72`/`.75` pt (decorative frames are thicker),
3. both sides are 4–14 pt and `|width − height| ≤ 0.25` pt,
4. the nearest printed text line is `< 40` pt away and contains at least two
   letters (rejects bare numbers and punctuation; accepts free-form labels),
5. overlapping duplicate trace paths (IoU ≥ 0.5) are emitted once.

No option-word list, form field id or Wohngeld-specific constant remains.
The same rule extracts exactly the 202-square v2 set from the source PDF.

## Scoring

`tools/metrics/wohngeld_qualification.dart` no longer pins a GT total. Recall
divides by the squares in the supplied `--checkbox-gt` file; the
`expected 153` failure is gone. Precision/recall thresholds and all other
metrics are unchanged.

Same product snapshot, only the GT changes:

| GT | GT | TP | FN | FP | recall | precision | verdict |
|---|---:|---:|---:|---:|---:|---:|---|
| v1 | 153 | 125 | 28 | 38 | 0.816993 | 0.766871 | FAIL |
| v2 | 202 | 163 | 39 | 0 | 0.806931 | 1.000000 | FAIL |

Unchanged under both runs: 298 suggestions, 8 pages, label coverage 0.875839,
label accuracy 0.429119, 98 strong types / 6 mismatches (rate 0.061224), OCR
70 lines / CER 0.013867, export unverified / 0 pages. Verdict stays FAIL on
label accuracy, type mismatch rate, checkbox recall and export. Full detail:
`comparison-v1-v2.json`, `score-v1-original.json`, `score-v2-corrected.json`.

## Reproduction

```sh
python3 tools/metrics/pdf_vector_boxes.py \
  --pdf Wohngeldantrag.pdf --output checkbox-gt.json
sha256sum checkbox-gt.json # v2: 01cd134d…

dart run tools/metrics/wohngeld_qualification.dart \
  --run wohngeld-analysis-run.json --pdf Wohngeldantrag.pdf \
  --checkbox-gt checkbox-gt-v2-corrected.json \
  --output score-v2-corrected.json --markdown score-v2-corrected.md

python3 -m unittest tools/metrics/test_pdf_vector_boxes.py
T403_WOHNGELD_PDF=Wohngeldantrag.pdf \
  python3 -m unittest tools/metrics/test_pdf_vector_boxes.py
```

## Limits

- The GT is the printed tick box, not an interactive AcroForm widget; the form
  is marked print-only.
- 11 of the 202 squares remain undetected by the product, so checkbox recall
  is 0.807 and the suite verdict remains FAIL.
- Historical reports produced with v1 keep their published counts; this
  directory is the canonical corrected GT for new runs.

# T403 acceptance handoff — 2026-12-06

Two-page owner summary: `summary.pdf` (sha256 in `manifest.json`).

Contents:

- Product E2E on `emulator-5554` (T025 Pixel7 API 35), run
  `reports/t403/run-20261205-textmissing-product`: suggestions 361 -> 323,
  correct labels 256 -> 258, v2 accuracy 82.58 -> 82.96 %, coverage
  85.87 -> 96.28 %; checkboxes 202/202.
- Independent v3 reference: false candidates 44 -> 6, field precision
  87.81 -> 98.14 %, recall 81.70 %, label accuracy 69.09 -> 69.72 %,
  fully correct 184 -> 186.
- Lab-only recall reconstruction: 40 bands recover 36 of 71 false
  negatives with 4 false additions; fused recall 90.98 %, precision
  97.25 %, F1 94.01 %. Not product-activated.
- Page overlays: red = removed false candidates, blue = missing v3 fields,
  orange = remaining false positives. Real emulator screenshot from the
  previous run is included in the PDF with that caption.

v2 and v3 are separate series. The 90 % label-accuracy gate is unchanged.

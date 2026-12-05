# T10H fixture provenance

`wohngeld-p1.png` is page 1 of the public Bavarian Wohngeld application form,
rendered once at 200 DPI (1654 x 2339 px, RGB PNG) with Poppler `pdftoppm`.

- Source PDF: `wohngeld-bayern-mietzuschuss-antrag.pdf`
- PDF SHA-256: `35a760c0c3b4a6ab5b97e6e1a93310b01e0400c21c23af45f243e24c6970cfb2`
- Render command: `pdftoppm -r 200 -png <pdf> page` (Poppler 26.10.0)
- Image SHA-256: `135fb72ecf5d07e50583c0832b152a779146b72c9d81535c6a3621b39eefea83`
- Display size: 595.32 x 841.92 pt; this is the production 2x raster size
  (1654 x 2339 px).

The page is a public administrative form. It contains no personal data. The
same render is the input fixture of the FEX-DE-10A information-loss report
(`reports/fex-de/2026-12-05-fex-de-10a-info-loss`). The test only reads the
image; it does not add corpus vocabulary, thresholds or ground truth.

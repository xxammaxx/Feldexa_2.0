# Addendum 2026-12-06 (after the two-page summary)

- OCR-word evidence: the integration test now stores control ML Kit lines for all
  8 pages. Page 4 control OCR reads the complete Euro column header at 200 dpi;
  the production analysis path loses those lines. This is an analysis-path loss,
  not an ML Kit capability limit.
- Caption flow: word-union flow rect for inflated line boxes, abbreviation
  continuation and bracket-safe joins. Product effect on T403 is neutral
  (323 suggestions / 311 labeled / 258 correct / v2 82.96 %, 0 label diffs).
  Tests 76/76; two independent reviews (FAIL fixed, then PASS).
- E2E stage separation: final combined run executed; every stage recorded
  (placement PROVEN, export values PASS, static gates PASS), driver exits 1 only
  on the unchanged label gate, compute slot settles immediately.
- Recall lab unchanged: 36/71 false negatives recovered, 4 false additions;
  fused recall 90.98 %, precision 97.25 %, F1 94.01 % (lab only).
- Ownership correction: 48 canonical wrong labels; near-term target is the 7
  sibling cases. Page 4 (24/48) needs table-role work.

Reports: reports/fex-de/2026-12-06-t403-ocr-word-caption.md,
2026-12-06-t403-recall-reconstruction.md, 2026-12-06-t403-e2e-stage-separation.md,
2026-12-06-t403-noncheckbox-label-errors.md.

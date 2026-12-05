# FEX-DE-10H combined E2E result (corrected comparability)

Run `run-20261205-mask-textnorm`, fixture 57f4f3f9, emulator-5554, TEST_EXIT 0.

## Same-scorer comparison
The textnorm-only run (`run-20261205-textnorm3`) was scored with the legacy label metric; the combined
run includes scorer v2 (caption-block fallback, merged before the E2E). Therefore:

- Scorer v2: textnorm 243/306 = 0.7941 -> combined 256/310 = 0.8258; **+13 matches, +3.17 pp**.
- Legacy: 203/306 = 0.6634 -> 207/310 = 0.6677; **+4 matches, +0.43 pp**.
- The previously reported +53/+16.24 pp is mostly the scorer change (+40 on unchanged textnorm3,
  +9 interaction) and must not be attributed to the OCR input fix.

## Other gates
- 361 suggestions, 310 labeled, coverage 0.858726.
- Checkbox 202/0/0; CER 0.013867 unchanged; export verified 8 pages, 830878 B, sha 06b76de4...
- Type strong 145 / 6 mismatches = 0.041379 (<0.05 gate, but regression from 1/142).
- The 5 new checkbox mismatches are cross-kind duplicate label ownership on 84.625-pt table cells
  (Geschlecht/Taetigkeit), whose labels `divers`/`nein` belong to adjacent small checkbox squares.
  This is a typing/scorer ownership issue, not a mask/typing bug; follow-up guard required.

Gate remains FAIL: label 0.8258 < 0.90.

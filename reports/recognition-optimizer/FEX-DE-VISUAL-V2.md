# FEX-DE-VISUAL-V2 — visuelle Vorher/Nachher-Abnahme

| Feld | Wert |
|---|---|
| Task | FEX-DE-VISUAL-V2 |
| Datum | 2026-12-05 |
| Branch | `fex-de-visual-v2` |
| Basis-Commit | `48a1c434face53b17bab4a96d9a8c2ed770ea60c` |
| Benchmark | `wohngeld-mz-2023` |
| Paket | `reports/fex-de/handoff/2026-12-05-combined-v2` |
| Fixture | `57f4f3f9…` (8 Seiten, 0 AcroForm-Felder) |
| Vorher | `run-20261205-textnorm3` (Textnorm) |
| Nachher | `run-20261205-mask-textnorm` (Maske + Textnorm) |
| Bearbeitung | deepseek/deepseek-v4-flash |

## Ergebnis

| Reihe | Vorher | Nachher | Same-scorer-Delta |
|---|---:|---:|---:|
| **Scorer v2** (primär) | 243/306 = 79.41 % | 256/310 = 82.58 % | **+3.17 pp** |
| Legacy | 203/306 = 66.34 % | 207/310 = 66.77 % | +0.43 pp |

**Die 82,58 % sind Scorer-v2, nicht Legacy.** Legacy liegt nachher bei
66.77 %. Der ehrliche Fortschritt ist der
same-scorer-v2-Wert **+3.17 Punkte**; die 90-%-Schwelle
bleibt FAIL (7.42 Punkte Abstand).

Weitere Kennzahlen (Nachher): Checkbox 202/202
TP, FN 0, FP 0, Precision 1.000;
CER 1.387 %; Typ 145/6 =
4.14 % (5 cross-kind ownership); Export 8 Seiten,
830.878 B, SHA-256 `06b76de44016afdb23c7a2b93a054225b70df623705799d6371e5263887d88ad`.

## Grenzen

- Nur Checkbox-GT v2 (202 Quadrate); Nicht-Checkbox-Felder haben keine unabhängige
  Feld-GT und bleiben unverifiziert.
- Zwei Emulator-Screenshots zeigen nur App-Start und Import-UI, kein Feld-Review.
  Ein Feld-Screenshot wurde nicht aufgenommen und nicht simuliert.
- Keine Wiederholungsmessung, keine neuen Flutter-/Emulator-Tests in diesem Paket.
- Der Auftrag nennt für `run-20261204-label-words-r2` Legacy 201/306; dieser Lauf
  hat tatsächlich 185/289 = 0,6401. 201/306 gehört zu
  `run-20261204-combined-typefix2`. Beide Werte stehen im Manifest.

## Ausgaben

- `index.html` — statischer Bericht
- `summary.pdf` — 2 Seiten A4, SHA-256 `7ddd2ca6d5bcc25ba2abeb0e21d433fce88e4d18ad3ee4cb8772223a7810479b`
- `images/` — 16 Seiten-Overlays + 2 Emulator-Screenshots
- `manifest.json` — Provenienz, beide Scorer-Reihen, Tests, NOT_RUN, Defekte, SHA-256

Formular-PDFs (`Wohngeldantrag.pdf`, `wohngeld-export.pdf`) sind host-lokal und
nicht eingecheckt. `summary.pdf` ist das Berichtsartefakt.

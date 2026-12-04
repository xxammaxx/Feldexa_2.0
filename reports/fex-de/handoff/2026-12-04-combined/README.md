# FEX-DE visuelle Vorher/Nachher-Abnahme — 2026-12-04

Statisches, reproduzierbares Abnahmepaket für die FEX-DE-Formularerkennung.
Es vergleicht zwei Produktläufe auf dem exakt selben Fixture-PDF
(`57f4f3f9…`, 8 Seiten, 0 AcroForm-Felder):

- **Vorher**: `run-20261204-label-words-r2`
- **Nachher**: `run-20261204-combined-typefix2` (Basis-Commit `f596813`)

Beide werden gegen die Checkbox-GT v2 (202 Vektor-Quadrate) und den
PDF-Textlayer (`pdftotext -bbox-layout`) geprüft. Es wurden keine Editionen
gemischt.

## Inhalt

| Datei | Zweck |
|---|---|
| `index.html` | Statischer Bericht, kein JavaScript, kein Server, relative Bilder |
| `summary.pdf` | Druckbare Kurzfassung, genau 2 Seiten A4 |
| `images/wohngeld-before-p1..p8.png` | Overlays des Vorher-Laufs |
| `images/wohngeld-after-p1..p8.png` | Overlays des Nachher-Laufs |
| `manifest.json` | Provenienz, Kennzahlen, Tests, NOT_RUN, Defekte, SHA-256 |
| `generate.py` | Deterministischer Generator |
| `requirements.txt` | Python-Abhängigkeiten (Pillow, reportlab) |

## Farben

- **grün**: Checkbox-Treffer bei IoU ≥ 0,5 und Label stimmt mit Textlayer.
- **rot**: GT-Checkbox fehlt oder Label widerspricht dem Textlayer.
- **gelb**: Checkbox-Treffer, aber Label ohne Quelle oder ohne Label (unverifiziert).
- **blau**: Detektion ohne unabhängige Feld-GT (alle Nicht-Checkbox-Felder), neutral.

Keine Farbe stammt aus einer Produktaussage. Nicht-Checkbox-Felder bleiben
unverifiziert, auch wenn ihr Label zum Textlayer passt.

## Neu erzeugen

```sh
python3 generate.py
```

Der Generator braucht kein Netzwerk und nutzt `pdftoppm`, `pdfinfo`,
`pdftotext` (poppler-utils) sowie Pillow und reportlab. Das Fixture-PDF wird
nicht eingecheckt. Zwei aufeinanderfolgende Läufe sind byte-identisch.

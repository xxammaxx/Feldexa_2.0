# FEX-DE visuelle Vorher/Nachher-Abnahme V2 — 2026-12-05

Statisches, reproduzierbares Abnahmepaket für die FEX-DE-Formularerkennung.
Es vergleicht zwei Produktläufe auf dem exakt selben Fixture-PDF
(`57f4f3f9…`, 8 Seiten, 0 AcroForm-Felder):

- **Vorher**: `run-20261205-textnorm3` (Textnorm)
- **Nachher**: `run-20261205-mask-textnorm` (Maske + Textnorm)

Basis-Commit `48a1c43` (main). Beide Läufe werden gegen die Checkbox-GT v2
(202 Vektor-Quadrate) und den PDF-Textlayer (`pdftotext -bbox-layout`) geprüft.
Es wurden keine Editionen gemischt.

## Zwei Scorer-Reihen

Das Paket weist **beide** Reihen aus:

- **Scorer v2** (primär): 79,41 % → 82,58 %, same-scorer **+3,17 Punkte** (243/306 → 256/310).
- **Legacy**: 66,34 % → 66,77 %, same-scorer +0,43 Punkte (203/306 → 207/310).

Die 82,58 % sind **Scorer-v2, nicht Legacy**. Werte aus verschiedenen Reihen
dürfen nicht als Fortschritt verglichen werden.

## Inhalt

| Datei | Zweck |
|---|---|
| `index.html` | Statischer Bericht, kein JavaScript, kein Server, relative Bilder |
| `summary.pdf` | Druckbare Kurzfassung, genau 2 Seiten A4 |
| `images/wohngeld-before-p1..p8.png` | Overlays des Vorher-Laufs |
| `images/wohngeld-after-p1..p8.png` | Overlays des Nachher-Laufs |
| `images/emulator-splash.png` | Emulator-5554, App-Start (keine Feldprüfung) |
| `images/emulator-import.png` | Emulator-5554, „Meine Dokumente“/PDF-Import (keine Feldprüfung) |
| `manifest.json` | Provenienz, beide Kennzahlenreihen, Tests, NOT_RUN, Defekte, SHA-256 |
| `generate.py` | Deterministischer Generator |
| `requirements.txt` | Python-Abhängigkeiten (Pillow, reportlab) |

## Farben

- **grün**: Checkbox-Treffer bei IoU ≥ 0,5 und Label stimmt mit Textlayer (Scorer v2).
- **rot**: GT-Checkbox fehlt oder Label widerspricht dem Textlayer.
- **gelb**: Checkbox-Treffer, aber Label ohne Quelle oder ohne Label (unverifiziert).
- **blau**: Detektion ohne unabhängige Feld-GT (alle Nicht-Checkbox-Felder), neutral.

Keine Farbe stammt aus einer Produktaussage. Nicht-Checkbox-Felder bleiben
unverifiziert, auch wenn ihr Label zum Textlayer passt.

## Emulator-Evidenz

Die zwei Screenshots belegen nur App-Start und Import-UI auf `emulator-5554`.
Sie sind **kein Feld-Review**. Ein Feld-Screenshot wurde nicht aufgenommen und
nicht simuliert; die Seitenbilder sind PDF-Overlays, keine Gerätefotos.

## Neu erzeugen

```sh
python3 generate.py
```

Der Generator braucht kein Netzwerk und nutzt `pdftoppm`, `pdfinfo`,
`pdftotext` (poppler-utils) sowie Pillow und reportlab. Das Fixture-PDF und das
Export-PDF werden nicht eingecheckt. Zwei aufeinanderfolgende Läufe sind
byte-identisch.

`summary.pdf` ist das generierte Berichtsartefakt. Die Formular-PDFs
(`Wohngeldantrag.pdf`, `wohngeld-export.pdf`) bleiben host-lokal und werden
nicht committet.

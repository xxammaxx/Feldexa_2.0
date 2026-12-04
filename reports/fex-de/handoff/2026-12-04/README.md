# FEX-DE visuelle Abnahme — 2026-12-04 (korrigiert)

Statisches, reproduzierbares Abnahmepaket für die FEX-DE-Formularerkennung.
Es vergleicht den eingefrorenen Wohngeld-Lauf `04-refix2` mit der Checkbox-GT v2
(202 Vektor-Quadrate) für das exakt selbe Fixture-PDF (`57f4f3f9…`) und prüft
Label-Korrektheit mit dem PDF-Textlayer-Verfahren des offiziellen Scorers.
Bafög ist als zweite Familie vorhanden, aber ohne Produktlauf und deshalb
ehrlich als `BLOCKED_GT` markiert.

## Korrektur gegenüber e0e59d4

Die frühere Fassung überlagerte eine 385-Feld-GT aus dem interaktiven PDF
`35a760c0…` (387 AcroForm-Felder) auf das Fixture `57f4f3f9…`
(0 AcroForm-Felder). Das sind verschiedene Wohngeld-Editionen; die Overlays
waren falsch ausgerichtet. Diese Fassung verwendet ausschließlich:

- das exakte Fixture-PDF mit sha256 `57f4f3f9…`;
- `checkbox-gt-v2-corrected.json` (202 Quadrate, exakt dieses Fixture);
- `pdftotext -bbox-layout` auf demselben Fixture für die Labelzuordnung,
  mit denselben Fold-/Containment-Regeln wie
  `tools/metrics/wohngeld_qualification.dart`.

## Inhalt

| Datei | Zweck |
|---|---|
| `index.html` | Statischer Bericht, kein JavaScript, kein Server, relative Bilder |
| `summary.pdf` | Druckbare Kurzfassung, genau 2 Seiten A4 |
| `images/wohngeld-p1..p8.png` | Overlays: dünn blau = Detektion ohne Feld-GT; grün/gelb/rot = Checkbox-GT-Quadrat mit Textlayer-Labelabgleich; rot gestrichelt = GT-Quadrat ohne Detektion |
| `images/bafoeg-p1-gt-only.png` | GT-only-Seite für Bafög; keine Produktbewertung |
| `manifest.json` | Provenienz, Kennzahlen, Tests, NOT_RUN, offene Defekte, SHA-256 aller Artefakte |
| `generate.py` | Deterministischer Generator |
| `requirements.txt` | Python-Abhängigkeiten (Pillow, reportlab) |

## Neu erzeugen

```sh
python3 generate.py
```

Der Generator nutzt standardmäßig die Pfade dieses Arbeitsbereichs
(`run-tscn02hu`) und braucht kein Netzwerk. Das Fixture-PDF wird nicht
eingecheckt.

## Abhängigkeiten

- **Pillow** — Overlay-Zeichnung auf den gerenderten Seiten.
- **reportlab** — echte zweistufige Vektor-PDF-Kurzfassung.
- **poppler-utils** (`pdftoppm`, `pdfinfo`, `pdftotext`) — Seitenrendering,
  PDF-Seitenzahlnachweis und Textlayer-Extraktion.

## Determinismus und Prüfungen

Zwei aufeinanderfolgende Läufe erzeugen byte-identische Dateien. Das PDF
verwendet `invariant=1` (keine Zeitstempel), die PNGs enthalten keine
zeitbezogenen Metadaten, und der Generator schreibt keine Wanduhr-Zeit in
HTML oder Manifest. Das Manifest enthält SHA-256 für jede Datei.

## Evidenzgrenzen

- Die Checkbox-GT v2 enthält nur Quadrate, keine Feldlabels. Label-Korrektheit
  wird deshalb gegen den PDF-Textlayer geprüft, nicht gegen gespeicherte
  Feldlabels.
- Text-, Datums-, Zahlen-, Mehrzeilen- und Signaturfelder haben keine
  unabhängige Feld-GT. Sie bleiben blau und **unverifiziert**, auch wenn ihr
  Label zum Textlayer passt.
- Ein Checkbox-Treffer ohne Label ist gelb und unverifiziert.
- Es wurde kein Flutter-Test, kein Emulator- und kein Post-Fix-Lauf
  ausgeführt. Die Bilder zeigen den eingefrorenen Lauf `04-refix2`.
- Das Quell-PDF und `summary.pdf` bleiben host-lokal; das Quell-PDF wird
  nicht eingecheckt.

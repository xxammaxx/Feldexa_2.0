# FEX-DE visuelle Abnahme — 2026-12-04

Statisches, reproduzierbares Abnahmepaket für die FEX-DE-Formularerkennung.
Es vergleicht zwei eingefrorene Wohngeld-Läufe mit der committeten
385-Feld-Ground-Truth und zeigt die Abweichungen als farbige Overlays.
Bafög ist als zweite Familie vorhanden, aber ohne Produktlauf und deshalb
ehrlich als `BLOCKED_GT` markiert.

## Inhalt

| Datei | Zweck |
|---|---|
| `index.html` | Statischer Bericht, kein JavaScript, kein Server, relative Bilder |
| `summary.pdf` | Druckbare Kurzfassung, genau 2 Seiten A4 |
| `images/wohngeld-p1..p8.png` | Overlays der Originalseiten: Blau = Detektion, Grün/Gelb/Rot = Labelzuordnung gegen GT, rot gestrichelt = GT-Feld ohne Detektion |
| `images/bafoeg-p1-gt-only.png` | GT-only-Seite für Bafög; keine Produktbewertung |
| `manifest.json` | Commit, Benchmark, Kennzahlen, Tests, NOT_RUN, offene Defekte, SHA-256 aller Artefakte |
| `generate.py` | Deterministischer Generator |
| `requirements.txt` | Python-Abhängigkeiten (Pillow, reportlab) |

## Neu erzeugen

```sh
python3 generate.py
```

Optionen überschreiben die Host-Pfade, z. B.:

```sh
python3 generate.py \
  --baseline-run  <...>/wohngeld-run.json \
  --current-run   <...>/wohngeld-run.json \
  --gt-dir        <...>/2026-12-04-fex-de-gt \
  --wohngeld-pdf  <...>/Wohngeldantrag.pdf
```

Der Generator nutzt standardmäßig die Pfade dieses Arbeitsbereichs
(`run-tscn02hu`) und braucht kein Netzwerk.

## Abhängigkeiten

- **Pillow** — Overlay-Zeichnung auf den gerenderten Seiten.
- **reportlab** — echte, zweistufige Vektor-PDF-Kurzfassung. Eine
  HTML-zu-PDF-Kette (Browser, wkhtmltopdf, weasyprint) ist auf diesem Host
  nicht installiert; reportlab ist die kleinste belastbare Lösung.
- **poppler-utils** (`pdftoppm`, `pdfinfo`) — Seitenrendering und
  PDF-Seitenzahlnachweis.

Installation in einer beliebigen Python-Umgebung:

```sh
python3 -m pip install -r requirements.txt
```

## Determinismus

Zwei aufeinanderfolgende Läufe erzeugen byte-identische Dateien. Das PDF
verwendet `invariant=1` (keine Zeitstempel), die PNGs enthalten keine
Metadaten mit Zeitbezug, und der Generator schreibt keine Wanduhr-Zeit in
HTML oder Manifest.

## Evidenzgrenzen

- Die GT wurde aus dem interaktiven Corpus-PDF extrahiert
  (`35a760c0…`); die Produktläufe nutzten die Druckversion
  (`57f4f3f9…`). Beide haben 8 Seiten und dasselbe Layout, sind aber nicht
  byte-identisch. Die Überlagerung wurde auf Seite 1 visuell geprüft.
- Die Zuordnung folgt `field_metrics.dart`: IoU ≥ 0,5, gierig 1:1.
  Felder mit IoU 0,40–0,49 gelten als fehlend.
- Die Checkbox-GT v2 (202 Quadrate) und die Papier-GT (385 Felder) haben
  verschiedene Nenner und werden nicht gemischt.
- Es wurde kein Flutter-Test, kein Emulator- und kein Post-Fix-Lauf
  ausgeführt. Die Bilder zeigen den Pre-Fix-Layoutkandidaten.
- Das Quell-PDF und `summary.pdf` bleiben host-lokal; das Quell-PDF wird
  nicht eingecheckt.

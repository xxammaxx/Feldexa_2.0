# FEX-DE-VISUAL-REFRESH — Vorher/Nachher-Abnahme

- **Status**: COMPLETED
- **Datum**: 2026-12-04
- **Branch**: `fex-de-visual-refresh`
- **Basis-Commit**: `f596813f337f6b958d31e61f9cedd6697aec9b4e`
- **Benchmark**: `wohngeld-mz-2023`
- **Paket**: `reports/fex-de/handoff/2026-12-04-combined/`
- **Fixture**: `57f4f3f9…` (8 Seiten, 0 AcroForm-Felder, in beiden Läufen byte-identisch)

## Ergebnis

Die visuelle Vorher/Nachher-Auswertung ist erstellt. Beide Produktläufe wurden
gegen dieselbe Checkbox-GT v2 (202 Quadrate) und denselben PDF-Textlayer
(`pdftotext -bbox-layout`) geprüft. Die Label-Genauigkeit steigt von
**64.01 %** auf **65.69 %** (+1.67 Punkte) und bleibt damit **unter der Schwelle
90 %**. Das Gate bleibt **FAIL**. Checkbox-Erkennung und Export bleiben stabil:
202/202 GT-Quadrate bei IoU ≥ 0.5, Precision 1.000, CER 1.39 %, 8 Seiten
Export in beiden Läufen verifiziert.

## Kennzahlen

| Kennzahl | Vorher `label-words-r2` | Nachher `combined-typefix2` | Delta |
|---|---:|---:|---:|
| Verdikt | FAIL | FAIL | unverändert |
| Vorschläge | 337 | 361 | +24 |
| mit Label | 289 | 306 | +17 |
| Label-Coverage | 85.76 % | 84.76 % | −0.99 Punkte |
| Label-Genauigkeit | 64.01 % | 65.69 % | +1.67 Punkte |
| matched / mismatched / noSource | 185 / 104 / 0 | 201 / 105 / 0 | +16 / +1 / 0 |
| Checkbox GT / TP / FN / FP | 202 / 202 / 0 / 0 | 202 / 202 / 0 / 0 | stabil |
| Checkbox Recall / Precision | 1.000 / 1.000 | 1.000 / 1.000 | stabil |
| Typ stark / Abweichungen | 142 / 1 | 139 / 1 | 0.0070 → 0.0072 |
| OCR CER | 1.3867 % | 1.3867 % | unverändert |
| Export verifiziert / Seiten | ja / 8 | ja / 8 | stabil |

Visuelle Checkbox-Farben (nur GT-Quadrate, aus Textlayer und Laufdaten):

| Lauf | grün | gelb | rot | blau (ohne Feld-GT) |
|---|---:|---:|---:|---:|
| Vorher | 163 | 7 | 32 | 135 |
| Nachher | 161 | 8 | 33 | 159 |

Drei Checkbox-GT-Quadraten ändern den Status:

- `c-p1-026`: grün → rot, Label `ja` → `ia` (OCR-Fehler).
- `c-p2-056`: grün → rot, Label `ja` → `ija` (OCR-Fehler).
- `c-p4-128`: rot → gelb, Label `nein` → kein Label.

Sechs weitere Quadrate ändern nur den Labeltext bei gleichem Status. Die
Gesamtzahl passender Labels steigt, aber zwei Checkbox-Labels regressieren.

## Erzeugte Artefakte

| Artefakt | Pfad | SHA-256 |
|---|---|---|
| HTML-Bericht | `reports/fex-de/handoff/2026-12-04-combined/index.html` | `43d96e6e56b2c57ed14157f279ab0d53fa5fb5f15ec727dbcb4f7060f71a8dfd` |
| Summary-PDF | `reports/fex-de/handoff/2026-12-04-combined/summary.pdf` | `aa425ca21fd079dddc526d4fb05e085bf3909f542e063e14980c591b49950604` |
| Manifest | `reports/fex-de/handoff/2026-12-04-combined/manifest.json` | `b5975287261955dfa235e37bea5c7652065fde3d9a0514be59ea1c6bbe714e87` |
| Generator | `reports/fex-de/handoff/2026-12-04-combined/generate.py` | `b883265ddb7f717e701a6b2c0d8519952cb0a4432382ea93e94c15fcb4b40c15` |
| Bilder | `reports/fex-de/handoff/2026-12-04-combined/images/` | 16 PNG (8 vorher, 8 nachher) |

`summary.pdf`: **2 Seiten** (`pdfinfo`), 1,281,414 Bytes. Das Fixture-PDF und
das Export-PDF sind **nicht** eingecheckt; `summary.pdf` ist ein Berichtsartefakt,
kein Formular-PDF.

## Provenienz

- Vorher: `reports/t403/run-20261204-label-words-r2` — `TEST_EXIT:0`, `MARKERS_COMPLETE`, `SCORING_EXIT:1`.
- Nachher: `reports/t403/run-20261204-combined-typefix2` — `TEST_EXIT:0`, `MARKERS_COMPLETE`, `SCORING_EXIT:1`.
- Gerät: `emulator-5554`, AVD `T025_Pixel7_API35_KVM_20261115`, API 35, Evidenzklasse `EMULATOR`.
- **Kein Live-Emulator-Screenshot aufgenommen.** Alle Bilder sind deterministische
  PDF-Overlays mit `pdftoppm`, keine Gerätefotos oder Bildschirmaufnahmen.
- In diesem Paket wurde kein Flutter-, Emulator- oder Gerätelauf gestartet.

## Prüfungen

- Zwei Generatorläufe: 22 Dateien verglichen, **0 Unterschiede**, byte-identisch.
- `pdfinfo`: **2 Seiten** (≤ 2).
- 16 Bildpfade im HTML vorhanden und auflösbar.
- HTML ohne `<script>`, ohne Server, relative Pfade.
- Alle Artefakt-SHA-256 im Manifest stimmen mit den Dateien überein.
- Labelzähler beider Läufe stimmen mit `wohngeld-qualification.json` überein.
- Checkbox-TP/FN beider Läufe stimmen mit der Qualification überein (202/0).
- Beide PDFs haben denselben Fixture-Hash `57f4f3f9…`.
- Nur `summary.pdf` liegt als PDF im Paket; Formular-PDFs bleiben host-lokal.

## Offene Defekte / Blocker

- Label-Gate FAIL: 65.69 % < 90 %.
- Coverage sinkt um 0.99 Punkte, weil Vorschläge (+24) stärker wachsen als Labels (+17).
- 33 von 202 gematchten Checkbox-Feldern tragen ein Label, das dem Textlayer widerspricht (vorher 32).
- Zwei Checkbox-Labels regressieren grün → rot durch OCR-Fehler (`ja` → `ia`/`ija`).
- Nicht-Checkbox-Felder (159 nachher, 135 vorher) haben keine unabhängige Feld-GT und bleiben blau/unverifiziert.
- Keine Wiederholungsmessung; kein Kausalanspruch pro Commit.

## NOT_RUN

- Flutter-Unit-/Integrationstests.
- Emulator- oder Endgerätelauf; Live-Screenshot.
- Wiederholungsmessung der beiden Läufe.
- Produktlauf für Bafög oder eine dritte Familie.
- Neuberechnung von OCR oder Export.
- Unabhängige menschliche Sichtprüfung.

## Produktreife

Checkbox-Erkennung und Export sind belastbar und über beide Läufe stabil.
Die automatische Labelzuordnung ist **nicht produktionsreif**: 65.69 % statt
90 %, 33 Checkbox-Felder mit falschem Label, und zwei Checkbox-Labels
verschlechtern sich durch OCR-Fehler. Der Gesamttrend ist leicht positiv
(+1.67 Punkte), reicht aber nicht für eine Freigabe. Textfelder bleiben ohne
unabhängige GT unverifiziert. Freigabe nur mit manueller Prüfung.

## Reproduktion

```sh
cd reports/fex-de/handoff/2026-12-04-combined
python3 generate.py
```

Abhängigkeiten: Pillow, reportlab, poppler-utils (`pdftoppm`, `pdfinfo`,
`pdftotext`). Kein Netzwerk. Das Fixture-PDF bleibt host-lokal und wird nicht
eingecheckt.

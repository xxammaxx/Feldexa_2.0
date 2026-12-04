# FEX-DE-SCAN-QUALITY — P1 realistic scan/photo robustness

| Feld | Wert |
|---|---|
| Task | `FEX-DE-SCAN-QUALITY` |
| Status | **DONE** |
| Branch @ Head | `fex-de-scan-quality@b91363d` (Code-Commit `b91363d`; der Report-Commit folgt auf dem Branch) |
| Basis | `085d903` |
| Worktree | `run-tscn02hu/worktrees/fex-de-scan-quality` |
| Provider | `deepseek/deepseek-v4-flash` |
| Produktcode | 3 allgemeine Preprocessing-/Detektor-Korrekturen |
| Testsuite | `packages/feldexa_recognition/test/scan_quality_robustness_test.dart` (13 Tests) |

## Ergebnis

Die bestehende Produktionskette (`FormFieldMaskBuilder.build` → `FormFieldDetector.detect`)
wurde unter realistischen Scanbedingungen gemessen: 150/200/300 dpi, Rotationen
±1°/±3°, Shear/Perspektive, ungleichmäßige Beleuchtung, Schatten, Vignettierung,
ausgebrochene/fade Linien, Raster-Dropout, JPEG 40/70, farbige Hintergründe und
Kontrastverhältnisse 1,1:1 bis 2,3:1. Die synthetischen Transformationen ergänzen
die committeten Fixtures und echten Scans; sie ersetzen sie nicht.

Drei beobachtete Defekte wurden reproduziert; zwei allgemeine Korrekturen beheben sie:

1. **Fragmentierte Linien erzeugten Feld-Flut.** Bei 12 % Raster-Dropout zerfiel
   eine 300 pt-Regel in 17 kurze Regelkomponenten; jede wurde als eigener
   Unterstrich-Feldband emittiert (12 falsche Felder, 0/4 Treffer). Fix:
   `lineGapBridgePx` von 2 auf 4 px (≈1,9 pt bei 150 dpi, ≈1,0 pt bei 300 dpi).
   Messung danach: 2 Regeln wieder je eine Komponente, 3/4 Felder, 0 falsche.
2. **Rahmen-Slivers im AABB kleiner Rotationen.** Bei +1° Rotation lag der
   1,2 pt-Rahmen eines gerahmten Feldes teilweise in der achsenparallelen
   Bounding-Box des weißen Innenraums; die Innen-Tintenquote überschritt 12 %
   und das Feld wurde verworfen. Fix: Der Detektor zählt Tinte, die
   4-zusammenhängend mit dem Bounding-Box-Rand ist, nicht als Innen-Tinte.
   Gedruckter Inhalt im Feldinneren berührt den Rand nicht und zählt weiter.
   Messung danach: ±1° und ±3° finden alle 5/5 Felder.
3. **Derselbe Rahmen-Effekt verwarf den gerahmten Kasten bei 8 % Dropout.**
   Fix 2 behebt auch das: der 300 × 40 pt-Kasten bleibt erhalten
   (4/4 Felder bei 8 %).

Nicht geändert: `openFrameReconstruction` bleibt standardmäßig aus; ein stark
zerbrochener geschlossener Rahmen wird deshalb nicht rekonstruiert (siehe Reste).

## Messwerte / Toleranzhüllen

Bewertung: gierige 1:1-Zuordnung, IoU ≥ 0,5; IoU und Mittelpunktdifferenz gegen
die mit derselben Transformation abgebildeten GT-Rechtecke. „Assert" ist die im
Test erzwungene Untergrenze, „gemessen" der tatsächlich beobachtete Extremwert.

| Bedingung | Felder | IoU assert / gemessen | Mittelpunkt assert / gemessen |
|---|---|---|---|
| Farbe, 150 dpi | 5/5 | ≥0,85 / 0,899 | ≤1,0 / 0,50 pt |
| Farbe, 200 dpi | 5/5 | ≥0,85 / 0,890 | ≤1,0 / 0,23 pt |
| Farbe, 300 dpi | 5/5 | ≥0,85 / 0,927 | ≤1,0 / 0,13 pt |
| Hintergründe ocker/navy/grün, 200 dpi | 5/5 | ≥0,85 / 0,890 | ≤1,0 / 0,23 pt |
| Rotation ±1°, ±3° | 5/5 | ≥0,85 / ≈0,91–0,97 | ≤2,0 / ≤1,4 pt |
| Shear 0,02; 0,035/0,01; Perspektive 0,98/1,02; Rotation+Shear | 5/5 | ≥0,80 / 0,89–0,99 | ≤2,5 / ≤0,5 pt |
| Gradient, Vignette, Schatten 0,75/0,60/0,50, Gradient+Vignette | 5/5 | ≥0,85 / 0,890 | ≤1,5 / 0,23 pt |
| Monochrom 150 / 200 dpi | 4/4 | ≥0,80 / 0,861 / 0,912 | ≤2,0 / 0,58 / 0,96 pt |
| 8 % Raster-Dropout | 4/4 | ≥0,80 / ≈0,83–0,98 | ≤2,0 / ≤1,0 pt |
| 12 % Raster-Dropout | 3/4 (8-pt-Checkbox verloren) | ≥0,80 / ≈0,83–0,98 | ≤2,0 / ≤1,0 pt |
| Fade Regeln grau 120 auf Papier 250 | 4/4 | ≥0,80 / 0,86–0,91 | ≤2,0 / ≤1,0 pt |
| JPEG q70 und q40, Farbe | 5/5 | ≥0,85 / 0,890 | ≤1,5 / 0,23 pt |
| JPEG q70 und q40, monochrom | 4/4 | ≥0,80 / 0,912 | ≤2,0 / 0,96 pt |
| Kontrast ≥1,3:1 (Grau 180) | 5/5 | ≥0,85 / 0,890 | ≤1,5 / 0,23 pt |
| Ocker-Blend ≥1,64:1 | 5/5 | ≥0,85 / 0,890 | ≤1,5 / 0,23 pt |
| Kontrast 1,10:1 (unter der photometrischen Schwelle) | 1/5 strukturell | — | keine falschen Felder |

Jeder Szenariotest prüft zusätzlich: `falseNegatives == 0`, `falsePositives == 0`
(außer der dokumentierten 12-%-Hülle), exakte Feldanzahl, erhaltene Label-Tinte
(mindestens 2 von 6 Glyphenblöcken je Label) und dass kein Label-Mittelpunkt als
Feldmaske gilt. Ein Determinismustest baut Maske und Detektion für ein
JPEG-60-plus-Schatten-Bild zweimal und vergleicht Fingerprint, Pixelfuffer und
Detektions-JSON.

## Änderungen am Produktcode

| Datei | Änderung |
|---|---|
| `packages/feldexa_recognition/lib/src/form_field_mask.dart` | `FormFieldMaskConfig.lineGapBridgePx` 2 → 4; Dokumentation der pt-Äquivalente |
| `packages/feldexa_recognition/lib/src/form_field_detector.dart` | `_borderConnectedInk` + Ausschluss randverbundener Tinte von der Innen-Tintenquote; native PDF-Rechtecke unverändert |

Keine Koordinaten, keine Form-IDs, keine form-spezifischen Regeln, keine
Testabschwächung. Alle 568 bestehenden Recognition-Tests bleiben grün.

## Neue Testartefakte

- `packages/feldexa_recognition/test/scan_quality_robustness_test.dart` — 13 Tests.
- `packages/feldexa_recognition/test/support/scan_degradation.dart` — deterministische
  Rotation/Shear/Perspektive (physikalisch, seitentreu), Beleuchtung, Schatten,
  Vignette, Dropout, JPEG-Roundtrip, WCAG-Kontrastrechnung, GT-Transformation und
  gierige 1:1-Bewertung.

## Dependency-Hinweis

`image: 4.12.0` ist neu als **dev_dependency** von `feldexa_recognition` für den
JPEG-Roundtrip der Degradationsfixtures eingetragen. Die Version stand bereits
transitiv in `pubspec.lock` (auch direkte App-Abhängigkeit), Lizenz MIT
(`image-4.12.0/LICENSE`); Runtime-Code, Produktabhängigkeiten und Lockfile sind
unverändert. Der Roundtrip läuft ausschließlich in Tests.

## Exakte Befehle

```bash
cd packages/feldexa_recognition && /home/xxammaxx/flutter/bin/flutter test
cd packages/feldexa_application && /home/xxammaxx/flutter/bin/flutter test
cd /home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/worktrees/fex-de-scan-quality
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tools/repo -p 'test_*.py' -v
/home/xxammaxx/flutter/bin/flutter analyze
/home/xxammaxx/flutter/bin/cache/dart-sdk/bin/dart format --output=none --set-exit-if-changed .
```

Ergebnisse: Recognition **581 passed**, Application **224 passed**, Guards **19 OK**,
Analyze **No issues found (19.1 s)**, Format **424 files, 0 changed**.

## Reste / Grenzen

1. **Fade Tinte über Grau 128** liegt außerhalb der Tintenkarte
   (`inkLuminanceCeiling = 128`). Grau 120 auf Papier 250 wird erkannt, Grau 150
   nicht. Eine Anhebung der Schwelle wurde gemessen und verworfen: sie verliert
   weiße Felder in Schatten (Gain 0,5: 3/5 Felder verloren), weil Schattenpapier
   und fade Tinte beide mittelgrau sind. Eine saubere Lösung braucht eine lokale
   Hintergrundschätzung; das ist nicht Teil dieser Task.
2. **Schatten/Vignette:** Die Felder werden gefunden, aber die Tintenkarte
   übererfasst den abgedunkelten Hintergrund (bei Gain 0,6: 975.293 von 3,87 Mio.
   Pixeln), die Evidenz wird `mixed`/`ambiguousBackground`, und eine Checkbox im
   Schatten wird als Text klassifiziert. Geometrie, Recall und Precision bleiben
   korrekt; als gemessene Grenze dokumentiert.
3. **18 % Dropout** liegt außerhalb der Hülle: Regelfragmente erzeugen ein
   zusätzliches Band. 8 % (4/4) und 12 % (3/4, 8-pt-Checkbox verloren) sind die
   belegte Hülle; `openFrameReconstruction` bleibt aus.
4. **Rotation wird nicht entzerrt** (Maskenvertrag: Renderer-Aufgabe). Die
   Toleranzen gelten für die achsenparallele Hülle der rotierten GT; größere
   Winkel als ±3° wurden nicht gemessen.
5. Synthetische Transformationen sind kein Ersatz für echte Scans/Fotos.

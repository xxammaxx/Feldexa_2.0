# T389G — synthetische Farb-Korpusfixture `sf-006` (2026-11-29)

- **Evidenzklasse**: `NONE` (Host: Generator, Host-Tests, statische PDF-Prüfung).
  Keine Browser-, Emulator- oder Geräte-Evidenz; keine PASS-A/B-Messung wird als
  ausgeführt behauptet.
- **Task**: T389G, Voraussetzung für die Farb-A/B-Messung in T389F.
- **Fixture**: `sf-006`, Katalog `fixtures-1.2.0`.
- **Basis/Head der Korrekturrunde**: `9195678a` + Arbeitsstand dieses Reports.
- **Bericht ersetzt**: die Lieferbehauptung aus PR #398 (Review A/B,
  `2026-11-29-t389g-a-9195678.md` und `-b-9195678.md`).

## Lieferumfang

`sf-006` ist ein zweiseitiges A4-Formular (Portrait, `/Rotate 0`) mit:

- ockerfarbenem Header-Band `#C8A24A` (200,162,74) und gedämpftem
  Sektion-Band `#B89242` (184,146,66) auf weißem Papier;
- elf rahmenlosen weißen Eingabeflächen (Text, Datum mit `TT.MM.JJJJ`-Maske,
  Zahl, drei Checkboxen, Unterschrift, Mehrzeiler, Aktenzeichen);
- einer Hinweisbox `#F0F0F0` mit ockerfarbenem `RG`-Rahmen;
- einer neutralen mittelgrauen Tabellenkopfzeile `#999999` mit dunklem Text;
- sichtbaren `SIMULATED`-Markern in Masthead und Fußzeile.

Erzeugt wird das Fixture ausschließlich durch
`tools/corpus/synthetic/generate.dart` aus
`tools/corpus/synthetic/fixtures.dart` und `pdf_writer.dart`. Die
Kanonisch-, `web/`- und `tools/corpus/synthetic/`-Kopien sind byte-identisch.

## Design-Constraints (im Repo verifizierbar)

Die Zahlen sind aus dem committeten PDF und den PASS-A-Defaults in
`packages/feldexa_recognition/lib/src/color_field_inventory.dart` prüfbar; die
PASS-B-Dunkelbandschwelle ist Rec.601-Luminanz 140 (strikter `<`-Vergleich).
Dieselbe Tabelle steht in `tools/corpus/synthetic/README.md`.

| Constraint | Wert in `sf-006` |
| --- | --- |
| Weißer Papierrand | 36 pt rundum; Header-Band `x = 36…559,28`, `y = 36…344` |
| Kohärentes Farb-Header-Band | Header `#C8A24A` deckt 30,2 % des A4-Innenraums nach Abzug der weißen Felder; chromatische Formfläche 43,3 % (S. 1) / 35,0 % (S. 2), über der 25-%-Grenze, Kohärenz 98,7 % / 99,0 % |
| Farb-Cluster | Sektion-Band `#B89242` liegt 24 RGB-Einheiten vom Header entfernt, innerhalb der 48-RGB-Clusterdistanz |
| Rahmenlose weiße Felder auf Farbe | Alle 11 GT-Flächen sind `#FFFFFF`-`fillRect`-Flächen ohne Stroke und liegen in einem Ocker-Band; PASS-A-Ringfilter und PASS-B-Feldmaskierung greifen |
| Mittelgraue Rohzelle | Tabellenkopf `#999999` (Luminanz 153) mit dunklem Text; über 140 (kein Dunkelband) und unter 170 (keine Lichtmaske) |
| Dark-Band-Lücke | Header-Luminanz 163 und Sektion-Band 148 liegen 23 bzw. 8 Stufen über 140; keine Fläche ist dunkler als 140, daher bleibt PASS B (`< 140`) uninvertiert |
| Hinweisbox | `#F0F0F0`, 110 pt hoch, 0,8-pt-Ockerrahmen über `strokeRect`; alle fünf Notizzeilen enden bei 638,8 pt innerhalb der Unterkante 640 pt |
| Sichtbarer Marker | `SIMULATED` in Masthead und Fußzeile beider Seiten |

`fillRect` emittiert `rg` (Nonstroking-Füllung); `strokeRect` emittiert `RG`
(Stroking-Farbe) und klammert den Zustand in `q … S Q`. Beide Rahmen des
Fixtures rendern damit ocker statt PDF-Default-Schwarz.

## Ground Truth und Expected OCR

| Prüfung | Befund |
| --- | --- |
| GT-Felder | 11 Rechtecke: `p0-familienname`, `p0-vorname`, `p0-geburtsdatum` (`date`, `TT.MM.JJJJ`), `p0-geburtsort`, `p0-betrag` (`number`), drei `checkbox`, `p0-unterschrift` (`signature`), `p1-bemerkung` (`multiline`), `p1-aktenzeichen`; IDs eindeutig, Typen im erlaubten Satz, alle Rects innerhalb A4 |
| Expected OCR | 2 Seiten, **54 Blöcke** (28 + 26), sortiert nach `(y, x)`, alle innerhalb der Seite; jedes GT-Label ist als exakter Block vorhanden |
| Seiten/Metadaten | 2 Seiten A4 595,28 × 841,89 pt, `/Rotate 0`, feste `/ID` `FELDEXAFIXTURE01`, kein `/CreationDate`, `/ModDate`, `/Producer`, `/Creator` |
| PII/Rechte | `containsPersonalData: false`; fiktive Inhalte (`Musterstadt`, `Musteramt für Bürgerdienste`); Base-14 Helvetica, kein eingebettetes TTF |

## Determinismus, Kopien, Hashes

| Datei | Größe | SHA-256 |
| --- | --- | --- |
| `sf-006.pdf` (kanonisch, `web/`, `tools/corpus/synthetic/`) | 7.343 B | `132be62aa696e492e9296754bf82823707fe7a87dcf0535db554ce648aed2fae` |
| `sf-006.expected-ocr.json` (kanonisch, `web/`) | 31.506 B | `f969f91380623c10dd19968035455c371da3faf213cc3a74a352ec40477355a8` (unverändert) |
| `catalog.json` (kanonisch, `web/`) | 54.397 B | `cb232e59292b06831c648e6948fa0299dff5cd51d76d380f1267c9a30c075e38` |

- Bestehende Pins unverändert: `sf-001` `22c939cc…`, `sf-004` `009c3bab…`,
  `sf-005` `671dd6b8…`; der Katalogvergleich der Einträge `sf-001`…`sf-005`,
  `sf-protected`, `sf-truncated`, `sf-not-a-pdf` gegen `9195678a` ist
  byte-gleich (nur `sf-006` und die Katalogreihenfolge ändern sich).
- Katalogreihenfolge: `sf-001, sf-002, sf-003, sf-004, sf-005, sf-006,
  sf-protected, sf-truncated, sf-not-a-pdf`; `fixtureCount` 9.

## Korrekturen dieser Runde

1. **Katalogreihenfolge (P1).** `buildFormFixtures()` liefert wieder nur
   `sf-001`…`sf-004`; `sf-006` wird über `buildColourFormFixture()` **nach**
   dem T263-Block `sf-005` angehängt. Die drei Browser-/Integrationstests und
   der VM-Test in `synthetic_fixtures_test.dart` erwarten jetzt exakt diese
   Reihenfolge.
2. **`strokeRect`-Farbe (P2).** Der Writer emittiert die Stroking-Farbe `RG`
   statt `rg` und klammert `q … S Q`; das Fixture enthält zwei ockerfarbene
   Rahmen (`0.7216 0.5725 0.2588 RG 0.8 w … re S Q`) und keinen Stroke mit der
   Füllfarbe. Ein Stream-Test in `synthetic_fixtures_test.dart` sichert das.
3. **Sektion-Band-Luminanz (Review A P3).** `#B08A3C` (L 140, exakt auf der
   Schwelle) → `#B89242` (L 148, 24 RGB vom Header). Damit liegt die
   dokumentierte Dark-Band-Lücke tatsächlich vor.
4. **Hinweisbox (P3).** Höhe 100 → 110 pt (`fillRect` und `strokeRect`), damit
   die letzte Notizzeile (Blockende 638,8 pt) innerhalb der Unterkante 640 pt
   bleibt. GT-Felder und OCR sind davon unberührt.
5. **Fixture-Zahl (P2).** `simulated_browser_test.dart` erwartet 9 statt 8
   Fixtures (T028-Evidenz-Lane).
6. **Traceability.** Die Design-Constraints stehen jetzt im Repo
   (`tools/corpus/synthetic/README.md`, `PROVENANCE.md`); der Verweis auf das
   run-lokale `reports/t389/CORPUS-REALITY.md` ist entfernt.

## Verifikation (Host, 2026-11-29)

```bash
dart run tools/corpus/synthetic/generate.dart --check
# OK all 42 generated files are byte-for-byte current
# (catalog sha256 cb232e59292b06831c648e6948fa0299dff5cd51d76d380f1267c9a30c075e38)

cd apps/feldexa_app && flutter test --no-pub test/synthetic_fixtures_test.dart
# 49/49 passed

cd packages/feldexa_testkit && flutter test --no-pub \
  test/fixture_catalog_test.dart test/fixture_loader_test.dart
# 50/50 passed

bash tools/corpus/de-ocr/verify.sh
# T263 suite de-ocr-1.0.0 (sf-005): PASS; fixture pin, font coverage,
# ground-truth structure, and text-layer code points verified

dart analyze tools/corpus/synthetic
# No issues found!
dart analyze apps/feldexa_app/test/synthetic_fixtures_test.dart \
  packages/feldexa_adapters_simulated/test/simulated_browser_test.dart \
  packages/feldexa_testkit/test/fixture_catalog_test.dart \
  packages/feldexa_testkit/test/fixture_loader_test.dart
# No issues found!
```

Die drei Chrome-/Integration-Kopien der Katalogreihenfolge
(`web_import_browser_entry_test.dart:137-138`,
`web_recognition_browser_entry_test.dart:386-387`,
`integration_test/web_import_test.dart:146-147`) wurden gelesen und bleiben
unverändert; ihre Erwartung `sf-005` vor `sf-006` ist jetzt die tatsächliche
Katalogreihenfolge. Ein Ausführen der Browser-Lane ist in dieser Host-Runde
nicht Teil der Evidenz; die Ordnung ist zusätzlich durch den VM-Test
`synthetic_fixtures_test.dart` (exakte Liste) abgesichert.

## PASS-A/B-Sanity

Review A hat auf `9195678a` unabhängig mit Poppler 200 DPI gemessen:
Formhintergrund `#C8A24A`, `formBackgroundShare` 0,4326 (S. 1) / 0,3502
(S. 2), Kohärenz 0,9873 / 0,9896, 9 + 2 PASS-A-Kandidaten, alle 11 GT-Felder
mit IoU 0,951–0,998, keine Extras; die Hinweisbox wird über die Tinte, die
neun Tabellenzellen über den Ring-Test verworfen. Diese Runde ändert nur die
Sektion-Band-Farbe (weiterhin innerhalb der 48-RGB-Clusterdistanz), die
Hinweisbox-Höhe (weiterhin über Tinte verworfen) und die Rahmenfarbe; Bänder,
Feldflächen und alle GT-Rects bleiben geometrisch gleich. Die
Eignungsentscheidung bleibt der Ausführung in T389F vorbehalten.

## Grenzen

- Expected OCR ist deklariert, nicht von ML Kit erkannt; keine Android- oder
  Emulator-Aussage.
- PASS B ist nicht Teil dieses PRs; die Dark-Band-Lücke ist eine
  Design-Invariante, kein ausgeführter PASS-B-Test.
- Das Fixture enthält bewusst keine Fläche unter Luminanz 140; der
  Inversionspfad ist durch PASS-B-Sibling-Tests abgedeckt und bleibt für
  T389E/F an einem realen Wohngeldformular oder einem separaten
  Dunkelband-Fixture zu messen.
- Chrome-/Geräte-Lanes wurden hier nicht ausgeführt.

// T403 label-glyph normalization tests: the OCR boundary must strip exactly
// one fused checkbox glyph and never damage a legitimate label word.
@TestOn('vm')
library;

import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';
import 'package:flutter_test/flutter_test.dart';

LabelObservation _observation(String text) => LabelObservation(
  text: text,
  rect: DisplayRect(x: 10, y: 10, width: 40, height: 10),
  ocrConfidence: 0.9,
);

void main() {
  group('normalizeLabelText strips one fused checkbox glyph', () {
    const Map<String, String> cases = <String, String>{
      // Known option words, with and without a separating space.
      'O ja': 'ja',
      'Oja': 'ja',
      'D ja': 'ja',
      'Dja': 'ja',
      'Jja': 'ja',
      'nja': 'ja',
      'Onein': 'nein',
      'Unein': 'nein',
      '|nein': 'nein',
      r'\nein': 'nein',
      'O nein': 'nein',
      'O divers': 'divers',
      'O weiblich männlich': 'weiblich männlich',
      'O ja, verringern Uja, erhöhen': 'ja, verringern Uja, erhöhen',
      // Sentence punctuation after an option word belongs to the label.
      'O ja.': 'ja.',
      'O nein!': 'nein!',
      'O divers?': 'divers?',
      'O k.A.': 'k.A.',
      // All-caps options are still recognized through the closed vocabulary.
      'OJA': 'JA',
      'ONEIN': 'NEIN',
      // A fused glyph in front of a mixed-case, plausible label.
      'DErhöhung der': 'Erhöhung der',
      'OVerringerung des': 'Verringerung des',
      'O Verletztengeld in Hoehe': 'Verletztengeld in Hoehe',
      'O Kosten fuer Heizurng': 'Kosten fuer Heizurng',
      'O Wohngeld': 'Wohngeld',
      'O Häuslich pflegebedürftig': 'Häuslich pflegebedürftig',
      'O häuslich pflegebedürftig': 'häuslich pflegebedürftig',
      'D folgende/n Person/Leistungsträger (Name, Vorname, Anschrift)':
          'folgende/n Person/Leistungsträger (Name, Vorname, Anschrift)',
      'I Leistungen der Kinder-': 'Leistungen der Kinder-',
      'n Vorschuss auf Leistung': 'Vorschuss auf Leistung',
    };

    for (final MapEntry<String, String> entry in cases.entries) {
      test('${entry.key} -> ${entry.value}', () {
        expect(normalizeLabelText(entry.key), entry.value);
      });
    }
  });

  group('normalizeLabelText keeps legitimate labels untouched', () {
    const List<String> cases = <String>[
      'Ort',
      'Der',
      'Die',
      'Das',
      'In',
      'Im',
      'Ja',
      'Nein',
      'NEIN',
      'nein',
      'Ort, Datum',
      'Der Antrag bezieht sich auf die Menschen',
      // Real acronym labels start with a glyph-shaped letter but are no
      // fused checkbox; only a separated, plausible mixed-case label may strip.
      'IBAN-Nummer',
      'ID-Nummer',
      'USt-IdNr.',
      'DIN-Norm',
      'Ortsteil',
      'Derzeit ausgeübte',
      'Inhalt',
      'Name',
      'Oben',
      'Oder',
      'Unterkunft',
      'Jahr',
      'O',
      'O 5',
      'Oneja',
    ];

    for (final String text in cases) {
      test(text, () {
        expect(normalizeLabelText(text), text);
      });
    }
  });

  test('the observation keeps the raw OCR spelling beside the clean label', () {
    final LabelObservation observation = _observation('O ja');
    expect(observation.rawText, 'O ja');
    expect(observation.text, 'ja');
  });

  test('an unchanged observation exposes identical raw and clean text', () {
    final LabelObservation observation = _observation('Ort');
    expect(observation.rawText, 'Ort');
    expect(observation.text, 'Ort');
  });
}

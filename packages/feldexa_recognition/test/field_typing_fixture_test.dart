// Fixture replay of the real Wohngeld inventory plus the temporal question rule.
//
// `t403_input.json` is the committed inventory/OCR of the 8-page form used by
// the T403 qualification run. The replay pins the T403/cross-kind guards on
// that real geometry:
//  * a checkbox option word (`divers`, `ja`, `nein`) belongs to the square it
//    is printed beside; it must not also caption a wide Geschlecht/Taetigkeit
//    table cell, not through ranking and not through shared column headers;
//  * a non-inline `below` label must stay in the field's row band, so a later
//    question row cannot caption a tall writing block;
//  * `Ab wann?` is a temporal question and types the field `date`.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:feldexa_recognition/src/field_typing.dart';
import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';
import 'package:flutter_test/flutter_test.dart';

const double _pageWidthPt = 595.32;
const double _pageHeightPt = 841.92;

Map<String, Object?> _read(String name) =>
    jsonDecode(File('test/fixtures/graph_parity/$name').readAsStringSync())
        as Map<String, Object?>;

DisplayRect _rect(Map<String, Object?> box) => DisplayRect(
  x: (box['x']! as num).toDouble(),
  y: (box['y']! as num).toDouble(),
  width: (box['width']! as num).toDouble(),
  height: (box['height']! as num).toDouble(),
);

/// Replays one page of the committed real inventory through [FieldTyping].
FieldTypingResult _replayPage(int pageIndex) {
  final Map<String, Object?> input = _read('t403_input.json');
  final List<Map<String, Object?>> fields = (input['fields']! as List<Object?>)
      .cast<Map<String, Object?>>();
  final List<Map<String, Object?>> observations =
      (input['observations']! as List<Object?>).cast<Map<String, Object?>>();
  return FieldTyping.assign(
    candidates: <FormFieldCandidate>[
      for (final Map<String, Object?> field in fields)
        if (field['pageIndex'] == pageIndex)
          FormFieldCandidate.forFixtureReplay(
            id: field['id']! as String,
            pageIndex: pageIndex,
            rect: _rect(field['box']! as Map<String, Object?>),
            kind: field['fieldType'] == 'checkbox'
                ? FormFieldKind.checkbox
                : FormFieldKind.text,
          ),
    ],
    pageIndex: pageIndex,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
    observations: <LabelObservation>[
      for (final Map<String, Object?> observation in observations)
        if (observation['pageIndex'] == pageIndex)
          LabelObservation(
            text: observation['text']! as String,
            rect: _rect(observation['box']! as Map<String, Object?>),
            ocrConfidence: (observation['confidence']! as num).toDouble(),
          ),
    ],
  );
}

FieldAssignment _at(FieldTypingResult result, double x, double y) {
  return result.fields.firstWhere(
    (FieldAssignment field) =>
        (field.rect.x - x).abs() < 0.01 && (field.rect.y - y).abs() < 0.01,
    orElse: () => throw StateError('no field at $x,$y'),
  );
}

void main() {
  test('checkbox option words never caption the wide table cells', () {
    final FieldTypingResult result = _replayPage(1);

    // The three empty 84.625 pt Geschlecht cells take the shared column
    // header, never the `divers` option word of the row below.
    for (final double y in <double>[180.75, 218.875, 257.375]) {
      final FieldAssignment cell = _at(result, 255.5, y);
      expect(cell.labelText, 'Geschlecht');
      expect(cell.proposedType, 'text');
      expect(cell.ambiguousLabel, isFalse);
    }

    // The adjacent option squares keep their own option words.
    expect(_at(result, 261.25, 172.75).labelText, 'divers');
    expect(_at(result, 261.25, 210.875).labelText, 'divers');
    expect(_at(result, 261.25, 249.5).labelText, 'divers');
    for (final double y in <double>[172.75, 210.875, 249.5]) {
      expect(_at(result, 261.25, y).proposedType, 'checkbox');
    }
  });

  test('a later question row cannot caption the wide multiline cells', () {
    final FieldTypingResult result = _replayPage(1);

    // The two 37.75 pt Taetigkeit blocks take their own column header. The
    // `ja`/`nein` squares of the later question row are 20.8/58.9 pt below
    // them, outside the field's row band.
    for (final double y in <double>[218.875, 257.375]) {
      final FieldAssignment cell = _at(result, 462.875, y);
      expect(cell.labelText, 'Derzeit ausgeübte Tätigkeit');
      expect(cell.proposedType, 'multiline');
    }

    expect(_at(result, 469.375, 313.5).labelText, 'ja');
    expect(_at(result, 511.875, 313.5).labelText, 'nein');
  });

  test('a temporal question types the field date', () {
    final FormFieldCandidate field = FormFieldCandidate.forFixtureReplay(
      id: 's_p0_0033',
      pageIndex: 0,
      rect: DisplayRect(x: 468.25, y: 617.625, width: 79.25, height: 27.75),
      kind: FormFieldKind.text,
    );
    final FieldTypingResult result = FieldTyping.assign(
      candidates: <FormFieldCandidate>[field],
      pageIndex: 0,
      pageWidthPt: _pageWidthPt,
      pageHeightPt: _pageHeightPt,
      observations: <LabelObservation>[
        LabelObservation(
          text: 'Ab wann?',
          rect: DisplayRect(x: 473.25, y: 607.625, width: 38.25, height: 7.44),
          ocrConfidence: 0.95,
        ),
      ],
    );
    final FieldAssignment assignment = result.fields.single;
    expect(assignment.labelText, 'Ab wann?');
    expect(assignment.proposedType, 'date');
  });
}

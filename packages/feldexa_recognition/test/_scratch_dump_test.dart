
@TestOn('vm')
// ignore_for_file: avoid_print
library;

import 'dart:convert';
import 'dart:io';

import 'package:feldexa_recognition/src/field_typing.dart';
import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart' show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _read(String name) =>
    jsonDecode(File('test/fixtures/graph_parity/$name').readAsStringSync())
        as Map<String, Object?>;

DisplayRect _rect(Map<String, Object?> b) => DisplayRect(
  x: (b['x']! as num).toDouble(),
  y: (b['y']! as num).toDouble(),
  width: (b['width']! as num).toDouble(),
  height: (b['height']! as num).toDouble(),
);

void main() {
  test('dump t403 typing', () {
    final Map<String, Object?> input = _read('t403_input.json');
    final List<Map<String, Object?>> fields =
        (input['fields']! as List<Object?>).cast<Map<String, Object?>>();
    final List<Map<String, Object?>> observations =
        (input['observations']! as List<Object?>).cast<Map<String, Object?>>();
    final List<Map<String, Object?>> out = <Map<String, Object?>>[];
    for (int page = 0; page < 8; page++) {
      final FieldTypingResult result = FieldTyping.assign(
        candidates: <FormFieldCandidate>[
          for (final Map<String, Object?> f in fields)
            if (f['pageIndex'] == page)
              FormFieldCandidate.forFixtureReplay(
                id: f['id']! as String,
                pageIndex: page,
                rect: _rect(f['box']! as Map<String, Object?>),
                kind: f['fieldType'] == 'checkbox'
                    ? FormFieldKind.checkbox
                    : FormFieldKind.text,
              ),
        ],
        pageIndex: page,
        pageWidthPt: 595.32,
        pageHeightPt: 841.92,
        observations: <LabelObservation>[
          for (final Map<String, Object?> o in observations)
            if (o['pageIndex'] == page)
              LabelObservation(
                text: o['text']! as String,
                rect: _rect(o['box']! as Map<String, Object?>),
                ocrConfidence: (o['confidence']! as num).toDouble(),
              ),
        ],
      );
      for (final FieldAssignment a in result.fields) {
        out.add(<String, Object?>{
          'id': a.id,
          'page': a.pageIndex,
          'x': a.rect.x,
          'y': a.rect.y,
          'w': a.rect.width,
          'h': a.rect.height,
          'kind': a.kind.name,
          'type': a.proposedType,
          'label': a.labelText,
          'pos': a.labelPosition?.name,
          'gap': a.labelGapPt,
          'ambiguous': a.ambiguousLabel,
        });
      }
    }
    final String path = Platform.environment['DUMP_PATH']!;
    File(path).writeAsStringSync(jsonEncode(out));
  });
}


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
  test('replay t403 page 1', () {
    final Map<String, Object?> input = _read('t403_input.json');
    final List<Map<String, Object?>> fields =
        (input['fields']! as List<Object?>).cast<Map<String, Object?>>();
    final List<Map<String, Object?>> observations =
        (input['observations']! as List<Object?>).cast<Map<String, Object?>>();
    for (final int page in <int>[0, 1]) {
      final List<FormFieldCandidate> candidates = <FormFieldCandidate>[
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
      ];
      final List<LabelObservation> labels = <LabelObservation>[
        for (final Map<String, Object?> o in observations)
          if (o['pageIndex'] == page)
            LabelObservation(
              text: o['text']! as String,
              rect: _rect(o['box']! as Map<String, Object?>),
              ocrConfidence: (o['confidence']! as num).toDouble(),
            ),
      ];
      final FieldTypingResult result = FieldTyping.assign(
        candidates: candidates,
        pageIndex: page,
        pageWidthPt: 595.32,
        pageHeightPt: 841.92,
        observations: labels,
      );
      for (final FieldAssignment a in result.fields) {
        final bool watch = page == 0
            ? (a.rect.x > 430 && a.rect.y > 580 && a.rect.y < 680)
            : (a.rect.x > 240 && a.rect.x < 350 && a.rect.y > 150 && a.rect.y < 300) ||
              (a.rect.x > 450 && a.rect.x < 560 && a.rect.y > 200 && a.rect.y < 340);
        if (watch) {
          print('p$page ${a.id} ${a.kind.name} ${a.rect.x.toStringAsFixed(1)},'
              '${a.rect.y.toStringAsFixed(1)},${a.rect.width.toStringAsFixed(1)}'
              'x${a.rect.height.toStringAsFixed(1)} type=${a.proposedType} '
              'label=${a.labelText} pos=${a.labelPosition?.name} '
              'gap=${a.labelGapPt}');
        }
      }
    }
  });
}

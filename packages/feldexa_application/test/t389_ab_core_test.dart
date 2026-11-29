// T389F A/B harness test: the pure measurement core of
// `tools/evaluation/t389_ab_measurement.dart`.
//
// The harness itself renders with Poppler and runs the production stage; this
// test pins the deterministic parts the A/B numbers rest on:
//
//  * the PPM reader and the documented Rec.601 gray conversion,
//  * the frozen strict rule (one best suggestion per field by IoU, strict iff
//    that suggestion's type matches, every non-strict suggestion is an FP),
//  * the best-case definition (a lower-IoU type-correct alternative),
//  * duplicate counting and label accuracy,
//  * deterministic output.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../../../tools/evaluation/t389_ab_core.dart';

Uint8List _ppm(List<int> rgb, {int width = 2, int height = 1}) {
  final List<int> header = utf8.encode('P6\n$width $height\n255\n');
  return Uint8List.fromList(<int>[...header, ...rgb]);
}

Map<String, Object?> _suggestion(
  String id,
  String type,
  AbRect rect, {
  String? label,
}) => <String, Object?>{
  'id': id,
  'proposedType': type,
  'labelText': label,
  'rect': <String, Object?>{
    'x': rect.x,
    'y': rect.y,
    'width': rect.width,
    'height': rect.height,
  },
};

AbField _field(
  String id,
  String type,
  AbRect rect, {
  String label = 'Label',
  int pageIndex = 0,
}) =>
    AbField(id: id, type: type, label: label, pageIndex: pageIndex, rect: rect);

void main() {
  group('PPM and raster conversions', () {
    test('reads a binary PPM with a comment and rejects P5', () {
      final List<int> bytes = <int>[
        ...utf8.encode('P6\n# synthetic\n2 1\n255\n'),
        255,
        0,
        0,
        0,
        128,
        255,
      ];
      final AbPpm page = AbPpm.decode(Uint8List.fromList(bytes), 'inline');
      expect(page.width, 2);
      expect(page.height, 1);
      expect(page.rgb, <int>[255, 0, 0, 0, 128, 255]);
      expect(
        () => AbPpm.decode(
          Uint8List.fromList(<int>[...utf8.encode('P5\n2 1\n255\n')]),
          'inline',
        ),
        throwsFormatException,
      );
    });

    test('Rec.601 luma and the grayscale identity', () {
      expect(abLuma(255, 0, 0), 76);
      expect(abLuma(0, 255, 0), 150);
      expect(abLuma(0, 0, 255), 29);
      expect(abLuma(235, 235, 235), 235);
      final AbPpm page = AbPpm.decode(
        _ppm(<int>[255, 0, 0, 10, 10, 10]),
        'inline',
      );
      expect(abGrayFromRgb(page), <int>[76, 10]);
    });

    test('RGBA is opaque non-premultiplied', () {
      final AbPpm page = AbPpm.decode(
        _ppm(<int>[1, 2, 3, 250, 251, 252]),
        'inline',
      );
      expect(abRgbaFromRgb(page), <int>[1, 2, 3, 255, 250, 251, 252, 255]);
    });
  });

  group('frozen strict scoring', () {
    final AbRect a = const AbRect(0, 0, 100, 20);
    final AbRect b = const AbRect(0, 100, 100, 20);
    final AbRect c = const AbRect(0, 200, 100, 20);
    final List<AbField> fields = <AbField>[
      _field('a', 'text', a, label: 'Name'),
      _field('b', 'number', b),
      _field('c', 'date', c),
    ];
    final List<Map<String, Object?>> suggestions = <Map<String, Object?>>[
      _suggestion('s1', 'text', a, label: 'Name'),
      _suggestion('s5', 'text', a, label: 'Name'),
      _suggestion('s2', 'text', b),
      _suggestion('s3', 'number', const AbRect(0, 110, 100, 10)),
      _suggestion('s4', 'text', const AbRect(400, 400, 50, 10)),
    ];

    test('best-by-IoU is the only match; a type fix cannot rescue it', () {
      final AbScore score = abScorePage(
        suggestions: suggestions,
        fields: fields,
      );
      // a: s1 (IoU 1.0) strict. b: s2 (IoU 1.0, wrong type) is the chosen
      // match; s3 (IoU 0.6, correct type) only lifts the best case.
      expect(score.strictTp, 1);
      expect(score.strictFn, 2);
      expect(score.strictFp, 4);
      expect(score.bestCase, 2);
      expect(score.duplicates, 2);
      expect(score.labelCorrect, 1);
      expect(score.meanIouStrict, 1.0);
      final Map<String, Object?> bField = score.fields
          .firstWhere((AbFieldScore field) => field.id == 'b')
          .toJson();
      expect(bField['suggestionId'], 's2');
      expect(bField['strict'], isFalse);
      expect(bField['iou'], 1.0);
    });

    test('suggestion order does not change the result', () {
      final AbScore forward = abScorePage(
        suggestions: suggestions,
        fields: fields,
      );
      final AbScore reversed = abScorePage(
        suggestions: suggestions.reversed.toList(),
        fields: fields,
      );
      expect(jsonEncode(reversed.toJson()), jsonEncode(forward.toJson()));
    });

    test('the empty list is zero, not a division error', () {
      final AbScore score = abScorePage(
        suggestions: const <Map<String, Object?>>[],
        fields: fields,
      );
      expect(score.strictTp, 0);
      expect(score.strictFp, 0);
      expect(score.precision, 0);
      expect(score.f1, 0);
    });
  });
}

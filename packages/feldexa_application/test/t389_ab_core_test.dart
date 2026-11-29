// T389F A/B harness test: the pure measurement core of
// `tools/evaluation/t389_ab_measurement.dart`.
//
// The harness itself renders with Poppler and runs the production stage; this
// test pins the deterministic parts the A/B numbers rest on:
//
//  * the PPM reader and the documented Rec.601 gray conversion,
//  * the frozen strict rule (one-to-one assignment by IoU, strict iff the
//    assigned suggestion's type matches, every unassigned suggestion is an FP),
//  * the best-case definition (a lower-IoU type-correct alternative),
//  * duplicate counting and label accuracy,
//  * deterministic output,
//  * the committed baseline and T389H suggestion lists, scored with the same
//    rule so the published 16/7/39 and 18/5/37 stay pinned.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../../../tools/evaluation/t389_ab_core.dart';
import 'support/package_root.dart';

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

/// Repository root, independent of the test runner's working directory.
String get _repositoryRoot => packageRoot.parent.parent.path;

Map<String, Object?> _jsonObject(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

Map<String, Object?> _catalogFixture(String id) {
  final Map<String, Object?> catalog = _jsonObject(
    '$_repositoryRoot/apps/feldexa_app/assets/fixtures/catalog.json',
  );
  return (catalog['fixtures']! as List<Object?>)
      .cast<Map<String, Object?>>()
      .firstWhere((Map<String, Object?> entry) => entry['id'] == id);
}

/// Document totals of a committed suggestion-list JSON, scored page by page
/// against the catalogue ground truth with [abScorePage].
({
  int suggestions,
  int strictTp,
  int strictFn,
  int strictFp,
  int bestCase,
  int labelCorrect,
  int duplicates,
})
_documentTotals(String documentPath, Map<String, Object?> fixture) {
  final Map<String, Object?> document = _jsonObject(documentPath);
  int suggestions = 0;
  int strictTp = 0;
  int strictFn = 0;
  int strictFp = 0;
  int bestCase = 0;
  int labelCorrect = 0;
  int duplicates = 0;
  for (final Object? raw in document['pages']! as List<Object?>) {
    final Map<String, Object?> page = (raw! as Map<Object?, Object?>)
        .cast<String, Object?>();
    final AbScore score = abScorePage(
      suggestions: (page['suggestions']! as List<Object?>)
          .cast<Map<String, Object?>>(),
      fields: AbField.fromCatalog(
        fixture,
        pageIndex: page['pageIndex']! as int,
      ),
    );
    suggestions += score.suggestions;
    strictTp += score.strictTp;
    strictFn += score.strictFn;
    strictFp += score.strictFp;
    bestCase += score.bestCase;
    labelCorrect += score.labelCorrect;
    duplicates += score.duplicates;
  }
  return (
    suggestions: suggestions,
    strictTp: strictTp,
    strictFn: strictFn,
    strictFp: strictFp,
    bestCase: bestCase,
    labelCorrect: labelCorrect,
    duplicates: duplicates,
  );
}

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

    test(
      'one suggestion is assigned to at most one of two overlapping fields',
      () {
        final List<AbField> overlapping = <AbField>[
          _field('f1', 'text', const AbRect(0, 0, 100, 20)),
          _field('f2', 'text', const AbRect(0, 5, 100, 20)),
        ];
        final AbScore score = abScorePage(
          suggestions: <Map<String, Object?>>[
            _suggestion('s1', 'text', const AbRect(0, 0, 100, 20)),
          ],
          fields: overlapping,
        );
        // s1 overlaps f1 at IoU 1.0 and f2 at 0.6; it is counted once, so the
        // second field is an FN rather than a second TP.
        expect(score.strictTp, 1);
        expect(score.strictFn, 1);
        expect(score.strictFp, 0);
        expect(score.precision, 1.0);
      },
    );

    test('a second suggestion for the same field is one FP', () {
      final List<AbField> single = <AbField>[
        _field('f1', 'text', const AbRect(0, 0, 100, 20)),
      ];
      final List<Map<String, Object?>> twoSuggestions = <Map<String, Object?>>[
        _suggestion('s1', 'text', const AbRect(0, 0, 100, 20)),
        _suggestion('s2', 'text', const AbRect(0, 0, 100, 20)),
      ];
      final AbScore score = abScorePage(
        suggestions: twoSuggestions,
        fields: single,
      );
      expect(score.strictTp, 1);
      expect(score.strictFn, 0);
      expect(score.strictFp, 1);
      expect(score.duplicates, 1);
      expect(score.fields.single.suggestionId, 's1');
    });
  });

  group('committed-input reproduction', () {
    // No new measurement: the committed suggestion lists are scored with the
    // frozen rule against the catalogue ground truth.
    final Map<String, Object?> fixture = _catalogFixture('sf-001');

    test('reproduces the frozen baseline strict scores', () {
      final totals = _documentTotals(
        '$_repositoryRoot/specs/001-scanned-form-workflow/reports/artifacts/'
        '2026-11-29-t389-baseline/t335-baseline.json',
        fixture,
      );
      expect(totals.suggestions, 55);
      expect(totals.strictTp, 16);
      expect(totals.strictFn, 7);
      expect(totals.strictFp, 39);
      expect(totals.bestCase, 17);
      expect(totals.labelCorrect, 11);
      expect(totals.duplicates, 4);
    });

    test('reproduces the T389H after strict scores', () {
      final totals = _documentTotals(
        '$_repositoryRoot/specs/001-scanned-form-workflow/reports/artifacts/'
        '2026-11-29-t389h/after.json',
        fixture,
      );
      expect(totals.suggestions, 55);
      expect(totals.strictTp, 18);
      expect(totals.strictFn, 5);
      expect(totals.strictFp, 37);
      expect(totals.bestCase, 19);
      expect(totals.labelCorrect, 13);
      expect(totals.duplicates, 4);
    });
  });
}

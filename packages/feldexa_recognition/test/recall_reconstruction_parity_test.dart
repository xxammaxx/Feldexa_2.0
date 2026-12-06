// Python-lab parity of the post-OCR recall reconstruction.
//
// Frozen T403 inputs (the exact Python lab inputs):
//   * the Python lab's binarized 200 dpi ink maps (committed PNGs),
//   * the production OCR control lines,
//   * the production 323-suggestion inventory (rectangles),
//   * the v3 field rectangles (id/page/type/rect only).
//
// The expected conservative result is the lab's measured fusion:
// 361 suggestions, 353 TP / 8 FP / 35 FN, R 90.98 / P 97.78 / F1 94.26.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart' show FieldSurface;
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';
import 'package:feldexa_recognition/src/recall_reconstruction.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/package_root.dart';

const int _widthPx = 1654;
const int _heightPx = 2339;
const double _pageWidthPt = 595.32;
const double _pageHeightPt = 841.92;
const String _fixtureDir = 'test/fixtures/recall';

Map<String, Object?> _json(String name) => jsonDecode(
  File('${packageRoot.path}/$_fixtureDir/$name').readAsStringSync(),
) as Map<String, Object?>;

DisplayRect _rect(Map<String, Object?> value) => DisplayRect(
  x: (value['x']! as num).toDouble(),
  y: (value['y']! as num).toDouble(),
  width: (value['width']! as num).toDouble(),
  height: (value['height']! as num).toDouble(),
);

Future<Uint8List> _loadInk(int pageIndex) async {
  final Uint8List bytes = File(
    '${packageRoot.path}/$_fixtureDir/ink/page-${pageIndex + 1}.png',
  ).readAsBytesSync();
  final ui.Codec codec = await ui.instantiateImageCodec(bytes);
  final ui.FrameInfo frame = await codec.getNextFrame();
  expect(frame.image.width, _widthPx);
  expect(frame.image.height, _heightPx);
  final ByteData? data = await frame.image.toByteData(
    format: ui.ImageByteFormat.rawRgba,
  );
  final Uint8List rgba = data!.buffer.asUint8List();
  final Uint8List ink = Uint8List(_widthPx * _heightPx);
  for (int index = 0; index < ink.length; index++) {
    ink[index] = rgba[index * 4] < 128 ? 1 : 0;
  }
  return ink;
}

FormFieldCandidate _standIn(Map<String, Object?> suggestion) {
  final DisplayRect rect = _rect(suggestion['rect']! as Map<String, Object?>);
  return FormFieldCandidate.reconstructed(
    id: suggestion['id']! as String,
    pageIndex: (suggestion['pageIndex']! as num).toInt(),
    rect: rect,
    normalizedRect: rect,
    surface: FieldSurface.reconstructedTableCell,
    reconstruction: ReconstructionCandidateEvidence(
      source: 'parity-stand-in',
      surface: 'table_cell',
      cellRect: rect,
      cellHeightPt: rect.height,
      bandHeightPt: rect.height,
      blankRatio: 1,
      bandInkFraction: 0,
      captionBlockId: null,
      captionText: null,
      captionRole: 'none',
      bandLineRatio: null,
      accepted: false,
      gateReason: 'none',
    ),
  );
}

double _iou(DisplayRect a, DisplayRect b) {
  final double left = a.x > b.x ? a.x : b.x;
  final double top = a.y > b.y ? a.y : b.y;
  final double right = (a.x + a.width) < (b.x + b.width)
      ? a.x + a.width
      : b.x + b.width;
  final double bottom = (a.y + a.height) < (b.y + b.height)
      ? a.y + a.height
      : b.y + b.height;
  if (right <= left || bottom <= top) {
    return 0;
  }
  final double intersection = (right - left) * (bottom - top);
  final double union = a.width * a.height + b.width * b.height - intersection;
  return union > 0 ? intersection / union : 0;
}

double _r8(double value) => (value * 8).round() / 8;

String _flat(String text) => text.replaceAll(RegExp(r'\s+'), ' ').trim();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Dart reconstruction reproduces the Python lab on frozen T403 ink',
    () async {
      final List<Map<String, Object?>> inventoryRows =
          (_json('t403_inventory.json')['suggestions']! as List<Object?>)
              .cast<Map<String, Object?>>();
      final List<Map<String, Object?>> ocrRows =
          (_json('t403_ocr_lines.json')['lines']! as List<Object?>)
              .cast<Map<String, Object?>>();
      final List<Map<String, Object?>> labRows =
          (_json('t403_lab_additions.json')['additions']! as List<Object?>)
              .cast<Map<String, Object?>>();
      final List<Map<String, Object?>> gtFields =
          (_json('t403_gt_rects.json')['fields']! as List<Object?>)
              .cast<Map<String, Object?>>();

      final List<({int page, DisplayRect rect})> reconstructed =
          <({int page, DisplayRect rect})>[];
      final Map<int, List<Map<String, Object?>>> labByPage =
          <int, List<Map<String, Object?>>>{};
      for (final Map<String, Object?> row in labRows) {
        if (row['conservativeKeep'] != true) {
          continue;
        }
        labByPage
            .putIfAbsent(
              (row['page']! as num).toInt(),
              () => <Map<String, Object?>>[],
            )
            .add(row);
      }

      for (int page = 0; page < 8; page++) {
        final Uint8List ink = await _loadInk(page);
        final List<FormFieldCandidate> inventory = <FormFieldCandidate>[
          for (final Map<String, Object?> row in inventoryRows)
            if ((row['pageIndex']! as num).toInt() == page) _standIn(row),
        ];
        final List<LabelObservation> labels = <LabelObservation>[
          for (final Map<String, Object?> row in ocrRows)
            if ((row['pageIndex']! as num).toInt() == page)
              LabelObservation(
                text: row['text']! as String,
                rect: _rect(row['rect']! as Map<String, Object?>),
                ocrConfidence: (row['confidence']! as num).toDouble(),
              ),
        ];
        final RecallReconstructionResult result =
            FieldRecallReconstruction.reconstructFromInk(
              pageIndex: page,
              pageWidthPt: _pageWidthPt,
              pageHeightPt: _pageHeightPt,
              widthPx: _widthPx,
              heightPx: _heightPx,
              ink: ink,
              candidates: inventory,
              labels: labels,
              ocrUsed: true,
              pageContrastLow: false,
            );
        final List<Map<String, Object?>> expected =
            labByPage[page] ?? const <Map<String, Object?>>[];
        expect(
          result.reconstructed.length,
          expected.length,
          reason: 'page $page conservative additions',
        );
        final List<Map<String, Object?>> remaining =
            List<Map<String, Object?>>.of(expected);
        for (final FormFieldCandidate candidate in result.reconstructed) {
          Map<String, Object?>? best;
          double bestIou = 0;
          for (final Map<String, Object?> row in remaining) {
            final double score = _iou(
              candidate.rect,
              _rect(row['rect']! as Map<String, Object?>),
            );
            if (score > bestIou) {
              bestIou = score;
              best = row;
            }
          }
          expect(best, isNotNull, reason: 'page $page unmatched candidate');
          expect(
            bestIou,
            greaterThan(0.975),
            reason: 'page $page candidate IoU',
          );
          final DisplayRect labRect = _rect(
            best!['rect']! as Map<String, Object?>,
          );
          expect(
            (candidate.rect.x - _r8(labRect.x)).abs(),
            lessThanOrEqualTo(0.1251),
          );
          expect(
            (candidate.rect.y - _r8(labRect.y)).abs(),
            lessThanOrEqualTo(0.1251),
          );
          expect(
            (candidate.rect.width - _r8(labRect.width)).abs(),
            lessThanOrEqualTo(0.1251),
          );
          expect(
            (candidate.rect.height - _r8(labRect.height)).abs(),
            lessThanOrEqualTo(0.1251),
          );
          expect(
            candidate.reconstruction?.surface,
            best['surface'],
            reason: 'page $page surface',
          );
          expect(
            candidate.reconstruction?.gateReason,
            best['conservativeReason'],
            reason: 'page $page gate reason',
          );
          expect(
            candidate.reconstruction?.captionRole,
            best['role'],
            reason: 'page $page caption role',
          );
          expect(
            _flat(candidate.reconstruction!.captionText!),
            _flat(best['blockText']! as String),
            reason: 'page $page caption text',
          );
          remaining.remove(best);
          reconstructed.add((page: page, rect: candidate.rect));
        }
        expect(remaining, isEmpty, reason: 'page $page unmatched lab rows');
      }

      expect(
        <int, int>{
          for (final ({int page, DisplayRect rect}) item in reconstructed)
            item.page: reconstructed
                .where(
                  (({int page, DisplayRect rect}) other) =>
                      other.page == item.page,
                )
                .length,
        },
        <int, int>{0: 9, 1: 7, 2: 5, 3: 8, 4: 3, 5: 5, 6: 1},
      );
      expect(reconstructed, hasLength(38));

      final List<DisplayRect> inventoryRects = <DisplayRect>[
        for (final Map<String, Object?> row in inventoryRows)
          _rect(row['rect']! as Map<String, Object?>),
      ];
      final List<int> inventoryPages = <int>[
        for (final Map<String, Object?> row in inventoryRows)
          (row['pageIndex']! as num).toInt(),
      ];
      expect(inventoryRects, hasLength(323));

      int baseTp = 0;
      for (final Map<String, Object?> field in gtFields) {
        final int page = (field['pageIndex']! as num).toInt();
        final DisplayRect gt = _rect(field['rect']! as Map<String, Object?>);
        for (int index = 0; index < inventoryRects.length; index++) {
          if (inventoryPages[index] == page &&
              _iou(gt, inventoryRects[index]) >= 0.5) {
            baseTp++;
            break;
          }
        }
      }
      expect(baseTp, 317);

      int matched = 0;
      final List<double> falseNearest = <double>[];
      for (final ({int page, DisplayRect rect}) item in reconstructed) {
        double best = 0;
        for (final Map<String, Object?> field in gtFields) {
          if ((field['pageIndex']! as num).toInt() != item.page) {
            continue;
          }
          final String type = field['type']! as String;
          if (type == 'checkbox' || type == 'radio') {
            continue;
          }
          final double score = _iou(
            item.rect,
            _rect(field['rect']! as Map<String, Object?>),
          );
          if (score > best) {
            best = score;
          }
        }
        if (best >= 0.5) {
          matched++;
        } else {
          falseNearest.add(best);
        }
      }
      expect(matched, 36);
      expect(falseNearest, hasLength(2));
      expect(falseNearest[0], closeTo(0.456, 0.01));
      expect(falseNearest[1], closeTo(0.457, 0.01));

      final int predictions = inventoryRects.length + reconstructed.length;
      final int tp = baseTp + matched;
      final int total = gtFields.length;
      expect(predictions, 361);
      expect(tp, 353);
      expect(predictions - tp, 8);
      expect(total - tp, 35);
      expect((tp / total * 10000).round() / 10000, 0.9098);
      expect((tp / predictions * 10000).round() / 10000, 0.9778);
      final double f1 =
          2 *
          (tp / predictions) *
          (tp / total) /
          ((tp / predictions) + (tp / total));
      expect((f1 * 10000).round() / 10000, 0.9426);
    },
  );

  test('the reconstruction run is deterministic', () async {
    final List<Map<String, Object?>> ocrRows =
        (_json('t403_ocr_lines.json')['lines']! as List<Object?>)
            .cast<Map<String, Object?>>();
    final List<LabelObservation> labels = <LabelObservation>[
      for (final Map<String, Object?> row in ocrRows)
        if ((row['pageIndex']! as num).toInt() == 3)
          LabelObservation(
            text: row['text']! as String,
            rect: _rect(row['rect']! as Map<String, Object?>),
            ocrConfidence: (row['confidence']! as num).toDouble(),
          ),
    ];
    final Uint8List ink = await _loadInk(3);
    String run() => jsonEncode(
      FieldRecallReconstruction.reconstructFromInk(
        pageIndex: 3,
        pageWidthPt: _pageWidthPt,
        pageHeightPt: _pageHeightPt,
        widthPx: _widthPx,
        heightPx: _heightPx,
        ink: ink,
        candidates: const <FormFieldCandidate>[],
        labels: labels,
        ocrUsed: true,
        pageContrastLow: false,
      ).toJson(),
    );
    expect(run(), run());
  });
}

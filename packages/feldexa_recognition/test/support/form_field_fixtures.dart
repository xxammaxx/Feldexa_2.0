// T402 host-test support: real fixture rasters, catalogue ground truth and the
// frozen one-to-one scoring rule.
//
// The rasters are committed PNG renders of the committed synthetic fixture
// PDFs at 200 DPI (Poppler, 1654 x 2339 px, opaque RGBA after decode). They are
// project-generated, contain no private data, and are byte-stable. Decoding uses
// the Flutter engine's PNG codec (`dart:ui`), so no new package dependency is
// added. Ground truth comes from the committed catalog; expected OCR files are
// loaded only to prove the detector never consumes them.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;

import 'package_root.dart';

/// Display size shared by both fixtures and every committed page.
const double formFixturePageWidthPt = 595.28;

/// Display height shared by both fixtures and every committed page.
const double formFixturePageHeightPt = 841.89;

/// One decoded page render.
final class FormFixtureRaster {
  const FormFixtureRaster({
    required this.fixtureId,
    required this.pageIndex,
    required this.widthPx,
    required this.heightPx,
    required this.rgba,
  });

  /// Catalogue fixture id (`sf-001`, `sf-006`).
  final String fixtureId;

  /// Zero-based page index.
  final int pageIndex;

  /// Raster width in pixels.
  final int widthPx;

  /// Raster height in pixels.
  final int heightPx;

  /// Opaque, non-premultiplied RGBA bytes.
  final Uint8List rgba;
}

/// One catalogue ground-truth field.
final class GroundTruthField {
  const GroundTruthField({
    required this.id,
    required this.type,
    required this.pageIndex,
    required this.rect,
  });

  /// Catalogue field id.
  final String id;

  /// Declared field type.
  final String type;

  /// Zero-based page index.
  final int pageIndex;

  /// Declared blank input rectangle in display points.
  final DisplayRect rect;
}

/// Repository root, resolved from the package-root helper.
Directory get formFixtureRepositoryRoot => packageRoot.parent.parent;

/// Decodes one committed fixture raster.
Future<FormFixtureRaster> loadFormFixtureRaster(
  String fixtureId,
  int pageIndex,
) async {
  final File file = File(
    '${packageRoot.path}/test/fixtures/t402/'
    '$fixtureId-${pageIndex + 1}.png',
  );
  final Uint8List bytes = file.readAsBytesSync();
  final ui.Codec codec = await ui.instantiateImageCodec(bytes);
  final ui.FrameInfo frame = await codec.getNextFrame();
  final ByteData? data = await frame.image.toByteData(
    format: ui.ImageByteFormat.rawRgba,
  );
  if (data == null) {
    throw StateError('could not decode ${file.path}');
  }
  return FormFixtureRaster(
    fixtureId: fixtureId,
    pageIndex: pageIndex,
    widthPx: frame.image.width,
    heightPx: frame.image.height,
    rgba: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
  );
}

/// Loads the catalogue ground truth for one fixture.
List<GroundTruthField> loadGroundTruth(String fixtureId) {
  final File file = File(
    '${formFixtureRepositoryRoot.path}/apps/feldexa_app/assets/fixtures/'
    'catalog.json',
  );
  final Map<String, Object?> catalog =
      jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  final List<Object?> fixtures = catalog['fixtures']! as List<Object?>;
  final Map<String, Object?> fixture = fixtures
      .cast<Map<String, Object?>>()
      .firstWhere((Map<String, Object?> entry) => entry['id'] == fixtureId);
  final Map<String, Object?> groundTruth =
      fixture['groundTruth']! as Map<String, Object?>;
  final List<Object?> fields = groundTruth['fields']! as List<Object?>;
  return <GroundTruthField>[
    for (final Object? entry in fields) _field(entry! as Map<String, Object?>),
  ];
}

/// Whether the committed expected-OCR observation file exists for a fixture.
///
/// The detector never reads it; tests use this only to prove that the frozen
/// field inventory is produced without OCR input.
bool hasExpectedOcr(String fixtureId) {
  return File(
    '${formFixtureRepositoryRoot.path}/apps/feldexa_app/assets/fixtures/'
    '$fixtureId.expected-ocr.json',
  ).existsSync();
}

GroundTruthField _field(Map<String, Object?> entry) {
  final Map<String, Object?> rect = entry['rect']! as Map<String, Object?>;
  return GroundTruthField(
    id: entry['id']! as String,
    type: entry['type']! as String,
    pageIndex: (entry['pageIndex']! as num).toInt(),
    rect: DisplayRect(
      x: (rect['xPt']! as num).toDouble(),
      y: (rect['yPt']! as num).toDouble(),
      width: (rect['widthPt']! as num).toDouble(),
      height: (rect['heightPt']! as num).toDouble(),
    ),
  );
}

/// Intersection-over-union of two display rectangles, 0..1.
double intersectionOverUnion(DisplayRect a, DisplayRect b) {
  final double left = math.max(a.x, b.x);
  final double top = math.max(a.y, b.y);
  final double right = math.min(a.x + a.width, b.x + b.width);
  final double bottom = math.min(a.y + a.height, b.y + b.height);
  if (right <= left || bottom <= top) {
    return 0;
  }
  final double intersection = (right - left) * (bottom - top);
  return intersection /
      (a.width * a.height + b.width * b.height - intersection);
}

/// One-to-one detection score (geometry-only).
///
/// This is the frozen one-to-one assignment (IoU >= 0.5, greedy, each field and
/// candidate used once). It is **not** the T389 strict rule: the detector
/// assigns no declared type/label, so `GroundTruthField.type` is not compared
/// here. Kind counts are pinned separately in the fixture test.
final class FormFixtureScore {
  const FormFixtureScore({
    required this.truePositives,
    required this.falsePositives,
    required this.falseNegatives,
    required this.bestIoUByField,
    required this.matchedFieldIds,
  });

  /// Fields matched by an unclaimed candidate with IoU >= 0.5.
  final int truePositives;

  /// Candidates left unclaimed by the one-to-one assignment.
  final int falsePositives;

  /// Ground-truth fields left unmatched.
  final int falseNegatives;

  /// Best IoU per ground-truth id, matched or not.
  final Map<String, double> bestIoUByField;

  /// Ground-truth ids that were assigned.
  final Set<String> matchedFieldIds;

  /// Precision, or 0 when no candidate was emitted.
  double get precision => truePositives + falsePositives == 0
      ? 0
      : truePositives / (truePositives + falsePositives);

  /// Recall, or 0 when the fixture declares no field.
  double get recall => truePositives + falseNegatives == 0
      ? 0
      : truePositives / (truePositives + falseNegatives);

  /// Harmonic mean of precision and recall.
  double get f1 {
    final double p = precision;
    final double r = recall;
    return p + r == 0 ? 0 : 2 * p * r / (p + r);
  }
}

/// Scores detections against one page's ground truth with the frozen rule.
FormFixtureScore scoreFields({
  required List<GroundTruthField> groundTruth,
  required List<FormFieldCandidate> detected,
  double minimumIoU = 0.5,
}) {
  final List<List<double>> pairs = <List<double>>[];
  final Map<String, double> best = <String, double>{};
  for (int fieldIndex = 0; fieldIndex < groundTruth.length; fieldIndex++) {
    double bestForField = 0;
    for (
      int candidateIndex = 0;
      candidateIndex < detected.length;
      candidateIndex++
    ) {
      final double overlapping = intersectionOverUnion(
        groundTruth[fieldIndex].rect,
        detected[candidateIndex].rect,
      );
      if (overlapping > bestForField) {
        bestForField = overlapping;
      }
      if (overlapping >= minimumIoU) {
        pairs.add(<double>[
          overlapping,
          fieldIndex.toDouble(),
          candidateIndex.toDouble(),
        ]);
      }
    }
    best[groundTruth[fieldIndex].id] = bestForField;
  }
  pairs.sort((List<double> a, List<double> b) {
    final int byIoU = b[0].compareTo(a[0]);
    if (byIoU != 0) {
      return byIoU;
    }
    final int byField = a[1].compareTo(b[1]);
    return byField != 0 ? byField : a[2].compareTo(b[2]);
  });
  final Set<int> claimedFields = <int>{};
  final Set<int> claimedCandidates = <int>{};
  final Set<String> matched = <String>{};
  for (final List<double> pair in pairs) {
    final int fieldIndex = pair[1].toInt();
    final int candidateIndex = pair[2].toInt();
    if (claimedFields.contains(fieldIndex) ||
        claimedCandidates.contains(candidateIndex)) {
      continue;
    }
    claimedFields.add(fieldIndex);
    claimedCandidates.add(candidateIndex);
    matched.add(groundTruth[fieldIndex].id);
  }
  return FormFixtureScore(
    truePositives: claimedFields.length,
    falsePositives: detected.length - claimedCandidates.length,
    falseNegatives: groundTruth.length - claimedFields.length,
    bestIoUByField: best,
    matchedFieldIds: matched,
  );
}

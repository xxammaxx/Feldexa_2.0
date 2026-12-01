// T402 host tests: the same mask contract and the same detector on a
// monochrome and a coloured committed fixture (issue #402).
//
// sf-001 declares 23 monochrome fields and sf-006 declares 11 coloured fields
// in the committed catalogue. Both use exactly one builder and one detector.
// Scoring is the frozen one-to-one rule (IoU >= 0.5, greedy, each field and
// candidate used once).

@TestOn('vm')
// ignore_for_file: avoid_print
library;

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/form_field_fixtures.dart';

void main() {
  late List<GroundTruthField> sf001;
  late List<GroundTruthField> sf006;

  setUpAll(() {
    sf001 = loadGroundTruth('sf-001');
    sf006 = loadGroundTruth('sf-006');
  });

  test('sf-001 monochrome: 23 declared fields are found by the same detector', () async {
    int truePositives = 0;
    int falsePositives = 0;
    int falseNegatives = 0;
    final List<double> matchedIoUs = <double>[];
    for (int pageIndex = 0; pageIndex < 2; pageIndex++) {
      final FormFixtureRaster raster = await loadFormFixtureRaster(
        'sf-001',
        pageIndex,
      );
      final FormFieldMask mask = FormFieldMaskBuilder.build(
        rgba: raster.rgba,
        widthPx: raster.widthPx,
        heightPx: raster.heightPx,
        pageWidthPt: formFixturePageWidthPt,
        pageHeightPt: formFixturePageHeightPt,
        pageIndex: pageIndex,
      );
      final FormFieldDetection detection = FormFieldDetector.detect(mask);
      final FormFixtureScore score = scoreFields(
        groundTruth: sf001
            .where((GroundTruthField field) => field.pageIndex == pageIndex)
            .toList(),
        detected: detection.fields,
      );
      truePositives += score.truePositives;
      falsePositives += score.falsePositives;
      falseNegatives += score.falseNegatives;
      for (final String id in score.matchedFieldIds) {
        matchedIoUs.add(score.bestIoUByField[id]!);
      }
      expect(
        mask.assessment.evidence,
        FormFieldMaskEvidence.structural,
        reason:
            'sf-$pageIndex is monochrome paper; colour is not a precondition',
      );
      expect(score.truePositives, detection.fields.length);
      expect(score.falsePositives, 0);
      expect(score.falseNegatives, 0);
      // Kind classification is pinned per page: 3 + 2 checkbox fields, the
      // rest text-shaped.
      expect(
        detection.checkboxes,
        hasLength(pageIndex == 0 ? 3 : 2),
        reason: 'sf-001/$pageIndex checkbox classification',
      );
      expect(
        detection.textFields,
        hasLength(pageIndex == 0 ? 10 : 8),
        reason: 'sf-001/$pageIndex text classification',
      );
    }

    final double precision = truePositives / (truePositives + falsePositives);
    final double recall = truePositives / (truePositives + falseNegatives);
    print(
      'sf-001: TP=$truePositives FP=$falsePositives FN=$falseNegatives '
      'P=${precision.toStringAsFixed(3)} R=${recall.toStringAsFixed(3)} '
      'minIoU=${matchedIoUs.reduce((double a, double b) => a < b ? a : b).toStringAsFixed(3)}',
    );
    expect(truePositives, 23);
    expect(precision, 1.0);
    expect(recall, 1.0);
    expect(matchedIoUs, hasLength(23));
    final double minimum = matchedIoUs.reduce(
      (double a, double b) => a < b ? a : b,
    );
    final double maximum = matchedIoUs.reduce(
      (double a, double b) => a > b ? a : b,
    );
    expect(minimum, closeTo(0.7018, 0.0005));
    expect(maximum, closeTo(0.9923, 0.0005));
  });

  test('sf-006 colour: 11 declared fields are found by the same detector', () async {
    int truePositives = 0;
    int falsePositives = 0;
    int falseNegatives = 0;
    final List<double> matchedIoUs = <double>[];
    for (int pageIndex = 0; pageIndex < 2; pageIndex++) {
      final FormFixtureRaster raster = await loadFormFixtureRaster(
        'sf-006',
        pageIndex,
      );
      final FormFieldMask mask = FormFieldMaskBuilder.build(
        rgba: raster.rgba,
        widthPx: raster.widthPx,
        heightPx: raster.heightPx,
        pageWidthPt: formFixturePageWidthPt,
        pageHeightPt: formFixturePageHeightPt,
        pageIndex: pageIndex,
      );
      final FormFieldDetection detection = FormFieldDetector.detect(mask);
      final FormFixtureScore score = scoreFields(
        groundTruth: sf006
            .where((GroundTruthField field) => field.pageIndex == pageIndex)
            .toList(),
        detected: detection.fields,
      );
      truePositives += score.truePositives;
      falsePositives += score.falsePositives;
      falseNegatives += score.falseNegatives;
      for (final String id in score.matchedFieldIds) {
        matchedIoUs.add(score.bestIoUByField[id]!);
      }
      expect(mask.assessment.evidence, FormFieldMaskEvidence.photometric);
      expect(score.truePositives, detection.fields.length);
      expect(score.falsePositives, 0);
      expect(score.falseNegatives, 0);
      expect(
        detection.checkboxes,
        hasLength(pageIndex == 0 ? 3 : 0),
        reason: 'sf-006/$pageIndex checkbox classification',
      );
      expect(
        detection.textFields,
        hasLength(pageIndex == 0 ? 6 : 2),
        reason: 'sf-006/$pageIndex text classification',
      );
    }

    final double precision = truePositives / (truePositives + falsePositives);
    final double recall = truePositives / (truePositives + falseNegatives);
    print(
      'sf-006: TP=$truePositives FP=$falsePositives FN=$falseNegatives '
      'P=${precision.toStringAsFixed(3)} R=${recall.toStringAsFixed(3)} '
      'minIoU=${matchedIoUs.reduce((double a, double b) => a < b ? a : b).toStringAsFixed(3)}',
    );
    expect(truePositives, 11);
    expect(precision, 1.0);
    expect(recall, 1.0);
    expect(matchedIoUs, hasLength(11));
    final double minimum = matchedIoUs.reduce(
      (double a, double b) => a < b ? a : b,
    );
    final double maximum = matchedIoUs.reduce(
      (double a, double b) => a > b ? a : b,
    );
    expect(minimum, closeTo(0.9497, 0.0005));
    expect(maximum, closeTo(0.9994, 0.0005));
  });

  test('both fixtures share one mask contract and one detector call', () async {
    for (final String fixtureId in <String>['sf-001', 'sf-006']) {
      final FormFixtureRaster raster = await loadFormFixtureRaster(
        fixtureId,
        0,
      );
      final FormFieldMask mask = FormFieldMaskBuilder.build(
        rgba: raster.rgba,
        widthPx: raster.widthPx,
        heightPx: raster.heightPx,
        pageWidthPt: formFixturePageWidthPt,
        pageHeightPt: formFixturePageHeightPt,
        pageIndex: 0,
      );
      expect(mask.widthPx, raster.widthPx);
      expect(mask.heightPx, raster.heightPx);
      expect(mask.pixels.length, raster.widthPx * raster.heightPx);
      expect(mask.provenance.length, mask.pixels.length);
      expect(mask.inkPixels.length, mask.pixels.length);
      expect(mask.pageWidthPt, formFixturePageWidthPt);
      expect(mask.pageHeightPt, formFixturePageHeightPt);
      final FormFieldDetection detection = FormFieldDetector.detect(mask);
      expect(detection.fields, isNotEmpty);
      expect(detection.pageUncertain, isFalse);
    }
  });

  test('fixture detection is deterministic and content-free', () async {
    final FormFixtureRaster raster = await loadFormFixtureRaster('sf-001', 0);
    FormFieldMask build() => FormFieldMaskBuilder.build(
      rgba: raster.rgba,
      widthPx: raster.widthPx,
      heightPx: raster.heightPx,
      pageWidthPt: formFixturePageWidthPt,
      pageHeightPt: formFixturePageHeightPt,
      pageIndex: 0,
    );
    final FormFieldMask first = build();
    final FormFieldMask second = build();
    final FormFieldDetection firstDetection = FormFieldDetector.detect(first);
    final FormFieldDetection secondDetection = FormFieldDetector.detect(second);

    expect(first.fingerprint, second.fingerprint);
    expect(
      firstDetection.toJson().toString(),
      secondDetection.toJson().toString(),
    );
    for (final FormFieldCandidate field in firstDetection.fields) {
      final Map<String, Object?> json = field.toJson();
      expect(json.containsKey('label'), isFalse);
      expect(json.containsKey('text'), isFalse);
      expect(json['evidence'], 'structural');
    }
  });

  test(
    'expected OCR artifacts exist, but ids stay geometric ordinals',
    () async {
      expect(hasExpectedOcr('sf-001'), isTrue);
      expect(hasExpectedOcr('sf-006'), isTrue);
      final FormFixtureRaster raster = await loadFormFixtureRaster('sf-006', 0);
      final FormFieldMask mask = FormFieldMaskBuilder.build(
        rgba: raster.rgba,
        widthPx: raster.widthPx,
        heightPx: raster.heightPx,
        pageWidthPt: formFixturePageWidthPt,
        pageHeightPt: formFixturePageHeightPt,
        pageIndex: 0,
      );
      final FormFieldDetection detection = FormFieldDetector.detect(mask);

      // The detector API has no OCR input; ids are positional ordinals from
      // the frozen mask. The companion negative source scan in
      // form_field_detector_test.dart is the real guard.
      for (final FormFieldCandidate field in detection.fields) {
        expect(RegExp(r'^f_p0_\d{4}$').hasMatch(field.id), isTrue);
        final Map<String, Object?> json = field.toJson();
        expect(json.containsKey('label'), isFalse);
        expect(json.containsKey('text'), isFalse);
      }
    },
  );
}

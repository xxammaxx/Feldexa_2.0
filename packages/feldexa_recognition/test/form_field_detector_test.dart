// T402 host tests: the single colour-agnostic geometry-first detector.
//
// The detector consumes only a FormFieldMask. These tests pin geometry,
// ordering, ids, filters, coordinate round-trips, uncertainty, and the absence
// of any OCR or legacy proposal-generator call.

@TestOn('vm')
library;

import 'dart:io';

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/raster.dart' show PixelRect;
import 'package:flutter_test/flutter_test.dart';

import 'support/package_root.dart';
import 'support/synthetic_form_page.dart';

const List<int> _ocher = <int>[196, 157, 86];
const List<int> _white = <int>[255, 255, 255];
const List<int> _ink = <int>[28, 28, 28];

FormFieldMask _mask(
  SyntheticFormPage page, {
  FormFieldMaskConfig config = FormFieldMaskConfig.production,
}) {
  return FormFieldMaskBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: page.pageWidthPt,
    pageHeightPt: page.pageHeightPt,
    pageIndex: 0,
    config: config,
  );
}

FormFieldDetection _detect(
  FormFieldMask mask, {
  FormFieldDetectorConfig config = FormFieldDetectorConfig.production,
}) => FormFieldDetector.detect(mask, config: config);

void main() {
  test('coordinate round-trip is stable through the detection report', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: _ocher,
    );
    final DisplayRect declared = DisplayRect(
      x: 190.25,
      y: 148.75,
      width: 300.5,
      height: 18,
    );
    final PixelRect span = FormFieldDetector.pixelRectForDisplayRect(
      rect: declared,
      widthPx: page.widthPx,
      heightPx: page.heightPx,
      pageWidthPt: page.pageWidthPt,
      pageHeightPt: page.pageHeightPt,
    );
    final DisplayRect mappedBack = FormFieldDetector.displayRectForPixelRect(
      rect: span,
      widthPx: page.widthPx,
      heightPx: page.heightPx,
      pageWidthPt: page.pageWidthPt,
      pageHeightPt: page.pageHeightPt,
    );
    for (int y = span.top; y < span.bottom; y++) {
      for (int x = span.left; x < span.right; x++) {
        page.setPixel(x, y, _white);
      }
    }
    final FormFieldDetection detection = _detect(_mask(page));

    expect(detection.fields, hasLength(1));
    final FormFieldCandidate field = detection.fields.single;
    expect(field.rect.x, closeTo(mappedBack.x, 0.125));
    expect(field.rect.y, closeTo(mappedBack.y, 0.125));
    expect(field.rect.width, closeTo(mappedBack.width, 0.125));
    expect(field.rect.height, closeTo(mappedBack.height, 0.125));
    final PixelRect roundTrip = FormFieldDetector.pixelRectForDisplayRect(
      rect: mappedBack,
      widthPx: page.widthPx,
      heightPx: page.heightPx,
      pageWidthPt: page.pageWidthPt,
      pageHeightPt: page.pageHeightPt,
    );
    // The documented inverse holds exactly for a pixel-edge-aligned rectangle.
    expect(roundTrip, span);
    // A detector report rounded to 1/8 pt may cover at most one more raster
    // pixel on each edge; it never drifts further.
    final PixelRect reportedSpan = FormFieldDetector.pixelRectForDisplayRect(
      rect: field.rect,
      widthPx: page.widthPx,
      heightPx: page.heightPx,
      pageWidthPt: page.pageWidthPt,
      pageHeightPt: page.pageHeightPt,
    );
    expect((reportedSpan.left - span.left).abs(), lessThanOrEqualTo(1));
    expect((reportedSpan.top - span.top).abs(), lessThanOrEqualTo(1));
    expect((reportedSpan.right - span.right).abs(), lessThanOrEqualTo(1));
    expect((reportedSpan.bottom - span.bottom).abs(), lessThanOrEqualTo(1));
  });

  test('reading order and ids are deterministic and strictly ordinal', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    );
    page.fillRectPt(400, 100, 120, 20, _white);
    page.fillRectPt(190, 200, 120, 20, _white);
    final FormFieldDetection detection = _detect(_mask(page));

    expect(detection.fields, hasLength(2));
    expect(detection.fields[0].rect.y, closeTo(100, 1));
    expect(detection.fields[1].rect.y, closeTo(200, 1));
    expect(detection.fields[0].id, 'f_p0_0001');
    expect(detection.fields[1].id, 'f_p0_0002');
    for (final FormFieldCandidate field in detection.fields) {
      expect(RegExp(r'^f_p\d+_\d{4}$').hasMatch(field.id), isTrue);
    }
  });

  test('checkbox is a geometry-only class, independent of colour', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    );
    page.fillRectPt(190, 430, 12, 12, _white);
    page.fillRectPt(320, 430, 200, 20, _white);
    final FormFieldDetection detection = _detect(_mask(page));

    final FormFieldCandidate checkbox = detection.checkboxes.single;
    final FormFieldCandidate text = detection.textFields.single;
    expect(checkbox.rect.width, closeTo(12, 1));
    expect(checkbox.rect.height, closeTo(12, 1));
    expect(text.rect.width, closeTo(200, 1));
  });

  test('print margin and page border are never fields', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    );
    page.fillRectPt(190, 4, 300, 10, _white);
    final FormFieldDetection detection = _detect(_mask(page));

    expect(detection.fields, isEmpty);
    expect(detection.rejectedByMargin, greaterThan(0));
    expect(detection.reason, FormFieldDetectionReason.noAcceptableCandidates);
    expect(detection.pageUncertain, isTrue);
  });

  test('components below the side minimum are rejected, not reported', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    );
    page.fillRectPt(190, 148, 3, 3, _white);
    final FormFieldDetection detection = _detect(_mask(page));

    expect(detection.fields, isEmpty);
    expect(detection.rejectedBySize, greaterThan(0));
  });

  test('a wide field at the model minimum height is accepted', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    )..fillRectPt(190, 148, 300, 7.1, _white);
    final FormFieldDetection detection = _detect(_mask(page));

    expect(detection.fields, hasLength(1));
    expect(detection.fields.single.kind, FormFieldKind.text);
  });

  test('an over-long aspect ratio is still rejected', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    )..fillRectPt(20, 148, 550, 6, _white);
    final FormFieldDetection detection = _detect(
      _mask(page, config: const FormFieldMaskConfig(morphologyRadiusPx: 0)),
    );

    expect(detection.fields, isEmpty);
    expect(detection.rejectedByAspect, greaterThan(0));
  });

  test('printed ink inside a candidate rejects it as non-field', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    );
    page.fillRectPt(190, 148, 300, 40, _white);
    // A solid printed block inside the light area; it does not split the white
    // region but makes the interior ink fraction exceed the 12 % limit.
    page.fillRectPt(200, 155, 100, 15, _ink);
    final FormFieldDetection detection = _detect(_mask(page));

    expect(detection.fields, isEmpty);
    expect(detection.rejectedByInk, greaterThan(0));
  });

  test('a printed placeholder below the ink limit does not reject a field', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    );
    page.fillRectPt(190, 148, 300, 40, _white);
    // 100 x 6 pt = 5 % ink, e.g. a printed date placeholder.
    page.fillRectPt(200, 160, 100, 6, _ink);
    final FormFieldDetection detection = _detect(_mask(page));

    expect(detection.fields, hasLength(1));
    expect(detection.fields.single.inkFraction, lessThan(0.12));
  });

  test('a mask component on the raster border is rejected as a margin', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _white,
    )..drawLinePt(190, 3, 490, 3, 2, _ink);
    final FormFieldDetection detection = _detect(_mask(page));

    expect(detection.fields, isEmpty);
    expect(detection.rejectedByBorder, greaterThan(0));
    expect(detection.pageUncertain, isTrue);
  });

  test('a light component over the decorative area limit is rejected', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    )..fillRectPt(90, 120, 400, 600, _white);
    final FormFieldDetection detection = _detect(_mask(page));

    expect(detection.fields, isEmpty);
    expect(detection.rejectedByDecorative, greaterThan(0));
  });

  test('a light component below the fill ratio is rejected', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    )..strokeRectPt(190, 300, 300, 100, 3, _white);
    final FormFieldDetection detection = _detect(_mask(page));

    expect(detection.fields, isEmpty);
    expect(detection.rejectedByFill, greaterThan(0));
  });

  test('an all-uncertain page reports page uncertainty', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: <int>[200, 200, 200],
    )..fillRectPt(190, 148, 300, 18, <int>[215, 215, 215]);
    final FormFieldMask mask = _mask(page);
    final FormFieldDetection detection = FormFieldDetector.detect(
      mask,
      config: const FormFieldDetectorConfig(uncertaintyConfidence: 0.995),
    );

    expect(detection.fields, hasLength(1));
    expect(detection.fields.single.uncertain, isTrue);
    expect(detection.reason, FormFieldDetectionReason.fieldCandidatesFound);
    expect(detection.pageUncertain, isTrue);
  });

  test('empty mask keeps page uncertainty explicit', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _white,
    );
    final FormFieldDetection detection = _detect(_mask(page));

    expect(detection.fields, isEmpty);
    expect(detection.pageUncertain, isTrue);
    expect(detection.reason, FormFieldDetectionReason.insufficientEvidence);
    expect(detection.maskAssessment.isInsufficientEvidence, isTrue);
  });

  test('equal masks produce byte-equal detection reports', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    );
    page.fillRectPt(190, 148, 300, 18, _white);
    page.fillRectPt(190, 502, 10, 10, _white);
    final FormFieldMask mask = _mask(page);
    final FormFieldDetection first = _detect(mask);
    final FormFieldDetection second = _detect(mask);

    expect(first.toJson().toString(), second.toJson().toString());
    expect(first.maskAssessment, same(mask.assessment));
  });

  test('normalized rectangles map linearly to page fractions', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    )..fillRectPt(190, 148, 300, 18, _white);
    final FormFieldCandidate field = _detect(_mask(page)).fields.single;

    expect(
      field.normalizedRect.x,
      closeTo(field.rect.x / page.pageWidthPt, 1e-12),
    );
    expect(
      field.normalizedRect.width,
      closeTo(field.rect.width / page.pageWidthPt, 1e-12),
    );
    expect(
      field.normalizedRect.height,
      closeTo(field.rect.height / page.pageHeightPt, 1e-12),
    );
  });

  test('detector source has no OCR or legacy proposal-generator path', () {
    final Directory source = Directory('${packageRoot.path}/lib/src');
    for (final String name in <String>[
      'form_field_mask.dart',
      'form_field_detector.dart',
    ]) {
      final String contents = File('${source.path}/$name').readAsStringSync();
      expect(
        RegExp(
          r"import\s+'[^']*(field_inventory|suggestion_schema|"
          r"color_|type_inference|page_analysis|ocr)[^']*'",
          multiLine: true,
        ).hasMatch(contents),
        isFalse,
        reason: '$name must not import legacy/OCR modules',
      );
      expect(
        RegExp(
          r'\b(FieldInventory|SuggestionBuilder|FieldSuggestion|'
          r'GeometryDetector|MlKit|TextRecognizer|Recognizer|Ocr[A-Za-z]*)\b',
        ).hasMatch(contents),
        isFalse,
        reason: '$name must not call legacy/OCR APIs',
      );
    }
  });
}

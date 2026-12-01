// T402 host tests: the unified adaptive field mask (issue #402).
//
// These tests pin the mask contract, the optional colour signal, the structural
// (monochrome) evidence path, weak-contrast behaviour, and the explicit
// uncertainty instead of a hallucinated field.

@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:flutter_test/flutter_test.dart';

import 'support/form_field_fixtures.dart' show intersectionOverUnion;
import 'support/synthetic_form_page.dart';

const List<int> _ocher = <int>[196, 157, 86];
const List<int> _navy = <int>[25, 35, 90];
const List<int> _green = <int>[44, 110, 74];
const List<int> _white = <int>[255, 255, 255];
const List<int> _ink = <int>[28, 28, 28];

FormFieldMask _mask(
  SyntheticFormPage page, {
  int pageIndex = 0,
  FormFieldMaskConfig config = FormFieldMaskConfig.production,
}) {
  return FormFieldMaskBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: page.pageWidthPt,
    pageHeightPt: page.pageHeightPt,
    pageIndex: pageIndex,
    config: config,
  );
}

FormFieldDetection _detect(FormFieldMask mask) =>
    FormFieldDetector.detect(mask);

void main() {
  test('mask contract: binary buffer, geometry, provenance and accessor', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    )..fillRectPt(190, 148, 300, 18, _white);
    final FormFieldMask mask = _mask(page);

    expect(mask.pixels.length, page.widthPx * page.heightPx);
    expect(mask.provenance.length, page.widthPx * page.heightPx);
    expect(mask.inkPixels.length, page.widthPx * page.heightPx);
    expect(mask.pageIndex, 0);
    expect(mask.pageWidthPt, page.pageWidthPt);
    expect(mask.pageHeightPt, page.pageHeightPt);
    expect(mask.assessment.pagePixelCount, page.widthPx * page.heightPx);
    for (final int byte in mask.pixels) {
      expect(byte == 0 || byte == 1, isTrue);
    }
    for (final int byte in mask.provenance) {
      expect(byte >= 0 && byte <= 3, isTrue);
    }
    expect(mask.isFieldPixel(page.pixelX(340), page.pixelY(156)), isTrue);
    expect(mask.isFieldPixel(page.pixelX(20), page.pixelY(20)), isFalse);
    expect(mask.isFieldPixel(-1, 0), isFalse);
    expect(mask.fieldPixelCount, greaterThan(0));
    expect(mask.assessment.hasColouredFormBackground, isTrue);
    expect(mask.assessment.evidence, FormFieldMaskEvidence.photometric);
    expect(mask.toJson()['fingerprint'], mask.fingerprint);
  });

  test('different coloured form backgrounds use one photometric mask', () {
    for (final List<int> background in <List<int>>[_ocher, _navy, _green]) {
      final SyntheticFormPage page = SyntheticFormPage(
        dpi: 150,
        background: background,
      )..fillRectPt(190, 148, 300, 18, _white);
      final FormFieldMask mask = _mask(page);
      final FormFieldDetection detection = _detect(mask);

      expect(
        mask.assessment.backgroundSource,
        FormFieldBackgroundSource.colouredForm,
      );
      expect(detection.fields, hasLength(1));
      final FormFieldCandidate field = detection.fields.single;
      expect(field.evidence, FormFieldCandidateEvidence.photometric);
      expect(field.kind, FormFieldKind.text);
      expect(field.rect.x, closeTo(190, 1));
      expect(field.rect.y, closeTo(148, 1));
      expect(field.rect.width, closeTo(300, 1));
      expect(field.rect.height, closeTo(18, 1));
    }
  });

  test('monochrome underlined field is found from structural evidence', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _white,
    )..drawLinePt(190, 166, 490, 166, 2, _ink);
    final FormFieldMask mask = _mask(page);
    final FormFieldDetection detection = _detect(mask);

    expect(mask.assessment.hasColouredFormBackground, isFalse);
    expect(mask.assessment.evidence, FormFieldMaskEvidence.structural);
    expect(detection.fields, hasLength(1));
    final FormFieldCandidate field = detection.fields.single;
    expect(field.evidence, FormFieldCandidateEvidence.structural);
    expect(field.kind, FormFieldKind.text);
    // Blank band above the rule: 300 x 24 pt, so it overlaps the 18 pt GT.
    final DisplayRect expected = DisplayRect(
      x: 190,
      y: 148,
      width: 300,
      height: 18,
    );
    // The painter draws a thick anti-aliased rule, so the measured band is a
    // little wider than the nominal 300 x 24 pt; the overlap stays strong.
    expect(
      intersectionOverUnion(field.rect, expected),
      greaterThanOrEqualTo(0.65),
    );
    expect(field.rect.y + field.rect.height, closeTo(166, 2));
  });

  test('monochrome enclosed box and checkbox use the same mask/detector', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _white,
    )..strokeRectPt(190, 152, 348.58, 76, 2, _ink);
    page.strokeRectPt(190, 502, 10, 10, 2, _ink);
    final FormFieldMask mask = _mask(page);
    final FormFieldDetection detection = _detect(mask);

    expect(detection.fields, hasLength(2));
    final FormFieldCandidate box = detection.fields.first;
    expect(box.kind, FormFieldKind.text);
    final DisplayRect expectedBox = DisplayRect(
      x: 190,
      y: 152,
      width: 348.58,
      height: 76,
    );
    expect(
      intersectionOverUnion(box.rect, expectedBox),
      greaterThanOrEqualTo(0.9),
    );
    final FormFieldCandidate checkbox = detection.fields.last;
    expect(checkbox.kind, FormFieldKind.checkbox);
    // The 2 pt painter stroke consumes part of the 10 pt outer square; the
    // real fixture pins the 9.4 pt interior against the 10 pt GT.
    expect(checkbox.rect.width, closeTo(10, 3));
    expect(checkbox.rect.height, closeTo(10, 3));
  });

  test(
    'weak but above-threshold contrast is detected with lower confidence',
    () {
      final SyntheticFormPage weak = SyntheticFormPage(
        dpi: 150,
        background: <int>[200, 200, 200],
      )..fillRectPt(190, 148, 300, 18, <int>[215, 215, 215]);
      final SyntheticFormPage strong = SyntheticFormPage(
        dpi: 150,
        background: <int>[120, 120, 120],
      )..fillRectPt(190, 148, 300, 18, _white);

      final FormFieldDetection weakDetection = _detect(_mask(weak));
      final FormFieldDetection strongDetection = _detect(_mask(strong));

      expect(weakDetection.fields, hasLength(1));
      expect(strongDetection.fields, hasLength(1));
      expect(
        weakDetection.fields.single.confidence,
        lessThan(strongDetection.fields.single.confidence),
      );
      expect(weakDetection.pageUncertain, isFalse);
    },
  );

  test('contrast below the threshold yields an empty, uncertain mask', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: <int>[200, 200, 200],
    )..fillRectPt(190, 148, 300, 18, <int>[208, 208, 208]);

    final FormFieldMask mask = _mask(page);
    final FormFieldDetection detection = _detect(mask);

    expect(mask.fieldPixelCount, 0);
    expect(mask.assessment.reason, FormFieldMaskReason.insufficientEvidence);
    expect(detection.fields, isEmpty);
    expect(detection.pageUncertain, isTrue);
    expect(detection.reason, FormFieldDetectionReason.insufficientEvidence);
  });

  test('white-on-white without structure: uncertainty, no hallucination', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _white,
    );
    final FormFieldMask mask = _mask(page);
    final FormFieldDetection detection = _detect(mask);

    expect(mask.fieldPixelCount, 0);
    expect(mask.assessment.isInsufficientEvidence, isTrue);
    expect(detection.fields, isEmpty);
    expect(detection.pageUncertain, isTrue);
    expect(detection.toJson()['fields'], isEmpty);
  });

  test('open page margin is not a potential input area', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    )..fillRectPt(0, 100, 60, 40, _white);

    final FormFieldMask mask = _mask(page);
    final FormFieldDetection detection = _detect(mask);

    expect(mask.isFieldPixel(0, page.pixelY(110)), isFalse);
    expect(detection.fields, isEmpty);
  });

  test('deterministic mask and detection for equal input', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    );
    page.fillRectPt(190, 148, 300, 18, _white);
    page.fillRectPt(190, 502, 10, 10, _white);

    final FormFieldMask first = _mask(page);
    final FormFieldMask second = _mask(page);
    final FormFieldDetection firstDetection = _detect(first);
    final FormFieldDetection secondDetection = _detect(second);

    expect(first.pixels, orderedEquals(second.pixels));
    expect(first.provenance, orderedEquals(second.provenance));
    expect(first.fingerprint, second.fingerprint);
    expect(first.toJson(), second.toJson());
    expect(
      firstDetection.toJson().toString(),
      secondDetection.toJson().toString(),
    );
  });

  test('different content produces a different mask fingerprint', () {
    final SyntheticFormPage first = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    )..fillRectPt(190, 148, 300, 18, _white);
    final SyntheticFormPage second = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    )..fillRectPt(190, 200, 300, 18, _white);

    expect(_mask(first).fingerprint, isNot(_mask(second).fingerprint));
  });

  test('framed coloured field is accepted, not dropped by the ring', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    )..fillRectPt(190, 148, 300, 18, _white);
    page.strokeRectPt(190, 148, 300, 18, 1.5, _ink);

    final FormFieldMask mask = _mask(page);
    final FormFieldDetection detection = _detect(mask);

    expect(
      mask.assessment.backgroundSource,
      FormFieldBackgroundSource.colouredForm,
    );
    expect(detection.fields, hasLength(1));
    final FormFieldCandidate field = detection.fields.single;
    expect(field.evidence, FormFieldCandidateEvidence.photometric);
    expect(field.kind, FormFieldKind.text);
    expect(field.rect.x, closeTo(190, 2));
    expect(field.rect.y, closeTo(148, 2));
    expect(field.rect.width, closeTo(300, 3));
    expect(field.rect.height, closeTo(18, 3));
  });

  test('mixed borderless and framed fields on one coloured form', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _navy,
    )..fillRectPt(190, 148, 300, 18, _white);
    page
      ..fillRectPt(190, 200, 300, 18, _white)
      ..strokeRectPt(190, 200, 300, 18, 1.5, _ink);

    final FormFieldDetection detection = _detect(_mask(page));

    expect(detection.fields, hasLength(2));
    expect(
      detection.fields.every(
        (FormFieldCandidate field) =>
            field.evidence == FormFieldCandidateEvidence.photometric,
      ),
      isTrue,
    );
    expect(detection.checkboxes, isEmpty);
    expect(detection.fields.first.rect.y, closeTo(148, 2));
    expect(detection.fields.last.rect.y, closeTo(200, 2));
  });

  test(
    'monochrome label + whitespace is a field without any line or frame',
    () {
      final SyntheticFormPage page = SyntheticFormPage(
        dpi: 150,
        background: _white,
      );
      // A short label run: six glyph-sized blocks with word gaps.
      for (int i = 0; i < 6; i++) {
        page.fillRectPt(190 + i * 10, 150, 8, 8, _ink);
      }
      // A compact right boundary (a unit/hint), not a line or frame.
      page.fillRectPt(500, 150, 8, 8, _ink);

      final FormFieldMask mask = _mask(page);
      final FormFieldDetection detection = _detect(mask);

      expect(mask.assessment.hasColouredFormBackground, isFalse);
      expect(mask.assessment.evidence, FormFieldMaskEvidence.structural);
      expect(mask.assessment.whitespaceBandCount, 1);
      expect(detection.fields, hasLength(1));
      final FormFieldCandidate field = detection.fields.single;
      expect(field.kind, FormFieldKind.text);
      expect(field.evidence, FormFieldCandidateEvidence.structural);
      expect(field.rect.x, closeTo(250, 5));
      expect(field.rect.width, closeTo(250, 6));
      expect(field.rect.y, closeTo(150, 2));
    },
  );

  test('a scaled glyph counter does not pass as a checkbox or text field', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: _white,
    )..strokeEllipsePt(300, 200, 8, 12, 2.2, _ink);

    final FormFieldMask mask = _mask(page);
    final FormFieldDetection detection = _detect(mask);

    expect(mask.assessment.enclosedHoleCount, 0);
    expect(detection.fields, isEmpty);
    expect(detection.pageUncertain, isTrue);
  });

  test('checkbox inside an enclosing frame stays a distinct field', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: _white,
    )..strokeRectPt(190, 148, 300, 300, 2, _ink);
    page.strokeRectPt(330, 288, 20, 20, 2, _ink);

    final FormFieldDetection detection = _detect(_mask(page));

    expect(detection.textFields, hasLength(1));
    expect(detection.checkboxes, hasLength(1));
    expect(
      detection.fields.every(
        (FormFieldCandidate field) => field.collapsedDuplicateCount == 0,
      ),
      isTrue,
    );
    expect(detection.pageUncertain, isFalse);
  });

  test('empty fillable table cells are kept, printed cells are not', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _white,
    )..strokeRectPt(190, 400, 300, 100, 2, _ink);
    page
      ..drawLinePt(340, 400, 340, 500, 2, _ink)
      ..drawLinePt(190, 450, 490, 450, 2, _ink);

    final FormFieldDetection empty = _detect(_mask(page));
    expect(empty.fields, hasLength(4));
    expect(empty.checkboxes, isEmpty);
    expect(empty.pageUncertain, isFalse);

    // Printed cells carry content and are dropped; the empty cell stays.
    page.fillRectPt(200, 410, 90, 8, _ink);
    page.fillRectPt(350, 410, 90, 8, _ink);
    page.fillRectPt(200, 460, 90, 8, _ink);
    final FormFieldDetection printed = _detect(_mask(page));
    expect(printed.fields, hasLength(1));
  });

  test('grey page keeps both photometric and structural evidence', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: <int>[200, 200, 200],
    )..fillRectPt(190, 148, 300, 18, _white);
    page
      ..drawLinePt(190, 300, 490, 300, 2, _ink)
      ..fillRectPt(190, 380, 300, 18, _white)
      ..strokeRectPt(190, 380, 300, 18, 1.5, _ink);

    final FormFieldMask mask = _mask(page);
    final FormFieldDetection detection = _detect(mask);

    expect(mask.assessment.backgroundSource, FormFieldBackgroundSource.paper);
    expect(mask.assessment.photometricPixelCount, greaterThan(0));
    expect(mask.assessment.structuralPixelCount, greaterThan(0));
    expect(mask.assessment.evidence, FormFieldMaskEvidence.mixed);
    expect(detection.fields, hasLength(3));
    expect(detection.pageUncertain, isFalse);
    final Set<FormFieldCandidateEvidence> evidences = detection.fields
        .map((FormFieldCandidate field) => field.evidence)
        .toSet();
    expect(evidences, contains(FormFieldCandidateEvidence.photometric));
    expect(evidences, contains(FormFieldCandidateEvidence.structural));
    expect(evidences, contains(FormFieldCandidateEvidence.mixed));
  });

  test('ambiguous background is propagated as page uncertainty', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: <int>[200, 60, 60],
    );
    const List<List<int>> stripes = <List<int>>[
      <int>[200, 60, 60],
      <int>[60, 200, 60],
      <int>[60, 60, 200],
      <int>[200, 200, 60],
      <int>[60, 200, 200],
      <int>[200, 60, 200],
    ];
    for (int i = 0; i < 14; i++) {
      page.fillRectPt(20 + i * 40, 20, 40, 800, stripes[i % stripes.length]);
    }
    page
      ..fillRectPt(190, 148, 300, 18, _white)
      ..strokeRectPt(190, 148, 300, 18, 1.5, _ink);

    final FormFieldMask mask = _mask(page);
    final FormFieldDetection detection = _detect(mask);

    expect(
      mask.assessment.backgroundSource,
      FormFieldBackgroundSource.ambiguous,
    );
    expect(mask.assessment.reason, FormFieldMaskReason.ambiguousBackground);
    expect(detection.fields, isNotEmpty);
    expect(detection.pageUncertain, isTrue);
  });

  test('mask buffers are unmodifiable views', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    )..fillRectPt(190, 148, 300, 18, _white);
    final FormFieldMask mask = _mask(page);

    expect(() => mask.pixels[0] = 1, throwsUnsupportedError);
    expect(() => mask.provenance[0] = 1, throwsUnsupportedError);
    expect(() => mask.inkPixels[0] = 1, throwsUnsupportedError);
  });

  test('fingerprint includes page geometry and the ink map', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _white,
    );
    final FormFieldMask narrow = _mask(page);
    final FormFieldMask wide = FormFieldMaskBuilder.build(
      rgba: page.rgba,
      widthPx: page.widthPx,
      heightPx: page.heightPx,
      pageWidthPt: 612,
      pageHeightPt: page.pageHeightPt,
      pageIndex: 0,
    );
    expect(narrow.fieldPixelCount, 0);
    expect(wide.fieldPixelCount, 0);
    expect(narrow.fingerprint, isNot(wide.fingerprint));

    final SyntheticFormPage inked = SyntheticFormPage(
      dpi: 150,
      background: _white,
    )..drawLinePt(300, 300, 305, 300, 1, _ink);
    final FormFieldMask clean = _mask(page);
    final FormFieldMask withInk = _mask(inked);
    expect(clean.fieldPixelCount, 0);
    expect(withInk.fieldPixelCount, 0);
    expect(clean.fingerprint, isNot(withInk.fingerprint));
  });

  test('inputs are validated without leaking content', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 72,
      background: _ocher,
    );
    expect(
      () => FormFieldMaskBuilder.build(
        rgba: page.rgba,
        widthPx: page.widthPx,
        heightPx: page.heightPx,
        pageWidthPt: page.pageWidthPt,
        pageHeightPt: page.pageHeightPt,
        pageIndex: -1,
      ),
      throwsArgumentError,
    );
    expect(
      () => FormFieldMaskBuilder.build(
        rgba: Uint8List(page.widthPx * page.heightPx * 4 - 1),
        widthPx: page.widthPx,
        heightPx: page.heightPx,
        pageWidthPt: page.pageWidthPt,
        pageHeightPt: page.pageHeightPt,
        pageIndex: 0,
      ),
      throwsArgumentError,
    );
  });
}

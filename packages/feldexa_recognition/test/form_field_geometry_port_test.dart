// FEX-DE geometry port: general caption band, nominal small-frame area and the
// default-off open-frame guard.
//
// The three layouts are general printed structures, not form ids: a table cell
// with one compact caption at its top (the writing band is below it), a
// 6.5 pt drawn option square whose raster interior is below 9 pt^2, and a
// U-shaped frame with a printed caption inside (reconstruction stays off by
// default). Every test is a host test on the synthetic painter; no OCR,
// renderer, emulator or form vocabulary is involved.

@TestOn('vm')
library;

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/synthetic_form_page.dart';

const List<int> _white = <int>[255, 255, 255];
const List<int> _ink = <int>[28, 28, 28];

/// A 2x2 grid with 235 x 59 pt cells at 150 dpi.
SyntheticFormPage _gridPage() {
  final SyntheticFormPage page = SyntheticFormPage(dpi: 150, background: _white)
    ..strokeRectPt(100, 200, 470, 118, 2, _ink);
  page
    ..drawLinePt(335, 200, 335, 318, 2, _ink)
    ..drawLinePt(100, 259, 570, 259, 2, _ink);
  return page;
}

/// A printed caption line: glyph-shaped ink strokes with word-sized gaps.
void _caption(
  SyntheticFormPage page,
  double leftPt,
  double topPt,
  double widthPt,
  double heightPt,
) {
  const int glyphs = 24;
  const double gapPt = 1;
  final double glyphWidthPt = (widthPt - gapPt * (glyphs - 1)) / glyphs;
  for (int glyph = 0; glyph < glyphs; glyph++) {
    page.fillRectPt(
      leftPt + glyph * (glyphWidthPt + gapPt),
      topPt,
      glyphWidthPt,
      heightPt,
      _ink,
    );
  }
}

/// Sets a filled pixel rectangle in inclusive pixel coordinates.
void _fillPixels(
  SyntheticFormPage page,
  int left,
  int top,
  int right,
  int bottom,
) {
  for (int y = top; y <= bottom; y++) {
    for (int x = left; x <= right; x++) {
      page.setPixel(x, y, _ink);
    }
  }
}

/// Draws a closed pixel frame around a blank interior.
void _drawPixelFrame(
  SyntheticFormPage page, {
  required int left,
  required int top,
  required int sidePx,
  required int strokePx,
}) {
  final int right = left + sidePx - 1;
  final int bottom = top + sidePx - 1;
  _fillPixels(page, left, top, right, top + strokePx - 1);
  _fillPixels(page, left, bottom - strokePx + 1, right, bottom);
  _fillPixels(page, left, top, left + strokePx - 1, bottom);
  _fillPixels(page, right - strokePx + 1, top, right, bottom);
}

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
  SyntheticFormPage page, {
  FormFieldMaskConfig config = FormFieldMaskConfig.production,
}) => FormFieldDetector.detect(_mask(page, config: config));

void main() {
  test('a top-captioned table cell keeps the blank band below the caption', () {
    final SyntheticFormPage page = _gridPage();
    _caption(page, 345, 205, 150, 7);

    final FormFieldDetection detection = _detect(page);

    expect(detection.fields, hasLength(4));
    final FormFieldCandidate cell = detection.fields.singleWhere(
      (FormFieldCandidate field) =>
          field.rect.x > 330 && field.rect.y > 200 && field.rect.y < 235,
    );
    // The field is the blank writing band below the one caption line, not the
    // whole printed cell and not the caption itself.
    expect(cell.rect.y, closeTo(213, 2.5));
    expect(cell.rect.height, greaterThan(35));
    expect(cell.rect.height, lessThan(49));
    expect(cell.inkFraction, 0);
    expect(cell.kind, FormFieldKind.text);
  });

  test('a top-captioned cell whose blank band is below the minimum stays '
      'printed content', () {
    final SyntheticFormPage page = _gridPage();
    _caption(page, 345, 200, 150, 7);
    _caption(page, 345, 230, 150, 7);

    final FormFieldDetection detection = _detect(page);

    // No blank row run reaches the 24 pt minimum, so the cell stays a printed
    // table cell and no band is invented.
    expect(detection.fields, hasLength(3));
    expect(
      detection.fields.any(
        (FormFieldCandidate field) =>
            field.rect.x > 330 && field.rect.y > 200 && field.rect.y < 240,
      ),
      isFalse,
    );
  });

  test('a U-frame with a printed caption stays unreconstructed by default '
      'and behind the flag', () {
    final SyntheticFormPage page =
        SyntheticFormPage(dpi: 200, background: _white)
          ..drawLinePt(100, 100, 100, 140, 1.5, _ink)
          ..drawLinePt(140, 100, 140, 140, 1.5, _ink)
          ..drawLinePt(100, 140, 140, 140, 1.5, _ink);
    _caption(page, 104, 104, 32, 6);

    final FormFieldMask defaultMask = _mask(page);
    expect(
      defaultMask.regions.where(
        (MaskRegion region) => region.surface == FieldSurface.openFrame,
      ),
      isEmpty,
    );
    expect(
      FormFieldDetector.detect(defaultMask).fields.where(
        (FormFieldCandidate field) => field.surface == FieldSurface.openFrame,
      ),
      isEmpty,
    );

    // The optional pass stays gated on the existing strict-blank interior: a
    // frame holding a caption is still refused, so the caption can never be
    // painted white for OCR.
    final FormFieldMask enabledMask = _mask(
      page,
      config: const FormFieldMaskConfig(openFrameReconstruction: true),
    );
    expect(
      enabledMask.regions.where(
        (MaskRegion region) => region.surface == FieldSurface.openFrame,
      ),
      isEmpty,
    );
  });

  test('a 6.5 pt drawn square with a sub-9 pt^2 interior is a checkbox', () {
    const int dpi = 200;
    final SyntheticFormPage page =
        SyntheticFormPage(dpi: dpi, background: _white)
          ..drawLinePt(50, 100, 550, 100, 1, _ink)
          ..drawLinePt(50, 130, 550, 130, 1, _ink);
    // The outer drawn side is 6.5 pt; a 5 px stroke leaves an 8x8 px interior,
    // 8.3 pt^2, below the 9 pt^2 enclosed-hole gate.
    final int sidePx = (6.5 * dpi / 72).round();
    _drawPixelFrame(
      page,
      left: page.pixelX(100),
      top: page.pixelY(110),
      sidePx: sidePx,
      strokePx: 5,
    );

    final FormFieldDetection detection = _detect(page);
    final List<FormFieldCandidate> checkboxes = detection.checkboxes
        .where(
          (FormFieldCandidate field) =>
              field.rect.x > 95 &&
              field.rect.x < 112 &&
              field.rect.y > 105 &&
              field.rect.y < 120,
        )
        .toList();

    expect(
      checkboxes,
      hasLength(1),
      reason: 'the small drawn square must survive the mask hole gate',
    );
    final FormFieldCandidate box = checkboxes.single;
    // The emitted rect is the measured frame rect and must satisfy the model's
    // 4 pt checkbox floor; the drawn outer side is 6.5 pt.
    expect(box.rect.width, greaterThanOrEqualTo(4));
    expect(box.rect.height, greaterThanOrEqualTo(4));
    expect(box.rect.width, lessThanOrEqualTo(6.5 + 0.6));
    expect(box.evidence, FormFieldCandidateEvidence.structural);
  });

  test('a dense printed table yields no fields', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: _white,
    );
    // A 2x2 ruled table whose every cell carries three printed text lines.
    for (final double y in <double>[200, 266, 332]) {
      page.drawLinePt(100, y, 400, y, 1, _ink);
    }
    for (final double x in <double>[100, 250, 400]) {
      page.drawLinePt(x, 200, x, 332, 1, _ink);
    }
    for (final double top in <double>[200, 266]) {
      for (final double left in <double>[100, 250]) {
        for (int line = 0; line < 3; line++) {
          _caption(page, left + 15, top + 12 + line * 12, 120, 5);
        }
      }
    }

    final FormFieldDetection detection = _detect(page);

    expect(detection.fields, isEmpty);
  });

  test('detection is raster-only: the mask needs no text layer or OCR', () {
    final SyntheticFormPage page = _gridPage();
    _caption(page, 345, 205, 150, 7);
    final FormFieldMask mask = _mask(page);

    // The caption band comes from ink rows and cell geometry alone; there is
    // no words/label/text argument on the mask or detector entry points.
    expect(
      mask.regions.where(
        (MaskRegion region) => region.surface == FieldSurface.bottomCaption,
      ),
      hasLength(1),
    );
    expect(FormFieldDetector.detect(mask).fields, hasLength(4));
  });

  test('a text-only page yields no fields', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _white,
    );
    for (int line = 0; line < 8; line++) {
      _caption(page, 100, 120.0 + line * 22, 400, 7);
    }

    final FormFieldDetection detection = _detect(page);

    expect(detection.fields, isEmpty);
    expect(detection.reason, FormFieldDetectionReason.insufficientEvidence);
  });
}

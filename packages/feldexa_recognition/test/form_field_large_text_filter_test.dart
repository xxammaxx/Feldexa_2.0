// T403 host tests: large text-bearing regions are not fillable fields.
//
// The filter is image-based: it uses the original render's dark-ink map from
// the mask preprocessing, never OCR, field ids or label text. The rule is
// calibrated on synthetic pages, not on an acceptance threshold:
//  * a large header/title box whose interior carries printed text is dropped,
//  * a large empty input area (for example a justification field) is kept,
//  * a small date mask with a printed placeholder is kept (below the area
//    floor; the 12 % ink limit still applies),
//  * a checkbox is kept (far below the area floor),
//  * a tall multiline input area with an empty interior is kept.

@TestOn('vm')
library;

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/synthetic_form_page.dart';

const List<int> _ocher = <int>[196, 157, 86];
const List<int> _white = <int>[255, 255, 255];
const List<int> _ink = <int>[28, 28, 28];

FormFieldDetection _detect(SyntheticFormPage page) {
  final FormFieldMask mask = FormFieldMaskBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: page.pageWidthPt,
    pageHeightPt: page.pageHeightPt,
    pageIndex: 0,
  );
  return FormFieldDetector.detect(mask);
}

/// Paints a printed text line as glyph-shaped ink strokes.
///
/// The gaps between the strokes are what make the ink text-like: one raster
/// row carries many horizontal runs, unlike a solid placeholder, a ruling
/// rule, or a nested frame.
void _printTextLine(
  SyntheticFormPage page,
  double leftPt,
  double topPt,
  double widthPt,
  double heightPt, {
  int glyphs = 24,
}) {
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

void main() {
  test('large header box with printed text is not an input field', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    );
    page.fillRectPt(150, 100, 280, 90, _white);
    _printTextLine(page, 160, 130, 250, 9);

    final FormFieldDetection detection = _detect(page);

    expect(detection.fields, isEmpty);
    expect(detection.rejectedByLargeText, greaterThan(0));
    expect(detection.reason, FormFieldDetectionReason.noAcceptableCandidates);
  });

  test('large empty input box stays a field', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    )..fillRectPt(150, 100, 280, 90, _white);

    final FormFieldDetection detection = _detect(page);

    expect(detection.fields, hasLength(1));
    final FormFieldCandidate field = detection.fields.single;
    expect(field.kind, FormFieldKind.text);
    expect(field.inkFraction, 0);
    expect(field.rect.width * field.rect.height, greaterThan(5000));
    expect(detection.rejectedByLargeText, 0);
  });

  test('small date mask with a printed placeholder stays a field', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    );
    page.fillRectPt(150, 100, 120, 20, _white);
    // Eight narrow glyph blocks hold the placeholder below the 12 % ink
    // limit; the whole mask is below the large-field area floor.
    _printTextLine(page, 158, 106, 50, 5, glyphs: 8);

    final FormFieldDetection detection = _detect(page);

    expect(detection.fields, hasLength(1));
    final FormFieldCandidate field = detection.fields.single;
    expect(field.kind, FormFieldKind.text);
    expect(field.inkFraction, lessThan(0.12));
    expect(field.rect.width * field.rect.height, lessThan(5000));
    expect(detection.rejectedByLargeText, 0);
  });

  test('checkbox is never large enough to be filtered', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    )..fillRectPt(150, 100, 12, 12, _white);

    final FormFieldDetection detection = _detect(page);

    expect(detection.fields, hasLength(1));
    expect(detection.fields.single.kind, FormFieldKind.checkbox);
    expect(detection.rejectedByLargeText, 0);
  });

  test('tall multiline input area with an empty interior stays a field', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    );
    // A printed label above the area is not part of the white component.
    _printTextLine(page, 150, 360, 160, 8, glyphs: 6);
    page.fillRectPt(150, 380, 300, 140, _white);

    final FormFieldDetection detection = _detect(page);

    expect(detection.fields, hasLength(1));
    final FormFieldCandidate field = detection.fields.single;
    expect(field.kind, FormFieldKind.text);
    expect(field.inkFraction, 0);
    expect(field.rect.height, greaterThan(100));
    expect(detection.rejectedByLargeText, 0);
  });

  test('wide/short signature row with a printed prompt stays a field', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _ocher,
    );
    // A wide, short strip on the bottom edge, with a text-like printed prompt
    // inside. Without the signature guard the ink would match the large-text
    // rule; the guard keeps the row.
    page.fillRectPt(70, 700, 460, 34, _white);
    _printTextLine(page, 90, 712, 150, 6);

    final FormFieldDetection detection = _detect(page);

    expect(detection.fields, hasLength(1));
    final FormFieldCandidate field = detection.fields.single;
    expect(field.kind, FormFieldKind.text);
    expect(field.rect.width, greaterThan(400));
    expect(field.rect.height, lessThan(40));
    expect(field.inkFraction, greaterThan(0));
    expect(detection.rejectedByLargeText, 0);
  });
}

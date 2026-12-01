// #402 text-mask tests: mask field interiors, keep the rest readable for OCR.
@TestOn('vm')
library;

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/text_mask.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/synthetic_form_page.dart';

const double _pageWidthPt = 595.28;
const double _pageHeightPt = 841.89;

SyntheticFormPage _page() => SyntheticFormPage(
  dpi: 150,
  background: const <int>[196, 157, 86],
  pageWidthPt: _pageWidthPt,
  pageHeightPt: _pageHeightPt,
)..fillRectPt(100, 100, 200, 20, const <int>[255, 255, 255]);

TextMaskResult _build(SyntheticFormPage page) {
  final FormFieldMask mask = FormFieldMaskBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
    pageIndex: 0,
  );
  final FormFieldDetection detection = FormFieldDetector.detect(mask);
  return TextMaskBuilder.build(
    rgba: page.rgba,
    mask: mask,
    fields: detection.fields,
  );
}

void main() {
  test('the field interior is white and the mask is full-page gray8', () {
    final SyntheticFormPage page = _page();
    final TextMaskResult mask = _build(page);
    expect(mask.widthPx, page.widthPx);
    expect(mask.heightPx, page.heightPx);
    expect(mask.grayBytes.length, page.widthPx * page.heightPx);
    expect(mask.maskedFieldCount, 1);
    expect(mask.inventoryFieldIds, <String>['f_p0_0001']);
    // A pixel inside the field is painted white; a pixel in the form face is
    // normalised, not the raw ocher luminance.
    final int fieldX = ((100 + 100) * page.pixelsPerPtX).round();
    final int fieldY = ((100 + 10) * page.pixelsPerPtY).round();
    expect(mask.luminanceAt(fieldX, fieldY), 255);
    final int faceX = (10 * page.pixelsPerPtX).round();
    final int faceY = (400 * page.pixelsPerPtY).round();
    expect(mask.luminanceAt(faceX, faceY), lessThan(255));
  });

  test('the OCR hand-off is a tight gray8 value, not a port DTO', () {
    final TextMaskResult mask = _build(_page());
    final TextMaskOcrInput input = mask.toOcrInput();
    expect(input.width, mask.widthPx);
    expect(input.height, mask.heightPx);
    expect(input.bytesPerRow, mask.widthPx);
    expect(input.format, 'gray8');
    expect(input.bytes.length, mask.widthPx * mask.heightPx);
    // copyBytes is mutable and independent of the immutable mask view.
    final List<int> copy = input.copyBytes();
    copy[0] = 7;
    expect(input.bytes[0], isNot(7));
  });

  test('the text mask is deterministic', () {
    final TextMaskResult first = _build(_page());
    final TextMaskResult second = _build(_page());
    expect(first.grayBytes, second.grayBytes);
    expect(first.inventoryFingerprint, second.inventoryFingerprint);
  });

  test('an empty inventory masks nothing', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: const <int>[255, 255, 255],
      pageWidthPt: _pageWidthPt,
      pageHeightPt: _pageHeightPt,
    );
    final TextMaskResult mask = _build(page);
    expect(mask.maskedFieldCount, 0);
    expect(mask.maskedPixelCount, 0);
  });
}

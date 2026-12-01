// #402 text-mask tests: mask field interiors, keep the rest readable for OCR.
@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/raster.dart';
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

  test('a non-opaque or short buffer is a content-free error', () {
    final SyntheticFormPage page = _page();
    final FormFieldMask mask = FormFieldMaskBuilder.build(
      rgba: page.rgba,
      widthPx: page.widthPx,
      heightPx: page.heightPx,
      pageWidthPt: _pageWidthPt,
      pageHeightPt: _pageHeightPt,
      pageIndex: 0,
    );
    final List<FormFieldCandidate> fields = FormFieldDetector.detect(mask)
        .fields;

    final Uint8List translucent = Uint8List.fromList(page.rgba)..[3] = 128;
    expect(
      () =>
          TextMaskBuilder.build(rgba: translucent, mask: mask, fields: fields),
      throwsArgumentError,
    );
    expect(
      () => TextMaskBuilder.build(
        rgba: Uint8List(99),
        mask: mask,
        fields: fields,
      ),
      throwsArgumentError,
    );
  });

  test('masks every detected field white and keeps the labels dark', () {
    final SyntheticFormPage page =
        SyntheticFormPage(
            dpi: 200,
            background: const <int>[196, 157, 86],
            pageWidthPt: _pageWidthPt,
            pageHeightPt: _pageHeightPt,
          )
          ..fillRectPt(80, 100, 300, 22, const <int>[255, 255, 255])
          ..fillRectPt(80, 140, 300, 22, const <int>[255, 255, 255])
          // Printed content inside the fields must be removed by the mask.
          ..fillRectPt(90, 108, 6, 4, const <int>[30, 30, 30])
          ..fillRectPt(90, 148, 6, 4, const <int>[30, 30, 30])
          // Labels outside the fields must survive as dark text.
          ..fillRectPt(30, 104, 35, 8, const <int>[30, 30, 30])
          ..fillRectPt(30, 144, 35, 8, const <int>[30, 30, 30]);
    final TextMaskResult mask = _build(page);
    expect(mask.maskedFieldCount, 2);
    expect(mask.inventoryFieldIds, hasLength(2));

    int expectedMaskedPixels = 0;
    final List<FormFieldCandidate> fields = <FormFieldCandidate>[];
    final FormFieldMask fieldMask = FormFieldMaskBuilder.build(
      rgba: page.rgba,
      widthPx: page.widthPx,
      heightPx: page.heightPx,
      pageWidthPt: _pageWidthPt,
      pageHeightPt: _pageHeightPt,
      pageIndex: 0,
    );
    fields.addAll(FormFieldDetector.detect(fieldMask).fields);
    for (final FormFieldCandidate candidate in fields) {
      final PixelRect span = TextMaskBuilder.pixelRectForDisplayRect(
        rect: candidate.rect,
        widthPx: page.widthPx,
        heightPx: page.heightPx,
        pageWidthPt: _pageWidthPt,
        pageHeightPt: _pageHeightPt,
      );
      expectedMaskedPixels += span.area;
      for (int y = span.top; y < span.bottom; y++) {
        for (int x = span.left; x < span.right; x++) {
          expect(mask.luminanceAt(x, y), 255, reason: candidate.id);
        }
      }
    }
    expect(mask.maskedPixelCount, expectedMaskedPixels);
    expect(mask.luminanceAt(page.pixelX(45), page.pixelY(108)), lessThan(64));
    expect(mask.luminanceAt(page.pixelX(45), page.pixelY(148)), lessThan(64));
    expect(
      mask.luminanceAt(page.pixelX(500), page.pixelY(700)),
      greaterThan(128),
    );
  });

  test('normalises a dark header locally without inverting the page', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: const <int>[196, 157, 86],
      pageWidthPt: _pageWidthPt,
      pageHeightPt: _pageHeightPt,
    )..fillRectPt(0, 0, _pageWidthPt, 90, const <int>[25, 35, 90]);
    // Thin light strokes act as the letterhead print: narrower than one
    // classification tile, so the tile majority stays the dark background.
    for (int i = 0; i < 8; i++) {
      page.fillRectPt(60 + i * 14, 25, 4, 40, const <int>[255, 255, 255]);
    }
    page
      ..fillRectPt(60, 74, 90, 4, const <int>[255, 255, 255])
      ..fillRectPt(60, 180, 120, 10, const <int>[30, 30, 30])
      ..fillRectPt(80, 250, 300, 22, const <int>[255, 255, 255]);
    final TextMaskResult mask = _build(page);
    expect(mask.maskedFieldCount, greaterThanOrEqualTo(1));
    expect(mask.contrastStretched, isTrue);
    expect(mask.invertedAreaCount, greaterThan(0));
    expect(mask.darkTileCount, greaterThan(0));
    expect(
      mask.invertedAreaCount,
      lessThan((page.widthPx * page.heightPx) ~/ 4),
    );
    // The dark header becomes light and its light print becomes dark.
    expect(
      mask.luminanceAt(page.pixelX(10), page.pixelY(10)),
      greaterThan(200),
    );
    expect(mask.luminanceAt(page.pixelX(61.5), page.pixelY(30)), lessThan(64));
    // The body is not globally inverted.
    expect(
      mask.luminanceAt(page.pixelX(400), page.pixelY(400)),
      greaterThan(200),
    );
    expect(mask.luminanceAt(page.pixelX(80), page.pixelY(185)), lessThan(64));
  });

  test('applies a robust percentile stretch to a low-contrast page', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: const <int>[150, 150, 150],
      pageWidthPt: _pageWidthPt,
      pageHeightPt: _pageHeightPt,
    )..fillRectPt(80, 100, 300, 22, const <int>[255, 255, 255]);
    // More than 1 % of the page is 100-level print, so the lower percentile
    // binds and the stretch is exercised.
    for (int row = 0; row < 20; row++) {
      page.fillRectPt(60, 300 + row * 14, 480, 6, const <int>[100, 100, 100]);
    }
    final TextMaskResult mask = _build(page);
    expect(mask.contrastStretched, isTrue);
    expect(mask.contrastLowBound, 100);
    expect(mask.contrastHighBound, 150);
    expect(mask.luminanceAt(page.pixelX(200), page.pixelY(303)), 0);
    expect(mask.luminanceAt(page.pixelX(500), page.pixelY(700)), 255);
  });

  test('skips the contrast stretch below the minimum span on a flat page', () {
    // The 1 %/99 % span is 10, inside 1..15: the stretch is skipped and the
    // raw luminance kept. A `> 0` guard would stretch (150 -> 0, 160 -> 255).
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: const <int>[160, 160, 160],
      pageWidthPt: _pageWidthPt,
      pageHeightPt: _pageHeightPt,
    );
    for (int row = 0; row < 8; row++) {
      page.fillRectPt(40, 300 + row * 30, 480, 20, const <int>[150, 150, 150]);
    }
    final TextMaskResult mask = _build(page);
    expect(mask.contrastStretched, isFalse);
    expect(mask.contrastLowBound, 0);
    expect(mask.contrastHighBound, 255);
    expect(mask.darkTileCount, 0);
    expect(mask.invertedAreaCount, 0);
    expect(mask.luminanceAt(page.pixelX(100), page.pixelY(700)), 160);
    expect(mask.luminanceAt(page.pixelX(100), page.pixelY(310)), 150);
  });

  test('keeps field interiors white inside a dark header band', () {
    final SyntheticFormPage page =
        SyntheticFormPage(
            dpi: 200,
            background: const <int>[255, 255, 255],
            pageWidthPt: _pageWidthPt,
            pageHeightPt: _pageHeightPt,
          )
          ..fillRectPt(0, 0, _pageWidthPt, 300, const <int>[25, 35, 90])
          ..fillRectPt(100, 100, 200, 20, const <int>[255, 255, 255]);
    final TextMaskResult mask = _build(page);
    expect(mask.maskedFieldCount, greaterThanOrEqualTo(1));
    final FormFieldMask fieldMask = FormFieldMaskBuilder.build(
      rgba: page.rgba,
      widthPx: page.widthPx,
      heightPx: page.heightPx,
      pageWidthPt: _pageWidthPt,
      pageHeightPt: _pageHeightPt,
      pageIndex: 0,
    );
    for (final FormFieldCandidate candidate in FormFieldDetector.detect(
      fieldMask,
    ).fields) {
      final PixelRect span = TextMaskBuilder.pixelRectForDisplayRect(
        rect: candidate.rect,
        widthPx: page.widthPx,
        heightPx: page.heightPx,
        pageWidthPt: _pageWidthPt,
        pageHeightPt: _pageHeightPt,
      );
      for (int y = span.top; y < span.bottom; y++) {
        for (int x = span.left; x < span.right; x++) {
          expect(mask.luminanceAt(x, y), 255, reason: candidate.id);
        }
      }
    }
    // The band itself is inverted to light; the paper body stays light.
    expect(
      mask.luminanceAt(page.pixelX(500), page.pixelY(20)),
      greaterThan(200),
    );
    expect(
      mask.luminanceAt(page.pixelX(500), page.pixelY(700)),
      greaterThan(200),
    );
  });

  test('counts the dark-band gate on tile area, not dark pixels', () {
    final SyntheticFormPage page =
        SyntheticFormPage(
            dpi: 200,
            background: const <int>[255, 255, 255],
            pageWidthPt: 300,
            pageHeightPt: 400,
          )
          ..fillRectPt(30, 30, 240, 340, const <int>[196, 157, 86])
          ..fillRectPt(80, 100, 150, 20, const <int>[255, 255, 255])
          ..fillRectPt(80, 140, 150, 20, const <int>[255, 255, 255])
          ..fillRectPt(40, 220, 100, 10, const <int>[30, 30, 30]);
    final TextMaskResult mask = _build(page);
    final int pagePixels = page.widthPx * page.heightPx;
    // A 100 x 10 pt label prints 0.83 % of the page, but its dark tiles cover
    // more than the 1 % gate, so the documented boundary inverts the label.
    expect(mask.invertedAreaCount / pagePixels, greaterThanOrEqualTo(0.01));
    expect(mask.invertedAreaCount / pagePixels, lessThan(0.05));
    expect(
      mask.luminanceAt(page.pixelX(90), page.pixelY(225)),
      greaterThan(200),
    );
  });

  test('is not the simple inverse of the field mask (labels survive)', () {
    final SyntheticFormPage page =
        SyntheticFormPage(
            dpi: 200,
            background: const <int>[196, 157, 86],
            pageWidthPt: _pageWidthPt,
            pageHeightPt: _pageHeightPt,
          )
          ..fillRectPt(80, 100, 300, 22, const <int>[255, 255, 255])
          ..fillRectPt(30, 104, 35, 8, const <int>[30, 30, 30]);
    final TextMaskResult mask = _build(page);
    final FormFieldMask fieldMask = FormFieldMaskBuilder.build(
      rgba: page.rgba,
      widthPx: page.widthPx,
      heightPx: page.heightPx,
      pageWidthPt: _pageWidthPt,
      pageHeightPt: _pageHeightPt,
      pageIndex: 0,
    );
    final FormFieldCandidate candidate = FormFieldDetector.detect(fieldMask)
        .fields
        .single;
    final PixelRect span = TextMaskBuilder.pixelRectForDisplayRect(
      rect: candidate.rect,
      widthPx: page.widthPx,
      heightPx: page.heightPx,
      pageWidthPt: _pageWidthPt,
      pageHeightPt: _pageHeightPt,
    );
    // The non-field background keeps a real grey value, not 0/255.
    final int background = mask.luminanceAt(page.pixelX(500), page.pixelY(700));
    expect(background, allOf(isNot(0), isNot(255)));
    // The field is white in the real mask but black in a naive inverse.
    expect(mask.luminanceAt(span.left, span.top), 255);
    // The outside label stays dark in the real mask.
    expect(mask.luminanceAt(page.pixelX(45), page.pixelY(108)), lessThan(64));
  });
}

// T389 PASS B host tests: complementary colour text mask.
// ignore_for_file: depend_on_referenced_packages

@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:feldexa_recognition/src/color_field_inventory.dart';
import 'package:feldexa_recognition/src/color_text_mask.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart';
import 'package:feldexa_recognition/src/raster.dart';
import 'package:flutter_test/flutter_test.dart';

const double _pageWidthPt = 595.28;
const double _pageHeightPt = 841.89;

const List<int> _ocher = <int>[196, 157, 86];
const List<int> _white = <int>[255, 255, 255];
const List<int> _ink = <int>[30, 30, 30];
const List<int> _navy = <int>[25, 35, 90];

/// A synthetic upright RGBA page at a chosen DPI.
class _Page {
  _Page({
    required this.dpi,
    required List<int> background,
    this.pageWidthPt = _pageWidthPt,
    this.pageHeightPt = _pageHeightPt,
  }) : widthPx = (pageWidthPt / 72 * dpi).round(),
       heightPx = (pageHeightPt / 72 * dpi).round() {
    rgba = Uint8List(widthPx * heightPx * 4);
    fillAll(background);
  }

  final int dpi;
  final double pageWidthPt;
  final double pageHeightPt;
  final int widthPx;
  final int heightPx;
  late final Uint8List rgba;

  double get pixelsPerPtX => widthPx / pageWidthPt;
  double get pixelsPerPtY => heightPx / pageHeightPt;

  int pixelX(double xPt) => (xPt * pixelsPerPtX).round().clamp(0, widthPx);
  int pixelY(double yPt) => (yPt * pixelsPerPtY).round().clamp(0, heightPx);

  void fillAll(List<int> color) {
    for (int i = 0; i < widthPx * heightPx; i++) {
      final int offset = i * 4;
      rgba[offset] = color[0];
      rgba[offset + 1] = color[1];
      rgba[offset + 2] = color[2];
      rgba[offset + 3] = 255;
    }
  }

  void setPixel(int x, int y, List<int> color) {
    if (x < 0 || y < 0 || x >= widthPx || y >= heightPx) {
      return;
    }
    final int offset = (y * widthPx + x) * 4;
    rgba[offset] = color[0];
    rgba[offset + 1] = color[1];
    rgba[offset + 2] = color[2];
    rgba[offset + 3] = 255;
  }

  void fillRectPt(
    double xPt,
    double yPt,
    double widthPt,
    double heightPt,
    List<int> color,
  ) {
    final int left = pixelX(xPt);
    final int top = pixelY(yPt);
    final int right = pixelX(xPt + widthPt);
    final int bottom = pixelY(yPt + heightPt);
    for (int y = top; y < bottom; y++) {
      for (int x = left; x < right; x++) {
        setPixel(x, y, color);
      }
    }
  }
}

ColorFieldInventory _inventory(_Page page, {int pageIndex = 0}) {
  return ColorFieldInventoryBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: page.pageWidthPt,
    pageHeightPt: page.pageHeightPt,
    pageIndex: pageIndex,
  );
}

ColorTextMaskResult _mask(
  _Page page,
  ColorFieldInventory inventory, {
  ColorTextMaskConfig config = ColorTextMaskConfig.production,
}) {
  return ColorTextMaskBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: page.pageWidthPt,
    pageHeightPt: page.pageHeightPt,
    pageIndex: inventory.pageIndex,
    inventory: inventory,
    config: config,
  );
}

PixelRect _span(_Page page, DisplayRect rect) {
  return ColorTextMaskBuilder.pixelRectForDisplayRect(
    rect: rect,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: page.pageWidthPt,
    pageHeightPt: page.pageHeightPt,
  );
}

int _nonWhiteIn(ColorTextMaskResult result, PixelRect span) {
  int nonWhite = 0;
  for (int y = span.top; y < span.bottom; y++) {
    for (int x = span.left; x < span.right; x++) {
      if (result.luminanceAt(x, y) != 255) {
        nonWhite++;
      }
    }
  }
  return nonWhite;
}

void _expectContentFreeArgumentError(void Function() body) {
  try {
    body();
  } on ArgumentError catch (error) {
    final String message = error.toString();
    expect(message.length, lessThan(240), reason: message);
    expect(message, isNot(contains('\n')), reason: message);
    return;
  }
  fail('expected a content-free ArgumentError');
}

void main() {
  test('masks field interiors white and keeps labels readable end-to-end', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 300, 22, _white)
      ..fillRectPt(80, 140, 300, 22, _white)
      // User/printed ink inside the fields, below PASS A's 3 % gate, must be
      // removed by the mask.
      ..fillRectPt(90, 108, 6, 4, _ink)
      ..fillRectPt(90, 148, 6, 4, _ink)
      // Labels outside the fields must survive as readable dark text.
      ..fillRectPt(30, 104, 35, 8, _ink)
      ..fillRectPt(30, 144, 35, 8, _ink);

    final ColorFieldInventory inventory = _inventory(page);
    expect(inventory.fields, hasLength(2));
    expect(inventory.fields.every((c) => c.kind == ColorFieldKind.text), true);

    final ColorTextMaskResult result = _mask(page, inventory);

    expect(result.maskedFieldCount, 2);
    expect(result.inventoryFieldIds, <String>[
      for (final ColorFieldCandidate candidate in inventory.fields)
        candidate.id,
    ]);
    expect(result.inventoryFingerprint, startsWith('p0|2|'));
    expect(result.inventoryFingerprint, contains(inventory.fields.first.id));
    expect(result.widthPx, page.widthPx);
    expect(result.heightPx, page.heightPx);
    expect(result.grayBytes.length, page.widthPx * page.heightPx);

    int expectedMaskedPixels = 0;
    for (final ColorFieldCandidate candidate in inventory.fields) {
      final PixelRect span = _span(page, candidate.rect);
      expectedMaskedPixels += span.area;
      expect(_nonWhiteIn(result, span), 0, reason: candidate.id);
    }
    expect(result.maskedPixelCount, expectedMaskedPixels);

    // The small field content is gone (inside span, asserted above); the
    // outside labels are still dark.
    expect(result.luminanceAt(page.pixelX(45), page.pixelY(108)), lessThan(64));
    expect(result.luminanceAt(page.pixelX(45), page.pixelY(148)), lessThan(64));
    // Background away from fields and labels stays light.
    expect(
      result.luminanceAt(page.pixelX(500), page.pixelY(700)),
      greaterThan(128),
    );

    final Map<String, Object?> json = result.toJson();
    for (final String key in <String>[
      'pageIndex',
      'pageSizePt',
      'widthPx',
      'heightPx',
      'inventoryFingerprint',
      'inventoryFieldIds',
      'maskedFieldCount',
      'maskedPixelCount',
      'invertedAreaCount',
      'darkTileCount',
      'contrastLowBound',
      'contrastHighBound',
      'contrastStretched',
      'nonFieldPixelCount',
      'ocrInput',
    ]) {
      expect(json, contains(key));
    }
  });

  test(
    'masks only the given rectangles with a stable coordinate roundtrip',
    () {
      final _Page page = _Page(dpi: 200, background: _ocher)
        ..fillRectPt(100, 100, 200, 20, _white);
      final ColorFieldInventory inventory = _inventory(page);
      expect(inventory.fields, hasLength(1));
      final ColorFieldCandidate candidate = inventory.fields.single;
      final PixelRect span = _span(page, candidate.rect);

      // A marker outside the span proves the mask is half-open at `right`.
      final int markerY = span.top + span.height ~/ 2;
      page.setPixel(span.right, markerY, _ink);

      final ColorTextMaskResult result = _mask(page, inventory);

      expect(result.maskedFieldCount, 1);
      expect(result.maskedPixelCount, span.area);
      expect(_nonWhiteIn(result, span), 0);
      expect(result.luminanceAt(span.right - 1, markerY), 255);
      expect(result.luminanceAt(span.right, markerY), lessThan(128));

      // display -> pixel -> display -> pixel is exact, and the point-space
      // rectangle round-trips within one raster pixel.
      final DisplayRect back = ColorTextMaskBuilder.displayRectForPixelRect(
        rect: span,
        widthPx: page.widthPx,
        heightPx: page.heightPx,
        pageWidthPt: page.pageWidthPt,
        pageHeightPt: page.pageHeightPt,
      );
      expect(
        ColorTextMaskBuilder.pixelRectForDisplayRect(
          rect: back,
          widthPx: page.widthPx,
          heightPx: page.heightPx,
          pageWidthPt: page.pageWidthPt,
          pageHeightPt: page.pageHeightPt,
        ),
        span,
      );
      final double pixelPtX = page.pageWidthPt / page.widthPx;
      final double pixelPtY = page.pageHeightPt / page.heightPx;
      expect(back.x, closeTo(candidate.rect.x, pixelPtX));
      expect(back.y, closeTo(candidate.rect.y, pixelPtY));
      expect(back.width, closeTo(candidate.rect.width, 2 * pixelPtX));
      expect(back.height, closeTo(candidate.rect.height, 2 * pixelPtY));
      expect(
        span.contains(
          page.pixelX(candidate.rect.x),
          page.pixelY(candidate.rect.y),
        ),
        isTrue,
      );
    },
  );

  test('normalises a dark header locally without inverting the page', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(0, 0, _pageWidthPt, 90, _navy);
    // Thin light strokes act as the letterhead print. They stay narrower than
    // a classification tile so the tile majority remains the dark background.
    for (int i = 0; i < 8; i++) {
      page.fillRectPt(60 + i * 14, 25, 4, 40, _white);
    }
    page
      ..fillRectPt(60, 74, 90, 4, _white)
      ..fillRectPt(60, 180, 120, 10, _ink)
      ..fillRectPt(80, 250, 300, 22, _white)
      ..fillRectPt(90, 258, 6, 4, _ink);

    final ColorFieldInventory inventory = _inventory(page);
    expect(inventory.fields, isNotEmpty);
    final ColorTextMaskResult result = _mask(page, inventory);

    expect(result.contrastStretched, isTrue);
    expect(result.invertedAreaCount, greaterThan(0));
    expect(result.darkTileCount, greaterThan(0));
    expect(
      result.invertedAreaCount,
      lessThan((page.widthPx * page.heightPx) ~/ 4),
    );

    // Dark header background becomes light and its white print becomes dark.
    expect(
      result.luminanceAt(page.pixelX(10), page.pixelY(10)),
      greaterThan(200),
    );
    expect(
      result.luminanceAt(page.pixelX(61.5), page.pixelY(30)),
      lessThan(64),
    );
    // The body is not globally inverted: white paper stays white and its black
    // label stays black.
    expect(
      result.luminanceAt(page.pixelX(400), page.pixelY(400)),
      greaterThan(200),
    );
    expect(result.luminanceAt(page.pixelX(80), page.pixelY(185)), lessThan(64));
    for (final ColorFieldCandidate candidate in inventory.fields) {
      expect(_nonWhiteIn(result, _span(page, candidate.rect)), 0);
    }
  });

  test('returns the normalised original text page for an empty inventory', () {
    final _Page page = _Page(dpi: 200, background: _white);
    for (int row = 0; row < 20; row++) {
      page.fillRectPt(80, 120 + row * 14, 400, 4, const <int>[0, 0, 0]);
    }

    final ColorFieldInventory inventory = _inventory(page);
    expect(inventory.fields, isEmpty);

    final ColorTextMaskResult result = _mask(page, inventory);
    expect(result.maskedFieldCount, 0);
    expect(result.maskedPixelCount, 0);
    expect(result.invertedAreaCount, 0);
    expect(result.contrastStretched, isTrue);

    // With pure black/white content the stretch is the identity, so the mask
    // must equal the existing gray conversion exactly.
    final GrayRaster expected = GrayRaster.fromRgba8888(
      width: page.widthPx,
      height: page.heightPx,
      bytes: page.rgba,
    );
    expect(result.grayBytes, equals(expected.pixels));
    expect(result.luminanceAt(page.pixelX(100), page.pixelY(121)), 0);
    expect(result.luminanceAt(page.pixelX(500), page.pixelY(700)), 255);
  });

  test('applies a robust percentile stretch to a low-contrast page', () {
    final _Page page = _Page(dpi: 200, background: const <int>[150, 150, 150])
      ..fillRectPt(80, 100, 300, 22, _white);
    // More than 1 % of the page is 100-level print, so the lower percentile
    // binds and the stretch is exercised.
    for (int row = 0; row < 20; row++) {
      page.fillRectPt(60, 300 + row * 14, 480, 6, const <int>[100, 100, 100]);
    }

    final ColorFieldInventory inventory = _inventory(page);
    expect(inventory.fields, hasLength(1));

    final ColorTextMaskResult result = _mask(page, inventory);

    expect(result.contrastStretched, isTrue);
    expect(result.contrastLowBound, 100);
    expect(result.contrastHighBound, 150);
    expect(result.luminanceAt(page.pixelX(200), page.pixelY(303)), 0);
    expect(result.luminanceAt(page.pixelX(500), page.pixelY(700)), 255);
    expect(_nonWhiteIn(result, _span(page, inventory.fields.single.rect)), 0);
  });

  test('skips the contrast stretch below the minimum span on a flat page', () {
    // The 1 %/99 % span is 10, inside 1..15: the stretch must be skipped and
    // the raw luminance kept. With a `> 0` guard instead of
    // `>= minimumContrastSpan` the page would stretch (150 -> 0, 160 -> 255)
    // and these assertions would fail.
    final _Page page = _Page(dpi: 200, background: const <int>[160, 160, 160]);
    for (int row = 0; row < 8; row++) {
      page.fillRectPt(40, 300 + row * 30, 480, 20, const <int>[150, 150, 150]);
    }

    final ColorFieldInventory inventory = _inventory(page);
    expect(inventory.hasFormBackground, isFalse);

    final ColorTextMaskResult result = _mask(page, inventory);

    expect(result.contrastStretched, isFalse);
    expect(result.contrastLowBound, 0);
    expect(result.contrastHighBound, 255);
    expect(result.darkTileCount, 0);
    expect(result.invertedAreaCount, 0);
    expect(result.luminanceAt(page.pixelX(100), page.pixelY(700)), 160);
    expect(result.luminanceAt(page.pixelX(100), page.pixelY(310)), 150);
  });

  test(
    'keeps a dark label on a coloured form when a white margin is present',
    () {
      // PASS A's F1 contract: a white paper margin surrounds the coloured form.
      // The label is below 1 % of the non-field pixels, so the 1 % percentile
      // is the form face itself. Stretching with the white margin as the white
      // point made the form the black point, and the dark-band step then
      // inverted the whole form and erased the label.
      final _Page page =
          _Page(
              dpi: 200,
              background: _white,
              pageWidthPt: 300,
              pageHeightPt: 400,
            )
            ..fillRectPt(30, 30, 240, 340, _ocher)
            ..fillRectPt(80, 100, 150, 20, _white)
            ..fillRectPt(80, 140, 150, 20, _white)
            ..fillRectPt(50, 220, 60, 10, _ink);

      final ColorFieldInventory inventory = _inventory(page);
      expect(inventory.hasFormBackground, isTrue);
      expect(inventory.fields, hasLength(2));

      final ColorTextMaskResult result = _mask(page, inventory);

      expect(result.maskedFieldCount, 2);
      for (final ColorFieldCandidate candidate in inventory.fields) {
        expect(_nonWhiteIn(result, _span(page, candidate.rect)), 0);
      }
      // The label on the form survives as dark print.
      expect(
        result.luminanceAt(page.pixelX(55), page.pixelY(225)),
        lessThan(64),
      );
      // The form is not inverted as a whole and stays the light side.
      expect(result.invertedAreaCount, 0);
      expect(result.darkTileCount, 0);
      expect(result.contrastStretched, isFalse);
      expect(result.contrastLowBound, 0);
      expect(result.contrastHighBound, 255);
      expect(
        result.luminanceAt(page.pixelX(60), page.pixelY(260)),
        greaterThan(140),
      );
      // The white paper margin is clamped to 255.
      expect(result.luminanceAt(page.pixelX(10), page.pixelY(10)), 255);
    },
  );

  test(
    'does not invert a mid-grey table cell above the raw dark threshold',
    () {
      // 100-level print above 1 % of the page binds the black anchor at 100, so
      // the stretch maps the mid-grey cell (raw 170) to 115 < 140. Classifying
      // dark tiles on the stretched value would invert the cell and turn its
      // dark text white; the raw physical threshold keeps the tile share below
      // the 50 % gate.
      final _Page page = _Page(dpi: 200, background: _white);
      for (int row = 0; row < 20; row++) {
        page.fillRectPt(60, 300 + row * 14, 400, 4, const <int>[100, 100, 100]);
      }
      page.fillRectPt(200, 500, 200, 100, const <int>[170, 170, 170]);
      for (int row = 0; row < 4; row++) {
        page.fillRectPt(220, 520 + row * 20, 120, 6, const <int>[30, 30, 30]);
      }

      final ColorFieldInventory inventory = _inventory(page);
      expect(inventory.fields, isEmpty);

      final ColorTextMaskResult result = _mask(page, inventory);

      expect(result.contrastStretched, isTrue);
      expect(result.contrastLowBound, 100);
      expect(result.contrastHighBound, 255);
      // Dark text on the cell stays dark and nothing is inverted.
      expect(
        result.luminanceAt(page.pixelX(250), page.pixelY(523)),
        lessThan(64),
      );
      expect(result.invertedAreaCount, 0);
      expect(result.darkTileCount, 0);
      // The cell background keeps its stretched grey value, it does not flip.
      expect(
        result.luminanceAt(page.pixelX(210), page.pixelY(560)),
        inInclusiveRange(100, 140),
      );
    },
  );

  test('is not the simple inverse of the field mask (labels survive)', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 300, 22, _white)
      ..fillRectPt(30, 104, 35, 8, _ink);
    final ColorFieldInventory inventory = _inventory(page);
    final ColorTextMaskResult result = _mask(page, inventory);

    // A naive field-mask inverse: 0 inside the field, 255 everywhere else.
    final Uint8List naiveInverse = Uint8List(page.widthPx * page.heightPx);
    final PixelRect span = _span(page, inventory.fields.single.rect);
    for (int y = 0; y < page.heightPx; y++) {
      for (int x = 0; x < page.widthPx; x++) {
        naiveInverse[y * page.widthPx + x] = span.contains(x, y) ? 0 : 255;
      }
    }

    // The non-field background keeps a real grey value after normalisation,
    // not the binary 0/255 of the naive inverse.
    final int background = result.luminanceAt(
      page.pixelX(500),
      page.pixelY(700),
    );
    expect(background, allOf(isNot(0), isNot(255)));
    // The field is white in the real mask but black in the inverse.
    expect(result.luminanceAt(span.left, span.top), 255);
    expect(naiveInverse[span.top * page.widthPx + span.left], 0);
    // The outside label is dark in the real mask but white in the inverse.
    final int labelX = page.pixelX(45);
    final int labelY = page.pixelY(108);
    expect(result.luminanceAt(labelX, labelY), lessThan(64));
    expect(naiveInverse[labelY * page.widthPx + labelX], 255);
  });

  test('is deterministic and immutable and exposes the OCR input shape', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 300, 22, _white)
      ..fillRectPt(30, 104, 35, 8, _ink);
    final ColorFieldInventory inventory = _inventory(page);

    final ColorTextMaskResult first = _mask(page, inventory);
    final ColorTextMaskResult second = _mask(page, inventory);
    expect(first.grayBytes, equals(second.grayBytes));
    expect(first.inventoryFingerprint, second.inventoryFingerprint);
    expect(first.maskedPixelCount, second.maskedPixelCount);
    expect(first.invertedAreaCount, second.invertedAreaCount);
    expect(first.contrastLowBound, second.contrastLowBound);
    expect(first.contrastHighBound, second.contrastHighBound);

    final Uint8List snapshot = Uint8List.fromList(first.grayBytes);
    page.fillAll(_white);
    expect(first.grayBytes, equals(snapshot));

    final Uint8List view = first.grayBytes;
    expect(() => view[0] = 0, throwsUnsupportedError);

    final ColorTextMaskOcrInput input = first.toOcrInput();
    expect(input.width, page.widthPx);
    expect(input.height, page.heightPx);
    expect(input.bytesPerRow, page.widthPx);
    expect(input.format, 'gray8');
    expect(input.bytes.length, page.widthPx * page.heightPx);
    expect(input.bytes, equals(snapshot));
    expect(() => input.bytes[0] = 0, throwsUnsupportedError);

    final Uint8List mutable = input.copyBytes();
    mutable[0] = 17;
    expect(input.bytes, equals(snapshot));
    expect(first.grayBytes, equals(snapshot));

    final GrayRaster raster = input.toGrayRaster();
    expect(raster.width, page.widthPx);
    expect(raster.height, page.heightPx);
    expect(raster.pixels, equals(snapshot));
    expect(first.toGrayRaster().pixels, equals(snapshot));

    // The OCR wrapper rejects mismatched buffers and non-positive dimensions.
    _expectContentFreeArgumentError(() {
      ColorTextMaskOcrInput.gray8(bytes: Uint8List(99), width: 10, height: 10);
    });
    _expectContentFreeArgumentError(() {
      ColorTextMaskOcrInput.gray8(bytes: Uint8List(0), width: 0, height: 0);
    });
    _expectContentFreeArgumentError(() {
      ColorTextMaskOcrInput.gray8(bytes: Uint8List(4), width: 2, height: -2);
    });
  });

  test(
    'rejects invalid dimensions, alpha, geometry and identity content-free',
    () {
      final _Page page = _Page(dpi: 100, background: _ocher)
        ..fillRectPt(80, 100, 200, 20, _white);
      final ColorFieldInventory inventory = _inventory(page);

      _expectContentFreeArgumentError(() {
        ColorTextMaskBuilder.build(
          rgba: Uint8List(4),
          widthPx: page.widthPx,
          heightPx: page.heightPx,
          pageWidthPt: page.pageWidthPt,
          pageHeightPt: page.pageHeightPt,
          pageIndex: 0,
          inventory: inventory,
        );
      });
      _expectContentFreeArgumentError(() {
        ColorTextMaskBuilder.build(
          rgba: page.rgba,
          widthPx: 0,
          heightPx: page.heightPx,
          pageWidthPt: page.pageWidthPt,
          pageHeightPt: page.pageHeightPt,
          pageIndex: 0,
          inventory: inventory,
        );
      });
      _expectContentFreeArgumentError(() {
        ColorTextMaskBuilder.build(
          rgba: page.rgba,
          widthPx: page.widthPx,
          heightPx: -1,
          pageWidthPt: page.pageWidthPt,
          pageHeightPt: page.pageHeightPt,
          pageIndex: 0,
          inventory: inventory,
        );
      });
      _expectContentFreeArgumentError(() {
        ColorTextMaskBuilder.build(
          rgba: page.rgba,
          widthPx: page.widthPx,
          heightPx: page.heightPx,
          pageWidthPt: double.nan,
          pageHeightPt: page.pageHeightPt,
          pageIndex: 0,
          inventory: inventory,
        );
      });
      _expectContentFreeArgumentError(() {
        ColorTextMaskBuilder.build(
          rgba: page.rgba,
          widthPx: page.widthPx,
          heightPx: page.heightPx,
          pageWidthPt: page.pageWidthPt,
          pageHeightPt: 0,
          pageIndex: 0,
          inventory: inventory,
        );
      });
      _expectContentFreeArgumentError(() {
        ColorTextMaskBuilder.build(
          rgba: page.rgba,
          widthPx: page.widthPx,
          heightPx: page.heightPx,
          pageWidthPt: page.pageWidthPt,
          pageHeightPt: page.pageHeightPt,
          pageIndex: -1,
          inventory: inventory,
        );
      });

      // A translucent pixel anywhere, including inside a masked field, is
      // rejected.
      final Uint8List translucent = Uint8List.fromList(page.rgba);
      final PixelRect span = _span(page, inventory.fields.single.rect);
      final int insideOffset = (span.top * page.widthPx + span.left) * 4;
      translucent[insideOffset + 3] = 254;
      _expectContentFreeArgumentError(() {
        ColorTextMaskBuilder.build(
          rgba: translucent,
          widthPx: page.widthPx,
          heightPx: page.heightPx,
          pageWidthPt: page.pageWidthPt,
          pageHeightPt: page.pageHeightPt,
          pageIndex: 0,
          inventory: inventory,
        );
      });

      // Inventory identity: another page index or page size is rejected.
      final ColorFieldInventory otherPage = _inventory(page, pageIndex: 1);
      _expectContentFreeArgumentError(() {
        ColorTextMaskBuilder.build(
          rgba: page.rgba,
          widthPx: page.widthPx,
          heightPx: page.heightPx,
          pageWidthPt: page.pageWidthPt,
          pageHeightPt: page.pageHeightPt,
          pageIndex: 0,
          inventory: otherPage,
        );
      });
      _expectContentFreeArgumentError(() {
        ColorTextMaskBuilder.build(
          rgba: page.rgba,
          widthPx: page.widthPx,
          heightPx: page.heightPx,
          pageWidthPt: page.pageWidthPt - 10,
          pageHeightPt: page.pageHeightPt,
          pageIndex: 0,
          inventory: inventory,
        );
      });

      // A rectangle outside the page and a pixel span outside the raster are
      // rejected at the single mapping point.
      _expectContentFreeArgumentError(() {
        ColorTextMaskBuilder.pixelRectForDisplayRect(
          rect: DisplayRect(x: _pageWidthPt - 1, y: 10, width: 10, height: 10),
          widthPx: page.widthPx,
          heightPx: page.heightPx,
          pageWidthPt: page.pageWidthPt,
          pageHeightPt: page.pageHeightPt,
        );
      });
      _expectContentFreeArgumentError(() {
        ColorTextMaskBuilder.pixelRectForDisplayRect(
          rect: DisplayRect(x: -5, y: 10, width: 10, height: 10),
          widthPx: page.widthPx,
          heightPx: page.heightPx,
          pageWidthPt: page.pageWidthPt,
          pageHeightPt: page.pageHeightPt,
        );
      });
      _expectContentFreeArgumentError(() {
        ColorTextMaskBuilder.displayRectForPixelRect(
          rect: PixelRect(left: page.widthPx - 1, top: 0, width: 2, height: 1),
          widthPx: page.widthPx,
          heightPx: page.heightPx,
          pageWidthPt: page.pageWidthPt,
          pageHeightPt: page.pageHeightPt,
        );
      });

      // The 40 000 px extent cap is enforced before any allocation, at both
      // entry points.
      _expectContentFreeArgumentError(() {
        ColorTextMaskBuilder.build(
          rgba: Uint8List(4),
          widthPx: maxRasterExtentPx + 1,
          heightPx: 1,
          pageWidthPt: page.pageWidthPt,
          pageHeightPt: page.pageHeightPt,
          pageIndex: 0,
          inventory: inventory,
        );
      });
      _expectContentFreeArgumentError(() {
        ColorTextMaskOcrInput.gray8(
          bytes: Uint8List(1),
          width: maxRasterExtentPx + 1,
          height: 1,
        );
      });
    },
  );

  test('includes checkbox-sized fields in the masked interior', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(100, 100, 10, 10, _white)
      ..fillRectPt(200, 220, 220, 22, _white)
      ..fillRectPt(40, 230, 40, 10, _ink);
    final ColorFieldInventory inventory = _inventory(page);
    expect(inventory.checkboxes, isNotEmpty);

    final ColorTextMaskResult result = _mask(page, inventory);
    expect(result.maskedFieldCount, inventory.fields.length);
    for (final ColorFieldCandidate candidate in inventory.fields) {
      expect(_nonWhiteIn(result, _span(page, candidate.rect)), 0);
    }
    expect(result.luminanceAt(page.pixelX(45), page.pixelY(235)), lessThan(64));
  });

  test('keeps field interiors white inside a dark header band', () {
    // The navy band is the dominant chromatic interior (>= 25 %), so PASS A
    // emits the white field inside it; the local band inversion must not touch
    // that masked field.
    final _Page page = _Page(dpi: 200, background: _white)
      ..fillRectPt(0, 0, _pageWidthPt, 300, _navy)
      ..fillRectPt(100, 100, 200, 20, _white);
    final ColorFieldInventory inventory = _inventory(page);
    expect(inventory.hasFormBackground, isTrue);
    expect(inventory.fields, isNotEmpty);

    final ColorTextMaskResult result = _mask(page, inventory);
    expect(result.maskedFieldCount, inventory.fields.length);
    for (final ColorFieldCandidate candidate in inventory.fields) {
      expect(_nonWhiteIn(result, _span(page, candidate.rect)), 0);
    }
    // The band itself is inverted to light; the white paper body stays light.
    expect(
      result.luminanceAt(page.pixelX(500), page.pixelY(20)),
      greaterThan(200),
    );
    expect(
      result.luminanceAt(page.pixelX(500), page.pixelY(700)),
      greaterThan(200),
    );
  });

  test('keeps light knockout print on a dark form above the anchor gate', () {
    // A form face below the dark threshold is itself a dark band, so it must
    // not anchor white. Anchoring at navy 38 (L) stretched the form to 255
    // and the knockout print to 255; the raw-threshold tiles still saw 38
    // and the local inversion mapped both to 0, erasing the print. The
    // anchor falls back to the bright end (here the white paper body).
    final _Page page = _Page(dpi: 200, background: _white)
      ..fillRectPt(0, 0, _pageWidthPt, 500, _navy)
      // A black logotype box: >= 1 % of the non-field pixels, so the 1 %
      // percentile is 0 and the stretch is exercised.
      ..fillRectPt(40, 40, 120, 60, const <int>[0, 0, 0]);
    // Light knockout heading on the form: thin bars spaced more than one
    // classification tile apart, so every tile containing print still has a
    // dark majority.
    for (int row = 0; row < 3; row++) {
      page.fillRectPt(40, 120 + row * 24, 200, 4, _white);
    }

    final ColorFieldInventory inventory = _inventory(page);
    expect(inventory.hasFormBackground, isTrue);

    final ColorTextMaskResult result = _mask(page, inventory);

    // The bright end is the anchor, not the dark form face.
    expect(result.contrastStretched, isTrue);
    // The form is inverted locally (dark background on white paper): it
    // comes out light but not whitened, and its knockout print is dark. On
    // the old anchor both were inverted to 0 (black form, erased print).
    final int form = result.luminanceAt(page.pixelX(300), page.pixelY(300));
    expect(form, allOf(greaterThan(200), lessThan(255)));
    expect(
      result.luminanceAt(page.pixelX(100), page.pixelY(122)),
      lessThan(64),
    );
    // The anchors pin the mechanism: bright end, not navy 38.
    expect(result.contrastLowBound, 0);
    expect(result.contrastHighBound, 255);
  });

  test('counts the dark-band gate on tile area, not dark pixels', () {
    // Same 300 x 400 pt coloured-form fixture as the white-margin regression,
    // whose 60 x 10 pt label stays below the gate (invertedAreaCount == 0).
    // This 100 x 10 pt label prints 0.83 % of the page, but its dark tiles
    // cover 22 tiles = 12,672 px = 1.37 % of the page, so the gate sees tile
    // area rather than dark pixels and inverts the label (erases it). That is
    // the documented boundary of minimumDarkBandAreaFraction, not a promise.
    final _Page page =
        _Page(dpi: 200, background: _white, pageWidthPt: 300, pageHeightPt: 400)
          ..fillRectPt(30, 30, 240, 340, _ocher)
          ..fillRectPt(80, 100, 150, 20, _white)
          ..fillRectPt(80, 140, 150, 20, _white)
          ..fillRectPt(40, 220, 100, 10, _ink);

    final ColorFieldInventory inventory = _inventory(page);
    final int pagePixels = page.widthPx * page.heightPx;

    final ColorTextMaskResult result = _mask(page, inventory);

    expect(result.invertedAreaCount / pagePixels, greaterThanOrEqualTo(0.01));
    expect(result.invertedAreaCount / pagePixels, lessThan(0.05));
    expect(
      result.luminanceAt(page.pixelX(90), page.pixelY(225)),
      greaterThan(200),
    );
  });
}

// T389 PASS A host tests: colour-based field existence without OCR.
// ignore_for_file: depend_on_referenced_packages

@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:feldexa_recognition/src/color_field_inventory.dart';
import 'package:flutter_test/flutter_test.dart';

const double _pageWidthPt = 595.28;
const double _pageHeightPt = 841.89;

const List<int> _ocher = <int>[196, 157, 86];
const List<int> _white = <int>[255, 255, 255];
const List<int> _ink = <int>[30, 30, 30];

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

  void fillVerticalGradient(List<int> top, List<int> bottom) {
    for (int y = 0; y < heightPx; y++) {
      final double t = heightPx == 1 ? 0 : y / (heightPx - 1);
      for (int x = 0; x < widthPx; x++) {
        final int offset = (y * widthPx + x) * 4;
        rgba[offset] = (top[0] + (bottom[0] - top[0]) * t).round();
        rgba[offset + 1] = (top[1] + (bottom[1] - top[1]) * t).round();
        rgba[offset + 2] = (top[2] + (bottom[2] - top[2]) * t).round();
        rgba[offset + 3] = 255;
      }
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

  void drawLinePt(
    double x1,
    double y1,
    double x2,
    double y2,
    double thicknessPt,
    List<int> color,
  ) {
    final int x1p = pixelX(x1);
    final int y1p = pixelY(y1);
    final int x2p = pixelX(x2);
    final int y2p = pixelY(y2);
    final int steps = math.max((x2p - x1p).abs(), (y2p - y1p).abs());
    final int radius = math.max(
      1,
      (thicknessPt * math.min(pixelsPerPtX, pixelsPerPtY) / 2).round(),
    );
    for (int i = 0; i <= steps; i++) {
      final double t = steps == 0 ? 0 : i / steps;
      final int x = (x1p + (x2p - x1p) * t).round();
      final int y = (y1p + (y2p - y1p) * t).round();
      for (int dy = -radius; dy <= radius; dy++) {
        for (int dx = -radius; dx <= radius; dx++) {
          setPixel(x + dx, y + dy, color);
        }
      }
    }
  }
}

ColorFieldInventory _inventory(
  _Page page, {
  int pageIndex = 0,
  ColorFieldInventoryConfig config = ColorFieldInventoryConfig.production,
}) {
  return ColorFieldInventoryBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: page.pageWidthPt,
    pageHeightPt: page.pageHeightPt,
    pageIndex: pageIndex,
    config: config,
  );
}

void _expectInvariants(ColorFieldInventory inventory) {
  final Set<String> ids = <String>{};
  ColorFieldCandidate? previous;
  const double rowTolerance = 0.5;
  for (final ColorFieldCandidate candidate in inventory.fields) {
    expect(candidate.rect.x, greaterThanOrEqualTo(0));
    expect(candidate.rect.y, greaterThanOrEqualTo(0));
    expect(candidate.rect.width, greaterThan(0));
    expect(candidate.rect.height, greaterThan(0));
    expect(
      candidate.rect.x + candidate.rect.width,
      lessThanOrEqualTo(inventory.pageWidthPt + 1e-9),
    );
    expect(
      candidate.rect.y + candidate.rect.height,
      lessThanOrEqualTo(inventory.pageHeightPt + 1e-9),
    );
    expect(candidate.normalizedRect.x, inInclusiveRange(0, 1));
    expect(candidate.normalizedRect.y, inInclusiveRange(0, 1));
    expect(candidate.normalizedRect.width, inInclusiveRange(0, 1));
    expect(candidate.normalizedRect.height, inInclusiveRange(0, 1));
    expect(
      candidate.normalizedRect.x,
      closeTo(candidate.rect.x / inventory.pageWidthPt, 1e-12),
    );
    expect(
      candidate.normalizedRect.y,
      closeTo(candidate.rect.y / inventory.pageHeightPt, 1e-12),
    );
    expect(
      candidate.normalizedRect.width,
      closeTo(candidate.rect.width / inventory.pageWidthPt, 1e-12),
    );
    expect(
      candidate.normalizedRect.height,
      closeTo(candidate.rect.height / inventory.pageHeightPt, 1e-12),
    );
    expect(candidate.confidence, inInclusiveRange(0, 1));
    expect(candidate.fillRatio, inInclusiveRange(0, 1));
    expect(candidate.inkFraction, inInclusiveRange(0, 1));
    expect(candidate.backgroundDistance, greaterThan(0));
    expect(candidate.componentAreaPx, greaterThan(0));
    expect(candidate.collapsedDuplicateCount, greaterThanOrEqualTo(0));
    expect(
      candidate.id,
      matches(RegExp('^c_p${inventory.pageIndex}_\\d{4}\$')),
    );
    expect(ids.add(candidate.id), isTrue);

    if (previous != null) {
      final int previousRow = (previous.rect.y / rowTolerance).round();
      final int currentRow = (candidate.rect.y / rowTolerance).round();
      final int previousColumn = (previous.rect.x / rowTolerance).round();
      final int currentColumn = (candidate.rect.x / rowTolerance).round();
      final bool ordered =
          previousRow < currentRow ||
          (previousRow == currentRow && previousColumn <= currentColumn);
      expect(ordered, isTrue, reason: 'fields must be in reading order');
    }
    previous = candidate;
  }
}

void main() {
  test('finds borderless white fields on a full-bleed ocher form', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 90, 300, 22, _white)
      ..fillRectPt(80, 125, 300, 22, _white)
      ..fillRectPt(80, 170, 140, 22, _white)
      ..fillRectPt(235, 170, 145, 22, _white);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(4));
    expect(inventory.textFields, hasLength(4));
    expect(inventory.checkboxes, isEmpty);
    expect(inventory.hasFormBackground, isTrue);
    expect(inventory.isApplicable, isTrue);
    expect(
      inventory.assessment.backgroundSource,
      ColorFieldBackgroundSource.formCluster,
    );
    expect(
      inventory.assessment.reason,
      ColorFieldPageReason.fieldCandidatesFound,
    );
    expect(inventory.assessment.candidateCount, 4);
    expect(
      inventory.assessment.candidateCount +
          inventory.assessment.collapsedCount +
          inventory.assessment.rejectedCount,
      inventory.assessment.componentCount,
    );
    expect(inventory.assessment.backgroundRed, closeTo(196, 3));
    expect(inventory.assessment.backgroundGreen, closeTo(157, 3));
    expect(inventory.assessment.backgroundBlue, closeTo(86, 3));
    expect(inventory.fields[0].rect.y, closeTo(90, 2));
    expect(inventory.fields[0].rect.x, closeTo(80, 2));
    expect(inventory.fields[0].rect.width, closeTo(300, 2));
    expect(inventory.fields[0].rect.height, closeTo(22, 2));
    for (final ColorFieldCandidate candidate in inventory.fields) {
      expect(candidate.confidence, greaterThan(0.3));
      expect(candidate.backgroundDistance, greaterThan(100));
      expect(candidate.fillRatio, greaterThan(0.9));
    }
    _expectInvariants(inventory);
  });

  test(
    'finds fields when a white paper margin surrounds the coloured form',
    () {
      // Regression for review F1: the outer 2 % border is white paper, the form
      // background is the ocher interior. The old border-only estimate made the
      // white fields distance-0 and returned no candidates.
      final _Page page =
          _Page(
              dpi: 200,
              background: _white,
              pageWidthPt: 300,
              pageHeightPt: 400,
            )
            ..fillRectPt(30, 30, 240, 340, _ocher)
            ..fillRectPt(80, 100, 150, 20, _white)
            ..fillRectPt(80, 140, 150, 20, _white);

      final ColorFieldInventory inventory = _inventory(page);

      expect(inventory.fields, hasLength(2));
      expect(inventory.hasFormBackground, isTrue);
      expect(
        inventory.assessment.backgroundSource,
        ColorFieldBackgroundSource.formCluster,
      );
      expect(inventory.assessment.paperRed, closeTo(255, 2));
      expect(inventory.assessment.backgroundRed, closeTo(196, 5));
      expect(inventory.fields[0].rect.y, closeTo(100, 2));
      expect(inventory.fields[1].rect.y, closeTo(140, 2));
      _expectInvariants(inventory);
    },
  );

  test('detects fields on other background colours', () {
    for (final List<int> background in <List<int>>[
      <int>[120, 150, 180],
      <int>[150, 170, 120],
    ]) {
      final _Page page = _Page(dpi: 200, background: background)
        ..fillRectPt(100, 120, 280, 24, _white);
      final ColorFieldInventory inventory = _inventory(page);
      expect(inventory.fields, hasLength(1), reason: 'background $background');
      expect(inventory.fields.single.kind, ColorFieldKind.text);
      _expectInvariants(inventory);
    }
  });

  test('pins the relative light threshold at 175 on ocher', () {
    // Ocher background luminance is 161, so lightMin = 161 + 14 = 175 while
    // the absolute floor 170 is not binding here.
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 200, 20, const <int>[175, 175, 175])
      ..fillRectPt(80, 160, 200, 20, const <int>[174, 174, 174]);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(1));
    expect(inventory.fields.single.rect.y, closeTo(100, 2));
    _expectInvariants(inventory);
  });

  test('pins the absolute-light floor at 170 on dark paper', () {
    // Grey paper has luminance 100, so lightMin = max(114, 170) = 170: the
    // absolute floor binds and 169 must be rejected while 171 passes.
    final _Page page = _Page(dpi: 200, background: const <int>[100, 100, 100])
      ..fillRectPt(80, 100, 200, 20, const <int>[171, 171, 171])
      ..fillRectPt(80, 160, 200, 20, const <int>[169, 169, 169]);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(1));
    expect(inventory.fields.single.rect.y, closeTo(100, 2));
    expect(inventory.isApplicable, isFalse);
  });

  test('pins the luminance-contrast threshold independently of the floor', () {
    const ColorFieldInventoryConfig config = ColorFieldInventoryConfig(
      absoluteLightLuminanceMin: 0,
    );
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 200, 20, const <int>[175, 175, 175])
      ..fillRectPt(80, 160, 200, 20, const <int>[174, 174, 174]);

    final ColorFieldInventory inventory = _inventory(page, config: config);

    expect(inventory.fields, hasLength(1));
    expect(inventory.fields.single.rect.y, closeTo(100, 2));
  });

  test('pins the neutral-saturation cap at 60 on ocher', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 200, 20, const <int>[200, 200, 140])
      ..fillRectPt(80, 160, 200, 20, const <int>[200, 200, 139]);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(1));
    expect(inventory.fields.single.rect.y, closeTo(100, 2));
  });

  test('pins the saturation margin at 20 on pale tinted paper', () {
    // Background saturation 40, so the neutral tolerance is
    // min(60, max(12, 40 - 20)) = 20: saturation 19 passes, 25 is rejected.
    final _Page page = _Page(dpi: 200, background: const <int>[200, 180, 160])
      ..fillRectPt(80, 100, 200, 20, const <int>[210, 205, 191])
      ..fillRectPt(80, 160, 200, 20, const <int>[210, 200, 185]);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(1));
    expect(inventory.fields.single.rect.y, closeTo(100, 2));
  });

  test('pins the colour-distance floor on very light paper', () {
    final _Page page = _Page(dpi: 200, background: const <int>[245, 245, 245])
      ..fillRectPt(80, 120, 280, 24, _white);

    final ColorFieldInventory blocked = _inventory(page);
    expect(blocked.fields, isEmpty);
    expect(blocked.hasFormBackground, isFalse);

    final ColorFieldInventory allowed = _inventory(
      page,
      config: const ColorFieldInventoryConfig(backgroundDistanceMin: 0),
    );
    expect(allowed.fields, hasLength(1));
  });

  test('uses the interior form background and reports applicability', () {
    final _Page coloured = _Page(dpi: 150, background: _ocher)
      ..fillRectPt(80, 100, 200, 20, _white);
    final ColorFieldInventory fullBleed = _inventory(coloured);
    expect(fullBleed.hasFormBackground, isTrue);

    final ColorFieldInventory blankWhite = _inventory(
      _Page(dpi: 150, background: _white),
    );
    expect(blankWhite.fields, isEmpty);
    expect(blankWhite.hasFormBackground, isFalse);
    expect(blankWhite.isApplicable, isFalse);
    expect(blankWhite.assessment.reason, ColorFieldPageReason.monochrome);
    expect(
      blankWhite.assessment.backgroundSource,
      ColorFieldBackgroundSource.pageBorder,
    );

    final ColorFieldInventory blankOcher = _inventory(
      _Page(dpi: 150, background: _ocher),
    );
    expect(blankOcher.fields, isEmpty);
    expect(blankOcher.hasFormBackground, isTrue);
    expect(blankOcher.isApplicable, isTrue);
    expect(
      blankOcher.assessment.reason,
      ColorFieldPageReason.noFieldCandidates,
    );
    expect(blankOcher.assessment.candidateCount, 0);
  });

  test('reports a monochrome page as unsuitable, not as an empty form', () {
    // sf-001-like input: white paper, black labels and underlines, no colour
    // form background. PASS A must say it is not applicable and leave the
    // fallback decision to T389E.
    final _Page page = _Page(dpi: 150, background: _white);
    for (int line = 0; line < 6; line++) {
      page
        ..fillRectPt(80, 100 + line * 40, 60, 4, _ink)
        ..fillRectPt(160, 112 + line * 40, 300, 1, _ink);
    }

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, isEmpty);
    expect(inventory.hasFormBackground, isFalse);
    expect(inventory.isApplicable, isFalse);
    expect(inventory.assessment.reason, ColorFieldPageReason.monochrome);
    expect(
      inventory.assessment.backgroundSource,
      ColorFieldBackgroundSource.pageBorder,
    );
  });

  test('rejects a coloured letterhead on white paper as not applicable', () {
    // Review A F6: a coloured logo must not become the form background.
    final _Page page = _Page(
      dpi: 200,
      background: _white,
      pageWidthPt: 300,
      pageHeightPt: 400,
    )..fillRectPt(40, 40, 150, 100, const <int>[40, 80, 160]);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, isEmpty);
    expect(inventory.isApplicable, isFalse);
    expect(
      inventory.assessment.backgroundSource,
      ColorFieldBackgroundSource.pageBorder,
    );
    expect(
      inventory.assessment.reason,
      ColorFieldPageReason.lowBackgroundSupport,
    );
    expect(inventory.assessment.formBackgroundShare, lessThan(0.25));
  });

  test('rejects two competing colour panels as ambiguous', () {
    // Review A F7: the blue left half and ocher right half are both large;
    // the page must not pass as one applicable form background.
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(0, 0, _pageWidthPt / 2, _pageHeightPt, const <int>[
        40,
        80,
        160,
      ])
      ..fillRectPt(360, 100, 150, 20, _white)
      ..fillRectPt(360, 140, 150, 20, _white);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, isEmpty);
    expect(inventory.isApplicable, isFalse);
    expect(
      inventory.assessment.backgroundSource,
      ColorFieldBackgroundSource.ambiguous,
    );
    expect(inventory.assessment.reason, ColorFieldPageReason.mixedBackground);
    expect(inventory.assessment.formBackgroundShare, greaterThan(0.25));
    expect(inventory.assessment.formClusterCoherence, lessThan(0.8));
  });

  test('reports rejected-by-ring for a framed field but stays applicable', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 200, 20, _white)
      ..fillRectPt(78, 98, 204, 2, _ink)
      ..fillRectPt(78, 120, 204, 2, _ink)
      ..fillRectPt(78, 98, 2, 24, _ink)
      ..fillRectPt(280, 98, 2, 24, _ink);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, isEmpty);
    expect(inventory.isApplicable, isTrue);
    expect(inventory.assessment.reason, ColorFieldPageReason.noFieldCandidates);
    expect(inventory.assessment.rejectedByRing, greaterThan(0));
    expect(inventory.assessment.candidateCount, 0);
  });

  test('applies T264 print-margin semantics on all four edges', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      // Wholly inside the band: excluded.
      ..fillRectPt(0, 100, 10, 20, _white)
      ..fillRectPt(100, 0, 100, 10, _white)
      ..fillRectPt(_pageWidthPt - 10, 320, 10, 20, _white)
      ..fillRectPt(100, _pageHeightPt - 10, 100, 10, _white)
      // Straddling the band: kept, exactly as T264 keeps them.
      ..fillRectPt(10, 140, 100, 20, _white)
      ..fillRectPt(200, 10, 100, 20, _white)
      ..fillRectPt(_pageWidthPt - 110, 240, 100, 20, _white)
      ..fillRectPt(200, _pageHeightPt - 30, 100, 20, _white);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(4));
    expect(inventory.fields[0].rect.y, closeTo(10, 2));
    expect(inventory.fields[1].rect.y, closeTo(140, 2));
    expect(inventory.fields[2].rect.y, closeTo(240, 2));
    expect(inventory.fields[3].rect.y, closeTo(_pageHeightPt - 30, 2));
    _expectInvariants(inventory);
  });

  test('opening removes a one-pixel bridge between close neighbours', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 180, 20, _white)
      ..fillRectPt(264, 100, 180, 20, _white);
    final int bridgeY = page.pixelY(110);
    for (int x = page.pixelX(260); x <= page.pixelX(264); x++) {
      page.setPixel(x, bridgeY, _white);
    }

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(2));
    _expectInvariants(inventory);
  });

  test('classifies checkbox boundaries and aspect', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 4, 4, _white)
      ..fillRectPt(120, 100, 20, 20, _white)
      ..fillRectPt(160, 100, 21, 21, _white)
      ..fillRectPt(80, 200, 10, 20, _white)
      ..fillRectPt(80, 250, 10, 10, _white);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.checkboxes, hasLength(3));
    expect(inventory.textFields, hasLength(2));
    for (final ColorFieldCandidate checkbox in inventory.checkboxes) {
      expect(checkbox.rect.width, lessThanOrEqualTo(20.5));
      expect(checkbox.rect.height, lessThanOrEqualTo(20.5));
    }
    expect(
      inventory.fields
          .firstWhere(
            (ColorFieldCandidate candidate) =>
                candidate.rect.width > 20.5 && candidate.rect.height > 20.5,
          )
          .kind,
      ColorFieldKind.text,
    );
    _expectInvariants(inventory);
  });

  test('excludes a filled checkbox using the T264 12 % ink gate', () {
    // An 8 x 8 pt ink blob inside a 20 x 20 pt box is 16 % ink and does not
    // split the light component, so this test exercises the checkbox gate
    // itself (a plus would fragment the box into 0 %-ink quadrants).
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 300, 20, 20, _white)
      ..fillRectPt(86, 306, 8, 8, _ink);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, isEmpty);
    expect(inventory.assessment.rejectedByInk, greaterThan(0));
    expect(inventory.assessment.reason, ColorFieldPageReason.noFieldCandidates);
  });

  test('accepts a light checkmark below the 12 % checkbox limit', () {
    // A two-stroke mark at about 4.8 % ink is below T264's 12 % gate; this is
    // the documented filled-checkbox limit, not a promise to catch every mark.
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 300, 20, 20, _white)
      ..fillRectPt(85, 309, 10, 1, _ink)
      ..fillRectPt(88, 305, 1, 10, _ink);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(1));
    expect(inventory.fields.single.kind, ColorFieldKind.checkbox);
    expect(inventory.fields.single.inkFraction, lessThan(0.12));
  });

  test('excludes a thin printed note box above the 3 % text-ink gate', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 200, 80, _white)
      ..fillRectPt(90, 120, 180, 2, _ink)
      ..fillRectPt(90, 150, 180, 2, _ink);

    expect(_inventory(page).fields, isEmpty);
  });

  test('rejects glyph counters and printed logo panels', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 200, 150, _white)
      ..fillRectPt(150, 150, 20, 20, _ink)
      ..fillRectPt(153, 153, 14, 14, _white);

    expect(_inventory(page).fields, isEmpty);
  });

  test('does not propose dense printed text as a field', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 120, 220, 70, _white);
    for (int line = 0; line < 5; line++) {
      page.fillRectPt(90, 128 + line * 12, 200, 8, _ink);
    }

    expect(_inventory(page).fields, isEmpty);
  });

  test('rejects a partial horizontal printed line through a field', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 140, 40, _white)
      ..fillRectPt(90, 119, 120, 2, _ink);

    expect(_inventory(page).fields, isEmpty);
  });

  test('collapses a diagonal printed-line split into one candidate', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 140, 40, _white)
      ..drawLinePt(79, 99, 221, 141, 2, const <int>[160, 160, 160]);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(1));
    expect(
      inventory.fields.single.collapsedDuplicateCount,
      greaterThanOrEqualTo(1),
    );
    _expectInvariants(inventory);
  });

  test('rejects overlapping duplicate candidates independently of ink', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 140, 40, _white)
      ..drawLinePt(79, 99, 221, 141, 2, _ink);

    // A black diagonal is above the 3 % text-ink gate, so the default run
    // returns nothing; raising the gate isolates the duplicate collapse.
    expect(_inventory(page).fields, isEmpty);
    final ColorFieldInventory permissive = _inventory(
      page,
      config: const ColorFieldInventoryConfig(maxFieldInkFraction: 0.10),
    );
    expect(permissive.fields, hasLength(1));
    expect(
      permissive.fields.single.collapsedDuplicateCount,
      greaterThanOrEqualTo(1),
    );
  });

  test('rejects a decorative page-sized light region', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(40, 100, 500, 600, _white);

    expect(_inventory(page).fields, isEmpty);
  });

  test('rejects an irregular L-shaped light region by fill ratio', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 50, 200, _white)
      ..fillRectPt(80, 250, 200, 50, _white);

    expect(_inventory(page).fields, isEmpty);
  });

  test('rejects an extremely long light strip by aspect ratio', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 400, 7, _white);

    expect(_inventory(page).fields, isEmpty);
  });

  test('keeps a legitimate full-width field admitted by the margin rule', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(18, 100, _pageWidthPt - 36, 20, _white);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(1));
    expect(inventory.fields.single.rect.width, closeTo(_pageWidthPt - 36, 2));
    _expectInvariants(inventory);
  });

  test('detects fields over a saturated shadow-like gradient', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillVerticalGradient(<int>[180, 140, 65], <int>[220, 185, 115])
      ..fillRectPt(100, 120, 300, 24, _white)
      ..fillRectPt(100, 650, 300, 24, _white);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(2));
    expect(inventory.fields[0].rect.y, closeTo(120, 2));
    expect(inventory.fields[1].rect.y, closeTo(650, 2));
    _expectInvariants(inventory);
  });

  test('pins the documented neutral-gradient limit', () {
    // A strong neutral luminance gradient crosses the light threshold, so the
    // bright lower part becomes one decorative component and a field inside
    // it is lost. This is the disclosed limit, not a crash.
    final _Page page = _Page(dpi: 200, background: const <int>[120, 120, 120])
      ..fillVerticalGradient(
        const <int>[120, 120, 120],
        const <int>[235, 235, 235],
      )
      ..fillRectPt(100, 700, 300, 24, _white);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, isEmpty);
    expect(inventory.hasFormBackground, isFalse);
  });

  test('keeps page index and ids stable for a second page', () {
    final _Page page = _Page(dpi: 150, background: _ocher)
      ..fillRectPt(100, 200, 250, 20, _white);

    final ColorFieldInventory first = _inventory(page);
    final ColorFieldInventory second = _inventory(page, pageIndex: 1);

    expect(first.fields.single.id, 'c_p0_0001');
    expect(first.fields.single.pageIndex, 0);
    expect(second.fields.single.id, 'c_p1_0001');
    expect(second.fields.single.pageIndex, 1);
    expect(first.fields.single.rect, second.fields.single.rect);

    final _Page other = _Page(dpi: 150, background: _ocher)
      ..fillRectPt(100, 300, 250, 20, _white)
      ..fillRectPt(100, 360, 250, 20, _white);
    expect(_inventory(other, pageIndex: 1).fields, hasLength(2));
  });

  test('sorts near-equal rows deterministically by x, not scan order', () {
    // Rows 416 and 417 at 300 DPI: different scan rows, same 0.5 pt reading
    // row. A raw scan/id order would put x=300 first; reading order puts the
    // left field first.
    final _Page page = _Page(dpi: 300, background: _ocher)
      ..fillRectPt(300, 99.9, 100, 20, _white)
      ..fillRectPt(80, 100, 100, 20, _white);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(2));
    expect(inventory.fields[0].rect.x, closeTo(80, 2));
    expect(inventory.fields[1].rect.x, closeTo(300, 2));
    expect(inventory.fields[0].id, 'c_p0_0001');
    _expectInvariants(inventory);
  });

  test('produces the same page geometry at 150, 200 and 300 DPI', () {
    ColorFieldInventory build(int dpi) {
      final _Page page = _Page(dpi: dpi, background: _ocher)
        ..fillRectPt(80, 90, 300, 22, _white)
        ..fillRectPt(80, 130, 140, 22, _white)
        ..fillRectPt(300, 130, 140, 22, _white)
        ..fillRectPt(80, 200, 4, 4, _white);
      return _inventory(page);
    }

    final ColorFieldInventory at150 = build(150);
    final ColorFieldInventory at200 = build(200);
    final ColorFieldInventory at300 = build(300);

    for (final ColorFieldInventory inventory in <ColorFieldInventory>[
      at150,
      at200,
      at300,
    ]) {
      expect(inventory.fields, hasLength(4));
      expect(inventory.checkboxes, hasLength(1));
      _expectInvariants(inventory);
    }
    for (int i = 0; i < 4; i++) {
      expect(at150.fields[i].id, at200.fields[i].id);
      expect(at200.fields[i].id, at300.fields[i].id);
      expect(at150.fields[i].rect.x, closeTo(at300.fields[i].rect.x, 1.5));
      expect(at150.fields[i].rect.y, closeTo(at300.fields[i].rect.y, 1.5));
      expect(
        at150.fields[i].rect.width,
        closeTo(at300.fields[i].rect.width, 1.5),
      );
      expect(
        at150.fields[i].rect.height,
        closeTo(at300.fields[i].rect.height, 1.5),
      );
    }
  });

  test('maps pixel bounds to page points and back exactly', () {
    const double fieldX = 80;
    const double fieldY = 120;
    const double fieldWidth = 280;
    const double fieldHeight = 24;
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(fieldX, fieldY, fieldWidth, fieldHeight, _white);
    final ColorFieldInventory inventory = _inventory(page);
    final ColorFieldCandidate candidate = inventory.fields.single;

    final int expectedLeftPx = page.pixelX(fieldX);
    final int expectedTopPx = page.pixelY(fieldY);
    final int expectedRightPx = page.pixelX(fieldX + fieldWidth);
    final int expectedBottomPx = page.pixelY(fieldY + fieldHeight);

    final int actualLeftPx = (candidate.rect.x * page.pixelsPerPtX).round();
    final int actualTopPx = (candidate.rect.y * page.pixelsPerPtY).round();
    final int actualRightPx =
        ((candidate.rect.x + candidate.rect.width) * page.pixelsPerPtX).round();
    final int actualBottomPx =
        ((candidate.rect.y + candidate.rect.height) * page.pixelsPerPtY)
            .round();

    expect(actualLeftPx, expectedLeftPx);
    expect(actualTopPx, expectedTopPx);
    expect(actualRightPx, expectedRightPx);
    expect(actualBottomPx, expectedBottomPx);
    expect(
      candidate.normalizedRect.x,
      closeTo(candidate.rect.x / page.pageWidthPt, 1e-12),
    );
    expect(
      candidate.normalizedRect.width,
      closeTo(candidate.rect.width / page.pageWidthPt, 1e-12),
    );
    _expectInvariants(inventory);
  });

  test('serialises a meaningful inventory and is deterministic/frozen', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 90, 300, 22, _white)
      ..fillRectPt(80, 140, 10, 10, _white);

    final ColorFieldInventory first = _inventory(page);
    final ColorFieldInventory second = _inventory(page);

    expect(first.toJson(), second.toJson());
    final Map<String, Object?> json = first.toJson();
    expect(json.keys.toSet(), <String>{
      'pageIndex',
      'pageSizePt',
      'assessment',
      'fields',
    });
    expect((json['assessment']! as Map<String, Object?>).keys.toSet(), <String>{
      'backgroundSource',
      'hasFormBackground',
      'isApplicable',
      'reason',
      'backgroundRgb',
      'paperRgb',
      'formBackgroundShare',
      'formClusterCoherence',
      'componentCount',
      'candidateCount',
      'collapsedCount',
      'rejectedCount',
      'rejectedBy',
    });
    expect(
      ((json['assessment']! as Map<String, Object?>)['rejectedBy']!
              as Map<String, Object?>)
          .keys
          .toSet(),
      <String>{
        'margin',
        'decorative',
        'size',
        'aspect',
        'fill',
        'ink',
        'ring',
        'hole',
      },
    );
    final List<Object?> fieldsJson = json['fields']! as List<Object?>;
    expect(fieldsJson, hasLength(2));
    final Map<String, Object?> candidateJson =
        fieldsJson.first! as Map<String, Object?>;
    expect(candidateJson.keys.toSet(), <String>{
      'id',
      'pageIndex',
      'kind',
      'source',
      'rect',
      'normalizedRect',
      'confidence',
      'backgroundDistance',
      'fillRatio',
      'inkFraction',
      'componentAreaPx',
      'collapsedDuplicateCount',
    });
    expect(candidateJson['id'], 'c_p0_0001');
    expect(candidateJson['kind'], 'text');
    expect(candidateJson['source'], 'color-mask');
    expect(
      (candidateJson['rect']! as Map<String, Object?>)['x'],
      first.fields.first.rect.x,
    );
    expect(
      (candidateJson['normalizedRect']! as Map<String, Object?>)['width'],
      first.fields.first.normalizedRect.width,
    );
    expect(() => first.fields.clear(), throwsUnsupportedError);
    expect(() => first.fields.add(first.fields.first), throwsUnsupportedError);
  });

  test('rejects invalid input dimensions, buffers and alpha', () {
    final _Page page = _Page(dpi: 150, background: _ocher);
    expect(
      () => ColorFieldInventoryBuilder.build(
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
      () => ColorFieldInventoryBuilder.build(
        rgba: page.rgba,
        widthPx: page.widthPx,
        heightPx: page.heightPx,
        pageWidthPt: 0,
        pageHeightPt: page.pageHeightPt,
        pageIndex: 0,
      ),
      throwsArgumentError,
    );
    expect(
      () => ColorFieldInventoryBuilder.build(
        rgba: page.rgba,
        widthPx: page.widthPx,
        heightPx: page.heightPx,
        pageWidthPt: page.pageWidthPt,
        pageHeightPt: double.nan,
        pageIndex: 0,
      ),
      throwsArgumentError,
    );
    expect(
      () => ColorFieldInventoryBuilder.build(
        rgba: Uint8List(0),
        widthPx: 0,
        heightPx: 0,
        pageWidthPt: page.pageWidthPt,
        pageHeightPt: page.pageHeightPt,
        pageIndex: 0,
      ),
      throwsArgumentError,
    );
    expect(
      () => ColorFieldInventoryBuilder.build(
        rgba: Uint8List(10),
        widthPx: 2,
        heightPx: 2,
        pageWidthPt: page.pageWidthPt,
        pageHeightPt: page.pageHeightPt,
        pageIndex: 0,
      ),
      throwsArgumentError,
    );
    final Uint8List translucent = Uint8List.fromList(page.rgba);
    translucent[3] = 254;
    expect(
      () => ColorFieldInventoryBuilder.build(
        rgba: translucent,
        widthPx: page.widthPx,
        heightPx: page.heightPx,
        pageWidthPt: page.pageWidthPt,
        pageHeightPt: page.pageHeightPt,
        pageIndex: 0,
      ),
      throwsArgumentError,
    );
  });

  test('returns an empty inventory for an empty page', () {
    expect(_inventory(_Page(dpi: 150, background: _ocher)).fields, isEmpty);
    expect(_inventory(_Page(dpi: 150, background: _white)).fields, isEmpty);
  });

  test('segments a synthetic A4 page and reports warm-run p50', () {
    // 200 DPI A4: 1654 x 2339 RGBA, the stated PASS A workload. Page
    // construction is outside the stopwatch; this is a host-VM measurement,
    // not the product's 3 s/gate or SC-004.
    final _Page page = _Page(dpi: 200, background: _ocher);
    for (int row = 0; row < 10; row++) {
      page
        ..fillRectPt(60, 80 + row * 60, 220, 20, _white)
        ..fillRectPt(320, 80 + row * 60, 220, 20, _white);
    }
    expect(page.widthPx, 1654);
    expect(page.heightPx, 2339);

    // One warm-up run, then three measured runs.
    _inventory(page);
    final List<int> runs = <int>[];
    int maxRss = ProcessInfo.maxRss;
    for (int i = 0; i < 3; i++) {
      final int rssBefore = ProcessInfo.currentRss;
      final Stopwatch stopwatch = Stopwatch()..start();
      final ColorFieldInventory inventory = _inventory(page);
      stopwatch.stop();
      final int rssAfter = ProcessInfo.currentRss;
      expect(inventory.fields, hasLength(20));
      runs.add(stopwatch.elapsedMilliseconds);
      maxRss = math.max(maxRss, math.max(rssAfter, rssBefore));
    }
    runs.sort();
    final int p50 = runs[1];
    final double maxRssMiB = maxRss / (1024 * 1024);
    // ignore: avoid_print
    print(
      'PASS A A4 1654x2339 warm runs: $runs ms, p50 ${p50}ms, '
      'process maxRss ${maxRssMiB.toStringAsFixed(1)} MiB',
    );
    expect(p50, lessThan(5000));
  });
}

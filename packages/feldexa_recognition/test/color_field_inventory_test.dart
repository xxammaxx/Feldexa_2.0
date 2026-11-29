// T389 PASS A host tests: colour-based field existence without OCR.
// ignore_for_file: depend_on_referenced_packages

@TestOn('vm')
library;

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

  void fillRectPt(
    double xPt,
    double yPt,
    double widthPt,
    double heightPt,
    List<int> color,
  ) {
    final int left = _pxX(xPt);
    final int top = _pxY(yPt);
    final int right = _pxX(xPt + widthPt);
    final int bottom = _pxY(yPt + heightPt);
    for (int y = top; y < bottom; y++) {
      for (int x = left; x < right; x++) {
        final int offset = (y * widthPx + x) * 4;
        rgba[offset] = color[0];
        rgba[offset + 1] = color[1];
        rgba[offset + 2] = color[2];
        rgba[offset + 3] = 255;
      }
    }
  }

  int _pxX(double xPt) =>
      (xPt / pageWidthPt * widthPx).round().clamp(0, widthPx);

  int _pxY(double yPt) =>
      (yPt / pageHeightPt * heightPx).round().clamp(0, heightPx);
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
    expect(candidate.confidence, inInclusiveRange(0, 1));
    expect(candidate.fillRatio, inInclusiveRange(0, 1));
    expect(candidate.inkFraction, inInclusiveRange(0, 1));
    expect(candidate.backgroundDistance, greaterThanOrEqualTo(0));
    expect(candidate.componentAreaPx, greaterThan(0));
    expect(ColorFieldCandidate.source, 'color-mask');
    expect(
      candidate.id,
      matches(RegExp('^c_p${inventory.pageIndex}_\\d{4}\$')),
    );
    expect(ids.add(candidate.id), isTrue);

    if (previous != null) {
      int order = previous.rect.y.compareTo(candidate.rect.y);
      if (order == 0) {
        order = previous.rect.x.compareTo(candidate.rect.x);
      }
      if (order == 0) {
        order = previous.rect.height.compareTo(candidate.rect.height);
      }
      if (order == 0) {
        order = previous.rect.width.compareTo(candidate.rect.width);
      }
      expect(order, lessThanOrEqualTo(0), reason: 'fields must be sorted');
    }
    previous = candidate;
  }
}

void main() {
  test('detects borderless white fields on an ocher page', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 90, 300, 22, _white)
      ..fillRectPt(80, 125, 300, 22, _white)
      ..fillRectPt(80, 170, 140, 22, _white)
      ..fillRectPt(235, 170, 145, 22, _white);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(4));
    expect(inventory.textFields, hasLength(4));
    expect(inventory.checkboxes, isEmpty);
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

  test('excludes print margins and printed note boxes', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      // In the left print-margin band.
      ..fillRectPt(4, 120, 100, 20, _white)
      // A white notice box densely covered by printed text.
      ..fillRectPt(80, 300, 220, 50, _white);
    for (int line = 0; line < 4; line++) {
      page.fillRectPt(90, 306 + line * 10, 200, 6, _ink);
    }
    // A real empty field below both exclusions.
    page.fillRectPt(80, 420, 220, 20, _white);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(1));
    expect(inventory.fields.single.rect.y, closeTo(420, 2));
    _expectInvariants(inventory);
  });

  test('detects checkboxes and keeps close neighbours separate', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 100, 10, 10, _white)
      ..fillRectPt(94, 100, 10, 10, _white)
      ..fillRectPt(80, 200, 180, 20, _white)
      ..fillRectPt(264, 200, 180, 20, _white);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(4));
    expect(inventory.checkboxes, hasLength(2));
    expect(inventory.textFields, hasLength(2));
    final List<ColorFieldCandidate> boxes = inventory.checkboxes;
    expect(boxes[0].rect.x + boxes[0].rect.width, lessThan(boxes[1].rect.x));
    final List<ColorFieldCandidate> texts = inventory.textFields;
    expect(texts[0].rect.x + texts[0].rect.width, lessThan(texts[1].rect.x));
    for (final ColorFieldCandidate checkbox in inventory.checkboxes) {
      expect(checkbox.rect.width, closeTo(10, 1.5));
      expect(checkbox.rect.height, closeTo(10, 1.5));
    }
    _expectInvariants(inventory);
  });

  test('produces the same page geometry at 150, 200 and 300 DPI', () {
    ColorFieldInventory build(int dpi) {
      final _Page page = _Page(dpi: dpi, background: _ocher)
        ..fillRectPt(80, 90, 300, 22, _white)
        ..fillRectPt(80, 130, 140, 22, _white)
        ..fillRectPt(300, 130, 140, 22, _white);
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
      expect(inventory.fields, hasLength(3));
      _expectInvariants(inventory);
    }
    for (int i = 0; i < 3; i++) {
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

  test('detects fields over a shadow-like gradient background', () {
    // A coloured paper with a luminance gradient stands in for uneven
    // illumination; PASS A claims no warp, only that the fields remain light
    // and neutral relative to the measured border background.
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillVerticalGradient(<int>[180, 140, 65], <int>[220, 185, 115])
      ..fillRectPt(100, 120, 300, 24, _white)
      ..fillRectPt(100, 650, 300, 24, _white);

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, hasLength(2));
    expect(inventory.fields[0].rect.y, closeTo(120, 2));
    expect(inventory.fields[1].rect.y, closeTo(650, 2));
    for (final ColorFieldCandidate candidate in inventory.fields) {
      expect(candidate.rect.height, lessThan(page.pageHeightPt / 2));
    }
    _expectInvariants(inventory);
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
  });

  test('maps pixel bounds to page points and back (roundtrip)', () {
    const double fieldX = 80;
    const double fieldY = 120;
    const double fieldWidth = 280;
    const double fieldHeight = 24;
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(fieldX, fieldY, fieldWidth, fieldHeight, _white);
    final ColorFieldInventory inventory = _inventory(page);
    final ColorFieldCandidate candidate = inventory.fields.single;

    final int expectedLeftPx = (fieldX / page.pageWidthPt * page.widthPx)
        .round();
    final int expectedTopPx = (fieldY / page.pageHeightPt * page.heightPx)
        .round();
    final int expectedRightPx =
        ((fieldX + fieldWidth) / page.pageWidthPt * page.widthPx).round();
    final int expectedBottomPx =
        ((fieldY + fieldHeight) / page.pageHeightPt * page.heightPx).round();

    final int actualLeftPx =
        (candidate.rect.x / page.pageWidthPt * page.widthPx).round();
    final int actualTopPx =
        (candidate.rect.y / page.pageHeightPt * page.heightPx).round();
    final int actualRightPx =
        ((candidate.rect.x + candidate.rect.width) /
                page.pageWidthPt *
                page.widthPx)
            .round();
    final int actualBottomPx =
        ((candidate.rect.y + candidate.rect.height) /
                page.pageHeightPt *
                page.heightPx)
            .round();

    expect(actualLeftPx, closeTo(expectedLeftPx, 1));
    expect(actualTopPx, closeTo(expectedTopPx, 1));
    expect(actualRightPx, closeTo(expectedRightPx, 1));
    expect(actualBottomPx, closeTo(expectedBottomPx, 1));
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

  test('is deterministic and freezes the inventory', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 90, 300, 22, _white)
      ..fillRectPt(80, 140, 10, 10, _white);

    final ColorFieldInventory first = _inventory(page);
    final ColorFieldInventory second = _inventory(page);

    expect(first.toJson(), second.toJson());
    expect(() => first.fields.clear(), throwsUnsupportedError);
    expect(() => first.fields.add(first.fields.first), throwsUnsupportedError);
  });

  test('does not propose printed text as a field', () {
    final _Page page = _Page(dpi: 200, background: _ocher)
      ..fillRectPt(80, 120, 220, 70, _white);
    for (int line = 0; line < 5; line++) {
      page.fillRectPt(90, 128 + line * 12, 200, 8, _ink);
    }

    final ColorFieldInventory inventory = _inventory(page);

    expect(inventory.fields, isEmpty);
  });

  test('returns an empty inventory for an empty page', () {
    expect(_inventory(_Page(dpi: 150, background: _ocher)).fields, isEmpty);
    expect(_inventory(_Page(dpi: 150, background: _white)).fields, isEmpty);
  });

  test(
    'excludes a light region as it enters the print margin monotonically',
    () {
      int countAt(double xPt) {
        final _Page page = _Page(dpi: 200, background: _ocher)
          ..fillRectPt(xPt, 200, 100, 20, _white);
        return _inventory(page).fields.length;
      }

      for (final double xPt in <double>[0, 5, 10, 15]) {
        expect(countAt(xPt), 0, reason: 'field at $xPt pt is in the margin');
      }
      for (final double xPt in <double>[20, 30, 60]) {
        expect(countAt(xPt), 1, reason: 'field at $xPt pt is inside the page');
      }
    },
  );

  test('segments a synthetic A4 page within the host budget', () {
    // 200 DPI A4: 1654 x 2339 RGBA, the stated PASS A workload.
    final _Page page = _Page(dpi: 200, background: _ocher);
    for (int row = 0; row < 10; row++) {
      page
        ..fillRectPt(60, 80 + row * 60, 220, 20, _white)
        ..fillRectPt(320, 80 + row * 60, 220, 20, _white);
    }
    expect(page.widthPx, 1654);
    expect(page.heightPx, 2339);

    final Stopwatch stopwatch = Stopwatch()..start();
    final ColorFieldInventory inventory = _inventory(page);
    stopwatch.stop();

    // Printed for the run report; the hard guard is only a gross-regression
    // tripwire, not the product's 3 s page budget.
    // ignore: avoid_print
    print(
      'PASS A A4 1654x2339: ${stopwatch.elapsedMilliseconds} ms '
      '(${inventory.fields.length} fields)',
    );
    expect(inventory.fields, hasLength(20));
    expect(stopwatch.elapsedMilliseconds, lessThan(5000));
    _expectInvariants(inventory);
  });
}

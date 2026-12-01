// T402 host-test support: a minimal deterministic RGBA page painter.
//
// The painter exists only so tests can construct controlled backgrounds,
// weak-contrast fields, ruled fields and empty pages without a real renderer.
// It is not used by production code.

import 'dart:math' as math;
import 'dart:typed_data';

/// One opaque synthetic page at a chosen DPI.
class SyntheticFormPage {
  SyntheticFormPage({
    required this.dpi,
    required List<int> background,
    this.pageWidthPt = 595.28,
    this.pageHeightPt = 841.89,
  }) : widthPx = (pageWidthPt / 72 * dpi).round(),
       heightPx = (pageHeightPt / 72 * dpi).round() {
    rgba = Uint8List(widthPx * heightPx * 4);
    fillAll(background);
  }

  /// Render resolution in dots per inch.
  final int dpi;

  /// Page width in display points.
  final double pageWidthPt;

  /// Page height in display points.
  final double pageHeightPt;

  /// Raster width in pixels.
  final int widthPx;

  /// Raster height in pixels.
  final int heightPx;

  /// Opaque row-major RGBA bytes.
  late final Uint8List rgba;

  /// Pixels per point on x.
  double get pixelsPerPtX => widthPx / pageWidthPt;

  /// Pixels per point on y.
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

  void strokeRectPt(
    double xPt,
    double yPt,
    double widthPt,
    double heightPt,
    double thicknessPt,
    List<int> color,
  ) {
    final double right = xPt + widthPt;
    final double bottom = yPt + heightPt;
    drawLinePt(xPt, yPt, right, yPt, thicknessPt, color);
    drawLinePt(xPt, bottom, right, bottom, thicknessPt, color);
    drawLinePt(xPt, yPt, xPt, bottom, thicknessPt, color);
    drawLinePt(right, yPt, right, bottom, thicknessPt, color);
  }

  /// Draws an elliptical ring, used to approximate a glyph counter (`o`, `0`)
  /// at an arbitrary text scale without a font renderer.
  void strokeEllipsePt(
    double centerXPt,
    double centerYPt,
    double radiusXPt,
    double radiusYPt,
    double thicknessPt,
    List<int> color,
  ) {
    final int radius = math.max(
      1,
      (thicknessPt * math.min(pixelsPerPtX, pixelsPerPtY) / 2).round(),
    );
    final int steps = math.max(
      32,
      ((radiusXPt + radiusYPt) * math.min(pixelsPerPtX, pixelsPerPtY)).round(),
    );
    final int centerX = pixelX(centerXPt);
    final int centerY = pixelY(centerYPt);
    final int rx = (radiusXPt * pixelsPerPtX).round();
    final int ry = (radiusYPt * pixelsPerPtY).round();
    for (int i = 0; i < steps; i++) {
      final double angle = 2 * math.pi * i / steps;
      final int x = centerX + (rx * math.cos(angle)).round();
      final int y = centerY + (ry * math.sin(angle)).round();
      for (int dy = -radius; dy <= radius; dy++) {
        for (int dx = -radius; dx <= radius; dx++) {
          setPixel(x + dx, y + dy, color);
        }
      }
    }
  }
}

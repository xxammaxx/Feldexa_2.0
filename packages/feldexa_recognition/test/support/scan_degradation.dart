// Scan-quality robustness support (FEX-DE-SCAN-QUALITY).
//
// Deterministic, test-only degradations of a synthetic page: small rotations,
// shear/perspective, uneven illumination, shadow, vignetting, ink dropout and
// JPEG round-trips. The transforms are defined in page coordinates (points or
// pixels; the shape is the same) so a ground-truth rectangle can be mapped
// with exactly the transform applied to the raster.
//
// These helpers complement real scans; they do not replace them. A synthetic
// degradation proves that the production mask/detector separates geometry and
// text under a controlled distortion, not that a camera photo of a printed
// form will be recognised.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:image/image.dart' as img;

import 'form_field_fixtures.dart' show intersectionOverUnion;
import 'synthetic_form_page.dart';

/// One point in page coordinates.
typedef PagePoint = ({double x, double y});

/// A forward/inverse mapping of page coordinates.
abstract interface class PageTransform {
  /// Maps an original page point to its transformed position.
  PagePoint forward(double x, double y);

  /// Maps a transformed page point back to the original page.
  PagePoint inverse(double x, double y);
}

/// Page aspect ratio (width / height) of the A4 fixtures.
const double defaultPageAspect = 595.28 / 841.89;

/// Rotation about the page centre in normalised page coordinates (0..1).
///
/// Normalised x and y have different physical scales, so [aspect] converts the
/// physical angle into the normalised coordinate system. Equal normalised and
/// physical rotation is only true for a square page.
final class RotationTransform implements PageTransform {
  /// Creates a rotation of [degrees] about the page centre.
  RotationTransform({required double degrees, this.aspect = defaultPageAspect})
    : radians = degrees * math.pi / 180;

  /// Rotation in radians.
  final double radians;

  /// Page width divided by page height.
  final double aspect;

  @override
  PagePoint forward(double x, double y) {
    final double dx = x - 0.5;
    final double dy = y - 0.5;
    final double c = math.cos(radians);
    final double s = math.sin(radians);
    return (
      x: 0.5 + dx * c - dy * s / aspect,
      y: 0.5 + dx * s * aspect + dy * c,
    );
  }

  @override
  PagePoint inverse(double x, double y) {
    final double dx = x - 0.5;
    final double dy = y - 0.5;
    final double c = math.cos(-radians);
    final double s = math.sin(-radians);
    return (
      x: 0.5 + dx * c - dy * s / aspect,
      y: 0.5 + dx * s * aspect + dy * c,
    );
  }
}

/// Linear shear in normalised page coordinates, expressed with the physical
/// definition `x' = x + kx * (y - cy)`, `y' = y + ky * (x - cx)`.
final class ShearTransform implements PageTransform {
  /// Creates a shear with the given dimensionless coefficients.
  const ShearTransform({
    required this.shearX,
    required this.shearY,
    this.aspect = defaultPageAspect,
  });

  /// Horizontal displacement per unit physical vertical distance.
  final double shearX;

  /// Vertical displacement per unit physical horizontal distance.
  final double shearY;

  /// Page width divided by page height.
  final double aspect;

  @override
  PagePoint forward(double x, double y) {
    final double dx = x - 0.5;
    final double dy = y - 0.5;
    return (
      x: 0.5 + dx + shearX * dy / aspect,
      y: 0.5 + dy + shearY * dx * aspect,
    );
  }

  @override
  PagePoint inverse(double x, double y) {
    final double tx = x - 0.5;
    final double ty = y - 0.5;
    final double a = shearX / aspect;
    final double b = shearY * aspect;
    final double determinant = 1 - a * b;
    return (
      x: 0.5 + (tx - a * ty) / determinant,
      y: 0.5 + (ty - b * tx) / determinant,
    );
  }
}

/// Vertical trapezoid in normalised page coordinates: the horizontal scale
/// changes linearly from the top edge ([topScale]) to the bottom edge
/// ([bottomScale]). This approximates a page photographed with a small
/// perspective tilt.
final class PerspectiveTransform implements PageTransform {
  /// Creates a trapezoid transform.
  const PerspectiveTransform({
    required this.topScale,
    required this.bottomScale,
  });

  /// Horizontal scale at the top edge.
  final double topScale;

  /// Horizontal scale at the bottom edge.
  final double bottomScale;

  double _scaleAt(double y) => topScale + (bottomScale - topScale) * y;

  @override
  PagePoint forward(double x, double y) {
    final double s = _scaleAt(y);
    return (x: 0.5 + (x - 0.5) * s, y: y);
  }

  @override
  PagePoint inverse(double x, double y) {
    final double s = _scaleAt(y);
    return (x: 0.5 + (x - 0.5) / s, y: y);
  }
}

/// A sequence of transforms applied in order.
final class CombinedTransform implements PageTransform {
  /// Creates a combined transform.
  const CombinedTransform(this.steps);

  /// The transforms, applied first to last by [forward].
  final List<PageTransform> steps;

  @override
  PagePoint forward(double x, double y) {
    PagePoint p = (x: x, y: y);
    for (final PageTransform step in steps) {
      final PagePoint next = step.forward(p.x, p.y);
      p = next;
    }
    return p;
  }

  @override
  PagePoint inverse(double x, double y) {
    PagePoint p = (x: x, y: y);
    for (final PageTransform step in steps.reversed) {
      final PagePoint next = step.inverse(p.x, p.y);
      p = next;
    }
    return p;
  }
}

/// Builds a rotation transform of [degrees] about the page centre.
RotationTransform rotation(double degrees) =>
    RotationTransform(degrees: degrees);

/// Copies a page byte-for-byte into a new page with the same geometry.
SyntheticFormPage copyPage(SyntheticFormPage source) {
  final SyntheticFormPage copy = SyntheticFormPage(
    dpi: source.dpi,
    background: const <int>[0, 0, 0],
    pageWidthPt: source.pageWidthPt,
    pageHeightPt: source.pageHeightPt,
  );
  copy.rgba.setAll(0, source.rgba);
  return copy;
}

/// Warps a page through the inverse of [transform], filling uncovered pixels
/// with [fill].
SyntheticFormPage warpPage(
  SyntheticFormPage source,
  PageTransform transform, {
  List<int> fill = const <int>[255, 255, 255],
}) {
  final SyntheticFormPage dest = SyntheticFormPage(
    dpi: source.dpi,
    background: fill,
    pageWidthPt: source.pageWidthPt,
    pageHeightPt: source.pageHeightPt,
  );
  final int width = source.widthPx;
  final int height = source.heightPx;
  final Uint8List src = source.rgba;
  final Uint8List dst = dest.rgba;
  for (int y = 0; y < height; y++) {
    final double py = y + 0.5;
    for (int x = 0; x < width; x++) {
      final PagePoint mapped = transform.inverse(
        (x + 0.5) / width,
        py / height,
      );
      final double sx = mapped.x * width - 0.5;
      final double sy = mapped.y * height - 0.5;
      if (sx < -0.5 || sy < -0.5 || sx > width - 0.5 || sy > height - 0.5) {
        continue;
      }
      final int x0 = sx.floor().clamp(0, width - 1);
      final int y0 = sy.floor().clamp(0, height - 1);
      final int x1 = (x0 + 1).clamp(0, width - 1);
      final int y1 = (y0 + 1).clamp(0, height - 1);
      final double fx = (sx - x0).clamp(0, 1);
      final double fy = (sy - y0).clamp(0, 1);
      final int offset = (y * width + x) * 4;
      for (int channel = 0; channel < 3; channel++) {
        final double top =
            src[(y0 * width + x0) * 4 + channel] * (1 - fx) +
            src[(y0 * width + x1) * 4 + channel] * fx;
        final double bottom =
            src[(y1 * width + x0) * 4 + channel] * (1 - fx) +
            src[(y1 * width + x1) * 4 + channel] * fx;
        dst[offset + channel] = (top * (1 - fy) + bottom * fy).round().clamp(
          0,
          255,
        );
      }
      dst[offset + 3] = 255;
    }
  }
  return dest;
}

/// Applies a multiplicative illumination field `gain(normalised x, y)` plus an
/// optional additive offset to every pixel.
SyntheticFormPage withIllumination(
  SyntheticFormPage source,
  double Function(double nx, double ny) gain, {
  double offset = 0,
}) {
  final SyntheticFormPage page = copyPage(source);
  final int width = page.widthPx;
  final int height = page.heightPx;
  for (int y = 0; y < height; y++) {
    final double ny = (y + 0.5) / height;
    for (int x = 0; x < width; x++) {
      final double nx = (x + 0.5) / width;
      final double factor = gain(nx, ny);
      final int offsetPx = (y * width + x) * 4;
      for (int channel = 0; channel < 3; channel++) {
        page.rgba[offsetPx +
            channel] = (page.rgba[offsetPx + channel] * factor + offset)
            .round()
            .clamp(0, 255);
      }
    }
  }
  return page;
}

/// Multiplies several gain functions into one.
double Function(double, double) multiplyGains(
  List<double Function(double, double)> gains,
) {
  return (double nx, double ny) {
    double product = 1;
    for (final double Function(double, double) gain in gains) {
      product *= gain(nx, ny);
    }
    return product;
  };
}

/// A left-to-right linear illumination gradient between two gains.
double Function(double, double) linearGradient({
  double left = 0.8,
  double right = 1.15,
}) =>
    (double nx, double ny) => left + (right - left) * nx;

/// A radial vignette that darkens the page corners by up to [strength].
double Function(double, double) vignette({double strength = 0.3}) {
  return (double nx, double ny) {
    final double dx = (nx - 0.5) * 2;
    final double dy = (ny - 0.5) * 2;
    final double radius = math.sqrt(dx * dx + dy * dy) / 1.41421356237;
    final double falloff = radius * radius;
    return 1 - strength * falloff;
  };
}

/// A soft shadow band centred at [centreY] with [halfHeight] and a linear
/// feather, both in normalised page units.
double Function(double, double) shadowBand({
  double centreY = 0.4,
  double halfHeight = 0.12,
  double feather = 0.05,
  double gain = 0.6,
}) {
  return (double nx, double ny) {
    final double distance = (ny - centreY).abs();
    if (distance <= halfHeight) {
      return gain;
    }
    if (distance >= halfHeight + feather) {
      return 1;
    }
    final double t = (distance - halfHeight) / feather;
    return gain + (1 - gain) * t;
  };
}

/// Deterministic dropout: whole raster blocks are cleared to [background] when
/// a linear-congruential generator selects them. Only dark pixels are cleared,
/// so printed ink and rules break while blank paper stays blank.
SyntheticFormPage withDropout(
  SyntheticFormPage source, {
  required List<int> background,
  double blockFraction = 0.12,
  int blockPx = 3,
  int seed = 20261204,
}) {
  final SyntheticFormPage page = copyPage(source);
  final int width = page.widthPx;
  final int height = page.heightPx;
  int state = seed & 0x7fffffff;
  int next() {
    state = (state * 1664525 + 1013904223) & 0x7fffffff;
    return state;
  }

  for (int blockY = 0; blockY < height; blockY += blockPx) {
    for (int blockX = 0; blockX < width; blockX += blockPx) {
      final double sample = next() / 0x7fffffff;
      if (sample >= blockFraction) {
        continue;
      }
      for (int y = blockY; y < math.min(height, blockY + blockPx); y++) {
        for (int x = blockX; x < math.min(width, blockX + blockPx); x++) {
          final int offset = (y * width + x) * 4;
          final double luminance =
              0.2126 * page.rgba[offset] +
              0.7152 * page.rgba[offset + 1] +
              0.0722 * page.rgba[offset + 2];
          if (luminance >= 140) {
            continue;
          }
          page.rgba[offset] = background[0];
          page.rgba[offset + 1] = background[1];
          page.rgba[offset + 2] = background[2];
        }
      }
    }
  }
  return page;
}

/// Encodes the page as JPEG at [quality] and decodes it back to RGBA.
SyntheticFormPage jpegRoundTrip(
  SyntheticFormPage source, {
  required int quality,
}) {
  final img.Image image = img.Image.fromBytes(
    width: source.widthPx,
    height: source.heightPx,
    bytes: source.rgba.buffer,
    order: img.ChannelOrder.rgba,
    numChannels: 4,
  );
  final Uint8List encoded = Uint8List.fromList(
    img.encodeJpg(image, quality: quality),
  );
  final img.Image decoded = img.decodeJpg(encoded)!;
  final Uint8List rgba = decoded
      .convert(numChannels: 4)
      .getBytes(order: img.ChannelOrder.rgba);
  final SyntheticFormPage page = copyPage(source);
  page.rgba.setAll(0, rgba);
  return page;
}

/// Converts one sRGB channel (0..255) to a linear-light value (0..1).
double linearChannel(int channel) {
  final double value = channel / 255;
  return value <= 0.04045
      ? value / 12.92
      : math.pow((value + 0.055) / 1.055, 2.4).toDouble();
}

/// WCAG relative luminance (0..1) of an RGB triple.
double relativeLuminance(List<int> rgb) =>
    0.2126 * linearChannel(rgb[0]) +
    0.7152 * linearChannel(rgb[1]) +
    0.0722 * linearChannel(rgb[2]);

/// WCAG contrast ratio between two RGB triples.
double contrastRatio(List<int> a, List<int> b) {
  final double first = relativeLuminance(a);
  final double second = relativeLuminance(b);
  final double lighter = math.max(first, second);
  final double darker = math.min(first, second);
  return (lighter + 0.05) / (darker + 0.05);
}

/// A neutral grey that reaches [ratio] against [background] (or the nearest
/// 8-bit grey when the ratio is unreachable).
List<int> greyForContrast(List<int> background, double ratio) {
  final double target = ratio * (relativeLuminance(background) + 0.05) - 0.05;
  int best = 255;
  double bestError = double.infinity;
  for (int grey = 0; grey <= 255; grey++) {
    final double error = (relativeLuminance(<int>[grey, grey, grey]) - target)
        .abs();
    if (error < bestError) {
      bestError = error;
      best = grey;
    }
  }
  return <int>[best, best, best];
}

/// A field colour that is [t] (0..1) of the way from [background] to white.
List<int> blendToWhite(List<int> background, double t) => <int>[
  (background[0] + (255 - background[0]) * t).round(),
  (background[1] + (255 - background[1]) * t).round(),
  (background[2] + (255 - background[2]) * t).round(),
];

/// The axis-aligned envelope of a transformed rectangle, in page points.
DisplayRect transformedEnvelope(
  DisplayRect rect,
  PageTransform transform, {
  double pageWidthPt = 595.28,
  double pageHeightPt = 841.89,
}) {
  final List<double> xs = <double>[rect.x, rect.x + rect.width];
  final List<double> ys = <double>[rect.y, rect.y + rect.height];
  final List<PagePoint> corners = <PagePoint>[
    for (final double x in xs)
      for (final double y in ys)
        transform.forward(x / pageWidthPt, y / pageHeightPt),
  ];
  double left = corners.first.x;
  double top = corners.first.y;
  double right = corners.first.x;
  double bottom = corners.first.y;
  for (final PagePoint corner in corners) {
    left = math.min(left, corner.x);
    top = math.min(top, corner.y);
    right = math.max(right, corner.x);
    bottom = math.max(bottom, corner.y);
  }
  return DisplayRect(
    x: left * pageWidthPt,
    y: top * pageHeightPt,
    width: (right - left) * pageWidthPt,
    height: (bottom - top) * pageHeightPt,
  );
}

/// One matched field pair.
final class MatchedField {
  /// Creates a matched pair.
  const MatchedField({
    required this.groundTruth,
    required this.detected,
    required this.iou,
    required this.centerOffsetPt,
  });

  /// Ground-truth envelope.
  final DisplayRect groundTruth;

  /// Detected candidate rectangle.
  final DisplayRect detected;

  /// IoU between both rectangles.
  final double iou;

  /// Centre distance in page points.
  final double centerOffsetPt;
}

/// Greedy one-to-one geometric score against transformed envelopes.
final class ScanQualityScore {
  /// Creates a score.
  const ScanQualityScore({
    required this.matches,
    required this.falsePositives,
    required this.falseNegatives,
  });

  /// Matched pairs, ordered by descending IoU.
  final List<MatchedField> matches;

  /// Detected candidates that were not assigned.
  final int falsePositives;

  /// Ground-truth fields that were not assigned.
  final int falseNegatives;

  /// Smallest matched IoU, or 0 when nothing matched.
  double get minimumIou => matches.isEmpty
      ? 0
      : matches
            .map((MatchedField match) => match.iou)
            .reduce((double a, double b) => a < b ? a : b);

  /// Largest matched centre offset in points, or 0 when nothing matched.
  double get maximumCenterOffsetPt => matches.isEmpty
      ? 0
      : matches
            .map((MatchedField match) => match.centerOffsetPt)
            .reduce((double a, double b) => a > b ? a : b);
}

/// Scores detections against ground-truth envelopes with IoU >= [minimumIoU].
ScanQualityScore scoreScan({
  required List<DisplayRect> groundTruth,
  required List<DisplayRect> detected,
  double minimumIoU = 0.5,
}) {
  final List<List<double>> pairs = <List<double>>[];
  for (int fieldIndex = 0; fieldIndex < groundTruth.length; fieldIndex++) {
    for (
      int candidateIndex = 0;
      candidateIndex < detected.length;
      candidateIndex++
    ) {
      final double iou = intersectionOverUnion(
        groundTruth[fieldIndex],
        detected[candidateIndex],
      );
      if (iou >= minimumIoU) {
        pairs.add(<double>[
          iou,
          fieldIndex.toDouble(),
          candidateIndex.toDouble(),
        ]);
      }
    }
  }
  pairs.sort((List<double> a, List<double> b) {
    final int byIou = b[0].compareTo(a[0]);
    if (byIou != 0) {
      return byIou;
    }
    final int byField = a[1].compareTo(b[1]);
    return byField != 0 ? byField : a[2].compareTo(b[2]);
  });
  final Set<int> claimedFields = <int>{};
  final Set<int> claimedCandidates = <int>{};
  final List<MatchedField> matches = <MatchedField>[];
  for (final List<double> pair in pairs) {
    final int fieldIndex = pair[1].toInt();
    final int candidateIndex = pair[2].toInt();
    if (claimedFields.contains(fieldIndex) ||
        claimedCandidates.contains(candidateIndex)) {
      continue;
    }
    claimedFields.add(fieldIndex);
    claimedCandidates.add(candidateIndex);
    final DisplayRect field = groundTruth[fieldIndex];
    final DisplayRect candidate = detected[candidateIndex];
    final double fieldCenterX = field.x + field.width / 2;
    final double fieldCenterY = field.y + field.height / 2;
    final double candidateCenterX = candidate.x + candidate.width / 2;
    final double candidateCenterY = candidate.y + candidate.height / 2;
    matches.add(
      MatchedField(
        groundTruth: field,
        detected: candidate,
        iou: pair[0],
        centerOffsetPt: math.sqrt(
          math.pow(candidateCenterX - fieldCenterX, 2) +
              math.pow(candidateCenterY - fieldCenterY, 2),
        ),
      ),
    );
  }
  return ScanQualityScore(
    matches: matches,
    falsePositives: detected.length - claimedCandidates.length,
    falseNegatives: groundTruth.length - claimedFields.length,
  );
}

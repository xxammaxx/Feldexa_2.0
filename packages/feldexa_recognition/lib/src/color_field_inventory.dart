// Colour-first field existence inventory (Issue #389, PASS A).
//
// Scope. This library answers one question independently of OCR and without
// assuming printed ruling lines or frames: where on a coloured form page are
// the light, neutral, fillable areas? It is additive to the existing
// geometry-first pipeline ([field_inventory.dart], T264) and does not replace,
// merge with, or modify it. It is pure: the output depends only on the RGBA
// page buffer, the page geometry, and the configuration. There is no I/O, no
// clock, no random source, no OCR, and no new dependency.
//
// Input contract. The page is an upright, rectified render as delivered by the
// documented pipeline (orientation and de-skew happen before PASS A). The
// buffer is non-premultiplied 8-bit RGBA, row-major, stride `4 * widthPx`, no
// padding, alpha opaque; alpha is ignored because the render is composited
// onto paper. No additional warp, rotation, or perspective correction is
// applied here.
//
// Algorithm (PASS A).
//  1. Background estimate: the median colour of the outer border bands (each
//     band `backgroundBandFraction` of the shorter page side) is the paper
//     background. This is adaptive: no fixed ocher/white value is assumed, and
//     a field that reaches into the border is a minority in the band.
//  2. Light-neutral mask: a pixel is a fillable pixel when it is neutral
//     enough (`saturation <= min(60, max(12, backgroundSaturation - 20))`),
//     clearly lighter than the measured background
//     (`luminance >= max(170, backgroundLuminance + 14)`), and measurably
//     different from the background colour (RGB Euclidean distance >= 18).
//     The absolute floor of 170 keeps dark pages from treating their whole
//     surface as light; the distance floor keeps a nearly uniform light page
//     from becoming one giant "field". All three thresholds are configuration
//     constants with the rationale recorded on the fields below.
//  3. Conservative morphology: one-pixel opening (erode then dilate with a
//     square structuring element, outside = empty). Opening removes isolated
//     raster noise and one-pixel halos; it cannot bridge the gap between two
//     neighbouring fields, so close neighbours stay separate. Closing is
//     deliberately omitted because it would fuse such neighbours.
//  4. Connected components: iterative flood fill over 4-connectivity, scanning
//     row-major, labels assigned in scan order. Traversal order never affects
//     the measured bounding box, pixel count, or distance sum.
//  5. Component filters (fixed order, first failure excludes the component):
//     print-margin band, decorative frame / page-sized background leak,
//     over-wide or over-tall region, minimum side, maximum aspect, minimum
//     fill ratio (irregular leak), and ink dominance (a light area whose
//     bounding box is mostly covered by dark printed ink is a printed label
//     or note box, not an empty field). A checkbox is a near-square component
//     with both sides in 4..20 pt and aspect <= 1.35.
//  6. Deterministic ids: components sort by (y, x, height, width, kind) in page
//     points and receive `c_p<page>_<0001>` in that order. The output list is
//     frozen.
//
// Confidence. Confidence is not a probability. It is a documented monotone
// combination of three measured signals, all in 0..1:
//
//   contrast = clamp(backgroundDistance / 120, 0, 1)
//   fill     = clamp((fillRatio - minFillRatio) / (1 - minFillRatio), 0, 1)
//   clean    = clamp(1 - inkFraction / maxFieldInkFraction, 0, 1)
//   confidence = 0.45 * contrast + 0.35 * fill + 0.20 * clean, capped at 0.99
//
// A component that survives the filters therefore has a measurable distance
// from the page background, a rectangular fill, and little interior ink.
//
// Non-goals. No line/rectangle detection, no OCR, no type inference beyond the
// text/checkbox distinction, no field labels, no conflicts, no app or Android
// wiring, and no schema change.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'geometry_detector.dart';

/// The geometric kind of a colour-inventory candidate.
enum ColorFieldKind {
  /// Rectangular light fillable area that is not checkbox-sized.
  text,

  /// Near-square light area with both sides in 4..20 pt.
  checkbox,
}

/// Thresholds and sizes for [ColorFieldInventoryBuilder].
///
/// Every value is a general segmentation constant, not a fixture-derived
/// number. Distances are page points wherever they describe page layout and
/// pixels only where they describe raster noise.
final class ColorFieldInventoryConfig {
  /// Creates a configuration.
  const ColorFieldInventoryConfig({
    this.printMarginPt = 18,
    this.backgroundBandFraction = 0.02,
    this.luminanceContrastMin = 14,
    this.absoluteLightLuminanceMin = 170,
    this.neutralSaturationCap = 60,
    this.minNeutralSaturationTolerance = 12,
    this.saturationMargin = 20,
    this.backgroundDistanceMin = 18,
    this.morphologyRadiusPx = 1,
    this.minFieldSidePt = 6,
    this.minCheckboxSidePt = 4,
    this.maxCheckboxSidePt = 20,
    this.maxCheckboxAspect = 1.35,
    this.minFillRatio = 0.45,
    this.maxFieldInkFraction = 0.30,
    this.decorativeSpanFraction = 0.8,
    this.decorativeAreaFraction = 0.25,
    this.maxFieldSpanFraction = 0.9,
    this.maxFieldAspect = 40,
    this.inkLuminanceCeiling = 128,
  }) : assert(printMarginPt >= 0),
       assert(backgroundBandFraction > 0 && backgroundBandFraction < 0.25),
       assert(luminanceContrastMin >= 0),
       assert(
         absoluteLightLuminanceMin >= 0 && absoluteLightLuminanceMin <= 255,
       ),
       assert(neutralSaturationCap >= 0 && neutralSaturationCap <= 255),
       assert(
         minNeutralSaturationTolerance >= 0 &&
             minNeutralSaturationTolerance <= 255,
       ),
       assert(saturationMargin >= 0),
       assert(backgroundDistanceMin >= 0),
       assert(morphologyRadiusPx >= 0 && morphologyRadiusPx <= 8),
       assert(minFieldSidePt > 0),
       assert(minCheckboxSidePt > 0),
       assert(maxCheckboxSidePt >= minCheckboxSidePt),
       assert(maxCheckboxAspect >= 1),
       assert(minFillRatio >= 0 && minFillRatio < 1),
       assert(maxFieldInkFraction > 0 && maxFieldInkFraction <= 1),
       assert(decorativeSpanFraction > 0 && decorativeSpanFraction <= 1),
       assert(decorativeAreaFraction > 0 && decorativeAreaFraction <= 1),
       assert(maxFieldSpanFraction > 0 && maxFieldSpanFraction <= 1),
       assert(maxFieldAspect >= 1),
       assert(inkLuminanceCeiling >= 0 && inkLuminanceCeiling <= 255);

  /// Page-edge band inside which a light region is treated as print margin.
  ///
  /// 18 pt matches the existing geometry inventory's margin so both paths
  /// agree on what "inside the page" means; scanner borders and registration
  /// marks live there and are not fields.
  final double printMarginPt;

  /// Fraction of the shorter page side sampled as background on each edge.
  ///
  /// 2 % is wide enough to contain hundreds of paper pixels at 150-300 DPI and
  /// narrow enough that a form's fill areas are normally not part of it.
  final double backgroundBandFraction;

  /// Extra luminance above the measured background required for a fill pixel.
  ///
  /// 14 grey levels (of 255) is above JPEG/AA noise in flat paper but far
  /// below the white-on-ocher contrast of real forms.
  final double luminanceContrastMin;

  /// Absolute luminance floor for "light".
  ///
  /// Without it, a dark paper would make its own mid-tones look "lighter than
  /// background". 170 corresponds to the light half of the 0..255 range.
  final double absoluteLightLuminanceMin;

  /// Largest saturation (max channel minus min channel) of a fill pixel.
  ///
  /// White and light grey have saturation 0; ocher, blue and green papers are
  /// well above 60. The cap is reduced further relative to the measured
  /// background saturation below.
  final double neutralSaturationCap;

  /// Smallest saturation tolerance kept even for a grey background.
  ///
  /// A grey page has background saturation 0; real white fields still carry a
  /// few levels of colour noise after JPEG, so 12 is allowed rather than 0.
  final double minNeutralSaturationTolerance;

  /// Margin below the measured background saturation still accepted as fill.
  ///
  /// A pale tinted paper can be close to neutral; 20 levels of separation keep
  /// the paper itself out while admitting white fields.
  final double saturationMargin;

  /// Smallest RGB Euclidean distance from the background colour.
  ///
  /// Prevents a nearly uniform light page (white paper with no visible fill
  /// areas) from being segmented into one giant region. 18 is a visible tint,
  /// about 7 % of the maximum RGB distance.
  final double backgroundDistanceMin;

  /// Opening radius in pixels.
  ///
  /// One pixel removes isolated raster noise at 150-300 DPI without eroding a
  /// 4 pt checkbox (8-17 px per side) or narrowing a real field.
  final int morphologyRadiusPx;

  /// Smallest side of a non-checkbox fill area.
  ///
  /// 6 pt is above glyph counters and punctuation holes (typically below 4 pt)
  /// and below any usable input height.
  final double minFieldSidePt;

  /// Smallest side of a checkbox.
  final double minCheckboxSidePt;

  /// Largest side of a checkbox.
  final double maxCheckboxSidePt;

  /// Largest equal-side ratio of a checkbox.
  final double maxCheckboxAspect;

  /// Smallest fraction of the bounding box that must be filled.
  ///
  /// A true rectangle is near 1.0. 0.45 admits JPEG erosion of corners while
  /// rejecting L-shaped or speckled leaks that fill less than half their box.
  final double minFillRatio;

  /// Largest dark-ink fraction inside a candidate's bounding box.
  ///
  /// A printed note box or a label area has its light background covered by
  /// text; above 30 % ink it is printed content, not an empty field. Empty
  /// input fields measure 0 %; a signature may later add ink, but PASS A sees
  /// the empty page.
  final double maxFieldInkFraction;

  /// Both-axis page span above which a region is a decorative frame.
  final double decorativeSpanFraction;

  /// Page-area fraction above which a region is a decorative background leak.
  final double decorativeAreaFraction;

  /// Largest fraction of a page axis a field may span.
  final double maxFieldSpanFraction;

  /// Largest aspect ratio (long side / short side) of a text field.
  ///
  /// 40 permits wide one-line fields but rejects one-pixel scan lines that
  /// survived morphology.
  final double maxFieldAspect;

  /// Absolute luminance below which a pixel counts as printed/filled ink.
  ///
  /// The effective ceiling is further reduced for dark backgrounds (see the
  /// builder); 128 is the conventional halftone midpoint.
  final double inkLuminanceCeiling;

  /// The production configuration.
  static const ColorFieldInventoryConfig production =
      ColorFieldInventoryConfig();
}

/// One light fillable area found by colour segmentation.
///
/// This is evidence, not a confirmed field and not a proposal type: [kind]
/// distinguishes only checkbox geometry from other rectangular fill areas.
final class ColorFieldCandidate {
  const ColorFieldCandidate._({
    required this.id,
    required this.pageIndex,
    required this.rect,
    required this.normalizedRect,
    required this.kind,
    required this.confidence,
    required this.backgroundDistance,
    required this.fillRatio,
    required this.inkFraction,
    required this.componentAreaPx,
  });

  /// Source token for every candidate: the colour mask pass.
  static const String source = 'color-mask';

  /// Stable id `c_p<page>_<ordinal>` in deterministic order.
  final String id;

  /// Zero-based page index.
  final int pageIndex;

  /// Bounding box in page points.
  final DisplayRect rect;

  /// The same box normalised by page width and height, each component 0..1.
  final DisplayRect normalizedRect;

  /// Checkbox-sized square or general light rectangle.
  final ColorFieldKind kind;

  /// Documented measured confidence in 0..1 (see the library comment).
  final double confidence;

  /// Mean RGB Euclidean distance of the component from the background colour.
  final double backgroundDistance;

  /// Component pixels divided by bounding-box pixels, 0..1.
  final double fillRatio;

  /// Dark-ink fraction inside the bounding box, 0..1.
  final double inkFraction;

  /// Raw component pixel count before conversion to points.
  final int componentAreaPx;

  /// A report-ready summary of this candidate.
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'pageIndex': pageIndex,
    'kind': kind.name,
    'source': source,
    'rect': <String, double>{
      'x': rect.x,
      'y': rect.y,
      'width': rect.width,
      'height': rect.height,
    },
    'normalizedRect': <String, double>{
      'x': normalizedRect.x,
      'y': normalizedRect.y,
      'width': normalizedRect.width,
      'height': normalizedRect.height,
    },
    'confidence': confidence,
    'backgroundDistance': backgroundDistance,
    'fillRatio': fillRatio,
    'inkFraction': inkFraction,
    'componentAreaPx': componentAreaPx,
  };
}

/// Frozen colour-based inventory of one page.
final class ColorFieldInventory {
  ColorFieldInventory._({
    required this.pageIndex,
    required this.pageWidthPt,
    required this.pageHeightPt,
    required List<ColorFieldCandidate> fields,
  }) : fields = List<ColorFieldCandidate>.unmodifiable(fields);

  /// Zero-based page index.
  final int pageIndex;

  /// Page width in display points.
  final double pageWidthPt;

  /// Page height in display points.
  final double pageHeightPt;

  /// All candidates in deterministic order; frozen.
  final List<ColorFieldCandidate> fields;

  /// Candidates classified as general text-shaped fill areas.
  List<ColorFieldCandidate> get textFields =>
      List<ColorFieldCandidate>.unmodifiable(
        fields.where(
          (ColorFieldCandidate candidate) =>
              candidate.kind == ColorFieldKind.text,
        ),
      );

  /// Candidates classified as checkbox-shaped fill areas.
  List<ColorFieldCandidate> get checkboxes =>
      List<ColorFieldCandidate>.unmodifiable(
        fields.where(
          (ColorFieldCandidate candidate) =>
              candidate.kind == ColorFieldKind.checkbox,
        ),
      );

  /// A report-ready summary of this inventory.
  Map<String, Object?> toJson() => <String, Object?>{
    'pageIndex': pageIndex,
    'pageSizePt': <String, double>{
      'width': pageWidthPt,
      'height': pageHeightPt,
    },
    'fields': <Map<String, Object?>>[
      for (final ColorFieldCandidate candidate in fields) candidate.toJson(),
    ],
  };
}

/// Builds a [ColorFieldInventory] from an RGBA page render.
final class ColorFieldInventoryBuilder {
  const ColorFieldInventoryBuilder._();

  /// Segments one upright RGBA page and returns its colour-based inventory.
  ///
  /// Throws a content-free [ArgumentError] for invalid dimensions, a buffer
  /// length different from `4 * widthPx * heightPx`, a negative page index, or
  /// non-finite / non-positive page metrics.
  static ColorFieldInventory build({
    required Uint8List rgba,
    required int widthPx,
    required int heightPx,
    required double pageWidthPt,
    required double pageHeightPt,
    required int pageIndex,
    ColorFieldInventoryConfig config = ColorFieldInventoryConfig.production,
  }) {
    if (pageIndex < 0) {
      throw ArgumentError('page index must be non-negative');
    }
    if (!pageWidthPt.isFinite ||
        !pageHeightPt.isFinite ||
        pageWidthPt <= 0 ||
        pageHeightPt <= 0) {
      throw ArgumentError('page size must be finite and strictly positive');
    }
    if (widthPx <= 0 || heightPx <= 0) {
      throw ArgumentError('raster dimensions must be strictly positive');
    }
    final int pixelCount = widthPx * heightPx;
    if (rgba.length != pixelCount * 4) {
      throw ArgumentError.value(
        rgba.length,
        'rgba.length',
        'expected exactly ${pixelCount * 4} for a ${widthPx}x$heightPx '
            'RGBA raster (four bytes per pixel, no padding)',
      );
    }
    if (pixelCount == 0) {
      throw StateError('unreachable: positive dimensions imply pixels');
    }

    final _ImageStats stats = _measureImage(
      rgba: rgba,
      width: widthPx,
      height: heightPx,
      config: config,
    );

    int lightMin = (stats.backgroundLuminance + config.luminanceContrastMin)
        .round();
    final int absoluteFloor = config.absoluteLightLuminanceMin.round();
    if (lightMin < absoluteFloor) {
      lightMin = absoluteFloor;
    }
    if (lightMin > 255) {
      lightMin = 255;
    }
    int neutralLimit =
        stats.backgroundSaturation.round() - config.saturationMargin.round();
    final int tolerated = config.minNeutralSaturationTolerance.round();
    if (neutralLimit < tolerated) {
      neutralLimit = tolerated;
    }
    final int saturationCap = config.neutralSaturationCap.round();
    if (neutralLimit > saturationCap) {
      neutralLimit = saturationCap;
    }
    final int minDistanceSquared =
        (config.backgroundDistanceMin * config.backgroundDistanceMin).round();
    final int inkCeiling = _inkLuminanceCeiling(
      stats.backgroundLuminance,
      config.inkLuminanceCeiling,
    );

    // Light-neutral mask.
    final Uint8List mask = Uint8List(pixelCount);
    for (int i = 0; i < pixelCount; i++) {
      final int offset = i * 4;
      final int red = rgba[offset];
      final int green = rgba[offset + 1];
      final int blue = rgba[offset + 2];
      final int luminance = _luminance601(red, green, blue);
      final int maxChannel = math.max(red, math.max(green, blue));
      final int minChannel = math.min(red, math.min(green, blue));
      if (maxChannel - minChannel > neutralLimit) {
        continue;
      }
      if (luminance < lightMin) {
        continue;
      }
      final int dr = red - stats.backgroundRed;
      final int dg = green - stats.backgroundGreen;
      final int db = blue - stats.backgroundBlue;
      if (dr * dr + dg * dg + db * db < minDistanceSquared) {
        continue;
      }
      mask[i] = 1;
    }

    final Uint8List opened = _open(
      mask,
      widthPx,
      heightPx,
      config.morphologyRadiusPx,
    );
    final List<_Component> components = _components(
      opened,
      widthPx,
      heightPx,
      rgba,
      stats.backgroundRed,
      stats.backgroundGreen,
      stats.backgroundBlue,
    );

    final List<_Measurement> measurements = <_Measurement>[];
    for (final _Component component in components) {
      final _Measurement? measurement = _measureComponent(
        component: component,
        lum: stats.luminance,
        widthPx: widthPx,
        heightPx: heightPx,
        pageWidthPt: pageWidthPt,
        pageHeightPt: pageHeightPt,
        inkCeiling: inkCeiling,
        config: config,
      );
      if (measurement != null) {
        measurements.add(measurement);
      }
    }

    measurements.sort(_compareMeasurements);
    final List<ColorFieldCandidate> candidates = <ColorFieldCandidate>[
      for (int i = 0; i < measurements.length; i++)
        measurements[i].toCandidate(
          id: 'c_p${pageIndex}_${(i + 1).toString().padLeft(4, '0')}',
          pageIndex: pageIndex,
          pageWidthPt: pageWidthPt,
          pageHeightPt: pageHeightPt,
        ),
    ];

    return ColorFieldInventory._(
      pageIndex: pageIndex,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      fields: candidates,
    );
  }

  static _Measurement? _measureComponent({
    required _Component component,
    required Uint8List lum,
    required int widthPx,
    required int heightPx,
    required double pageWidthPt,
    required double pageHeightPt,
    required int inkCeiling,
    required ColorFieldInventoryConfig config,
  }) {
    final int boxWidthPx = component.maxX - component.minX + 1;
    final int boxHeightPx = component.maxY - component.minY + 1;
    final int boxAreaPx = boxWidthPx * boxHeightPx;
    final double fillRatio = component.pixelCount / boxAreaPx;
    final double xPt = component.minX * pageWidthPt / widthPx;
    final double yPt = component.minY * pageHeightPt / heightPx;
    final double widthPt = boxWidthPx * pageWidthPt / widthPx;
    final double heightPt = boxHeightPx * pageHeightPt / heightPx;

    if (xPt < config.printMarginPt ||
        yPt < config.printMarginPt ||
        xPt + widthPt > pageWidthPt - config.printMarginPt ||
        yPt + heightPt > pageHeightPt - config.printMarginPt) {
      return null;
    }

    final double spanX = widthPt / pageWidthPt;
    final double spanY = heightPt / pageHeightPt;
    final double pageArea = pageWidthPt * pageHeightPt;
    final double areaFraction = (widthPt * heightPt) / pageArea;
    if ((spanX >= config.decorativeSpanFraction &&
            spanY >= config.decorativeSpanFraction) ||
        areaFraction >= config.decorativeAreaFraction) {
      return null;
    }
    if (spanX >= config.maxFieldSpanFraction ||
        spanY >= config.maxFieldSpanFraction) {
      return null;
    }

    final double shortSidePt = math.min(widthPt, heightPt);
    final double longSidePt = math.max(widthPt, heightPt);
    final bool checkboxShaped =
        shortSidePt >= config.minCheckboxSidePt &&
        longSidePt <= config.maxCheckboxSidePt &&
        longSidePt / shortSidePt <= config.maxCheckboxAspect &&
        fillRatio >= config.minFillRatio;

    final double minSide = checkboxShaped
        ? config.minCheckboxSidePt
        : config.minFieldSidePt;
    if (shortSidePt < minSide) {
      return null;
    }
    if (longSidePt / shortSidePt > config.maxFieldAspect) {
      return null;
    }
    if (fillRatio < config.minFillRatio) {
      return null;
    }

    int inkCount = 0;
    for (int y = component.minY; y <= component.maxY; y++) {
      final int row = y * widthPx;
      for (int x = component.minX; x <= component.maxX; x++) {
        if (lum[row + x] < inkCeiling) {
          inkCount++;
        }
      }
    }
    final double inkFraction = inkCount / boxAreaPx;
    if (inkFraction > config.maxFieldInkFraction) {
      return null;
    }

    final double meanDistance = component.distanceSum / component.pixelCount;
    final double contrastTerm = (meanDistance / 120).clamp(0.0, 1.0);
    final double fillTerm =
        ((fillRatio - config.minFillRatio) / (1 - config.minFillRatio)).clamp(
          0.0,
          1.0,
        );
    final double cleanTerm = (1 - inkFraction / config.maxFieldInkFraction)
        .clamp(0.0, 1.0);
    final double confidence =
        (0.45 * contrastTerm + 0.35 * fillTerm + 0.20 * cleanTerm).clamp(
          0.0,
          0.99,
        );

    return _Measurement(
      xPt: xPt,
      yPt: yPt,
      widthPt: widthPt,
      heightPt: heightPt,
      kind: checkboxShaped ? ColorFieldKind.checkbox : ColorFieldKind.text,
      confidence: confidence,
      backgroundDistance: meanDistance,
      fillRatio: fillRatio,
      inkFraction: inkFraction,
      componentAreaPx: component.pixelCount,
    );
  }

  static int _compareMeasurements(_Measurement a, _Measurement b) {
    int result = a.yPt.compareTo(b.yPt);
    if (result != 0) {
      return result;
    }
    result = a.xPt.compareTo(b.xPt);
    if (result != 0) {
      return result;
    }
    result = a.heightPt.compareTo(b.heightPt);
    if (result != 0) {
      return result;
    }
    result = a.widthPt.compareTo(b.widthPt);
    if (result != 0) {
      return result;
    }
    return a.kind.index.compareTo(b.kind.index);
  }

  static _ImageStats _measureImage({
    required Uint8List rgba,
    required int width,
    required int height,
    required ColorFieldInventoryConfig config,
  }) {
    final int shorterSide = math.min(width, height);
    int band = (shorterSide * config.backgroundBandFraction).round();
    if (band < 1) {
      band = 1;
    }
    if (band > (shorterSide - 1) ~/ 2) {
      band = math.max(1, (shorterSide - 1) ~/ 2);
    }
    final Int32List redHistogram = Int32List(256);
    final Int32List greenHistogram = Int32List(256);
    final Int32List blueHistogram = Int32List(256);
    final Int32List luminanceHistogram = Int32List(256);
    int samples = 0;

    void sample(int x, int y) {
      final int offset = (y * width + x) * 4;
      final int red = rgba[offset];
      final int green = rgba[offset + 1];
      final int blue = rgba[offset + 2];
      redHistogram[red]++;
      greenHistogram[green]++;
      blueHistogram[blue]++;
      luminanceHistogram[_luminance601(red, green, blue)]++;
      samples++;
    }

    for (int y = 0; y < band; y++) {
      for (int x = 0; x < width; x++) {
        sample(x, y);
      }
    }
    for (int y = height - band; y < height; y++) {
      for (int x = 0; x < width; x++) {
        sample(x, y);
      }
    }
    for (int y = band; y < height - band; y++) {
      for (int x = 0; x < band; x++) {
        sample(x, y);
      }
      for (int x = width - band; x < width; x++) {
        sample(x, y);
      }
    }

    final int backgroundRed = _histogramMedian(redHistogram, samples);
    final int backgroundGreen = _histogramMedian(greenHistogram, samples);
    final int backgroundBlue = _histogramMedian(blueHistogram, samples);
    final int backgroundLuminance = _histogramMedian(
      luminanceHistogram,
      samples,
    );
    final int backgroundSaturation =
        math.max(backgroundRed, math.max(backgroundGreen, backgroundBlue)) -
        math.min(backgroundRed, math.min(backgroundGreen, backgroundBlue));

    final Uint8List luminance = Uint8List(width * height);
    for (int i = 0; i < luminance.length; i++) {
      final int offset = i * 4;
      luminance[i] = _luminance601(
        rgba[offset],
        rgba[offset + 1],
        rgba[offset + 2],
      );
    }

    return _ImageStats(
      backgroundRed: backgroundRed,
      backgroundGreen: backgroundGreen,
      backgroundBlue: backgroundBlue,
      backgroundLuminance: backgroundLuminance.toDouble(),
      backgroundSaturation: backgroundSaturation.toDouble(),
      luminance: luminance,
    );
  }

  static int _histogramMedian(Int32List histogram, int count) {
    if (count <= 0) {
      return 0;
    }
    final int target = count ~/ 2;
    int accumulated = 0;
    for (int value = 0; value < histogram.length; value++) {
      accumulated += histogram[value];
      if (accumulated > target) {
        return value;
      }
    }
    return 255;
  }

  static int _inkLuminanceCeiling(
    double backgroundLuminance,
    double configurationCeiling,
  ) {
    int ceiling = math.min(
      configurationCeiling.round(),
      math.max(32, backgroundLuminance.round() - 20),
    );
    if (ceiling < 0) {
      ceiling = 0;
    }
    if (ceiling > 255) {
      ceiling = 255;
    }
    return ceiling;
  }

  static Uint8List _open(Uint8List source, int width, int height, int radius) {
    if (radius <= 0) {
      return Uint8List.fromList(source);
    }
    return _dilate(
      _erode(source, width, height, radius),
      width,
      height,
      radius,
    );
  }

  static Uint8List _erode(Uint8List source, int width, int height, int radius) {
    final Uint8List horizontal = Uint8List(width * height);
    for (int y = 0; y < height; y++) {
      final int row = y * width;
      for (int x = 0; x < width; x++) {
        int value = 1;
        final int from = math.max(0, x - radius);
        final int to = math.min(width - 1, x + radius);
        for (int xx = from; xx <= to; xx++) {
          if (source[row + xx] == 0) {
            value = 0;
            break;
          }
        }
        horizontal[row + x] = value;
      }
    }
    final Uint8List output = Uint8List(width * height);
    for (int y = 0; y < height; y++) {
      final int from = math.max(0, y - radius);
      final int to = math.min(height - 1, y + radius);
      final int row = y * width;
      for (int x = 0; x < width; x++) {
        int value = 1;
        for (int yy = from; yy <= to; yy++) {
          if (horizontal[yy * width + x] == 0) {
            value = 0;
            break;
          }
        }
        output[row + x] = value;
      }
    }
    return output;
  }

  static Uint8List _dilate(
    Uint8List source,
    int width,
    int height,
    int radius,
  ) {
    final Uint8List horizontal = Uint8List(width * height);
    for (int y = 0; y < height; y++) {
      final int row = y * width;
      for (int x = 0; x < width; x++) {
        int value = 0;
        final int from = math.max(0, x - radius);
        final int to = math.min(width - 1, x + radius);
        for (int xx = from; xx <= to; xx++) {
          if (source[row + xx] != 0) {
            value = 1;
            break;
          }
        }
        horizontal[row + x] = value;
      }
    }
    final Uint8List output = Uint8List(width * height);
    for (int y = 0; y < height; y++) {
      final int from = math.max(0, y - radius);
      final int to = math.min(height - 1, y + radius);
      final int row = y * width;
      for (int x = 0; x < width; x++) {
        int value = 0;
        for (int yy = from; yy <= to; yy++) {
          if (horizontal[yy * width + x] != 0) {
            value = 1;
            break;
          }
        }
        output[row + x] = value;
      }
    }
    return output;
  }

  static List<_Component> _components(
    Uint8List mask,
    int width,
    int height,
    Uint8List rgba,
    int backgroundRed,
    int backgroundGreen,
    int backgroundBlue,
  ) {
    final int pixelCount = width * height;
    final Int32List labels = Int32List(pixelCount);
    labels.fillRange(0, pixelCount, -1);
    final Int32List stack = Int32List(pixelCount);
    final List<_Component> components = <_Component>[];

    for (int startY = 0; startY < height; startY++) {
      final int rowStart = startY * width;
      for (int startX = 0; startX < width; startX++) {
        final int start = rowStart + startX;
        if (mask[start] == 0 || labels[start] != -1) {
          continue;
        }
        final int label = components.length;
        labels[start] = label;
        int top = 0;
        stack[top++] = start;
        int count = 0;
        int minX = startX;
        int maxX = startX;
        int minY = startY;
        int maxY = startY;
        double distanceSum = 0;

        while (top > 0) {
          final int index = stack[--top];
          final int x = index % width;
          final int y = index ~/ width;
          count++;
          if (x < minX) {
            minX = x;
          }
          if (x > maxX) {
            maxX = x;
          }
          if (y < minY) {
            minY = y;
          }
          if (y > maxY) {
            maxY = y;
          }
          final int offset = index * 4;
          final int dr = rgba[offset] - backgroundRed;
          final int dg = rgba[offset + 1] - backgroundGreen;
          final int db = rgba[offset + 2] - backgroundBlue;
          distanceSum += math.sqrt((dr * dr + dg * dg + db * db).toDouble());

          if (x > 0) {
            final int next = index - 1;
            if (mask[next] != 0 && labels[next] == -1) {
              labels[next] = label;
              stack[top++] = next;
            }
          }
          if (x + 1 < width) {
            final int next = index + 1;
            if (mask[next] != 0 && labels[next] == -1) {
              labels[next] = label;
              stack[top++] = next;
            }
          }
          if (y > 0) {
            final int next = index - width;
            if (mask[next] != 0 && labels[next] == -1) {
              labels[next] = label;
              stack[top++] = next;
            }
          }
          if (y + 1 < height) {
            final int next = index + width;
            if (mask[next] != 0 && labels[next] == -1) {
              labels[next] = label;
              stack[top++] = next;
            }
          }
        }

        components.add(
          _Component(
            minX: minX,
            minY: minY,
            maxX: maxX,
            maxY: maxY,
            pixelCount: count,
            distanceSum: distanceSum,
          ),
        );
      }
    }
    return components;
  }

  static int _luminance601(int red, int green, int blue) {
    return (299 * red + 587 * green + 114 * blue + 500) ~/ 1000;
  }
}

final class _ImageStats {
  const _ImageStats({
    required this.backgroundRed,
    required this.backgroundGreen,
    required this.backgroundBlue,
    required this.backgroundLuminance,
    required this.backgroundSaturation,
    required this.luminance,
  });

  final int backgroundRed;
  final int backgroundGreen;
  final int backgroundBlue;
  final double backgroundLuminance;
  final double backgroundSaturation;
  final Uint8List luminance;
}

final class _Component {
  const _Component({
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
    required this.pixelCount,
    required this.distanceSum,
  });

  final int minX;
  final int minY;
  final int maxX;
  final int maxY;
  final int pixelCount;
  final double distanceSum;
}

final class _Measurement {
  const _Measurement({
    required this.xPt,
    required this.yPt,
    required this.widthPt,
    required this.heightPt,
    required this.kind,
    required this.confidence,
    required this.backgroundDistance,
    required this.fillRatio,
    required this.inkFraction,
    required this.componentAreaPx,
  });

  final double xPt;
  final double yPt;
  final double widthPt;
  final double heightPt;
  final ColorFieldKind kind;
  final double confidence;
  final double backgroundDistance;
  final double fillRatio;
  final double inkFraction;
  final int componentAreaPx;

  ColorFieldCandidate toCandidate({
    required String id,
    required int pageIndex,
    required double pageWidthPt,
    required double pageHeightPt,
  }) {
    return ColorFieldCandidate._(
      id: id,
      pageIndex: pageIndex,
      rect: DisplayRect(x: xPt, y: yPt, width: widthPt, height: heightPt),
      normalizedRect: DisplayRect(
        x: xPt / pageWidthPt,
        y: yPt / pageHeightPt,
        width: widthPt / pageWidthPt,
        height: heightPt / pageHeightPt,
      ),
      kind: kind,
      confidence: confidence,
      backgroundDistance: backgroundDistance,
      fillRatio: fillRatio,
      inkFraction: inkFraction,
      componentAreaPx: componentAreaPx,
    );
  }
}

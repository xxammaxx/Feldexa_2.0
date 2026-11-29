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
// Input contract. The buffer is the upright page render delivered by the
// existing pipeline: orientation from the document's /Rotate is applied by the
// renderer, but skew is NOT corrected. The pipeline records `skewDegrees: 0`
// as a constant placeholder (`raster_page_stage.dart`) and
// `recognition-output.md` §3.5 preserves the original appearance; PASS A
// therefore segments the un-deskewed raster. With the default thresholds a
// solid 300 x 18 pt field rotated by about 3.4 degrees falls below the 0.5 IoU
// match threshold, and beyond about 4.3 degrees its bounding-box fill drops
// below `minFillRatio` (0.45), so it is not emitted. The suitability check
// (T389E) must flag `pageUncertain` for larger skew; PASS A cannot compensate.
// No additional warp, rotation, or perspective correction is applied. The
// buffer is non-premultiplied 8-bit RGBA, row-major, stride `4 * widthPx`, no
// padding, alpha opaque (validated here; translucent renders must be
// composited onto white first).
//
// Algorithm (PASS A).
//  1. Background estimate, in two layers. The median colour of the outer
//     border bands (`backgroundBandFraction` of the shorter side) is the paper
//     colour. The interior (inside `printMarginPt`) is sampled for a chromatic
//     cluster; when at least `formBackgroundMinShare` of the interior samples
//     are chromatic, that cluster's median is the *form background*. This is
//     what keeps a white paper margin around a coloured form from becoming the
//     background. Otherwise the paper border is used and the page assessment
//     reports `pageBorder`, so callers can tell "no form background found"
//     from a genuinely empty form. No fixed ocher/white value is assumed.
//  2. Light-neutral mask: a pixel is fillable when it is neutral enough
//     (`saturation <= min(60, max(12, backgroundSaturation - 20))`), clearly
//     lighter than the measured background
//     (`luminance >= max(170, backgroundLuminance + 14)`), and measurably
//     different from the background colour (RGB Euclidean distance >= 18).
//  3. Conservative morphology: one-pixel opening (erode then dilate with a
//     square structuring element, outside = empty). Opening removes isolated
//     raster noise and one-pixel bridges; it cannot bridge a real gap between
//     two fields, so close neighbours stay separate. Closing is deliberately
//     omitted because it would fuse them.
//  4. Connected components: iterative flood fill over 4-connectivity, scanning
//     row-major, labels assigned in scan order. The traversal order is fixed,
//     so bounding boxes, pixel counts, and the floating-point distance sum are
//     reproducible for equal input.
//  5. Component filters (fixed order, first failure excludes the component):
//     wholly-inside print margin (T264 parity), decorative page-sized area,
//     minimum side, maximum aspect, minimum fill ratio, ink dominance (text
//     fields 3 %, checkbox parity 12 %, see below), an immediate surrounding
//     ring that must match the form background, and an enclosed light "hole"
//     that marks a printed glyph counter or logo. A checkbox is a near-square
//     component with both sides in 4..20 pt and aspect <= 1.35.
//  6. Deterministic collapse: bounding boxes with IoU >= 0.5 or containment
//     >= 0.8 are the same physical place after a printed line split the light
//     area. The representative is chosen by fill ratio, confidence, area, and
//     scan order, and records how many duplicates it absorbed.
//  7. Deterministic ids: survivors sort in reading order (y rounded to
//     `readingOrderRowTolerancePt`, then x at the same tolerance, then raw
//     y/x/size/kind) and receive `c_p<page>_<0001>`. The output list is frozen.
//
// Ink thresholds and T264. T264 marks a checkbox with more than 12 % interior
// ink as a filled region and never offers it as empty; PASS A uses the same
// 12 % for checkboxes (`maxCheckboxInkFraction`) so both paths agree on a
// filled box. Text fields are stricter (3 %): an empty input area carries no
// printed ink, and 3 % sits above anti-aliasing/JPEG noise while rejecting a
// two-line note box measured at 3.9-4.9 % ink across DPIs. Filled text fields are expected
// to be handled by the suitability/fallback path (T389E), not emitted as empty.
//
// Applicability. PASS A is the *colour* path. A page is applicable only when
// the interior has a single coherent chromatic form background: the chromatic
// samples must cover at least `formBackgroundMinShare` (25 %) of the inner
// area, and at least `formClusterCoherenceMin` (80 %) of those samples must be
// within `formClusterCoherenceDistance` of the chosen background colour. This
// rejects a coloured logo/letterhead on white paper (too little support) and
// two large competing colour panels (`ambiguous`), both of which otherwise
// produce an applicable-but-empty inventory. White/monochrome paper, e.g. the
// committed sf-001 fixture, reports `hasFormBackground == false` /
// `isApplicable == false`; the suitability layer (T389E) must then use the
// existing path instead of treating an empty colour inventory as a confirmed
// empty form. White paper margins around a coloured form are *not* monochrome
// pages: the interior cluster supplies the form background and the page is
// applicable. An applicable page with zero candidates stays applicable but
// carries `reason: noFieldCandidates`; the assessment also exposes component,
// candidate, collapsed and per-filter rejection counts so T389E can tell an
// empty form from "everything was filtered out".
//
// Confidence. Confidence is not a probability. It is a documented monotone
// combination of three measured signals, all in 0..1:
//
//   contrast = clamp(backgroundDistance / 120, 0, 1)
//   fill     = clamp((fillRatio - minFillRatio) / (1 - minFillRatio), 0, 1)
//   clean    = clamp(1 - inkFraction / appliedInkLimit, 0, 1)
//   confidence = 0.45 * contrast + 0.35 * fill + 0.20 * clean, capped at 0.99
//
// A component that survives the filters therefore has a measurable distance
// from the page background, a rectangular fill, and little interior ink.
//
// Non-goals. No line/rectangle detection as a prerequisite, no OCR, no type
// inference beyond text/checkbox, no field labels, no conflicts, no app or
// Android wiring, and no schema change.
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

/// Where the segmentation background came from.
enum ColorFieldBackgroundSource {
  /// A chromatic interior cluster, i.e. the coloured form area was found.
  formCluster,

  /// No chromatic form cluster reached the support threshold; the page border
  /// was used. A page with no candidates and this source reports "no form
  /// background found" to the suitability layer.
  pageBorder,

  /// The interior is chromatic but is split between competing colour clusters
  /// (for example two large coloured panels). No single form background owns
  /// the page, so the paper border is kept and the page is not applicable.
  ambiguous,
}

/// Content-free outcome token for the suitability layer (T389E).
enum ColorFieldPageReason {
  /// A form background was found and at least one field candidate was emitted.
  fieldCandidatesFound,

  /// A form background was found, but every component was filtered out.
  noFieldCandidates,

  /// Competing chromatic clusters; the page cannot be assigned one form
  /// background.
  mixedBackground,

  /// No chromatic interior samples (white/monochrome paper, e.g. sf-001).
  monochrome,

  /// Chromatic pixels exist but support the interior too weakly (a coloured
  /// logo/letterhead on white paper, not a coloured form).
  lowBackgroundSupport,
}

/// Page-level evidence that tells an empty result from an unsuitable page.
final class ColorFieldAssessment {
  const ColorFieldAssessment({
    required this.backgroundSource,
    required this.reason,
    required this.backgroundRed,
    required this.backgroundGreen,
    required this.backgroundBlue,
    required this.paperRed,
    required this.paperGreen,
    required this.paperBlue,
    required this.formBackgroundShare,
    required this.formClusterCoherence,
    required this.componentCount,
    required this.candidateCount,
    required this.collapsedCount,
    required this.rejectedCount,
    required this.rejectedByMargin,
    required this.rejectedByDecorative,
    required this.rejectedBySize,
    required this.rejectedByAspect,
    required this.rejectedByFill,
    required this.rejectedByInk,
    required this.rejectedByRing,
    required this.rejectedByHole,
  });

  /// Which background layer was used for the mask.
  final ColorFieldBackgroundSource backgroundSource;

  /// Content-free outcome token for T389E.
  final ColorFieldPageReason reason;

  /// The background colour actually used, 0..255 per channel.
  final int backgroundRed;
  final int backgroundGreen;
  final int backgroundBlue;

  /// The paper/border colour before the interior refinement, for diagnostics.
  final int paperRed;
  final int paperGreen;
  final int paperBlue;

  /// Share of interior samples that were chromatic (0..1).
  final double formBackgroundShare;

  /// Share of chromatic samples close to the chosen form-background colour
  /// (0..1). Low values mean competing colour clusters.
  final double formClusterCoherence;

  /// Number of connected components considered.
  final int componentCount;

  /// Number of emitted candidates.
  final int candidateCount;

  /// Number of candidates absorbed by the overlap/nested collapse.
  final int collapsedCount;

  /// Number of components rejected before deduplication.
  final int rejectedCount;

  /// Rejections by the T264-parity print margin.
  final int rejectedByMargin;

  /// Rejections as decorative page-sized regions.
  final int rejectedByDecorative;

  /// Rejections by minimum/maximum side.
  final int rejectedBySize;

  /// Rejections by aspect ratio.
  final int rejectedByAspect;

  /// Rejections by bounding-box fill ratio.
  final int rejectedByFill;

  /// Rejections by text/checkbox ink gates.
  final int rejectedByInk;

  /// Rejections because the surrounding ring did not match the background.
  final int rejectedByRing;

  /// Rejections because an enclosed light hole marked printed content.
  final int rejectedByHole;

  /// Whether a single, sufficiently supported coloured form background was
  /// found.
  bool get hasFormBackground =>
      backgroundSource == ColorFieldBackgroundSource.formCluster;

  /// Whether PASS A is applicable to this page. Only a coherent, supported
  /// chromatic form cluster qualifies; monochrome, low-support and mixed pages
  /// must use the existing path.
  bool get isApplicable => hasFormBackground;

  /// A report-ready summary of this assessment.
  Map<String, Object?> toJson() => <String, Object?>{
    'backgroundSource': backgroundSource.name,
    'hasFormBackground': hasFormBackground,
    'isApplicable': isApplicable,
    'reason': reason.name,
    'backgroundRgb': <String, int>{
      'r': backgroundRed,
      'g': backgroundGreen,
      'b': backgroundBlue,
    },
    'paperRgb': <String, int>{'r': paperRed, 'g': paperGreen, 'b': paperBlue},
    'formBackgroundShare': formBackgroundShare,
    'formClusterCoherence': formClusterCoherence,
    'componentCount': componentCount,
    'candidateCount': candidateCount,
    'collapsedCount': collapsedCount,
    'rejectedCount': rejectedCount,
    'rejectedBy': <String, int>{
      'margin': rejectedByMargin,
      'decorative': rejectedByDecorative,
      'size': rejectedBySize,
      'aspect': rejectedByAspect,
      'fill': rejectedByFill,
      'ink': rejectedByInk,
      'ring': rejectedByRing,
      'hole': rejectedByHole,
    },
  };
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
    this.formChromaMin = 12,
    this.formBackgroundMinShare = 0.25,
    this.formClusterCoherenceDistance = 48,
    this.formClusterCoherenceMin = 0.80,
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
    this.maxFieldInkFraction = 0.03,
    this.maxCheckboxInkFraction = 0.12,
    this.minEnclosedHoleAreaPt2 = 9,
    this.ringBandPt = 2,
    this.ringBackgroundTolerance = 60,
    this.ringBackgroundMinFraction = 0.60,
    this.decorativeAreaFraction = 0.25,
    this.maxFieldAspect = 40,
    this.inkLuminanceCeiling = 128,
    this.overlapIou = 0.5,
    this.nestedContainment = 0.8,
    this.readingOrderRowTolerancePt = 0.5,
  }) : assert(printMarginPt >= 0),
       assert(backgroundBandFraction > 0 && backgroundBandFraction < 0.25),
       assert(formChromaMin >= 0 && formChromaMin <= 255),
       assert(formBackgroundMinShare > 0 && formBackgroundMinShare <= 1),
       assert(
         formClusterCoherenceDistance >= 0 &&
             formClusterCoherenceDistance <= 441,
       ),
       assert(formClusterCoherenceMin > 0 && formClusterCoherenceMin <= 1),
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
       assert(maxCheckboxInkFraction > 0 && maxCheckboxInkFraction <= 1),
       assert(minEnclosedHoleAreaPt2 > 0),
       assert(ringBandPt > 0),
       assert(ringBackgroundTolerance >= 0),
       assert(ringBackgroundMinFraction > 0 && ringBackgroundMinFraction <= 1),
       assert(decorativeAreaFraction > 0 && decorativeAreaFraction <= 1),
       assert(maxFieldAspect >= 1),
       assert(inkLuminanceCeiling >= 0 && inkLuminanceCeiling <= 255),
       assert(overlapIou > 0 && overlapIou <= 1),
       assert(nestedContainment > 0 && nestedContainment <= 1),
       assert(readingOrderRowTolerancePt > 0);

  /// Page-edge band inside which a light region is *wholly* print margin.
  ///
  /// 18 pt matches T264's margin. T264 excludes a region only when the whole
  /// region lies inside the band; a field that merely touches the band remains
  /// a candidate. PASS A uses the same predicate so the two paths agree on
  /// which fields near the paper edge survive.
  final double printMarginPt;

  /// Fraction of the shorter page side sampled as paper background on each
  /// edge.
  final double backgroundBandFraction;

  /// Saturation (max channel minus min channel) above which an interior pixel
  /// supports the chromatic form-background cluster.
  final double formChromaMin;

  /// Share of interior samples that must be chromatic before the interior
  /// cluster replaces the paper border as the background.
  ///
  /// 25 % excludes a coloured logo/letterhead on white paper (a 100 pt A4
  /// header is about 10 % of the inner area) while a coloured form that fills
  /// the content area is far above it.
  final double formBackgroundMinShare;

  /// Largest RGB distance from the form-background median that still counts
  /// as the same colour cluster.
  final double formClusterCoherenceDistance;

  /// Share of chromatic samples that must be close to the form-background
  /// median. Two large competing colour panels stay near 0.5 and are rejected
  /// as ambiguous; one coherent form background is near 1.0.
  final double formClusterCoherenceMin;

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
  final double neutralSaturationCap;

  /// Smallest saturation tolerance kept even for a grey background.
  final double minNeutralSaturationTolerance;

  /// Margin below the measured background saturation still accepted as fill.
  final double saturationMargin;

  /// Smallest RGB Euclidean distance from the background colour.
  ///
  /// Prevents a nearly uniform light page (white paper with no visible fill
  /// areas) from being segmented into one giant region.
  final double backgroundDistanceMin;

  /// Opening radius in pixels.
  ///
  /// One pixel removes isolated raster noise and one-pixel bridges at
  /// 150-300 DPI without eroding a 4 pt checkbox (8-17 px per side). It is
  /// kept in pixels because it describes raster noise, not field geometry.
  final int morphologyRadiusPx;

  /// Smallest side of a non-checkbox fill area.
  ///
  /// Comparisons allow one raster pixel of quantization slack, so a nominal
  /// 6 pt field measured as 5.9 pt at low DPI still passes.
  final double minFieldSidePt;

  /// Smallest side of a checkbox; one raster pixel of slack is applied.
  final double minCheckboxSidePt;

  /// Largest side of a checkbox; one raster pixel of slack is applied.
  final double maxCheckboxSidePt;

  /// Largest equal-side ratio of a checkbox.
  final double maxCheckboxAspect;

  /// Smallest fraction of the bounding box that must be filled.
  final double minFillRatio;

  /// Largest dark-ink fraction inside a text candidate's bounding box.
  ///
  /// 3 % is above edge/JPEG noise in an empty field and below the 3.9-4.9 %
  /// measured for a thin two-line printed note box across 100-200 DPI. This is deliberately
  /// stricter than T264's 12 % filled-checkbox gate because a text input area
  /// is expected to be empty on the page PASS A sees.
  final double maxFieldInkFraction;

  /// Largest dark-ink fraction inside a checkbox, matching T264's
  /// `filledInkFraction` (12 %) so a filled checkbox is not offered as empty.
  final double maxCheckboxInkFraction;

  /// Smallest enclosed light hole that marks printed content (glyph counter,
  /// ring, logo interior), in square points.
  ///
  /// 9 pt² is a 3 x 3 pt hole; small letter counters stay below it, while a
  /// 14 x 14 pt counter inside a printed ring is far above.
  final double minEnclosedHoleAreaPt2;

  /// Width of the ring sampled immediately outside a candidate.
  final double ringBandPt;

  /// Largest RGB distance from the form background still counted as ring
  /// match; 60 tolerates JPEG noise and moderate illumination drift.
  final double ringBackgroundTolerance;

  /// Share of the surrounding ring that must match the form background.
  final double ringBackgroundMinFraction;

  /// Page-area fraction above which a region is a decorative background leak.
  final double decorativeAreaFraction;

  /// Largest aspect ratio (long side / short side) of a text field.
  final double maxFieldAspect;

  /// Absolute luminance below which a pixel counts as printed/filled ink.
  final double inkLuminanceCeiling;

  /// IoU at or above which two bounding boxes are the same physical place.
  final double overlapIou;

  /// Containment fraction at or above which one box is nested in another.
  final double nestedContainment;

  /// Row tolerance for the deterministic reading-order sort.
  final double readingOrderRowTolerancePt;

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
    required this.collapsedDuplicateCount,
  });

  /// Source token for every candidate: the colour mask pass.
  static const String source = 'color-mask';

  /// Stable id `c_p<page>_<ordinal>` in deterministic reading order.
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

  /// Component pixel count after the one-pixel opening (not raw pre-opening).
  final int componentAreaPx;

  /// Number of overlapping/nested candidates collapsed into this one.
  final int collapsedDuplicateCount;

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
    'collapsedDuplicateCount': collapsedDuplicateCount,
  };
}

/// Frozen colour-based inventory of one page.
final class ColorFieldInventory {
  ColorFieldInventory._({
    required this.pageIndex,
    required this.pageWidthPt,
    required this.pageHeightPt,
    required this.assessment,
    required List<ColorFieldCandidate> fields,
  }) : fields = List<ColorFieldCandidate>.unmodifiable(fields);

  /// Zero-based page index.
  final int pageIndex;

  /// Page width in display points.
  final double pageWidthPt;

  /// Page height in display points.
  final double pageHeightPt;

  /// Background/form evidence for the suitability layer.
  final ColorFieldAssessment assessment;

  /// All candidates in deterministic order; frozen.
  final List<ColorFieldCandidate> fields;

  /// Whether a coloured form background was found.
  bool get hasFormBackground => assessment.hasFormBackground;

  /// Whether the colour path is applicable; false for monochrome pages.
  bool get isApplicable => assessment.isApplicable;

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
    'assessment': assessment.toJson(),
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
  /// length different from `4 * widthPx * heightPx`, a non-opaque alpha byte,
  /// a negative page index, or non-finite / non-positive page metrics.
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

    final _ImageStats stats = _measureImage(
      rgba: rgba,
      width: widthPx,
      height: heightPx,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      config: config,
    );

    if (stats.backgroundSource == ColorFieldBackgroundSource.ambiguous) {
      // No single form background owns the page. Do not guess from the
      // majority panel: return an explicit ambiguous assessment with no
      // candidates so T389E falls back instead of seeing a false success.
      return ColorFieldInventory._(
        pageIndex: pageIndex,
        pageWidthPt: pageWidthPt,
        pageHeightPt: pageHeightPt,
        assessment: ColorFieldAssessment(
          backgroundSource: stats.backgroundSource,
          reason: ColorFieldPageReason.mixedBackground,
          backgroundRed: stats.backgroundRed,
          backgroundGreen: stats.backgroundGreen,
          backgroundBlue: stats.backgroundBlue,
          paperRed: stats.paperRed,
          paperGreen: stats.paperGreen,
          paperBlue: stats.paperBlue,
          formBackgroundShare: stats.formBackgroundShare,
          formClusterCoherence: stats.formClusterCoherence,
          componentCount: 0,
          candidateCount: 0,
          collapsedCount: 0,
          rejectedCount: 0,
          rejectedByMargin: 0,
          rejectedByDecorative: 0,
          rejectedBySize: 0,
          rejectedByAspect: 0,
          rejectedByFill: 0,
          rejectedByInk: 0,
          rejectedByRing: 0,
          rejectedByHole: 0,
        ),
        fields: const <ColorFieldCandidate>[],
      );
    }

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

    final Uint8List inkMask = Uint8List(pixelCount);
    for (int i = 0; i < pixelCount; i++) {
      if (stats.luminance[i] < inkCeiling) {
        inkMask[i] = 1;
      }
    }

    final Uint8List opened = _open(
      mask,
      widthPx,
      heightPx,
      config.morphologyRadiusPx,
    );
    final Int32List labels = Int32List(pixelCount);
    labels.fillRange(0, pixelCount, -1);
    final Int32List stack = Int32List(pixelCount);
    final List<_Component> components = _components(
      opened,
      widthPx,
      heightPx,
      rgba,
      stats.backgroundRed,
      stats.backgroundGreen,
      stats.backgroundBlue,
      labels,
      stack,
    );

    final double pixelsPerPtX = widthPx / pageWidthPt;
    final double pixelsPerPtY = heightPx / pageHeightPt;
    final double pixelSlackPt = 1 / math.min(pixelsPerPtX, pixelsPerPtY);
    final int ringPixels = math.max(
      1,
      (config.ringBandPt * math.min(pixelsPerPtX, pixelsPerPtY)).round(),
    );
    final int minHoleAreaPx = math.max(
      1,
      (config.minEnclosedHoleAreaPt2 * pixelsPerPtX * pixelsPerPtY).ceil(),
    );
    int markValue = components.length + 1;
    final _RejectionTracker rejected = _RejectionTracker();
    final List<_Measurement> measurements = <_Measurement>[];
    for (final _Component component in components) {
      final _Measurement? measurement = _measureComponent(
        component: component,
        rgba: rgba,
        lum: stats.luminance,
        inkMask: inkMask,
        marks: labels,
        queue: stack,
        markValue: markValue,
        widthPx: widthPx,
        heightPx: heightPx,
        pageWidthPt: pageWidthPt,
        pageHeightPt: pageHeightPt,
        minHoleAreaPx: minHoleAreaPx,
        ringPixels: ringPixels,
        pixelSlackPt: pixelSlackPt,
        backgroundRed: stats.backgroundRed,
        backgroundGreen: stats.backgroundGreen,
        backgroundBlue: stats.backgroundBlue,
        inkCeiling: inkCeiling,
        config: config,
        rejected: rejected,
      );
      markValue++;
      if (measurement != null) {
        measurements.add(measurement);
      }
    }

    final List<_Measurement> survivors = _collapseDuplicates(
      measurements,
      config,
    );
    final int collapsedCount = survivors.fold<int>(
      0,
      (int sum, _Measurement measurement) =>
          sum + measurement.collapsedDuplicateCount,
    );
    survivors.sort((_Measurement a, _Measurement b) {
      return _compareMeasurements(a, b, config);
    });
    final List<ColorFieldCandidate> candidates = <ColorFieldCandidate>[
      for (int i = 0; i < survivors.length; i++)
        survivors[i].toCandidate(
          id: 'c_p${pageIndex}_${(i + 1).toString().padLeft(4, '0')}',
          pageIndex: pageIndex,
          pageWidthPt: pageWidthPt,
          pageHeightPt: pageHeightPt,
        ),
    ];

    final ColorFieldPageReason reason;
    switch (stats.backgroundSource) {
      case ColorFieldBackgroundSource.ambiguous:
        reason = ColorFieldPageReason.mixedBackground;
      case ColorFieldBackgroundSource.pageBorder:
        reason = stats.formBackgroundShare == 0
            ? ColorFieldPageReason.monochrome
            : ColorFieldPageReason.lowBackgroundSupport;
      case ColorFieldBackgroundSource.formCluster:
        reason = survivors.isEmpty
            ? ColorFieldPageReason.noFieldCandidates
            : ColorFieldPageReason.fieldCandidatesFound;
    }

    return ColorFieldInventory._(
      pageIndex: pageIndex,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      assessment: ColorFieldAssessment(
        backgroundSource: stats.backgroundSource,
        reason: reason,
        backgroundRed: stats.backgroundRed,
        backgroundGreen: stats.backgroundGreen,
        backgroundBlue: stats.backgroundBlue,
        paperRed: stats.paperRed,
        paperGreen: stats.paperGreen,
        paperBlue: stats.paperBlue,
        formBackgroundShare: stats.formBackgroundShare,
        formClusterCoherence: stats.formClusterCoherence,
        componentCount: components.length,
        candidateCount: survivors.length,
        collapsedCount: collapsedCount,
        rejectedCount: rejected.total,
        rejectedByMargin: rejected.margin,
        rejectedByDecorative: rejected.decorative,
        rejectedBySize: rejected.size,
        rejectedByAspect: rejected.aspect,
        rejectedByFill: rejected.fill,
        rejectedByInk: rejected.ink,
        rejectedByRing: rejected.ring,
        rejectedByHole: rejected.hole,
      ),
      fields: candidates,
    );
  }

  static _Measurement? _measureComponent({
    required _Component component,
    required Uint8List rgba,
    required Uint8List lum,
    required Uint8List inkMask,
    required Int32List marks,
    required Int32List queue,
    required int markValue,
    required int widthPx,
    required int heightPx,
    required double pageWidthPt,
    required double pageHeightPt,
    required int minHoleAreaPx,
    required int ringPixels,
    required double pixelSlackPt,
    required int backgroundRed,
    required int backgroundGreen,
    required int backgroundBlue,
    required int inkCeiling,
    required ColorFieldInventoryConfig config,
    required _RejectionTracker rejected,
  }) {
    final int boxWidthPx = component.maxX - component.minX + 1;
    final int boxHeightPx = component.maxY - component.minY + 1;
    final int boxAreaPx = boxWidthPx * boxHeightPx;
    final double fillRatio = component.pixelCount / boxAreaPx;
    final double xPt = component.minX * pageWidthPt / widthPx;
    final double yPt = component.minY * pageHeightPt / heightPx;
    final double widthPt = boxWidthPx * pageWidthPt / widthPx;
    final double heightPt = boxHeightPx * pageHeightPt / heightPx;

    // T264 parity: only a region wholly inside the print band is margin.
    if (xPt + widthPt <= config.printMarginPt ||
        yPt + heightPt <= config.printMarginPt ||
        xPt >= pageWidthPt - config.printMarginPt ||
        yPt >= pageHeightPt - config.printMarginPt) {
      rejected.margin++;
      return null;
    }

    final double pageArea = pageWidthPt * pageHeightPt;
    final double areaFraction = (widthPt * heightPt) / pageArea;
    if (areaFraction >= config.decorativeAreaFraction) {
      rejected.decorative++;
      return null;
    }

    final double shortSidePt = math.min(widthPt, heightPt);
    final double longSidePt = math.max(widthPt, heightPt);
    // One raster pixel of slack: a 4 pt box at 200 DPI measures 11 px, which
    // maps back to 3.96 pt without the slack and would miss its own gate.
    final bool checkboxShaped =
        shortSidePt + pixelSlackPt >= config.minCheckboxSidePt &&
        longSidePt - pixelSlackPt <= config.maxCheckboxSidePt &&
        longSidePt / shortSidePt <= config.maxCheckboxAspect &&
        fillRatio >= config.minFillRatio;
    final double minimumSidePt = checkboxShaped
        ? config.minCheckboxSidePt
        : config.minFieldSidePt;
    if (shortSidePt + pixelSlackPt < minimumSidePt) {
      rejected.size++;
      return null;
    }
    if (longSidePt / shortSidePt > config.maxFieldAspect) {
      rejected.aspect++;
      return null;
    }
    if (fillRatio < config.minFillRatio) {
      rejected.fill++;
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
    final double appliedInkLimit = checkboxShaped
        ? config.maxCheckboxInkFraction
        : config.maxFieldInkFraction;
    if (inkFraction > appliedInkLimit) {
      rejected.ink++;
      return null;
    }

    if (!_ringMatchesBackground(
      component: component,
      rgba: rgba,
      widthPx: widthPx,
      heightPx: heightPx,
      ringPixels: ringPixels,
      backgroundRed: backgroundRed,
      backgroundGreen: backgroundGreen,
      backgroundBlue: backgroundBlue,
      toleranceSquared:
          (config.ringBackgroundTolerance * config.ringBackgroundTolerance)
              .round(),
      minFraction: config.ringBackgroundMinFraction,
    )) {
      rejected.ring++;
      return null;
    }

    if (inkCount > 0 &&
        _hasEnclosedHole(
          component: component,
          inkMask: inkMask,
          marks: marks,
          queue: queue,
          markValue: markValue,
          widthPx: widthPx,
          minHoleAreaPx: minHoleAreaPx,
        )) {
      rejected.hole++;
      return null;
    }

    final double meanDistance = component.distanceSum / component.pixelCount;
    final double contrastTerm = (meanDistance / 120).clamp(0.0, 1.0);
    final double fillTerm =
        ((fillRatio - config.minFillRatio) / (1 - config.minFillRatio)).clamp(
          0.0,
          1.0,
        );
    final double cleanTerm = (1 - inkFraction / appliedInkLimit).clamp(
      0.0,
      1.0,
    );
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

  static bool _ringMatchesBackground({
    required _Component component,
    required Uint8List rgba,
    required int widthPx,
    required int heightPx,
    required int ringPixels,
    required int backgroundRed,
    required int backgroundGreen,
    required int backgroundBlue,
    required int toleranceSquared,
    required double minFraction,
  }) {
    final int left = math.max(0, component.minX - ringPixels);
    final int top = math.max(0, component.minY - ringPixels);
    final int right = math.min(widthPx - 1, component.maxX + ringPixels);
    final int bottom = math.min(heightPx - 1, component.maxY + ringPixels);
    int total = 0;
    int matching = 0;
    for (int y = top; y <= bottom; y++) {
      final int row = y * widthPx;
      for (int x = left; x <= right; x++) {
        if (x >= component.minX &&
            x <= component.maxX &&
            y >= component.minY &&
            y <= component.maxY) {
          continue;
        }
        final int index = row + x;
        total++;
        final int offset = index * 4;
        final int dr = rgba[offset] - backgroundRed;
        final int dg = rgba[offset + 1] - backgroundGreen;
        final int db = rgba[offset + 2] - backgroundBlue;
        if (dr * dr + dg * dg + db * db <= toleranceSquared) {
          matching++;
        }
      }
    }
    if (total == 0) {
      return false;
    }
    return matching / total >= minFraction;
  }

  static bool _hasEnclosedHole({
    required _Component component,
    required Uint8List inkMask,
    required Int32List marks,
    required Int32List queue,
    required int markValue,
    required int widthPx,
    required int minHoleAreaPx,
  }) {
    int top = 0;
    void push(int index) {
      if (inkMask[index] == 0 && marks[index] != markValue) {
        marks[index] = markValue;
        queue[top++] = index;
      }
    }

    for (int x = component.minX; x <= component.maxX; x++) {
      push(component.minY * widthPx + x);
      if (component.maxY != component.minY) {
        push(component.maxY * widthPx + x);
      }
    }
    for (int y = component.minY + 1; y < component.maxY; y++) {
      push(y * widthPx + component.minX);
      if (component.maxX != component.minX) {
        push(y * widthPx + component.maxX);
      }
    }
    while (top > 0) {
      final int index = queue[--top];
      final int x = index % widthPx;
      final int y = index ~/ widthPx;
      if (x > component.minX) {
        push(index - 1);
      }
      if (x < component.maxX) {
        push(index + 1);
      }
      if (y > component.minY) {
        push(index - widthPx);
      }
      if (y < component.maxY) {
        push(index + widthPx);
      }
    }

    int holeArea = 0;
    for (int y = component.minY; y <= component.maxY; y++) {
      final int row = y * widthPx;
      for (int x = component.minX; x <= component.maxX; x++) {
        final int index = row + x;
        if (inkMask[index] == 0 && marks[index] != markValue) {
          holeArea++;
        }
      }
    }
    return holeArea >= minHoleAreaPx;
  }

  static List<_Measurement> _collapseDuplicates(
    List<_Measurement> measurements,
    ColorFieldInventoryConfig config,
  ) {
    if (measurements.length < 2) {
      return measurements;
    }
    final List<_Measurement> ordered = measurements.toList()
      ..sort((_Measurement a, _Measurement b) {
        int result = b.fillRatio.compareTo(a.fillRatio);
        if (result != 0) {
          return result;
        }
        result = b.confidence.compareTo(a.confidence);
        if (result != 0) {
          return result;
        }
        result = (b.widthPt * b.heightPt).compareTo(a.widthPt * a.heightPt);
        if (result != 0) {
          return result;
        }
        return _compareMeasurements(a, b, config);
      });

    final List<_Measurement> kept = <_Measurement>[];
    for (final _Measurement measurement in ordered) {
      _Measurement? overlapping;
      for (final _Measurement representative in kept) {
        if (_overlaps(representative, measurement, config)) {
          overlapping = representative;
          break;
        }
      }
      if (overlapping != null) {
        overlapping.collapsedDuplicateCount++;
      } else {
        kept.add(measurement);
      }
    }
    return kept;
  }

  static bool _overlaps(
    _Measurement a,
    _Measurement b,
    ColorFieldInventoryConfig config,
  ) {
    final double intersectionWidth = math.min(
      a.xPt + a.widthPt,
      b.xPt + b.widthPt,
    );
    final double left = math.max(a.xPt, b.xPt);
    final double intersectionHeight = math.min(
      a.yPt + a.heightPt,
      b.yPt + b.heightPt,
    );
    final double top = math.max(a.yPt, b.yPt);
    final double width = intersectionWidth - left;
    final double height = intersectionHeight - top;
    if (width <= 0 || height <= 0) {
      return false;
    }
    final double intersection = width * height;
    final double areaA = a.widthPt * a.heightPt;
    final double areaB = b.widthPt * b.heightPt;
    final double union = areaA + areaB - intersection;
    final double iou = intersection / union;
    if (iou >= config.overlapIou) {
      return true;
    }
    final double containment = intersection / math.min(areaA, areaB);
    return containment >= config.nestedContainment;
  }

  static int _compareMeasurements(
    _Measurement a,
    _Measurement b,
    ColorFieldInventoryConfig config,
  ) {
    final double tolerance = config.readingOrderRowTolerancePt;
    int result = (a.yPt / tolerance).round().compareTo(
      (b.yPt / tolerance).round(),
    );
    if (result != 0) {
      return result;
    }
    result = (a.xPt / tolerance).round().compareTo((b.xPt / tolerance).round());
    if (result != 0) {
      return result;
    }
    result = a.yPt.compareTo(b.yPt);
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
    required double pageWidthPt,
    required double pageHeightPt,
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
    int insetX = (config.printMarginPt / pageWidthPt * width).round();
    int insetY = (config.printMarginPt / pageHeightPt * height).round();
    if (insetX < 0) {
      insetX = 0;
    }
    if (insetY < 0) {
      insetY = 0;
    }
    if (insetX > width ~/ 2) {
      insetX = width ~/ 2;
    }
    if (insetY > height ~/ 2) {
      insetY = height ~/ 2;
    }

    final Int32List paperRedHistogram = Int32List(256);
    final Int32List paperGreenHistogram = Int32List(256);
    final Int32List paperBlueHistogram = Int32List(256);
    final Int32List paperLuminanceHistogram = Int32List(256);
    final Int32List formRedHistogram = Int32List(256);
    final Int32List formGreenHistogram = Int32List(256);
    final Int32List formBlueHistogram = Int32List(256);
    final Int32List formLuminanceHistogram = Int32List(256);
    int paperSamples = 0;
    int interiorSamples = 0;
    int formSamples = 0;
    final int formChromaMin = config.formChromaMin.round();
    final Uint8List luminance = Uint8List(width * height);

    for (int y = 0; y < height; y++) {
      final int row = y * width;
      final bool borderRow = y < band || y >= height - band;
      final bool interiorRow = y >= insetY && y < height - insetY;
      for (int x = 0; x < width; x++) {
        final int index = row + x;
        final int offset = index * 4;
        final int red = rgba[offset];
        final int green = rgba[offset + 1];
        final int blue = rgba[offset + 2];
        final int alpha = rgba[offset + 3];
        if (alpha != 255) {
          throw ArgumentError(
            'rgba alpha must be 255 (opaque); composite onto white first',
          );
        }
        final int pixelLuminance = _luminance601(red, green, blue);
        luminance[index] = pixelLuminance;
        final int saturation =
            math.max(red, math.max(green, blue)) -
            math.min(red, math.min(green, blue));
        if (borderRow || x < band || x >= width - band) {
          paperRedHistogram[red]++;
          paperGreenHistogram[green]++;
          paperBlueHistogram[blue]++;
          paperLuminanceHistogram[pixelLuminance]++;
          paperSamples++;
        }
        if (interiorRow &&
            x >= insetX &&
            x < width - insetX &&
            y >= insetY &&
            y < height - insetY) {
          interiorSamples++;
          if (saturation > formChromaMin) {
            formRedHistogram[red]++;
            formGreenHistogram[green]++;
            formBlueHistogram[blue]++;
            formLuminanceHistogram[pixelLuminance]++;
            formSamples++;
          }
        }
      }
    }

    final int paperRed = _histogramMedian(paperRedHistogram, paperSamples);
    final int paperGreen = _histogramMedian(paperGreenHistogram, paperSamples);
    final int paperBlue = _histogramMedian(paperBlueHistogram, paperSamples);
    final int paperLuminance = _histogramMedian(
      paperLuminanceHistogram,
      paperSamples,
    );
    final double formBackgroundShare = interiorSamples == 0
        ? 0
        : formSamples / interiorSamples;
    ColorFieldBackgroundSource source = ColorFieldBackgroundSource.pageBorder;
    int backgroundRed = paperRed;
    int backgroundGreen = paperGreen;
    int backgroundBlue = paperBlue;
    int backgroundLuminance = paperLuminance;
    double formClusterCoherence = 0;
    if (formSamples > 0) {
      final int formRed = _histogramMedian(formRedHistogram, formSamples);
      final int formGreen = _histogramMedian(formGreenHistogram, formSamples);
      final int formBlue = _histogramMedian(formBlueHistogram, formSamples);
      final int formLuminance = _histogramMedian(
        formLuminanceHistogram,
        formSamples,
      );
      final int coherenceToleranceSquared =
          (config.formClusterCoherenceDistance *
                  config.formClusterCoherenceDistance)
              .round();
      int coherentSamples = 0;
      for (int y = insetY; y < height - insetY; y++) {
        final int row = y * width;
        for (int x = insetX; x < width - insetX; x++) {
          final int offset = (row + x) * 4;
          final int red = rgba[offset];
          final int green = rgba[offset + 1];
          final int blue = rgba[offset + 2];
          final int saturation =
              math.max(red, math.max(green, blue)) -
              math.min(red, math.min(green, blue));
          if (saturation <= formChromaMin) {
            continue;
          }
          final int dr = red - formRed;
          final int dg = green - formGreen;
          final int db = blue - formBlue;
          if (dr * dr + dg * dg + db * db <= coherenceToleranceSquared) {
            coherentSamples++;
          }
        }
      }
      formClusterCoherence = coherentSamples / formSamples;
      if (formBackgroundShare >= config.formBackgroundMinShare &&
          formClusterCoherence >= config.formClusterCoherenceMin) {
        source = ColorFieldBackgroundSource.formCluster;
        backgroundRed = formRed;
        backgroundGreen = formGreen;
        backgroundBlue = formBlue;
        backgroundLuminance = formLuminance;
      } else if (formBackgroundShare >= config.formBackgroundMinShare) {
        source = ColorFieldBackgroundSource.ambiguous;
      }
    }
    final int backgroundSaturation =
        math.max(backgroundRed, math.max(backgroundGreen, backgroundBlue)) -
        math.min(backgroundRed, math.min(backgroundGreen, backgroundBlue));

    return _ImageStats(
      paperRed: paperRed,
      paperGreen: paperGreen,
      paperBlue: paperBlue,
      backgroundSource: source,
      backgroundRed: backgroundRed,
      backgroundGreen: backgroundGreen,
      backgroundBlue: backgroundBlue,
      backgroundLuminance: backgroundLuminance.toDouble(),
      backgroundSaturation: backgroundSaturation.toDouble(),
      formBackgroundShare: formBackgroundShare,
      formClusterCoherence: formClusterCoherence,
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
    Int32List labels,
    Int32List stack,
  ) {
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
    required this.paperRed,
    required this.paperGreen,
    required this.paperBlue,
    required this.backgroundSource,
    required this.backgroundRed,
    required this.backgroundGreen,
    required this.backgroundBlue,
    required this.backgroundLuminance,
    required this.backgroundSaturation,
    required this.formBackgroundShare,
    required this.formClusterCoherence,
    required this.luminance,
  });

  final int paperRed;
  final int paperGreen;
  final int paperBlue;
  final ColorFieldBackgroundSource backgroundSource;
  final int backgroundRed;
  final int backgroundGreen;
  final int backgroundBlue;
  final double backgroundLuminance;
  final double backgroundSaturation;
  final double formBackgroundShare;
  final double formClusterCoherence;
  final Uint8List luminance;
}

final class _RejectionTracker {
  int margin = 0;
  int decorative = 0;
  int size = 0;
  int aspect = 0;
  int fill = 0;
  int ink = 0;
  int ring = 0;
  int hole = 0;

  int get total =>
      margin + decorative + size + aspect + fill + ink + ring + hole;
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
  _Measurement({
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
  int collapsedDuplicateCount = 0;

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
      collapsedDuplicateCount: collapsedDuplicateCount,
    );
  }
}

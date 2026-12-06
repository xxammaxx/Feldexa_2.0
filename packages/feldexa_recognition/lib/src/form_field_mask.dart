// Unified adaptive preprocessing for form fields (Issue #402).
//
// One original page render in, one binary field mask out. A white mask pixel is
// a *potential input area* (a blank, fillable region); every other pixel is
// black. The mask is produced by one adaptive pipeline for colour and
// monochrome pages alike; colour is only an optional input signal and never a
// precondition. The companion geometry-first detector
// ([form_field_detector.dart]) consumes the mask, not the colour image.
//
// Scope. This library is additive: it does not call, wrap, or change the
// legacy field-suggestion generator (`field_inventory.dart`,
// `suggestion_schema.dart`), the colour inventory (`color_field_inventory.dart`)
// or the existing geometry detector (`geometry_detector.dart`, which supplies
// only the shared [DisplayRect] value type). It performs no OCR, assigns no
// labels or types, and freezes no field ids. The detector owns ids and
// confidence.
//
// Mask contract
// -------------
//  * Input: one upright, opaque, non-premultiplied RGBA page render, its pixel
//    dimensions, the page size in display points, and the zero-based page
//    index. Skew/rotation are the renderer's responsibility, exactly as in the
//    existing raster stage.
//  * Output: [FormFieldMask.pixels], one byte per pixel in row-major order,
//    exactly `0` (rest) or `1` (potential input area). [FormFieldMask.provenance]
//    records which evidence produced a white pixel (`1` photometric, `2`
//    structural). [FormFieldMask.inkPixels] is the ancillary dark-ink
//    map from the same preprocessing. It is not a text mask and carries no
//    recognised characters; the detector uses it only to measure interior ink.
//  * Determinism: the result depends only on the bytes, the page geometry and
//    the configuration. Traversals are row-major with fixed stack order; there
//    is no clock, random source, locale, I/O or OCR.
//
// Evidence sources
// ----------------
// 1. Photometric evidence. The paper colour is the median of the outer border
//    bands. The form background is the median of a coherent interior chromatic
//    cluster when it covers at least `formBackgroundMinShare` of the interior
//    and `formClusterCoherenceMin` of its samples agree. On such a coloured
//    form, a fillable pixel is light (`luminance >= max(absoluteLightLuminanceMin,
//    background + luminanceContrastMin)`), neutral within the measured
//    background saturation tolerance, and measurably different from the
//    background colour. This is what detects white fields on ocher, navy or any
//    other coloured form background.
// 2. Structural evidence. A page whose paper and field areas share the same
//    colour (a monochrome form) carries no photometric contrast. There the mask
//    is built from printed structure: an enclosed light area is a hole of the
//    dark-ink map, a standalone horizontal ink rule contributes the blank band
//    directly above it (the classic underlined field), and a text run followed
//    by a wide blank band that ends at further printed ink contributes that
//    band (a label + whitespace field with no rule or frame). A long rule that
//    is part of a connected frame or grid is not treated as an underline; an
//    enclosed area whose frame is shared with different neighbouring holes is
//    a table cell, and a grid cell is only dropped when its interior carries
//    printed content (an empty fillable cell stays). Small enclosed glyph
//    counters are dropped by a shape test. No line or frame is *required*: a
//    label with whitespace is enough. A page with neither photometric nor
//    label/whitespace/line structural evidence yields an empty mask and an
//    explicit uncertainty flag instead of a guess.
//
// Evidence combination. On a coloured form, photometric evidence is
// authoritative when it exists (it already separates fillable areas from the
// form background; the structural guess would add blank gaps inside printed
// tables). On a paper/grey or ambiguous page the two evidence sources are
// unioned per pixel, so a page carrying both signals keeps both. `provenance`
// stores the per-pixel bits (`1` photometric, `2` structural, `3` both), which
// is what makes `FormFieldCandidateEvidence.mixed` reachable.
//
// Filtering in preprocessing (not detection)
// ------------------------------------------
// To keep the mask a truthful "potential input area" map, the builder drops
// evidence that cannot plausibly be fillable:
//  * photometric components that touch the raster border (open page margins),
//  * photometric components whose immediate ring neither matches the measured
//    form background nor encloses a proven framed field (a thin frame around a
//    light interior is kept; a table cell is dropped only by the grid rule),
//  * enclosed components smaller than `minEnclosedHoleAreaPt2` (raster
//    noise), unless the hole is the blank interior of one closed, thin drawn
//    frame: then the nominal drawn area (interior plus the measured stroke on
//    each side) is the gate value, so a 6.5 pt option square survives,
//  * small enclosed holes that are not thin rectangular frames (glyph
//    counters such as o/e/a/0, which otherwise can pass the 4 pt checkbox
//    gate once their scaled size reaches ~24 pt text),
//  * grid cells whose interior carries printed content (printed tables);
//    empty grid cells stay potential input areas,
//  * whitespace bands that are not anchored by a compact text run on the left
//    and by compact printed ink on the right, or that are already covered by
//    hole/underline evidence.
// All shape/size/aspect/ink decisions, duplicate collapse, ordering and ids are
// the detector's job, so the same mask can be tested independently.
//
// One-pixel opening removes isolated raster noise. It uses a square structuring
// element and an empty outside, so a 4 pt checkbox (about 11 px per side at
// 200 DPI) survives while a one-pixel bridge does not.
//
// Uncertainty. [FormFieldMaskAssessment.reason] is `insufficientEvidence` for
// an empty mask (whatever the background), `ambiguousBackground` for a non-empty
// mask on a page whose interior is not one coherent form background, and
// otherwise `fieldAreasFound`. The detector surfaces an ambiguous background as
// `pageUncertain`. Weak contrast is visible through
// [FormFieldMaskAssessment.contrast] (0..1); it never silently becomes a field.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'geometry_detector.dart' show DisplayRect;
import 'raster.dart' show PixelRect, maxRasterExtentPx;

/// Where the segmentation background came from.
enum FormFieldBackgroundSource {
  /// The page border supplies the background; the page is paper-coloured.
  paper,

  /// A coherent chromatic interior cluster supplies the form background.
  colouredForm,

  /// The interior has colour support but no single coherent background.
  ambiguous,
}

/// Which evidence produced the field mask.
///
/// [mixed] means the page carried both photometric and structural white pixels
/// (reachable on paper/grey pages, where the two sources are unioned).
enum FormFieldMaskEvidence { none, photometric, structural, mixed }

/// Where a mask component came from. Diagnostic and evidence only.
///
/// [FieldSurface.photometric] marks a kept photometric component;
/// [FieldSurface.hole] an enclosed structural hole, with [gridCell] and
/// [bottomCaption] naming the two grid-cell layouts, [underlineBand] the blank
/// band above a standalone rule, [whitespaceBand] a label-adjacent blank band,
/// and [openFrame] a reconstructed three-sided or dropout frame (only when
/// [FormFieldMaskConfig.openFrameReconstruction] is enabled).
/// [FieldSurface.native] is reserved for direct PDF rectangles, which are not
/// mask components.
enum FieldSurface {
  photometric,
  hole,
  gridCell,
  bottomCaption,
  underlineBand,
  whitespaceBand,
  openFrame,
  native,
  unknown,

  /// Evidence-only surface of a post-OCR reconstructed table-cell writing band.
  ///
  /// Never produced by [FormFieldMaskBuilder]; the recall reconstruction stage
  /// appends it to an evidence-only candidate.
  reconstructedTableCell,

  /// Evidence-only surface of a post-OCR reconstructed multiline writing band.
  reconstructedMultiline,
}

/// One structural mask region, recorded by the builder (compact; not per
/// pixel).
///
/// The rectangle is the half-open raster span the builder wrote (or, for an
/// open-frame reconstruction, the blank interior it filled). Regions are
/// evidence for [FormFieldMask.surfaceAt]; they never replace the pixel
/// buffers.
final class MaskRegion {
  /// Creates a region.
  const MaskRegion(this.rectPx, this.surface);

  /// Half-open raster span of the region.
  final PixelRect rectPx;

  /// Producing surface.
  final FieldSurface surface;

  @override
  String toString() => 'MaskRegion($rectPx, ${surface.name})';
}

/// Content-free outcome token for the assessment.
enum FormFieldMaskReason {
  /// At least one photometric or structural white pixel exists.
  fieldAreasFound,

  /// No photometric and no structural evidence at all.
  insufficientEvidence,

  /// The interior colour is not one coherent form background.
  ambiguousBackground,
}

/// Thresholds and sizes for [FormFieldMaskBuilder].
///
/// Every value is a general segmentation constant, not a fixture-derived
/// number. Distances are page points where they describe layout, pixels only
/// where they describe raster noise.
final class FormFieldMaskConfig {
  /// Creates a configuration.
  const FormFieldMaskConfig({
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
    this.inkLuminanceCeiling = 128,
    this.inkMarginBelowBackground = 20,
    this.ringBandPt = 2,
    this.ringBackgroundTolerance = 60,
    this.ringBackgroundMinFraction = 0.60,
    this.structuralMinLineLengthPt = 8,
    this.maxLineThicknessPt = 2.2,
    this.maxUnderlineLengthFraction = 0.75,
    this.underlineBandHeightPt = 24,
    this.minEnclosedHoleAreaPt2 = 9,
    this.gridNeighbourProbePt = 3,
    this.gridNeighbourMinSides = 2,
    this.gridCellInkMinFraction = 0.005,
    this.smallHoleMaxAreaPt2 = 400,
    this.smallHoleRowSpanMinFraction = 0.75,
    this.whitespaceBandMinWidthPt = 120,
    this.whitespaceBandMaxWidthPt = 360,
    this.whitespaceBandMinHeightPt = 12,
    this.whitespaceRunMaxGapPt = 4,
    this.whitespaceLabelMaxHeightPt = 22,
    this.whitespaceLabelMaxWidthPt = 80,
    this.whitespaceLabelMaxRunWidthPt = 100,
    this.whitespaceLabelGapPt = 2,
    this.whitespaceExistingMaskMaxOverlapFraction = 0.5,
    this.lineGapBridgePx = 2,
    this.bottomCaptionMinBlankHeightPt = 24,
    this.bottomCaptionMinBlankHeightFraction = 0.35,
    this.bottomCaptionMaxCaptionHeightPt = 14,
    this.bottomCaptionMaxCaptionHeightFraction = 0.3,
    this.bottomCaptionMaxBottomGapPt = 8,
    this.bottomCaptionMaxRowGapPt = 1.5,
    this.bottomCaptionMinInkWidthFraction = 0.3,
    this.openFrameReconstruction = false,
    this.openFrameMinSideCoverage = 0.8,
    this.openFrameMaxInteriorInkFraction = 0.01,
    this.openFrameMaxGapStrokeFactor = 3.0,
    this.openFrameMinWidthPt = 6,
    this.openFrameMinHeightPt = 6,
    this.openFrameExistingMaskMaxOverlapFraction = 0.5,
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
       assert(inkLuminanceCeiling >= 0 && inkLuminanceCeiling <= 255),
       assert(inkMarginBelowBackground >= 0),
       assert(ringBandPt > 0),
       assert(ringBackgroundTolerance >= 0),
       assert(ringBackgroundMinFraction > 0 && ringBackgroundMinFraction <= 1),
       assert(structuralMinLineLengthPt > 0),
       assert(maxLineThicknessPt > 0),
       assert(
         maxUnderlineLengthFraction > 0 && maxUnderlineLengthFraction <= 1,
       ),
       assert(underlineBandHeightPt > 0),
       assert(minEnclosedHoleAreaPt2 > 0),
       assert(gridNeighbourProbePt >= 1),
       assert(gridNeighbourMinSides >= 1 && gridNeighbourMinSides <= 4),
       assert(gridCellInkMinFraction >= 0 && gridCellInkMinFraction <= 1),
       assert(smallHoleMaxAreaPt2 > 0),
       assert(
         smallHoleRowSpanMinFraction > 0 && smallHoleRowSpanMinFraction <= 1,
       ),
       assert(whitespaceBandMinWidthPt > 0),
       assert(whitespaceBandMaxWidthPt >= whitespaceBandMinWidthPt),
       assert(whitespaceBandMinHeightPt > 0),
       assert(whitespaceRunMaxGapPt >= 0),
       assert(whitespaceLabelMaxHeightPt > 0),
       assert(whitespaceLabelMaxWidthPt > 0),
       assert(whitespaceLabelMaxRunWidthPt > 0),
       assert(whitespaceLabelGapPt >= 0),
       assert(
         whitespaceExistingMaskMaxOverlapFraction >= 0 &&
             whitespaceExistingMaskMaxOverlapFraction <= 1,
       ),
       assert(lineGapBridgePx >= 0 && lineGapBridgePx <= 8),
       assert(bottomCaptionMinBlankHeightPt > 0),
       assert(
         bottomCaptionMinBlankHeightFraction > 0 &&
             bottomCaptionMinBlankHeightFraction < 1,
       ),
       assert(bottomCaptionMaxCaptionHeightPt > 0),
       assert(
         bottomCaptionMaxCaptionHeightFraction > 0 &&
             bottomCaptionMaxCaptionHeightFraction < 1,
       ),
       assert(bottomCaptionMaxBottomGapPt >= 0),
       assert(bottomCaptionMaxRowGapPt >= 0),
       assert(
         bottomCaptionMinInkWidthFraction > 0 &&
             bottomCaptionMinInkWidthFraction <= 1,
       ),
       assert(openFrameMinSideCoverage > 0 && openFrameMinSideCoverage <= 1),
       assert(
         openFrameMaxInteriorInkFraction >= 0 &&
             openFrameMaxInteriorInkFraction <= 1,
       ),
       assert(openFrameMaxGapStrokeFactor >= 0),
       assert(openFrameMinWidthPt > 0),
       assert(openFrameMinHeightPt > 0),
       assert(
         openFrameExistingMaskMaxOverlapFraction >= 0 &&
             openFrameExistingMaskMaxOverlapFraction <= 1,
       );

  /// Page-edge band inside which an area wholly contained is print margin.
  final double printMarginPt;

  /// Fraction of the shorter page side sampled as paper background per edge.
  final double backgroundBandFraction;

  /// Saturation above which an interior pixel supports the coloured cluster.
  final double formChromaMin;

  /// Share of interior samples that must be chromatic for a coloured form.
  final double formBackgroundMinShare;

  /// Largest RGB distance from the chromatic median still in the cluster.
  final double formClusterCoherenceDistance;

  /// Share of chromatic samples that must agree with the median.
  final double formClusterCoherenceMin;

  /// Extra luminance above the measured background required for a fill pixel.
  final double luminanceContrastMin;

  /// Absolute luminance floor for "light".
  final double absoluteLightLuminanceMin;

  /// Largest saturation of a fill pixel.
  final double neutralSaturationCap;

  /// Smallest saturation tolerance kept even for a grey background.
  final double minNeutralSaturationTolerance;

  /// Margin below the measured background saturation accepted as fill.
  final double saturationMargin;

  /// Smallest RGB distance from the background colour for a fill pixel.
  final double backgroundDistanceMin;

  /// Opening radius in pixels.
  final int morphologyRadiusPx;

  /// Absolute luminance ceiling for printed/filled ink.
  final double inkLuminanceCeiling;

  /// Ink ceiling is lowered to at least this far below the background.
  final double inkMarginBelowBackground;

  /// Width of the ring sampled just outside a photometric component.
  final double ringBandPt;

  /// Largest RGB distance from the form background counted as ring match.
  final double ringBackgroundTolerance;

  /// Share of the ring that must match the form background.
  final double ringBackgroundMinFraction;

  /// Minimum length of a structural ink line (checkbox side, frame, rule).
  final double structuralMinLineLengthPt;

  /// Largest accepted thickness of a structural line in points.
  final double maxLineThicknessPt;

  /// Longest standalone rule treated as an underline, as a page-width share.
  final double maxUnderlineLengthFraction;

  /// Height of the blank band above an underline that becomes mask.
  final double underlineBandHeightPt;

  /// Smallest enclosed hole kept as potential input area, in square points.
  final double minEnclosedHoleAreaPt2;

  /// How far outside a hole to probe for a shared frame, in points.
  final double gridNeighbourProbePt;

  /// Number of hole sides that must show a neighbouring hole to drop a grid.
  final int gridNeighbourMinSides;

  /// Minimum interior ink share for a grid cell to count as a printed cell.
  ///
  /// A grid cell below this share is an empty, fillable cell and stays in the
  /// mask; a cell with printed content is a table cell and is dropped.
  final double gridCellInkMinFraction;

  /// Largest hole area (square points) subjected to the rectangularity test.
  ///
  /// Small enclosed areas are where glyph counters live; larger holes are
  /// fields, table cells or boxes and are not tested this way.
  final double smallHoleMaxAreaPt2;

  /// Share of rows/columns that must span the hole bounding box for a small
  /// hole to count as a rectangular (frame-like) area instead of a glyph
  /// counter.
  final double smallHoleRowSpanMinFraction;

  /// Smallest label-adjacent whitespace band kept as a field, in points.
  final double whitespaceBandMinWidthPt;

  /// Largest label-adjacent whitespace band accepted, in points.
  final double whitespaceBandMaxWidthPt;

  /// Smallest height of a label-adjacent whitespace band, in points.
  final double whitespaceBandMinHeightPt;

  /// Largest horizontal gap inside one compact text run, in points.
  final double whitespaceRunMaxGapPt;

  /// Largest height of an ink component that anchors a text run, in points.
  final double whitespaceLabelMaxHeightPt;

  /// Largest width of an ink component that anchors a text run, in points.
  final double whitespaceLabelMaxWidthPt;

  /// Largest width of a text run that can anchor a whitespace band, in
  /// points. A label is short; a sentence or a header row is not.
  final double whitespaceLabelMaxRunWidthPt;

  /// Gap between a text run and its whitespace band, in points.
  final double whitespaceLabelGapPt;

  /// Largest share of a whitespace band already covered by hole/underline
  /// evidence before the band is suppressed as a duplicate.
  final double whitespaceExistingMaskMaxOverlapFraction;

  /// Maximum collinear gap bridged inside one scan row/column, in pixels.
  final int lineGapBridgePx;

  /// Smallest blank band above a printed bottom caption, in points.
  ///
  /// A grid cell whose only printed content is one caption line at its bottom
  /// edge is a fillable cell with an inline label (the signature-cell layout).
  /// The blank band above the caption is the fillable area; it must be tall
  /// enough to be a field, not a sliver between two rules.
  final double bottomCaptionMinBlankHeightPt;

  /// Smallest blank band above a bottom caption as a share of the cell height.
  ///
  /// A caption in the middle of a printed table cell leaves only a small band
  /// above it; requiring the blank band to dominate the cell keeps such
  /// cells printed content instead of turning every table row into a field.
  final double bottomCaptionMinBlankHeightFraction;

  /// Largest height of the one printed caption line at the bottom, in points.
  final double bottomCaptionMaxCaptionHeightPt;

  /// Largest caption height as a share of the cell height.
  final double bottomCaptionMaxCaptionHeightFraction;

  /// Largest gap between the caption line and the cell's bottom rule, in
  /// points. A caption set below the cell (or a second line further down) is
  /// not the cell's inline label.
  final double bottomCaptionMaxBottomGapPt;

  /// Largest empty raster-row run inside the caption line, in points.
  ///
  /// One text line has ink on essentially every raster row; a two-line caption
  /// leaves a blank row run between the lines and is rejected.
  final double bottomCaptionMaxRowGapPt;

  /// Smallest horizontal ink span of the caption as a share of the cell width.
  ///
  /// A single stray mark does not caption a fillable cell.
  final double bottomCaptionMinInkWidthFraction;

  /// Whether three-sided and dropout frames become structural mask evidence.
  ///
  /// Off by default. The reconstruction is a new class of proposal, so it is
  /// enabled only after the FEX-DE-02 §8.3 precision gate on the FEX-DE-06
  /// validation split; until then the code and its tests ship disabled.
  /// Search-window rule: `fex-de.hypothesis.stroke-width`,
  /// `fex-de.hypothesis.group-size-variation`; never a reject gate on baseline
  /// candidates (the detector's own filters still decide).
  final bool openFrameReconstruction;

  /// Share of a side that must be backed by ink for the side to count as
  /// present.
  ///
  /// Engineering hypothesis (search window), not a validated norm.
  final double openFrameMinSideCoverage;

  /// Strict upper bound on interior ink before a frame is reconstructed.
  ///
  /// The reconstructed rectangle is painted white in the OCR text mask, so a
  /// frame holding a printed placeholder must not be reconstructed; 1 % keeps
  /// the text-mask/CER safety margin. Engineering hypothesis.
  final double openFrameMaxInteriorInkFraction;

  /// Largest accepted gap on a broken side, as a multiple of the measured
  /// document stroke median.
  ///
  /// Search-window rule `fex-de.hypothesis.stroke-width`; the stroke median is
  /// measured from the document, never a fixed millimetre value.
  final double openFrameMaxGapStrokeFactor;

  /// Smallest reconstructed interior width in points.
  final double openFrameMinWidthPt;

  /// Smallest reconstructed interior height in points.
  final double openFrameMinHeightPt;

  /// Largest share of an interior already covered by the final mask union
  /// (structural plus photometric) before the reconstruction is rejected.
  ///
  /// The share gate is followed by a 4-connectivity gate: any orthogonal
  /// contact between a pixel the fill would write and an existing union pixel
  /// merges components and is rejected even when the share is below this
  /// bound.
  final double openFrameExistingMaskMaxOverlapFraction;

  /// The production configuration.
  static const FormFieldMaskConfig production = FormFieldMaskConfig();
}

/// Page-level evidence measured while building one mask.
///
/// This is content-free: counts, colours, ratios and content tokens; no text.
final class FormFieldMaskAssessment {
  const FormFieldMaskAssessment({
    required this.backgroundSource,
    required this.reason,
    required this.evidence,
    required this.backgroundRed,
    required this.backgroundGreen,
    required this.backgroundBlue,
    required this.paperRed,
    required this.paperGreen,
    required this.paperBlue,
    required this.formBackgroundShare,
    required this.formClusterCoherence,
    required this.contrast,
    required this.photometricPixelCount,
    required this.structuralPixelCount,
    required this.inkPixelCount,
    required this.enclosedHoleCount,
    required this.underlineCount,
    required this.whitespaceBandCount,
    required this.pagePixelCount,
  });

  /// Background provenance.
  final FormFieldBackgroundSource backgroundSource;

  /// Content-free outcome token.
  final FormFieldMaskReason reason;

  /// Which evidence produced white pixels.
  final FormFieldMaskEvidence evidence;

  /// Measured form background colour, 0..255 per channel.
  final int backgroundRed;
  final int backgroundGreen;
  final int backgroundBlue;

  /// Measured paper colour, 0..255 per channel.
  final int paperRed;
  final int paperGreen;
  final int paperBlue;

  /// Share of interior samples supporting the chromatic cluster, 0..1.
  final double formBackgroundShare;

  /// Share of chromatic samples near the chromatic median, 0..1.
  final double formClusterCoherence;

  /// Measured evidence strength, 0..1 (see the library comment).
  final double contrast;

  /// White pixels contributed by photometric evidence.
  final int photometricPixelCount;

  /// White pixels contributed by structural evidence.
  final int structuralPixelCount;

  /// Dark-ink pixels measured on the original render.
  final int inkPixelCount;

  /// Enclosed holes kept as potential input areas.
  final int enclosedHoleCount;

  /// Standalone underline bands kept as potential input areas.
  final int underlineCount;

  /// Label-adjacent whitespace bands kept as potential input areas.
  final int whitespaceBandCount;

  /// Total raster pixel count.
  final int pagePixelCount;

  /// Whether the mask carries no evidence at all.
  bool get isInsufficientEvidence =>
      reason == FormFieldMaskReason.insufficientEvidence;

  /// Whether the page is paper-coloured (monochrome or grey form).
  bool get hasColouredFormBackground =>
      backgroundSource == FormFieldBackgroundSource.colouredForm;

  /// A report-ready summary.
  Map<String, Object?> toJson() => <String, Object?>{
    'backgroundSource': backgroundSource.name,
    'reason': reason.name,
    'evidence': evidence.name,
    'background': <String, int>{
      'red': backgroundRed,
      'green': backgroundGreen,
      'blue': backgroundBlue,
    },
    'paper': <String, int>{
      'red': paperRed,
      'green': paperGreen,
      'blue': paperBlue,
    },
    'formBackgroundShare': formBackgroundShare,
    'formClusterCoherence': formClusterCoherence,
    'contrast': contrast,
    'photometricPixelCount': photometricPixelCount,
    'structuralPixelCount': structuralPixelCount,
    'inkPixelCount': inkPixelCount,
    'enclosedHoleCount': enclosedHoleCount,
    'underlineCount': underlineCount,
    'whitespaceBandCount': whitespaceBandCount,
    'pagePixelCount': pagePixelCount,
  };
}

/// The frozen binary field mask of one page.
///
/// [pixels] is the contract: one byte per pixel, `1` = potential input area,
/// `0` = rest. [provenance] carries the producing evidence per pixel and
/// [inkPixels] the ancillary dark-ink map from the same render. All three
/// buffers are immutable views of builder-private copies.
final class FormFieldMask {
  FormFieldMask._({
    required this.pageIndex,
    required this.widthPx,
    required this.heightPx,
    required this.pageWidthPt,
    required this.pageHeightPt,
    required Uint8List pixels,
    required Uint8List provenance,
    required Uint8List inkPixels,
    required this.assessment,
    required List<MaskRegion> regions,
  }) : _pixels = Uint8List.fromList(pixels),
       _provenance = Uint8List.fromList(provenance),
       _inkPixels = Uint8List.fromList(inkPixels),
       regions = List<MaskRegion>.unmodifiable(regions);

  /// Zero-based page index.
  final int pageIndex;

  /// Raster width in pixels.
  final int widthPx;

  /// Raster height in pixels.
  final int heightPx;

  /// Page width in display points.
  final double pageWidthPt;

  /// Page height in display points.
  final double pageHeightPt;

  final Uint8List _pixels;
  final Uint8List _provenance;
  final Uint8List _inkPixels;

  /// Row-major field mask; each byte is `0` or `1`.
  late final Uint8List pixels = _pixels.asUnmodifiableView();

  /// Row-major evidence provenance; each byte is `0`, `1`, `2` or `3`.
  late final Uint8List provenance = _provenance.asUnmodifiableView();

  /// Row-major dark-ink map; each byte is `0` or `1`.
  late final Uint8List inkPixels = _inkPixels.asUnmodifiableView();

  /// Compact surface provenance: one rectangle per written mask area.
  ///
  /// Tens to hundreds of rects, never a per-pixel buffer. Order is builder
  /// order (photometric, hole, grid, underline, whitespace, open frame).
  final List<MaskRegion> regions;

  /// The [FieldSurface] of the region with the largest overlap with
  /// [component], or [FieldSurface.unknown] when nothing overlaps.
  ///
  /// Ties go to the smaller region, then to the earlier region in [regions].
  FieldSurface surfaceAt(PixelRect component) {
    MaskRegion? best;
    int bestOverlap = 0;
    for (final MaskRegion region in regions) {
      final PixelRect rect = region.rectPx;
      final int left = math.max(component.left, rect.left);
      final int top = math.max(component.top, rect.top);
      final int right = math.min(component.right, rect.right);
      final int bottom = math.min(component.bottom, rect.bottom);
      final int overlap = (right > left && bottom > top)
          ? (right - left) * (bottom - top)
          : 0;
      if (overlap <= 0) {
        continue;
      }
      if (overlap > bestOverlap ||
          (overlap == bestOverlap &&
              best != null &&
              rect.area < best.rectPx.area)) {
        best = region;
        bestOverlap = overlap;
      }
    }
    return best?.surface ?? FieldSurface.unknown;
  }

  /// Page-level evidence.
  final FormFieldMaskAssessment assessment;

  /// Number of white (potential input area) pixels.
  int get fieldPixelCount {
    int count = 0;
    for (int i = 0; i < _pixels.length; i++) {
      if (_pixels[i] != 0) {
        count++;
      }
    }
    return count;
  }

  /// Whether `(x, y)` is inside the raster and marked as a field pixel.
  bool isFieldPixel(int x, int y) {
    if (x < 0 || y < 0 || x >= widthPx || y >= heightPx) {
      return false;
    }
    return _pixels[y * widthPx + x] != 0;
  }

  /// A stable, content-free fingerprint of the mask bytes and geometry.
  ///
  /// FNV-1a over the field mask, the provenance, the ink map, the raster and
  /// display-page geometry and the page index. Equal inputs produce equal
  /// fingerprints; this is an identity aid for tests and reports, not a
  /// security primitive.
  int get fingerprint {
    int hash = 0x811c9dc5;
    void mix(int value) {
      hash ^= value & 0xff;
      hash = (hash * 0x01000193) & 0xffffffff;
    }

    for (final int byte in _pixels) {
      mix(byte);
    }
    for (final int byte in _provenance) {
      mix(byte);
    }
    for (final int byte in _inkPixels) {
      mix(byte);
    }
    final ByteData geometry = ByteData(16)
      ..setFloat64(0, pageWidthPt)
      ..setFloat64(8, pageHeightPt);
    for (int i = 0; i < geometry.lengthInBytes; i++) {
      mix(geometry.getUint8(i));
    }
    for (final int byte in <int>[
      pageIndex & 0xff,
      (pageIndex >> 8) & 0xff,
      widthPx & 0xff,
      (widthPx >> 8) & 0xff,
      (widthPx >> 16) & 0xff,
      (widthPx >> 24) & 0xff,
      heightPx & 0xff,
      (heightPx >> 8) & 0xff,
      (heightPx >> 16) & 0xff,
      (heightPx >> 24) & 0xff,
    ]) {
      mix(byte);
    }
    return hash;
  }

  /// A report-ready summary (no pixel payload).
  Map<String, Object?> toJson() => <String, Object?>{
    'pageIndex': pageIndex,
    'raster': <String, int>{'width': widthPx, 'height': heightPx},
    'pageSizePt': <String, double>{
      'width': pageWidthPt,
      'height': pageHeightPt,
    },
    'assessment': assessment.toJson(),
    'fingerprint': fingerprint,
  };
}

/// Builds a [FormFieldMask] from one RGBA page render.
final class FormFieldMaskBuilder {
  const FormFieldMaskBuilder._();

  /// Segments one upright RGBA page into a binary field mask.
  ///
  /// Throws a content-free [ArgumentError] for invalid dimensions, a buffer
  /// length different from `4 * widthPx * heightPx`, a non-opaque alpha byte,
  /// a negative page index, or non-finite / non-positive page metrics.
  static FormFieldMask build({
    required Uint8List rgba,
    required int widthPx,
    required int heightPx,
    required double pageWidthPt,
    required double pageHeightPt,
    required int pageIndex,
    FormFieldMaskConfig config = FormFieldMaskConfig.production,
  }) {
    _validatePageRaster(
      widthPx: widthPx,
      heightPx: heightPx,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      pageIndex: pageIndex,
    );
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
    final int inkCeiling = _inkLuminanceCeiling(
      stats.backgroundLuminance,
      config,
    );

    final Uint8List ink = Uint8List(pixelCount);
    int inkCount = 0;
    for (int i = 0; i < pixelCount; i++) {
      if (stats.luminance[i] < inkCeiling) {
        ink[i] = 1;
        inkCount++;
      }
    }

    // Photometric evidence.
    final Uint8List photometricRaw = Uint8List(pixelCount);
    int lightMin = math
        .max(
          stats.backgroundLuminance + config.luminanceContrastMin,
          config.absoluteLightLuminanceMin,
        )
        .round();
    if (lightMin > 255) {
      lightMin = 255;
    }
    int neutralLimit =
        stats.backgroundSaturation.round() - config.saturationMargin.round();
    if (neutralLimit < config.minNeutralSaturationTolerance.round()) {
      neutralLimit = config.minNeutralSaturationTolerance.round();
    }
    if (neutralLimit > config.neutralSaturationCap.round()) {
      neutralLimit = config.neutralSaturationCap.round();
    }
    final int minDistanceSquared =
        (config.backgroundDistanceMin * config.backgroundDistanceMin).round();
    for (int i = 0; i < pixelCount; i++) {
      final int offset = i * 4;
      final int red = rgba[offset];
      final int green = rgba[offset + 1];
      final int blue = rgba[offset + 2];
      final int maxChannel = math.max(red, math.max(green, blue));
      final int minChannel = math.min(red, math.min(green, blue));
      if (maxChannel - minChannel > neutralLimit) {
        continue;
      }
      if (stats.luminance[i] < lightMin) {
        continue;
      }
      final int dr = red - stats.backgroundRed;
      final int dg = green - stats.backgroundGreen;
      final int db = blue - stats.backgroundBlue;
      if (dr * dr + dg * dg + db * db < minDistanceSquared) {
        continue;
      }
      photometricRaw[i] = 1;
    }
    final Uint8List photometric = _open(
      photometricRaw,
      widthPx,
      heightPx,
      config.morphologyRadiusPx,
    );
    final List<MaskRegion> photometricRegions = <MaskRegion>[];
    final Uint8List photometricKept = _retainPhotometric(
      photometric,
      rgba: rgba,
      ink: ink,
      width: widthPx,
      height: heightPx,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      stats: stats,
      config: config,
      regions: photometricRegions,
    );

    // Structural evidence.
    final _StructuralResult structural = _buildStructural(
      ink: ink,
      luminance: stats.luminance,
      inkCeiling: inkCeiling,
      unionEvidence: photometricKept,
      width: widthPx,
      height: heightPx,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      config: config,
    );

    int photometricCount = 0;
    for (int i = 0; i < pixelCount; i++) {
      if (photometricKept[i] != 0) {
        photometricCount++;
      }
    }
    // On a coloured form with photometric evidence, photometry is
    // authoritative: it already separates fillable areas from the form
    // background, and adding the structural guess would only add blank gaps
    // inside printed tables. Everywhere else (paper, grey, ambiguous) the two
    // evidence sources are unioned per pixel, so a page carrying both signals
    // keeps both and `provenance` can be `3` (mixed). This is one mask and one
    // detector, never a second field generator.
    final bool colouredForm =
        stats.backgroundSource == FormFieldBackgroundSource.colouredForm;
    final bool useStructural = !colouredForm || photometricCount == 0;
    final Uint8List combined = Uint8List(pixelCount);
    final Uint8List provenance = Uint8List(pixelCount);
    int structuralCount = 0;
    for (int i = 0; i < pixelCount; i++) {
      final bool photo = photometricKept[i] != 0;
      final bool structuralPixel = useStructural && structural.pixels[i] != 0;
      if (structuralPixel) {
        structuralCount++;
      }
      int value = 0;
      if (photo) {
        value |= 1;
      }
      if (structuralPixel) {
        value |= 2;
      }
      if (value != 0) {
        combined[i] = 1;
        provenance[i] = value;
      }
    }
    final Uint8List pixels = _open(
      combined,
      widthPx,
      heightPx,
      config.morphologyRadiusPx,
    );

    int fieldCount = 0;
    for (int i = 0; i < pixelCount; i++) {
      if (pixels[i] != 0) {
        fieldCount++;
      }
    }
    final bool hasPhoto = photometricCount > 0;
    final bool hasStruct = structuralCount > 0;
    final FormFieldMaskEvidence evidence;
    if (hasPhoto && hasStruct) {
      evidence = FormFieldMaskEvidence.mixed;
    } else if (hasPhoto) {
      evidence = FormFieldMaskEvidence.photometric;
    } else if (hasStruct) {
      evidence = FormFieldMaskEvidence.structural;
    } else {
      evidence = FormFieldMaskEvidence.none;
    }

    // An empty mask is insufficient evidence whatever the background; an
    // ambiguous interior only names a *non-empty* mask's uncertainty. The
    // assessment keeps the background source in both cases, and the detector
    // propagates an ambiguous background to `pageUncertain`.
    final FormFieldMaskReason reason;
    if (fieldCount == 0) {
      reason = FormFieldMaskReason.insufficientEvidence;
    } else if (stats.backgroundSource == FormFieldBackgroundSource.ambiguous) {
      reason = FormFieldMaskReason.ambiguousBackground;
    } else {
      reason = FormFieldMaskReason.fieldAreasFound;
    }

    final double contrast = _contrastTerm(
      stats: stats,
      photometricCount: photometricCount,
      structuralCount: structuralCount,
    );

    return FormFieldMask._(
      pageIndex: pageIndex,
      widthPx: widthPx,
      heightPx: heightPx,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      pixels: pixels,
      provenance: provenance,
      inkPixels: ink,
      regions: <MaskRegion>[
        ...photometricRegions,
        if (useStructural) ...structural.regions,
      ],
      assessment: FormFieldMaskAssessment(
        backgroundSource: stats.backgroundSource,
        reason: reason,
        evidence: evidence,
        backgroundRed: stats.backgroundRed,
        backgroundGreen: stats.backgroundGreen,
        backgroundBlue: stats.backgroundBlue,
        paperRed: stats.paperRed,
        paperGreen: stats.paperGreen,
        paperBlue: stats.paperBlue,
        formBackgroundShare: stats.formBackgroundShare,
        formClusterCoherence: stats.formClusterCoherence,
        contrast: contrast,
        photometricPixelCount: photometricCount,
        structuralPixelCount: structuralCount,
        inkPixelCount: inkCount,
        enclosedHoleCount: structural.holeCount,
        underlineCount: structural.underlineCount,
        whitespaceBandCount: structural.whitespaceCount,
        pagePixelCount: pixelCount,
      ),
    );
  }

  /// Maps a display-space rectangle to the half-open pixel span it touches.
  ///
  /// Mirrors the documented mapping of the raster stage: pixel `i` covers
  /// `[i / scale, (i + 1) / scale)`. Edges are floored at the left/top and
  /// ceiled at the right/bottom, then clamped to the raster. Throws a
  /// content-free [ArgumentError] for invalid dimensions or a rectangle outside
  /// the page (one raster pixel of tolerance per axis).
  static PixelRect pixelRectForDisplayRect({
    required DisplayRect rect,
    required int widthPx,
    required int heightPx,
    required double pageWidthPt,
    required double pageHeightPt,
  }) {
    _validatePageRaster(
      widthPx: widthPx,
      heightPx: heightPx,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      pageIndex: 0,
    );
    final double toleranceX = pageWidthPt / widthPx;
    final double toleranceY = pageHeightPt / heightPx;
    if (rect.x < -toleranceX ||
        rect.y < -toleranceY ||
        rect.x + rect.width > pageWidthPt + toleranceX ||
        rect.y + rect.height > pageHeightPt + toleranceY) {
      throw ArgumentError('field rect must lie inside the page');
    }
    final double scaleX = widthPx / pageWidthPt;
    final double scaleY = heightPx / pageHeightPt;
    // The 1e-9 tolerance matches the raster-stage convention: an edge that is
    // mathematically a pixel boundary survives the divide/multiply round-trip
    // as the same pixel index instead of drifting by one.
    final int left = ((rect.x * scaleX) + 1e-9).floor().clamp(0, widthPx - 1);
    final int right = (((rect.x + rect.width) * scaleX) - 1e-9).ceil().clamp(
      left + 1,
      widthPx,
    );
    final int top = ((rect.y * scaleY) + 1e-9).floor().clamp(0, heightPx - 1);
    final int bottom = (((rect.y + rect.height) * scaleY) - 1e-9).ceil().clamp(
      top + 1,
      heightPx,
    );
    return PixelRect.fromLTRB(left, top, right, bottom);
  }

  /// Maps one half-open pixel span back to display-space points.
  ///
  /// Pixel edges map to `edge * pageWidthPt / widthPx` (and likewise on y).
  static DisplayRect displayRectForPixelRect({
    required PixelRect rect,
    required int widthPx,
    required int heightPx,
    required double pageWidthPt,
    required double pageHeightPt,
  }) {
    _validatePageRaster(
      widthPx: widthPx,
      heightPx: heightPx,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      pageIndex: 0,
    );
    if (rect.right > widthPx || rect.bottom > heightPx) {
      throw ArgumentError('pixel rect must lie inside the raster');
    }
    return DisplayRect(
      x: rect.left * pageWidthPt / widthPx,
      y: rect.top * pageHeightPt / heightPx,
      width: rect.width * pageWidthPt / widthPx,
      height: rect.height * pageHeightPt / heightPx,
    );
  }

  /// Builds the structural evidence for one page.
  ///
  /// [unionEvidence] is the photometric mask that the detector receives in
  /// the final union. The open-frame guard evaluates structural writes and
  /// this evidence together, so a reconstructed fill can never bridge two
  /// components that only meet in the final mask.
  static _StructuralResult _buildStructural({
    required Uint8List ink,
    required Uint8List luminance,
    required int inkCeiling,
    required Uint8List unionEvidence,
    required int width,
    required int height,
    required double pageWidthPt,
    required double pageHeightPt,
    required FormFieldMaskConfig config,
  }) {
    final int pixelCount = width * height;
    final Uint8List output = Uint8List(pixelCount);
    final List<MaskRegion> regions = <MaskRegion>[];
    final double pixelsPerPtX = width / pageWidthPt;
    final double pixelsPerPtY = height / pageHeightPt;
    final double minPixelsPerPt = math.min(pixelsPerPtX, pixelsPerPtY);
    final int minLineLengthPx = math.max(
      2,
      (config.structuralMinLineLengthPt * minPixelsPerPt).round(),
    );
    final int maxLineThicknessPx = math.max(
      1,
      (config.maxLineThicknessPt * minPixelsPerPt).round(),
    );
    final int bandHeightPx = math.max(
      1,
      (config.underlineBandHeightPt * minPixelsPerPt).round(),
    );
    final int maxUnderlinePx = math.max(
      minLineLengthPx,
      (config.maxUnderlineLengthFraction * pageWidthPt * pixelsPerPtX).round(),
    );
    final int minHoleAreaPx = math.max(
      1,
      (config.minEnclosedHoleAreaPt2 * pixelsPerPtX * pixelsPerPtY).ceil(),
    );

    // Ink connected components, needed to tell a standalone rule from a frame.
    final _LabeledMask inkComponents = _connectedComponents(ink, width, height);

    // Enclosed holes: blank regions that are not reachable from the border.
    final _LabeledMask holes = _enclosedHoles(ink, width, height);
    final int probePx = math.max(
      1,
      (config.gridNeighbourProbePt * minPixelsPerPt).round(),
    );
    final int frameProbePx = probePx + 2 * maxLineThicknessPx;
    final Set<int> gridHoles = _gridHoleIds(
      holes,
      width: width,
      height: height,
      probePx: probePx,
      lineThicknessPx: maxLineThicknessPx,
      minSides: config.gridNeighbourMinSides,
    );
    int holeCount = 0;
    for (int label = 0; label < holes.components.length; label++) {
      final _Component component = holes.components[label];
      if (component.pixelCount < minHoleAreaPx &&
          !_smallHoleNominalAreaReachesGate(
            component: component,
            ink: ink,
            inkComponents: inkComponents,
            width: width,
            height: height,
            probePx: frameProbePx,
            maxStrokePx: maxLineThicknessPx,
            pixelsPerPtX: pixelsPerPtX,
            pixelsPerPtY: pixelsPerPtY,
            minAreaPt2: config.minEnclosedHoleAreaPt2,
          )) {
        continue;
      }
      // A grid cell with printed content is a table cell. An empty grid cell
      // is a fillable table cell and stays: `gridCellInkMinFraction` is the
      // measured content gate, not a neighbourhood-only verdict. The one
      // printed layout that is still a fillable cell is a single inline
      // caption at the cell's bottom edge: the blank band above it is the
      // writing area (the signature-cell layout). The caption line itself
      // stays ink, so it can label the field from below through the normal
      // OCR/typing path.
      if (gridHoles.contains(label)) {
        final double cellInkFraction = _inkFractionInBox(
          minX: component.minX,
          minY: component.minY,
          maxX: component.maxX,
          maxY: component.maxY,
          ink: ink,
          width: width,
        );
        if (cellInkFraction >= config.gridCellInkMinFraction) {
          final _CaptionBand? captionBand = _captionBand(
            component: component,
            ink: ink,
            width: width,
            pixelsPerPtY: pixelsPerPtY,
            config: config,
          );
          if (captionBand == null) {
            continue;
          }
          holeCount++;
          for (int y = captionBand.top; y <= captionBand.bottom; y++) {
            final int row = y * width;
            for (int x = component.minX; x <= component.maxX; x++) {
              if (holes.labels[row + x] == label) {
                output[row + x] = 1;
              }
            }
          }
          regions.add(
            MaskRegion(
              PixelRect.fromLTRB(
                component.minX,
                component.minY,
                component.maxX + 1,
                component.maxY + 1,
              ),
              FieldSurface.bottomCaption,
            ),
          );
          continue;
        }
      }
      // Small enclosed areas are glyph counters unless they are rectangular
      // enough to be a frame. This is the text-size-independent guard against
      // a 24-32 pt counter passing the detector's 4 pt checkbox gate.
      final double areaPt2 =
          component.pixelCount / (pixelsPerPtX * pixelsPerPtY);
      if (areaPt2 <= config.smallHoleMaxAreaPt2 &&
          !_spansBoundingBox(
            component: component,
            holes: holes,
            label: label,
            width: width,
            minFraction: config.smallHoleRowSpanMinFraction,
          )) {
        continue;
      }
      holeCount++;
      for (int y = component.minY; y <= component.maxY; y++) {
        final int row = y * width;
        for (int x = component.minX; x <= component.maxX; x++) {
          if (holes.labels[row + x] == label) {
            output[row + x] = 1;
          }
        }
      }
      regions.add(
        MaskRegion(
          PixelRect.fromLTRB(
            component.minX,
            component.minY,
            component.maxX + 1,
            component.maxY + 1,
          ),
          gridHoles.contains(label) ? FieldSurface.gridCell : FieldSurface.hole,
        ),
      );
    }

    // Standalone horizontal rules contribute the blank band above them.
    final Uint8List horizontal = _lineRuns(
      ink,
      width,
      height,
      horizontal: true,
      minLengthPx: minLineLengthPx,
      gapBridgePx: config.lineGapBridgePx,
    );
    final _LabeledMask rules = _connectedComponents(horizontal, width, height);
    int underlineCount = 0;
    for (final _Component rule in rules.components) {
      final int spanPx = rule.widthPx;
      if (spanPx < minLineLengthPx || spanPx > maxUnderlinePx) {
        continue;
      }
      if (rule.heightPx > maxLineThicknessPx + 1) {
        continue;
      }
      int centerX = (rule.minX + rule.maxX) ~/ 2;
      int centerY = (rule.minY + rule.maxY) ~/ 2;
      int inkLabel = inkComponents.labels[centerY * width + centerX];
      if (inkLabel < 0) {
        // `_lineRuns` bridges a small dropout gap, so the exact centre of a
        // bridged rule can be blank. Probe the nearest inked pixel of the run
        // instead of dropping the whole underline.
        final int referenceX = centerX;
        final int referenceY = centerY;
        int bestDistance = 1 << 30;
        for (int y = rule.minY; y <= rule.maxY; y++) {
          for (int x = rule.minX; x <= rule.maxX; x++) {
            if (ink[y * width + x] == 0) {
              continue;
            }
            final int dx = x - referenceX;
            final int dy = y - referenceY;
            final int distance = dx * dx + dy * dy;
            if (distance < bestDistance) {
              bestDistance = distance;
              centerX = x;
              centerY = y;
              inkLabel = inkComponents.labels[y * width + x];
            }
          }
        }
      }
      if (inkLabel < 0) {
        continue;
      }
      final _Component inkComponent = inkComponents.components[inkLabel];
      // A rule connected to a tall structure (frame/grid side) is not a free
      // underline; the enclosing hole path handles boxes and cells instead.
      if (inkComponent.heightPx > maxLineThicknessPx + 2) {
        continue;
      }
      final int bandTop = math.max(0, rule.minY - bandHeightPx);
      for (int y = bandTop; y < rule.minY; y++) {
        final int row = y * width;
        for (int x = rule.minX; x <= rule.maxX; x++) {
          if (ink[row + x] == 0 && luminance[row + x] >= inkCeiling) {
            output[row + x] = 1;
          }
        }
      }
      if (rule.minY > bandTop) {
        regions.add(
          MaskRegion(
            PixelRect.fromLTRB(rule.minX, bandTop, rule.maxX + 1, rule.minY),
            FieldSurface.underlineBand,
          ),
        );
      }
      underlineCount++;
    }

    // Label + whitespace evidence: a compact text run followed by a wide blank
    // band that ends at further compact printed ink. No line or frame is
    // involved. Section headers (no right boundary) and table header gaps (a
    // tall rule as right boundary) are rejected by construction.
    final int whitespaceCount = _addWhitespaceBands(
      output: output,
      regions: regions,
      ink: ink,
      inkComponents: inkComponents,
      luminance: luminance,
      inkCeiling: inkCeiling,
      width: width,
      height: height,
      minPixelsPerPt: minPixelsPerPt,
      config: config,
    );

    // Three-sided and dropout frames are optional structural evidence. The
    // pass runs after every other structural write, so its guard sees the
    // complete structural mask united with the photometric evidence the
    // detector receives. It writes only strict-blank interiors and is
    // disabled by default until the §8.3 precision gate passes.
    if (config.openFrameReconstruction) {
      _openFrameBands(
        ink: ink,
        output: output,
        unionEvidence: unionEvidence,
        regions: regions,
        horizontalRuns: horizontal,
        width: width,
        height: height,
        pixelsPerPtX: pixelsPerPtX,
        pixelsPerPtY: pixelsPerPtY,
        minLineLengthPx: minLineLengthPx,
        config: config,
      );
    }

    for (int i = 0; i < pixelCount; i++) {
      if (ink[i] != 0) {
        output[i] = 0;
      }
    }
    return _StructuralResult(
      pixels: output,
      holeCount: holeCount,
      underlineCount: underlineCount,
      whitespaceCount: whitespaceCount,
      regions: regions,
    );
  }

  /// Adds label-adjacent whitespace bands and returns how many were kept.
  static int _addWhitespaceBands({
    required Uint8List output,
    required List<MaskRegion> regions,
    required Uint8List ink,
    required _LabeledMask inkComponents,
    required Uint8List luminance,
    required int inkCeiling,
    required int width,
    required int height,
    required double minPixelsPerPt,
    required FormFieldMaskConfig config,
  }) {
    final int runGapPx = math.max(
      0,
      (config.whitespaceRunMaxGapPt * minPixelsPerPt).round(),
    );
    final int labelGapPx = math.max(
      1,
      (config.whitespaceLabelGapPt * minPixelsPerPt).round(),
    );
    final int minBandWidthPx = math.max(
      1,
      (config.whitespaceBandMinWidthPt * minPixelsPerPt).round(),
    );
    final int maxBandWidthPx = math.max(
      minBandWidthPx,
      (config.whitespaceBandMaxWidthPt * minPixelsPerPt).round(),
    );
    final int minBandHeightPx = math.max(
      1,
      (config.whitespaceBandMinHeightPt * minPixelsPerPt).round(),
    );
    final int maxLabelHeightPx = math.max(
      1,
      (config.whitespaceLabelMaxHeightPt * minPixelsPerPt).round(),
    );
    final int maxLabelWidthPx = math.max(
      1,
      (config.whitespaceLabelMaxWidthPt * minPixelsPerPt).round(),
    );
    final int maxRunWidthPx = math.max(
      1,
      (config.whitespaceLabelMaxRunWidthPt * minPixelsPerPt).round(),
    );

    // Compact ink components only: glyphs, short words, checkbox frames.
    // Horizontal rules are too flat and vertical rules are too tall.
    final List<_Component> compact = <_Component>[];
    for (final _Component component in inkComponents.components) {
      if (component.heightPx > maxLabelHeightPx ||
          component.widthPx > maxLabelWidthPx) {
        continue;
      }
      compact.add(component);
    }
    compact.sort((_Component a, _Component b) {
      final int byX = a.minX.compareTo(b.minX);
      return byX != 0 ? byX : a.minY.compareTo(b.minY);
    });

    // Union components into horizontal text runs: overlapping rows and a
    // horizontal gap no wider than a word space.
    final List<int> parent = List<int>.generate(compact.length, (int i) => i);
    int find(int value) {
      int root = value;
      while (parent[root] != root) {
        root = parent[root];
      }
      while (parent[value] != root) {
        final int next = parent[value];
        parent[value] = root;
        value = next;
      }
      return root;
    }

    for (int i = 0; i < compact.length; i++) {
      final _Component a = compact[i];
      for (int j = i + 1; j < compact.length; j++) {
        final _Component b = compact[j];
        if (b.minX > a.maxX + runGapPx) {
          break;
        }
        if (b.maxX < a.minX - runGapPx) {
          continue;
        }
        final int overlap =
            (a.maxY < b.maxY ? a.maxY : b.maxY) -
            (a.minY > b.minY ? a.minY : b.minY) +
            1;
        final int shorter = math.min(a.heightPx, b.heightPx);
        if (overlap * 2 < shorter) {
          continue;
        }
        final int gap = b.minX > a.maxX
            ? b.minX - a.maxX - 1
            : (a.minX > b.maxX ? a.minX - b.maxX - 1 : 0);
        if (gap <= runGapPx) {
          final int rootA = find(i);
          final int rootB = find(j);
          if (rootA != rootB) {
            parent[rootB] = rootA;
          }
        }
      }
    }

    // Materialise one run per root.
    final Map<int, _TextRun> runs = <int, _TextRun>{};
    final List<int> runOfCompact = List<int>.filled(compact.length, -1);
    for (int i = 0; i < compact.length; i++) {
      final _Component component = compact[i];
      final int root = find(i);
      runOfCompact[i] = root;
      final _TextRun? existing = runs[root];
      if (existing == null) {
        runs[root] = _TextRun(
          minX: component.minX,
          minY: component.minY,
          maxX: component.maxX,
          maxY: component.maxY,
        );
      } else {
        existing
          ..minX = math.min(existing.minX, component.minX)
          ..minY = math.min(existing.minY, component.minY)
          ..maxX = math.max(existing.maxX, component.maxX)
          ..maxY = math.max(existing.maxY, component.maxY);
      }
    }
    // Map an ink component label back to its compact index, so a right-hand
    // boundary can be resolved to its whole text run.
    final Map<int, int> compactIndexByLabel = <int, int>{
      for (int i = 0; i < compact.length; i++) compact[i].label: i,
    };

    int kept = 0;
    for (final _TextRun run in runs.values) {
      if (run.maxX - run.minX + 1 > maxRunWidthPx) {
        continue;
      }
      final int startX = run.maxX + 1 + labelGapPx;
      if (startX >= width) {
        continue;
      }
      // Right boundary: the first printed ink to the right, searched only in
      // the text-row band. The label's own descent row cannot create one.
      int rightEdge = -1;
      int rightLabel = -1;
      final int searchEnd = math.min(width - 1, startX + maxBandWidthPx);
      for (int x = startX; x <= searchEnd; x++) {
        bool found = false;
        for (int y = run.minY; y <= run.maxY; y++) {
          final int index = y * width + x;
          if (ink[index] != 0) {
            rightLabel = inkComponents.labels[index];
            found = true;
            break;
          }
        }
        if (found) {
          rightEdge = x;
          break;
        }
      }
      if (rightEdge < 0 || rightLabel < 0) {
        continue;
      }
      final int bandWidthPx = rightEdge - startX;
      if (bandWidthPx < minBandWidthPx) {
        continue;
      }
      // The right boundary must be compact printed ink (a unit, a hint or a
      // checkbox), not a frame/grid side.
      final _Component boundary = inkComponents.components[rightLabel];
      if (boundary.heightPx > maxLabelHeightPx ||
          boundary.widthPx > maxLabelWidthPx) {
        continue;
      }
      final int? boundaryCompact = compactIndexByLabel[rightLabel];
      if (boundaryCompact == null) {
        continue;
      }
      final _TextRun boundaryRun = runs[runOfCompact[boundaryCompact]]!;
      if (boundaryRun.maxX - boundaryRun.minX + 1 > maxRunWidthPx) {
        continue;
      }
      final int bandTop = run.minY;
      final int bandBottom = math.min(
        height - 1,
        run.minY +
            (minBandHeightPx > run.maxY - run.minY + 1
                ? minBandHeightPx
                : run.maxY - run.minY + 1) -
            1,
      );
      int blankPixels = 0;
      int alreadyMasked = 0;
      bool blocked = false;
      for (int y = bandTop; y <= bandBottom && !blocked; y++) {
        final int row = y * width;
        for (int x = startX; x < rightEdge; x++) {
          final int index = row + x;
          if (ink[index] != 0 || luminance[index] < inkCeiling) {
            blocked = true;
            break;
          }
          blankPixels++;
          if (output[index] != 0) {
            alreadyMasked++;
          }
        }
      }
      if (blocked || blankPixels == 0) {
        continue;
      }
      if (alreadyMasked / blankPixels >
          config.whitespaceExistingMaskMaxOverlapFraction) {
        continue;
      }
      for (int y = bandTop; y <= bandBottom; y++) {
        final int row = y * width;
        for (int x = startX; x < rightEdge; x++) {
          output[row + x] = 1;
        }
      }
      regions.add(
        MaskRegion(
          PixelRect.fromLTRB(startX, bandTop, rightEdge, bandBottom + 1),
          FieldSurface.whitespaceBand,
        ),
      );
      kept++;
    }
    return kept;
  }

  /// Reconstructs three-sided and one-side-dropout frames as mask evidence.
  ///
  /// A U-shaped input area (two vertical rules and one joining horizontal
  /// rule) and a four-sided frame with one raster dropout are invisible to
  /// [_enclosedHoles] because their interior is reachable from the page
  /// border. This pass enumerates those hypotheses from the same gap-bridged
  /// run masks used for underlines:
  ///
  ///  1. pair two vertical rules whose overlap covers at least
  ///     `openFrameMinSideCoverage` of the shorter side;
  ///  2. attach a horizontal rule at the shared top and/or bottom end;
  ///  3. measure four-side coverage and the largest gap on each side, with the
  ///     gap tolerance scaled by the **measured** document stroke median;
  ///  4. require a strict-blank interior (`openFrameMaxInteriorInkFraction`),
  ///     no more than `openFrameExistingMaskMaxOverlapFraction` existing mask
  ///     pixels, and no 4-connectivity between a filled pixel and an existing
  ///     mask component.
  ///
  /// The overlap and connectivity gates run against the **final mask union**,
  /// not the structural buffer alone: the structural writes that already exist
  /// are united with [unionEvidence], the photometric mask the detector also
  /// receives. A filled interior that would touch (and therefore merge with)
  /// a photometric component is rejected, even though that component was
  /// never written by this pass. Only 4-connectivity is a connection; a
  /// diagonal touch leaves the components separate and is allowed. A
  /// one-pixel orthogonal bridge is still a connection and is rejected.
  ///
  /// Only `ink == 0` interior pixels are written, so the pass cannot enlarge
  /// or move an existing candidate, and a printed placeholder inside a frame
  /// is never painted white for OCR. Candidates are emitted in
  /// `(top, left, width, height)` order with scan order as the tie-break; no
  /// randomness is used. Returns the number of regions written.
  ///
  /// The parameters are engineering hypotheses (search windows), documented
  /// on [FormFieldMaskConfig]; none of them rejects a candidate the detector
  /// would otherwise keep.
  static int _openFrameBands({
    required Uint8List ink,
    required Uint8List output,
    required Uint8List unionEvidence,
    required List<MaskRegion> regions,
    required Uint8List horizontalRuns,
    required int width,
    required int height,
    required double pixelsPerPtX,
    required double pixelsPerPtY,
    required int minLineLengthPx,
    required FormFieldMaskConfig config,
  }) {
    final Uint8List verticalRuns = _lineRuns(
      ink,
      width,
      height,
      horizontal: false,
      minLengthPx: minLineLengthPx,
      gapBridgePx: config.lineGapBridgePx,
    );
    final _LabeledMask baseHorizontalRules = _connectedComponents(
      horizontalRuns,
      width,
      height,
    );
    final _LabeledMask baseVerticalRules = _connectedComponents(
      verticalRuns,
      width,
      height,
    );
    if (baseHorizontalRules.components.isEmpty ||
        baseVerticalRules.components.isEmpty) {
      return 0;
    }

    // Measured document stroke median: horizontal rule thickness in rows,
    // vertical rule thickness in columns. Never a fixed millimetre value.
    final List<double> strokeSamples = <double>[
      for (final _Component rule in baseHorizontalRules.components)
        rule.heightPx / pixelsPerPtY,
      for (final _Component rule in baseVerticalRules.components)
        rule.widthPx / pixelsPerPtX,
    ]..sort();
    if (strokeSamples.isEmpty) {
      return 0;
    }
    final double strokePt = _medianSorted(strokeSamples);
    if (strokePt <= 0) {
      return 0;
    }
    final double gapTolerancePt = config.openFrameMaxGapStrokeFactor * strokePt;
    // Rule hypotheses are labelled on a run mask bridged by the measured
    // stroke tolerance, so one scan dropout does not split a side into two
    // collinear components. Coverage and gaps are still measured on the
    // unbridged base masks above, so the dropout stays visible.
    final int horizontalBridgePx = math.max(
      config.lineGapBridgePx,
      (gapTolerancePt * pixelsPerPtX).ceil(),
    );
    final int verticalBridgePx = math.max(
      config.lineGapBridgePx,
      (gapTolerancePt * pixelsPerPtY).ceil(),
    );
    final _LabeledMask horizontalRules = _connectedComponents(
      _lineRuns(
        ink,
        width,
        height,
        horizontal: true,
        minLengthPx: minLineLengthPx,
        gapBridgePx: horizontalBridgePx,
      ),
      width,
      height,
    );
    final _LabeledMask verticalRules = _connectedComponents(
      _lineRuns(
        ink,
        width,
        height,
        horizontal: false,
        minLengthPx: minLineLengthPx,
        gapBridgePx: verticalBridgePx,
      ),
      width,
      height,
    );
    if (horizontalRules.components.isEmpty ||
        verticalRules.components.isEmpty) {
      return 0;
    }
    final int bridgePx = horizontalBridgePx;
    final List<_Component> verticals = verticalRules.components;
    final List<_OpenFrameHypothesis> found = <_OpenFrameHypothesis>[];
    int scanOrder = 0;
    for (int i = 0; i < verticals.length; i++) {
      for (int j = i + 1; j < verticals.length; j++) {
        final _Component a = verticals[i];
        final _Component b = verticals[j];
        final _Component v1;
        final _Component v2;
        if (a.minX < b.minX) {
          v1 = a;
          v2 = b;
        } else if (b.minX < a.minX) {
          v1 = b;
          v2 = a;
        } else {
          continue;
        }
        final int commonTop = math.max(v1.minY, v2.minY);
        final int commonBottom = math.min(v1.maxY, v2.maxY);
        final int overlap = commonBottom - commonTop + 1;
        if (overlap <= 0) {
          continue;
        }
        if (overlap <
            config.openFrameMinSideCoverage *
                math.min(v1.heightPx, v2.heightPx)) {
          continue;
        }
        final int interiorLeft = v1.maxX + 1;
        final int interiorRight = v2.minX - 1;
        if (interiorRight < interiorLeft) {
          continue;
        }
        final int interiorWidthPx = interiorRight - interiorLeft + 1;
        if (interiorWidthPx / pixelsPerPtX < config.openFrameMinWidthPt) {
          continue;
        }
        // A third vertical between the pair means a table or multi-column
        // structure, not one field.
        bool obstructed = false;
        for (final _Component other in verticals) {
          if (identical(other, v1) || identical(other, v2)) {
            continue;
          }
          if (other.minX > v1.maxX && other.maxX < v2.minX) {
            final int otherTop = other.minY > commonTop
                ? other.minY
                : commonTop;
            final int otherBottom = other.maxY < commonBottom
                ? other.maxY
                : commonBottom;
            final int otherOverlap = otherBottom - otherTop + 1;
            if (otherOverlap > 0 && otherOverlap * 2 >= overlap) {
              obstructed = true;
              break;
            }
          }
        }
        if (obstructed) {
          continue;
        }

        _Component? topRule;
        int topDistance = 1 << 30;
        _Component? bottomRule;
        int bottomDistance = 1 << 30;
        for (final _Component rule in horizontalRules.components) {
          // The rule must bridge the whole interior (both verticals).
          if (rule.minX > interiorLeft || rule.maxX < interiorRight) {
            continue;
          }
          final int toTop = (rule.maxY - commonTop).abs();
          if (toTop <= bridgePx + rule.heightPx && toTop < topDistance) {
            topRule = rule;
            topDistance = toTop;
          }
          final int toBottom = (rule.minY - commonBottom).abs();
          if (toBottom <= bridgePx + rule.heightPx &&
              toBottom < bottomDistance) {
            bottomRule = rule;
            bottomDistance = toBottom;
          }
        }
        if (topRule == null && bottomRule == null) {
          continue;
        }
        final int interiorTop = topRule != null ? topRule.maxY + 1 : commonTop;
        final int interiorBottom = bottomRule != null
            ? bottomRule.minY - 1
            : commonBottom;
        if (interiorBottom < interiorTop) {
          continue;
        }
        final int interiorHeightPx = interiorBottom - interiorTop + 1;
        if (interiorHeightPx / pixelsPerPtY < config.openFrameMinHeightPt) {
          continue;
        }
        final int interiorArea = interiorWidthPx * interiorHeightPx;

        final _SideCoverage topCoverage = topRule == null
            ? _SideCoverage(
                covered: 0,
                total: interiorWidthPx,
                maxGapPt: interiorWidthPx / pixelsPerPtX,
                openSide: true,
              )
            : _sideCoverage(
                horizontalRuns,
                width: width,
                horizontal: true,
                from: interiorLeft,
                to: interiorRight,
                ruleFrom: topRule.minY,
                ruleTo: topRule.maxY,
                pixelsPerPt: pixelsPerPtX,
              );
        final _SideCoverage bottomCoverage = bottomRule == null
            ? _SideCoverage(
                covered: 0,
                total: interiorWidthPx,
                maxGapPt: interiorWidthPx / pixelsPerPtX,
                openSide: true,
              )
            : _sideCoverage(
                horizontalRuns,
                width: width,
                horizontal: true,
                from: interiorLeft,
                to: interiorRight,
                ruleFrom: bottomRule.minY,
                ruleTo: bottomRule.maxY,
                pixelsPerPt: pixelsPerPtX,
              );
        final _SideCoverage leftCoverage = _sideCoverage(
          verticalRuns,
          width: width,
          horizontal: false,
          from: interiorTop,
          to: interiorBottom,
          ruleFrom: v1.minX,
          ruleTo: v1.maxX,
          pixelsPerPt: pixelsPerPtY,
        );
        final _SideCoverage rightCoverage = _sideCoverage(
          verticalRuns,
          width: width,
          horizontal: false,
          from: interiorTop,
          to: interiorBottom,
          ruleFrom: v2.minX,
          ruleTo: v2.maxX,
          pixelsPerPt: pixelsPerPtY,
        );
        final List<_SideCoverage> sides = <_SideCoverage>[
          topCoverage,
          bottomCoverage,
          leftCoverage,
          rightCoverage,
        ];
        int coveredSides = 0;
        double largestGapPt = 0;
        final List<_SideCoverage> belowThreshold = <_SideCoverage>[];
        for (final _SideCoverage side in sides) {
          if (side.fraction >= config.openFrameMinSideCoverage) {
            coveredSides++;
          } else {
            belowThreshold.add(side);
          }
          if (side.maxGapPt > largestGapPt) {
            largestGapPt = side.maxGapPt;
          }
        }
        if (coveredSides < 3) {
          continue;
        }
        bool accept;
        if (belowThreshold.isEmpty) {
          // Four backed sides: a truly closed rectangle is skipped (the hole
          // path already owns it); a frame with a raster dropout is kept when
          // its largest gap fits the measured-stroke tolerance.
          accept = largestGapPt > 0 && largestGapPt <= gapTolerancePt;
        } else if (belowThreshold.length == 1) {
          final _SideCoverage missing = belowThreshold.single;
          // An entirely missing side is the structural U-shape. A partially
          // backed side is a dropout and must fit the stroke tolerance.
          accept = missing.openSide || missing.maxGapPt <= gapTolerancePt;
        } else {
          accept = false;
        }
        if (!accept) {
          continue;
        }

        int interiorInk = 0;
        int interiorMasked = 0;
        for (int y = interiorTop; y <= interiorBottom; y++) {
          final int row = y * width;
          for (int x = interiorLeft; x <= interiorRight; x++) {
            final int index = row + x;
            if (ink[index] != 0) {
              interiorInk++;
            }
            if (_unionOccupied(output, unionEvidence, index)) {
              interiorMasked++;
            }
          }
        }
        if (interiorInk / interiorArea >=
            config.openFrameMaxInteriorInkFraction) {
          continue;
        }
        if (interiorMasked / interiorArea >
            config.openFrameExistingMaskMaxOverlapFraction) {
          continue;
        }
        // Filling must not merge with an existing mask component. Every pixel
        // the fill would write is tested against its four orthogonal
        // neighbours in the final union (structural + photometric); a single
        // contact, including a one-pixel bridge, would join the fill to that
        // component and is rejected. Diagonal neighbours are not connectivity
        // and are not inspected.
        bool connected = false;
        for (int y = interiorTop; y <= interiorBottom && !connected; y++) {
          final int row = y * width;
          for (int x = interiorLeft; x <= interiorRight; x++) {
            final int index = row + x;
            if (_unionOccupied(output, unionEvidence, index)) {
              continue;
            }
            if ((x > 0 && _unionOccupied(output, unionEvidence, index - 1)) ||
                (x + 1 < width &&
                    _unionOccupied(output, unionEvidence, index + 1)) ||
                (y > 0 &&
                    _unionOccupied(output, unionEvidence, index - width)) ||
                (y + 1 < height &&
                    _unionOccupied(output, unionEvidence, index + width))) {
              connected = true;
              break;
            }
          }
        }
        if (connected) {
          continue;
        }
        found.add(
          _OpenFrameHypothesis(
            rect: PixelRect.fromLTRB(
              interiorLeft,
              interiorTop,
              interiorRight + 1,
              interiorBottom + 1,
            ),
            scanOrder: scanOrder++,
          ),
        );
      }
    }
    if (found.isEmpty) {
      return 0;
    }
    found.sort((_OpenFrameHypothesis first, _OpenFrameHypothesis second) {
      int comparison = first.rect.top.compareTo(second.rect.top);
      if (comparison != 0) {
        return comparison;
      }
      comparison = first.rect.left.compareTo(second.rect.left);
      if (comparison != 0) {
        return comparison;
      }
      comparison = first.rect.width.compareTo(second.rect.width);
      if (comparison != 0) {
        return comparison;
      }
      comparison = first.rect.height.compareTo(second.rect.height);
      if (comparison != 0) {
        return comparison;
      }
      return first.scanOrder.compareTo(second.scanOrder);
    });
    final List<PixelRect> written = <PixelRect>[];
    int count = 0;
    for (final _OpenFrameHypothesis hypothesis in found) {
      final PixelRect rect = hypothesis.rect;
      bool duplicate = false;
      for (final PixelRect existing in written) {
        if (_overlapFraction(existing, rect) >
            config.openFrameExistingMaskMaxOverlapFraction) {
          duplicate = true;
          break;
        }
      }
      if (duplicate) {
        continue;
      }
      for (int y = rect.top; y < rect.bottom; y++) {
        final int row = y * width;
        for (int x = rect.left; x < rect.right; x++) {
          final int index = row + x;
          if (ink[index] == 0) {
            output[index] = 1;
          }
        }
      }
      regions.add(MaskRegion(rect, FieldSurface.openFrame));
      written.add(rect);
      count++;
    }
    return count;
  }

  /// Whether [index] is mask evidence in the final union.
  ///
  /// [structural] is the structural buffer as written so far and
  /// [photometric] the photometric mask the detector receives with it; both
  /// contribute to the one mask union, so either set bit is a pre-existing
  /// component the reconstruction must not touch.
  static bool _unionOccupied(
    Uint8List structural,
    Uint8List photometric,
    int index,
  ) {
    return structural[index] != 0 || photometric[index] != 0;
  }

  /// Backed share and largest gap of one interior side.
  static _SideCoverage _sideCoverage(
    Uint8List runs, {
    required int width,
    required bool horizontal,
    required int from,
    required int to,
    required int ruleFrom,
    required int ruleTo,
    required double pixelsPerPt,
  }) {
    int covered = 0;
    int total = 0;
    int currentGap = 0;
    int maxGapPx = 0;
    for (int position = from; position <= to; position++) {
      total++;
      bool backed = false;
      for (int rule = ruleFrom; rule <= ruleTo; rule++) {
        final int index = horizontal
            ? rule * width + position
            : position * width + rule;
        if (runs[index] != 0) {
          backed = true;
          break;
        }
      }
      if (backed) {
        covered++;
        if (currentGap > maxGapPx) {
          maxGapPx = currentGap;
        }
        currentGap = 0;
      } else {
        currentGap++;
      }
    }
    if (currentGap > maxGapPx) {
      maxGapPx = currentGap;
    }
    return _SideCoverage(
      covered: covered,
      total: total,
      maxGapPt: maxGapPx / pixelsPerPt,
      openSide: false,
    );
  }

  /// Intersection area over the smaller rectangle's area, 0..1.
  static double _overlapFraction(PixelRect first, PixelRect second) {
    final int left = math.max(first.left, second.left);
    final int top = math.max(first.top, second.top);
    final int right = math.min(first.right, second.right);
    final int bottom = math.min(first.bottom, second.bottom);
    if (right <= left || bottom <= top) {
      return 0;
    }
    final int intersection = (right - left) * (bottom - top);
    return intersection / math.min(first.area, second.area);
  }

  /// Median of an already sorted non-empty list.
  static double _medianSorted(List<double> sorted) {
    final int mid = sorted.length ~/ 2;
    if (sorted.length.isOdd) {
      return sorted[mid];
    }
    return (sorted[mid - 1] + sorted[mid]) / 2;
  }

  /// Ink share inside a hole's printed-content domain.
  ///
  /// The hole is, by construction, an ink-free region, but its minimal
  /// bounding box can still contain one anti-aliased pixel of the enclosing
  /// stroke in the outermost one-pixel ring: a 0.72 pt rule split across three
  /// raster rows leaves a sub-threshold corner pixel inside the box. That
  /// fringe belongs to the frame, not to the cell. Measured over the full
  /// bounding box it crosses the 0.5 % content gate of a 14x14 px option
  /// square (1/196 = 0.51 %) and an empty square is dropped as a printed
  /// table cell. The printed-content domain is therefore the bounding box
  /// without its boundary ring; real cell content (a caption, a label, a
  /// value) lies inside that ring.
  static double _inkFractionInBox({
    required int minX,
    required int minY,
    required int maxX,
    required int maxY,
    required Uint8List ink,
    required int width,
  }) {
    int left = minX;
    int top = minY;
    int right = maxX;
    int bottom = maxY;
    if (right - left >= 2 && bottom - top >= 2) {
      left++;
      top++;
      right--;
      bottom--;
    }
    final int area = (right - left + 1) * (bottom - top + 1);
    if (area <= 0) {
      return 0;
    }
    int inkCount = 0;
    for (int y = top; y <= bottom; y++) {
      final int row = y * width;
      for (int x = left; x <= right; x++) {
        if (ink[row + x] != 0) {
          inkCount++;
        }
      }
    }
    return inkCount / area;
  }

  /// The blank fillable band above a single bottom caption, or `null`.
  ///
  /// This is the one printed-grid layout that is still an input area: the
  /// cell's only ink is one text line at its bottom edge, and the blank band
  /// above it is the fillable area. The caption stays outside the returned
  /// band, so the normal typing path can own it as a `below` label. A second
  /// line, a caption in the middle of the cell, or a caption not at the
  /// bottom edge leaves the cell printed content.
  static _CaptionBand? _bottomCaptionBand({
    required _Component component,
    required Uint8List ink,
    required int width,
    required double pixelsPerPtY,
    required FormFieldMaskConfig config,
  }) {
    final int cellWidthPx = component.widthPx;
    final int cellHeightPx = component.heightPx;
    if (cellWidthPx <= 0 || cellHeightPx <= 0) {
      return null;
    }
    int inkTop = -1;
    int inkBottom = -1;
    int inkMinX = component.maxX;
    int inkMaxX = component.minX;
    for (int y = component.minY; y <= component.maxY; y++) {
      final int row = y * width;
      bool rowHasInk = false;
      for (int x = component.minX; x <= component.maxX; x++) {
        if (ink[row + x] != 0) {
          rowHasInk = true;
          if (x < inkMinX) {
            inkMinX = x;
          }
          if (x > inkMaxX) {
            inkMaxX = x;
          }
        }
      }
      if (rowHasInk) {
        if (inkTop < 0) {
          inkTop = y;
        }
        inkBottom = y;
      }
    }
    if (inkTop < 0 || inkBottom < 0) {
      return null;
    }
    final int blankPx = inkTop - component.minY;
    final double blankPt = blankPx / pixelsPerPtY;
    if (blankPt < config.bottomCaptionMinBlankHeightPt ||
        blankPx / cellHeightPx < config.bottomCaptionMinBlankHeightFraction) {
      return null;
    }
    final int captionPx = inkBottom - inkTop + 1;
    final double captionPt = captionPx / pixelsPerPtY;
    if (captionPt > config.bottomCaptionMaxCaptionHeightPt ||
        captionPx / cellHeightPx >
            config.bottomCaptionMaxCaptionHeightFraction) {
      return null;
    }
    final double bottomGapPt = (component.maxY - inkBottom) / pixelsPerPtY;
    if (bottomGapPt > config.bottomCaptionMaxBottomGapPt) {
      return null;
    }
    final int maxRowGapPx = math.max(
      1,
      (config.bottomCaptionMaxRowGapPt * pixelsPerPtY).round(),
    );
    int rowGapPx = 0;
    for (int y = inkTop; y <= inkBottom; y++) {
      final int row = y * width;
      bool rowHasInk = false;
      for (int x = component.minX; x <= component.maxX; x++) {
        if (ink[row + x] != 0) {
          rowHasInk = true;
          break;
        }
      }
      if (rowHasInk) {
        rowGapPx = 0;
      } else {
        rowGapPx++;
        if (rowGapPx > maxRowGapPx) {
          return null;
        }
      }
    }
    final int inkWidthPx = inkMaxX - inkMinX + 1;
    if (inkWidthPx / cellWidthPx < config.bottomCaptionMinInkWidthFraction) {
      return null;
    }
    return _CaptionBand(top: component.minY, bottom: inkTop - 1);
  }

  /// The largest blank writing band inside a printed grid cell, or `null`.
  ///
  /// [_bottomCaptionBand] runs first, so the signature layout and its inline
  /// `below` label keep their exact geometry and signature typing never
  /// regresses. When that bottom-only split fails, the general split takes the
  /// largest maximal run of ink-free rows anywhere in the cell (bottom-most on
  /// a tie). The run must touch one cell edge and all remaining ink must be one
  /// compact caption block at the opposite edge. A cell with a caption at the
  /// top therefore keeps the band below it, while a two-line caption, a caption
  /// in the middle or printed content between two blocks stays a printed table
  /// cell. Geometry-only: no OCR, field id or form vocabulary.
  static _CaptionBand? _captionBand({
    required _Component component,
    required Uint8List ink,
    required int width,
    required double pixelsPerPtY,
    required FormFieldMaskConfig config,
  }) {
    final _CaptionBand? bottom = _bottomCaptionBand(
      component: component,
      ink: ink,
      width: width,
      pixelsPerPtY: pixelsPerPtY,
      config: config,
    );
    if (bottom != null) {
      return bottom;
    }
    final int cellHeightPx = component.heightPx;
    final int cellWidthPx = component.widthPx;
    if (cellHeightPx <= 0 || cellWidthPx <= 0) {
      return null;
    }
    final List<bool> rowHasInk = List<bool>.filled(cellHeightPx, false);
    int inkTop = -1;
    int inkBottom = -1;
    int inkMinX = component.maxX;
    int inkMaxX = component.minX;
    for (int y = component.minY; y <= component.maxY; y++) {
      final int row = y * width;
      bool rowHasInkNow = false;
      for (int x = component.minX; x <= component.maxX; x++) {
        if (ink[row + x] != 0) {
          rowHasInkNow = true;
          if (x < inkMinX) {
            inkMinX = x;
          }
          if (x > inkMaxX) {
            inkMaxX = x;
          }
        }
      }
      rowHasInk[y - component.minY] = rowHasInkNow;
      if (rowHasInkNow) {
        if (inkTop < 0) {
          inkTop = y;
        }
        inkBottom = y;
      }
    }
    if (inkTop < 0 || inkBottom < 0) {
      return null;
    }
    // Longest maximal run of ink-free rows; the lower run wins a tie.
    int bestStart = -1;
    int bestLength = 0;
    int runStart = -1;
    for (int index = 0; index <= cellHeightPx; index++) {
      final bool blank = index < cellHeightPx && !rowHasInk[index];
      if (blank && runStart < 0) {
        runStart = index;
      } else if (!blank && runStart >= 0) {
        final int length = index - runStart;
        if (length > bestLength ||
            (length == bestLength && runStart > bestStart)) {
          bestStart = runStart;
          bestLength = length;
        }
        runStart = -1;
      }
    }
    if (bestStart < 0) {
      return null;
    }
    if (bestLength / pixelsPerPtY < config.bottomCaptionMinBlankHeightPt ||
        bestLength / cellHeightPx <
            config.bottomCaptionMinBlankHeightFraction) {
      return null;
    }
    final int bandTop = component.minY + bestStart;
    final int bandBottom = bandTop + bestLength - 1;
    final bool touchesTop = bestStart == 0;
    final bool touchesBottom = bestStart + bestLength == cellHeightPx;
    if (!touchesTop && !touchesBottom) {
      return null;
    }
    // The remaining ink is the caption. It must stay a single compact line at
    // the cell edge opposite the band; this is what rejects a two-line caption
    // and content between two printed blocks.
    if (touchesBottom) {
      if (inkBottom >= bandTop) {
        return null;
      }
      final double captionEdgeGapPt = (inkTop - component.minY) / pixelsPerPtY;
      if (captionEdgeGapPt > config.bottomCaptionMaxBottomGapPt) {
        return null;
      }
    } else {
      if (inkTop <= bandBottom) {
        return null;
      }
      final double captionEdgeGapPt =
          (component.maxY - inkBottom) / pixelsPerPtY;
      if (captionEdgeGapPt > config.bottomCaptionMaxBottomGapPt) {
        return null;
      }
    }
    final int captionPx = inkBottom - inkTop + 1;
    if (captionPx / pixelsPerPtY > config.bottomCaptionMaxCaptionHeightPt ||
        captionPx / cellHeightPx >
            config.bottomCaptionMaxCaptionHeightFraction) {
      return null;
    }
    final int maxRowGapPx = math.max(
      1,
      (config.bottomCaptionMaxRowGapPt * pixelsPerPtY).round(),
    );
    int rowGapPx = 0;
    for (int y = inkTop; y <= inkBottom; y++) {
      if (rowHasInk[y - component.minY]) {
        rowGapPx = 0;
      } else {
        rowGapPx++;
        if (rowGapPx > maxRowGapPx) {
          return null;
        }
      }
    }
    final int inkWidthPx = inkMaxX - inkMinX + 1;
    if (inkWidthPx / cellWidthPx < config.bottomCaptionMinInkWidthFraction) {
      return null;
    }
    return _CaptionBand(top: bandTop, bottom: bandBottom);
  }

  /// Whether a sub-gate hole is the blank interior of a thin closed frame.
  ///
  /// [minEnclosedHoleAreaPt2] drops raster noise. A drawn option square can be
  /// small enough that its white interior falls under the gate while its
  /// nominal drawn square (interior plus the full measured stroke on each
  /// side) does not. The four side strokes are measured at the hole's mid-rays;
  /// the nominal drawn area is the gate value. Only a closed, thin frame passes:
  /// a thick stroke, a missing side or two different enclosing ink components
  /// stay dropped, and [_spansBoundingBox] still rejects elliptical glyph
  /// counters.
  static bool _smallHoleNominalAreaReachesGate({
    required _Component component,
    required Uint8List ink,
    required _LabeledMask inkComponents,
    required int width,
    required int height,
    required int probePx,
    required int maxStrokePx,
    required double pixelsPerPtX,
    required double pixelsPerPtY,
    required double minAreaPt2,
  }) {
    int measureStroke(int startX, int startY, int stepX, int stepY) {
      int count = 0;
      int x = startX;
      int y = startY;
      for (int step = 0; step < probePx; step++) {
        if (x < 0 || y < 0 || x >= width || y >= height) {
          break;
        }
        if (ink[y * width + x] == 0) {
          break;
        }
        count++;
        x += stepX;
        y += stepY;
      }
      return count;
    }

    final int centerX = (component.minX + component.maxX) ~/ 2;
    final int centerY = (component.minY + component.maxY) ~/ 2;
    final int left = measureStroke(component.minX - 1, centerY, -1, 0);
    final int right = measureStroke(component.maxX + 1, centerY, 1, 0);
    final int top = measureStroke(centerX, component.minY - 1, 0, -1);
    final int bottom = measureStroke(centerX, component.maxY + 1, 0, 1);
    if (left == 0 ||
        right == 0 ||
        top == 0 ||
        bottom == 0 ||
        left > maxStrokePx ||
        right > maxStrokePx ||
        top > maxStrokePx ||
        bottom > maxStrokePx) {
      return false;
    }
    final int frameLabel = _enclosingInkLabel(
      hole: component,
      ink: ink,
      inkComponents: inkComponents,
      width: width,
      height: height,
      probePx: probePx,
    );
    if (frameLabel < 0) {
      return false;
    }
    final double nominalWidthPt =
        (component.widthPx + left + right) / pixelsPerPtX;
    final double nominalHeightPt =
        (component.heightPx + top + bottom) / pixelsPerPtY;
    return nominalWidthPt * nominalHeightPt >= minAreaPt2;
  }

  /// Whether a small hole is rectangular enough to be a frame, not a counter.
  ///
  /// Rows (and columns) of an axis-aligned rectangle span its bounding box
  /// almost fully; the rows of an elliptical glyph counter do not.
  static bool _spansBoundingBox({
    required _Component component,
    required _LabeledMask holes,
    required int label,
    required int width,
    required double minFraction,
  }) {
    final int boxWidth = component.widthPx;
    final int boxHeight = component.heightPx;
    if (boxWidth <= 0 || boxHeight <= 0) {
      return false;
    }
    int spanningRows = 0;
    for (int y = component.minY; y <= component.maxY; y++) {
      final int row = y * width;
      int count = 0;
      for (int x = component.minX; x <= component.maxX; x++) {
        if (holes.labels[row + x] == label) {
          count++;
        }
      }
      if (count >= 0.9 * boxWidth) {
        spanningRows++;
      }
    }
    int spanningColumns = 0;
    for (int x = component.minX; x <= component.maxX; x++) {
      int count = 0;
      for (int y = component.minY; y <= component.maxY; y++) {
        if (holes.labels[y * width + x] == label) {
          count++;
        }
      }
      if (count >= 0.9 * boxHeight) {
        spanningColumns++;
      }
    }
    return spanningRows / boxHeight >= minFraction &&
        spanningColumns / boxWidth >= minFraction;
  }

  static Uint8List _retainPhotometric(
    Uint8List mask, {
    required Uint8List rgba,
    required Uint8List ink,
    required int width,
    required int height,
    required double pageWidthPt,
    required double pageHeightPt,
    required _ImageStats stats,
    required FormFieldMaskConfig config,
    required List<MaskRegion> regions,
  }) {
    final _LabeledMask labeled = _connectedComponents(mask, width, height);
    final Uint8List kept = Uint8List(mask.length);
    final double pixelsPerPt = math.min(
      width / pageWidthPt,
      height / pageHeightPt,
    );
    final int ringPixels = math.max(
      1,
      (config.ringBandPt * pixelsPerPt).round(),
    );
    final int toleranceSquared =
        (config.ringBackgroundTolerance * config.ringBackgroundTolerance)
            .round();
    final int maxLineThicknessPx = math.max(
      1,
      (config.maxLineThicknessPt * pixelsPerPt).round(),
    );
    final int probePx = math.max(
      1,
      (config.gridNeighbourProbePt * pixelsPerPt).round(),
    );
    // Enclosed ink holes and grid membership are needed on every background,
    // not only on a coloured form: a white framed field on grey paper must be
    // distinguished from a white table cell there too.
    final _LabeledMask holes = _enclosedHoles(ink, width, height);
    final _LabeledMask inkComponents = _connectedComponents(ink, width, height);
    final Set<int> gridHoles = _gridHoleIds(
      holes,
      width: width,
      height: height,
      probePx: probePx,
      lineThicknessPx: maxLineThicknessPx,
      minSides: config.gridNeighbourMinSides,
    );
    final int frameProbePx = math.max(1, probePx + 2 * maxLineThicknessPx);
    final int frameMarginPx = 2 * maxLineThicknessPx + 2;
    for (int label = 0; label < labeled.components.length; label++) {
      final _Component component = labeled.components[label];
      if (component.minX <= 0 ||
          component.minY <= 0 ||
          component.maxX >= width - 1 ||
          component.maxY >= height - 1) {
        continue;
      }
      final bool ringMatches = _ringMatchesBackground(
        component: component,
        rgba: rgba,
        width: width,
        height: height,
        ringPixels: ringPixels,
        backgroundRed: stats.backgroundRed,
        backgroundGreen: stats.backgroundGreen,
        backgroundBlue: stats.backgroundBlue,
        toleranceSquared: toleranceSquared,
        minFraction: config.ringBackgroundMinFraction,
      );
      bool keep = ringMatches;
      if (!ringMatches) {
        // A framed input area has a light interior enclosed by the ink map;
        // its ring is the frame, not the form background. Keep it unless the
        // enclosing structure proves a printed table cell. This is the
        // frame-vs-cell decision, not "ring must match background".
        final int holeLabel = _holeLabelAt(
          component: component,
          componentLabel: label,
          labeled: labeled,
          holes: holes,
          width: width,
        );
        if (holeLabel >= 0) {
          final _Component hole = holes.components[holeLabel];
          // The hole must be enclosed by one tight, standalone frame. A table
          // cell is enclosed by the whole grid, whose ink bounding box is much
          // larger than the cell; that is the frame-vs-cell decision.
          final int frameLabel = _enclosingInkLabel(
            hole: hole,
            ink: ink,
            inkComponents: inkComponents,
            width: width,
            height: height,
            probePx: frameProbePx,
          );
          bool tightFrame = false;
          if (frameLabel >= 0) {
            final _Component frame = inkComponents.components[frameLabel];
            tightFrame =
                frame.widthPx <= hole.widthPx + 2 * frameMarginPx &&
                frame.heightPx <= hole.heightPx + 2 * frameMarginPx;
          }
          final bool printedGridCell =
              gridHoles.contains(holeLabel) &&
              _inkFractionInBox(
                    minX: hole.minX,
                    minY: hole.minY,
                    maxX: hole.maxX,
                    maxY: hole.maxY,
                    ink: ink,
                    width: width,
                  ) >=
                  config.gridCellInkMinFraction;
          keep = tightFrame && !printedGridCell;
        }
      }
      if (!keep) {
        continue;
      }
      for (int y = component.minY; y <= component.maxY; y++) {
        final int row = y * width;
        for (int x = component.minX; x <= component.maxX; x++) {
          if (labeled.labels[row + x] == label) {
            kept[row + x] = 1;
          }
        }
      }
      regions.add(
        MaskRegion(
          PixelRect.fromLTRB(
            component.minX,
            component.minY,
            component.maxX + 1,
            component.maxY + 1,
          ),
          FieldSurface.photometric,
        ),
      );
    }
    return kept;
  }

  /// The enclosed-hole label under a photometric component, or `-1`.
  ///
  /// Only pixels that belong to the component are inspected: the bounding box
  /// can contain printed ink and its glyph counters, which are not this
  /// component's location.
  static int _holeLabelAt({
    required _Component component,
    required int componentLabel,
    required _LabeledMask labeled,
    required _LabeledMask holes,
    required int width,
  }) {
    for (int y = component.minY; y <= component.maxY; y++) {
      final int row = y * width;
      for (int x = component.minX; x <= component.maxX; x++) {
        final int index = row + x;
        if (labeled.labels[index] != componentLabel) {
          continue;
        }
        final int label = holes.labels[index];
        if (label >= 0) {
          return label;
        }
      }
    }
    return -1;
  }

  /// The single ink component enclosing a hole on all four sides, or `-1`.
  ///
  /// A standalone frame touches the hole on every side with the same ink
  /// component. A hole inside a grid also does, but that component's bounding
  /// box spans the grid; the caller compares the extents.
  static int _enclosingInkLabel({
    required _Component hole,
    required Uint8List ink,
    required _LabeledMask inkComponents,
    required int width,
    required int height,
    required int probePx,
  }) {
    final int centerX = (hole.minX + hole.maxX) ~/ 2;
    final int centerY = (hole.minY + hole.maxY) ~/ 2;
    final List<int> labels = <int>[];
    void addLabel(int x, int y) {
      if (x < 0 || y < 0 || x >= width || y >= height) {
        return;
      }
      final int index = y * width + x;
      if (ink[index] == 0) {
        return;
      }
      final int label = inkComponents.labels[index];
      if (label >= 0 && !labels.contains(label)) {
        labels.add(label);
      }
    }

    for (int d = 1; d <= probePx; d++) {
      if (hole.minX - d >= 0 && ink[centerY * width + hole.minX - d] != 0) {
        addLabel(hole.minX - d, centerY);
        break;
      }
    }
    for (int d = 1; d <= probePx; d++) {
      if (hole.maxX + d < width && ink[centerY * width + hole.maxX + d] != 0) {
        addLabel(hole.maxX + d, centerY);
        break;
      }
    }
    for (int d = 1; d <= probePx; d++) {
      if (hole.minY - d >= 0 && ink[(hole.minY - d) * width + centerX] != 0) {
        addLabel(centerX, hole.minY - d);
        break;
      }
    }
    for (int d = 1; d <= probePx; d++) {
      if (hole.maxY + d < height &&
          ink[(hole.maxY + d) * width + centerX] != 0) {
        addLabel(centerX, hole.maxY + d);
        break;
      }
    }
    return labels.length == 1 ? labels.single : -1;
  }

  static bool _ringMatchesBackground({
    required _Component component,
    required Uint8List rgba,
    required int width,
    required int height,
    required int ringPixels,
    required int backgroundRed,
    required int backgroundGreen,
    required int backgroundBlue,
    required int toleranceSquared,
    required double minFraction,
  }) {
    final int left = math.max(0, component.minX - ringPixels);
    final int top = math.max(0, component.minY - ringPixels);
    final int right = math.min(width - 1, component.maxX + ringPixels);
    final int bottom = math.min(height - 1, component.maxY + ringPixels);
    int total = 0;
    int matching = 0;
    for (int y = top; y <= bottom; y++) {
      final int row = y * width;
      for (int x = left; x <= right; x++) {
        if (x >= component.minX &&
            x <= component.maxX &&
            y >= component.minY &&
            y <= component.maxY) {
          continue;
        }
        final int offset = (row + x) * 4;
        final int dr = rgba[offset] - backgroundRed;
        final int dg = rgba[offset + 1] - backgroundGreen;
        final int db = rgba[offset + 2] - backgroundBlue;
        total++;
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

  /// Labels enclosed blank regions (8-connected to the border is exterior).
  static _LabeledMask _enclosedHoles(Uint8List ink, int width, int height) {
    final int pixelCount = width * height;
    final Uint8List exterior = Uint8List(pixelCount);
    final Int32List stack = Int32List(pixelCount);
    int top = 0;
    void push(int index) {
      if (ink[index] == 0 && exterior[index] == 0) {
        exterior[index] = 1;
        stack[top++] = index;
      }
    }

    for (int x = 0; x < width; x++) {
      push(x);
      push((height - 1) * width + x);
    }
    for (int y = 0; y < height; y++) {
      push(y * width);
      push(y * width + width - 1);
    }
    while (top > 0) {
      final int index = stack[--top];
      final int x = index % width;
      final int y = index ~/ width;
      if (x > 0) {
        push(index - 1);
      }
      if (x + 1 < width) {
        push(index + 1);
      }
      if (y > 0) {
        push(index - width);
      }
      if (y + 1 < height) {
        push(index + width);
      }
    }
    final Uint8List holes = Uint8List(pixelCount);
    for (int i = 0; i < pixelCount; i++) {
      if (ink[i] == 0 && exterior[i] == 0) {
        holes[i] = 1;
      }
    }
    return _connectedComponents(holes, width, height);
  }

  static Set<int> _gridHoleIds(
    _LabeledMask holes, {
    required int width,
    required int height,
    required int probePx,
    required int lineThicknessPx,
    required int minSides,
  }) {
    final Set<int> grid = <int>{};
    for (int label = 0; label < holes.components.length; label++) {
      final _Component component = holes.components[label];
      final int innerWidth = component.widthPx;
      final int innerHeight = component.heightPx;
      final int insetX = math.max(1, innerWidth ~/ 5);
      final int insetY = math.max(1, innerHeight ~/ 5);
      int sharedSides = 0;
      if (_hasOtherHole(
        holes,
        label,
        component.minX + insetX,
        component.maxX - insetX,
        component.minY - probePx - lineThicknessPx,
        horizontal: true,
        width: width,
        height: height,
      )) {
        sharedSides++;
      }
      if (_hasOtherHole(
        holes,
        label,
        component.minX + insetX,
        component.maxX - insetX,
        component.maxY + probePx + lineThicknessPx,
        horizontal: true,
        width: width,
        height: height,
      )) {
        sharedSides++;
      }
      if (_hasOtherHole(
        holes,
        label,
        component.minY + insetY,
        component.maxY - insetY,
        component.minX - probePx - lineThicknessPx,
        horizontal: false,
        width: width,
        height: height,
      )) {
        sharedSides++;
      }
      if (_hasOtherHole(
        holes,
        label,
        component.minY + insetY,
        component.maxY - insetY,
        component.maxX + probePx + lineThicknessPx,
        horizontal: false,
        width: width,
        height: height,
      )) {
        sharedSides++;
      }
      if (sharedSides >= minSides) {
        grid.add(label);
      }
    }
    return grid;
  }

  static bool _hasOtherHole(
    _LabeledMask holes,
    int label,
    int from,
    int to,
    int fixed, {
    required bool horizontal,
    required int width,
    required int height,
  }) {
    for (int position = from; position <= to; position++) {
      final int x = horizontal ? position : fixed;
      final int y = horizontal ? fixed : position;
      if (x < 0 || y < 0 || x >= width || y >= height) {
        continue;
      }
      final int other = holes.labels[y * width + x];
      if (other >= 0 && other != label) {
        return true;
      }
    }
    return false;
  }

  /// Marks pixels in gap-bridged ink runs at least [minLengthPx] long.
  static Uint8List _lineRuns(
    Uint8List ink,
    int width,
    int height, {
    required bool horizontal,
    required int minLengthPx,
    required int gapBridgePx,
  }) {
    final Uint8List output = Uint8List(width * height);
    final int outer = horizontal ? height : width;
    final int inner = horizontal ? width : height;
    for (int line = 0; line < outer; line++) {
      int position = 0;
      while (position < inner) {
        final int first = _inkAt(ink, width, line, position, horizontal);
        if (first == 0) {
          position++;
          continue;
        }
        int start = position;
        int lastInk = position;
        int gap = 0;
        position++;
        while (position < inner) {
          if (_inkAt(ink, width, line, position, horizontal) != 0) {
            lastInk = position;
            gap = 0;
          } else {
            gap++;
            if (gap > gapBridgePx) {
              break;
            }
          }
          position++;
        }
        if (lastInk - start + 1 >= minLengthPx) {
          for (int step = start; step <= lastInk; step++) {
            final int index = horizontal
                ? line * width + step
                : step * width + line;
            output[index] = 1;
          }
        }
        if (gap <= gapBridgePx && position >= inner) {
          break;
        }
      }
    }
    return output;
  }

  static int _inkAt(
    Uint8List ink,
    int width,
    int line,
    int position,
    bool horizontal,
  ) {
    return horizontal
        ? ink[line * width + position]
        : ink[position * width + line];
  }

  static _LabeledMask _connectedComponents(
    Uint8List mask,
    int width,
    int height,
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
            label: label,
            minX: minX,
            minY: minY,
            maxX: maxX,
            maxY: maxY,
            pixelCount: count,
          ),
        );
      }
    }
    return _LabeledMask(labels, components);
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

  static _ImageStats _measureImage({
    required Uint8List rgba,
    required int width,
    required int height,
    required double pageWidthPt,
    required double pageHeightPt,
    required FormFieldMaskConfig config,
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

    final Int32List paperRed = Int32List(256);
    final Int32List paperGreen = Int32List(256);
    final Int32List paperBlue = Int32List(256);
    final Int32List paperLuminance = Int32List(256);
    final Int32List formRed = Int32List(256);
    final Int32List formGreen = Int32List(256);
    final Int32List formBlue = Int32List(256);
    final Uint8List luminance = Uint8List(width * height);
    int paperSamples = 0;
    int interiorSamples = 0;
    int formSamples = 0;
    final int chromaMin = config.formChromaMin.round();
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
        final int luma = _luminance601(red, green, blue);
        luminance[index] = luma;
        final int saturation =
            math.max(red, math.max(green, blue)) -
            math.min(red, math.min(green, blue));
        if (borderRow || x < band || x >= width - band) {
          paperRed[red]++;
          paperGreen[green]++;
          paperBlue[blue]++;
          paperLuminance[luma]++;
          paperSamples++;
        }
        if (interiorRow &&
            x >= insetX &&
            x < width - insetX &&
            y >= insetY &&
            y < height - insetY) {
          interiorSamples++;
          if (saturation > chromaMin) {
            formRed[red]++;
            formGreen[green]++;
            formBlue[blue]++;
            formSamples++;
          }
        }
      }
    }

    final int paperRedMedian = _histogramMedian(paperRed, paperSamples);
    final int paperGreenMedian = _histogramMedian(paperGreen, paperSamples);
    final int paperBlueMedian = _histogramMedian(paperBlue, paperSamples);
    final int paperLuminanceMedian = _histogramMedian(
      paperLuminance,
      paperSamples,
    );
    final double formShare = interiorSamples == 0
        ? 0
        : formSamples / interiorSamples;
    FormFieldBackgroundSource source = FormFieldBackgroundSource.paper;
    int backgroundRed = paperRedMedian;
    int backgroundGreen = paperGreenMedian;
    int backgroundBlue = paperBlueMedian;
    double backgroundLuminance = paperLuminanceMedian.toDouble();
    double formCoherence = 0;
    if (formSamples > 0) {
      final int clusterRed = _histogramMedian(formRed, formSamples);
      final int clusterGreen = _histogramMedian(formGreen, formSamples);
      final int clusterBlue = _histogramMedian(formBlue, formSamples);
      final int coherenceToleranceSquared =
          (config.formClusterCoherenceDistance *
                  config.formClusterCoherenceDistance)
              .round();
      int coherent = 0;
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
          if (saturation <= chromaMin) {
            continue;
          }
          final int dr = red - clusterRed;
          final int dg = green - clusterGreen;
          final int db = blue - clusterBlue;
          if (dr * dr + dg * dg + db * db <= coherenceToleranceSquared) {
            coherent++;
          }
        }
      }
      formCoherence = coherent / formSamples;
      if (formShare >= config.formBackgroundMinShare &&
          formCoherence >= config.formClusterCoherenceMin) {
        source = FormFieldBackgroundSource.colouredForm;
        backgroundRed = clusterRed;
        backgroundGreen = clusterGreen;
        backgroundBlue = clusterBlue;
        backgroundLuminance = _luminance601(
          clusterRed,
          clusterGreen,
          clusterBlue,
        ).toDouble();
      } else if (formShare >= config.formBackgroundMinShare) {
        source = FormFieldBackgroundSource.ambiguous;
      }
    }
    final int backgroundSaturation =
        math.max(backgroundRed, math.max(backgroundGreen, backgroundBlue)) -
        math.min(backgroundRed, math.min(backgroundGreen, backgroundBlue));
    return _ImageStats(
      paperRed: paperRedMedian,
      paperGreen: paperGreenMedian,
      paperBlue: paperBlueMedian,
      backgroundSource: source,
      backgroundRed: backgroundRed,
      backgroundGreen: backgroundGreen,
      backgroundBlue: backgroundBlue,
      backgroundLuminance: backgroundLuminance,
      backgroundSaturation: backgroundSaturation.toDouble(),
      formBackgroundShare: formShare,
      formClusterCoherence: formCoherence,
      luminance: luminance,
    );
  }

  static double _contrastTerm({
    required _ImageStats stats,
    required int photometricCount,
    required int structuralCount,
  }) {
    double term = 0;
    if (photometricCount > 0) {
      final int dr = 255 - stats.backgroundRed;
      final int dg = 255 - stats.backgroundGreen;
      final int db = 255 - stats.backgroundBlue;
      final double distance = math.sqrt(
        (dr * dr + dg * dg + db * db).toDouble(),
      );
      term = math.max(term, (distance / 200).clamp(0.0, 1.0));
    }
    if (structuralCount > 0) {
      term = math.max(term, (stats.inkContrast / 120).clamp(0.0, 1.0));
    }
    return term.clamp(0.0, 1.0);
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
    FormFieldMaskConfig config,
  ) {
    int ceiling = math.min(
      config.inkLuminanceCeiling.round(),
      math.max(
        32,
        backgroundLuminance.round() - config.inkMarginBelowBackground.round(),
      ),
    );
    if (ceiling < 0) {
      ceiling = 0;
    }
    if (ceiling > 255) {
      ceiling = 255;
    }
    return ceiling;
  }

  static int _luminance601(int red, int green, int blue) {
    return (299 * red + 587 * green + 114 * blue + 500) ~/ 1000;
  }

  static void _validatePageRaster({
    required int widthPx,
    required int heightPx,
    required double pageWidthPt,
    required double pageHeightPt,
    required int pageIndex,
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
    if (widthPx > maxRasterExtentPx || heightPx > maxRasterExtentPx) {
      throw ArgumentError('raster dimensions exceed the supported extent');
    }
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
  final FormFieldBackgroundSource backgroundSource;
  final int backgroundRed;
  final int backgroundGreen;
  final int backgroundBlue;
  final double backgroundLuminance;
  final double backgroundSaturation;
  final double formBackgroundShare;
  final double formClusterCoherence;
  final Uint8List luminance;

  /// Background-to-ink luminance distance used for structural confidence.
  ///
  /// Printed ink is dark; a 255 paper therefore has about 223 grey levels of
  /// structural contrast, and a mid-grey paper correspondingly less.
  double get inkContrast => math.max(0, backgroundLuminance - 32);
}

final class _Component {
  const _Component({
    required this.label,
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
    required this.pixelCount,
  });

  final int label;
  final int minX;
  final int minY;
  final int maxX;
  final int maxY;
  final int pixelCount;

  int get widthPx => maxX - minX + 1;

  int get heightPx => maxY - minY + 1;
}

/// Vertical span of the blank band above one bottom caption, in raster rows.
final class _CaptionBand {
  const _CaptionBand({required this.top, required this.bottom});

  final int top;
  final int bottom;
}

final class _LabeledMask {
  const _LabeledMask(this.labels, this.components);

  final Int32List labels;
  final List<_Component> components;
}

final class _StructuralResult {
  const _StructuralResult({
    required this.pixels,
    required this.holeCount,
    required this.underlineCount,
    required this.whitespaceCount,
    required this.regions,
  });

  final Uint8List pixels;
  final int holeCount;
  final int underlineCount;
  final int whitespaceCount;
  final List<MaskRegion> regions;
}

/// Backed share and largest gap of one open-frame interior side.
final class _SideCoverage {
  const _SideCoverage({
    required this.covered,
    required this.total,
    required this.maxGapPt,
    required this.openSide,
  });

  final int covered;
  final int total;

  /// Largest contiguous unbacked run, in points.
  final double maxGapPt;

  /// Whether the side has no rule at all (the structural U-shape side).
  final bool openSide;

  double get fraction => total == 0 ? 0 : covered / total;
}

/// One reconstructed open-frame interior, before ordering and writing.
final class _OpenFrameHypothesis {
  const _OpenFrameHypothesis({required this.rect, required this.scanOrder});

  final PixelRect rect;
  final int scanOrder;
}

/// One horizontal run of compact ink components (a label, word or hint).
final class _TextRun {
  _TextRun({
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
  });

  int minX;
  int minY;
  int maxX;
  int maxY;
}

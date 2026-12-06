// One colour-agnostic, geometry-first detector over the unified field mask
// (Issue #402).
//
// Scope. This library consumes exactly one [FormFieldMask] and nothing else:
// no colour image, no OCR, no labels, no types beyond the geometric
// text/checkbox split, and no legacy proposal generator. The same detector and
// the same mask contract run on a coloured and a monochrome fixture. It is
// additive; it does not modify or call the production pipeline or the legacy
// suggestion generator.
//
// Detection (fixed order)
// -----------------------
//  1. Connected components of the white mask pixels, 4-connectivity, row-major
//     scan with a fixed stack order. Labels and bounding boxes are therefore
//     deterministic for equal input.
//  2. Rejections, first failure wins (all counted for reports):
//     * a component touching the raster border is an open page margin,
//     * a component wholly inside the print margin is margin (T264 parity),
//     * a component covering `decorativeAreaFraction` or more of the page is a
//       background leak,
//     * a side shorter than the text/checkbox minimum (one raster pixel of
//       quantization slack),
//     * an aspect ratio above `maxFieldAspect`,
//     * a bounding-box fill ratio below `minFillRatio`,
//     * interior ink above 12 % (the existing model/contract limit, T264
//       parity; the same limit for text and checkbox candidates). Thin,
//       border-adjacent slivers of an enclosing frame are not interior
//       content and are excluded from this measurement, but only for a
//       candidate large enough to retain a minimum field side after the
//       sliver band is removed, so a small printed fragment keeps its full
//       ink measurement; a filled printed bar touching the frame is thicker
//       and keeps counting,
//     * a large candidate (`largeFieldAreaPt2`) whose original-render ink is
//       text-like: mean ink thickness across the candidate width above
//       `largeFieldInkThicknessPt` and at least `largeFieldMinInkRunsPerRow`
//       horizontal runs in one raster row. Empty large input areas, short
//       edge labels, compact solid placeholders, small date masks and
//       checkboxes are not filtered.
//     The ink map comes from the same mask preprocessing, never from OCR.
//  3. Duplicate collapse: boxes with IoU >= 0.5 or containment >= 0.8 are the
//     same physical place **and** their areas differ by less than a factor of
//     two; a small component inside a much larger one (a checkbox inside a
//     framed section) is a distinct field and is kept. The representative is
//     chosen by fill ratio, confidence, area and scan order, and records how
//     many it absorbed.
//  4. Deterministic reading order (rounded y, then x, then raw y/x/size/kind)
//     and ids `f_p<page>_<0001>`. The list is frozen.
//
// Geometry. Each component edge maps with `edge * pageWidthPt / widthPx`
// (and likewise on y), is rounded once to the nearest 1/8 pt (ties away from
// zero), and the rounded edges are clamped inward to the page. Ink and fill are
// measured on the exact half-open raster rectangle before rounding, so the
// reported confidence never depends on display rounding.
//
// Checkbox calibration (T403). A drawn option square is a closed thin ink
// frame; its raster interior is the printed path side minus one stroke. When a
// component is surrounded by a closed frame no thicker than
// `maxCheckboxFrameThicknessPt` and covering `checkboxFrameCoverage` of every
// side, the checkbox gate uses the nominal drawn side (interior + stroke), and
// the frame's interior must be a filled rectangle (`_minFramedSquareFill`).
// This keeps a 4-6 pt drawn square a checkbox when its raster interior falls
// just below 4 pt, while a thick-stroked printed glyph blob is text. A
// recovered square reports the nominal drawn rectangle; every other candidate
// keeps the measured interior. A structural band bounded by ink on only some
// sides (a table-row gap between rules) uses the tighter
// `maxOpenFrameAspect`; borderless photometric fills and closed frames keep
// `maxCheckboxAspect`.
//
// Confidence. Not a probability. Documented monotone combination of:
//
//   contrast = FormFieldMaskAssessment.contrast                 (0..1)
//   fill     = (fillRatio - minFillRatio) / (1 - minFillRatio)  (0..1)
//   clean    = 1 - inkFraction / appliedInkLimit                (0..1)
//   confidence = 0.45 * contrast + 0.35 * fill + 0.20 * clean, capped 0.99
//
// A candidate is [FormFieldCandidate.uncertain] below
// `uncertaintyConfidence`. An empty mask produces an empty detection with
// `pageUncertain == true`; it never hallucinates a field.
//
// Colour independence. The detector has no colour input and no branch on the
// page background source. It classifies a closed thin-framed near-square with
// a 4-20 pt nominal side as a checkbox purely from geometry, exactly for both
// fixtures; a borderless photometric square keeps the legacy 4-20 pt rule.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'form_field_mask.dart';
import 'geometry_detector.dart' show DisplayRect;
import 'raster.dart' show PixelRect;

/// The geometric kind of a detected field.
enum FormFieldKind { text, checkbox }

/// Which evidence supports a candidate.
///
/// [native] marks a direct-structure rectangle supplied by the PDF form
/// metadata; it is not a mask component, and it never replaces a detected
/// field (an overlapping mask candidate wins and the native duplicate is
/// dropped from the inventory).
enum FormFieldCandidateEvidence {
  photometric,
  structural,
  mixed,
  native,

  /// Appended by the post-OCR recall reconstruction stage; never emitted by
  /// the mask detector.
  reconstructed,
}

/// Content-free page outcome token.
enum FormFieldDetectionReason {
  /// At least one candidate survived.
  fieldCandidatesFound,

  /// The mask carried evidence but every component failed a filter.
  noAcceptableCandidates,

  /// The mask carried no evidence at all.
  insufficientEvidence,
}

/// Thresholds for [FormFieldDetector].
final class FormFieldDetectorConfig {
  /// Creates a configuration.
  const FormFieldDetectorConfig({
    this.printMarginPt = 18,
    this.minFieldSidePt = 6,
    this.minCheckboxSidePt = 4,
    this.maxCheckboxSidePt = 20,
    this.maxCheckboxAspect = 1.35,
    this.maxOpenFrameAspect = 1.15,
    this.maxCheckboxFrameThicknessPt = 3,
    this.frameSliverMaxThicknessPt = 3,
    this.frameSliverMaxDepthPt = 6,
    this.checkboxFrameCoverage = 0.8,
    this.minFillRatio = 0.45,
    this.maxFieldAspect = 80,
    this.maxFieldInkFraction = 0.12,
    this.maxCheckboxInkFraction = 0.12,
    this.largeFieldAreaPt2 = 5000,
    this.largeFieldInkThicknessPt = 0.4,
    this.largeFieldMinInkRunsPerRow = 20,
    this.decorativeAreaFraction = 0.25,
    this.overlapIou = 0.5,
    this.nestedContainment = 0.8,
    this.readingOrderRowTolerancePt = 0.5,
    this.uncertaintyConfidence = 0.5,
    this.rejectPrintedGraphicCandidates = true,
    this.printedGraphicMaxAspect = 0.90,
    this.printedGraphicMaxFillRatio = 0.99,
    this.printedGraphicMinInkFraction = 0.02,
    this.printedGraphicMaxAreaPt2 = 3000,
  }) : assert(printMarginPt >= 0),
       assert(minFieldSidePt > 0),
       assert(minCheckboxSidePt > 0),
       assert(maxCheckboxSidePt >= minCheckboxSidePt),
       assert(maxCheckboxAspect >= 1),
       assert(
         maxOpenFrameAspect >= 1 && maxOpenFrameAspect <= maxCheckboxAspect,
       ),
       assert(maxCheckboxFrameThicknessPt > 0),
       assert(frameSliverMaxThicknessPt > 0),
       assert(frameSliverMaxDepthPt > 0),
       assert(checkboxFrameCoverage > 0 && checkboxFrameCoverage <= 1),
       assert(minFillRatio >= 0 && minFillRatio < 1),
       assert(maxFieldAspect >= 1),
       assert(maxFieldInkFraction > 0 && maxFieldInkFraction <= 1),
       assert(maxCheckboxInkFraction > 0 && maxCheckboxInkFraction <= 1),
       assert(largeFieldAreaPt2 > 0),
       assert(largeFieldInkThicknessPt >= 0),
       assert(largeFieldMinInkRunsPerRow >= 0),
       assert(decorativeAreaFraction > 0 && decorativeAreaFraction <= 1),
       assert(overlapIou > 0 && overlapIou <= 1),
       assert(nestedContainment > 0 && nestedContainment <= 1),
       assert(readingOrderRowTolerancePt > 0),
       assert(uncertaintyConfidence >= 0 && uncertaintyConfidence <= 1),
       assert(printedGraphicMaxAspect > 0 && printedGraphicMaxAspect <= 1),
       assert(
         printedGraphicMaxFillRatio > 0 && printedGraphicMaxFillRatio <= 1,
       ),
       assert(
         printedGraphicMinInkFraction >= 0 && printedGraphicMinInkFraction <= 1,
       ),
       assert(printedGraphicMaxAreaPt2 > 0);

  /// Page-edge band inside which an area wholly contained is print margin.
  final double printMarginPt;

  /// Smallest side of a non-checkbox field.
  final double minFieldSidePt;

  /// Smallest side of a checkbox.
  final double minCheckboxSidePt;

  /// Largest side of a checkbox.
  final double maxCheckboxSidePt;

  /// Largest equal-side ratio of a checkbox.
  ///
  /// 1.35 is the documented near-square bound and is kept for borderless
  /// photometric fills and for closed frames: a drawn option square measures
  /// 1.00-1.07 after raster rounding, and a genuine near-square option box at
  /// 1.16-1.35 must not regress.
  final double maxCheckboxAspect;

  /// Largest equal-side ratio of a structural band enclosed by ink on only
  /// some sides (an open table-row gap between rules).
  ///
  /// Such a band is not a drawn square even when its bounding box is
  /// near-square, so it keeps the tighter 1.15 bound. The bound is applied
  /// only when the component carries structural evidence and no photometric
  /// evidence; a borderless photometric fill never takes this branch.
  final double maxOpenFrameAspect;

  /// Largest ink-stroke thickness of a drawn checkbox frame, in points.
  ///
  /// A drawn option square uses a thin rule (0.72 pt on the Wohngeld form; a
  /// 2 pt synthetic painter stroke measures about 2.4 pt after raster
  /// rounding); a printed glyph blob carries the font stroke and is not a
  /// checkbox frame. A 3 pt glyph stroke measures about 3.6 pt and stays
  /// above this cap.
  final double maxCheckboxFrameThicknessPt;

  /// Largest ink-run thickness treated as a border sliver of an enclosing
  /// frame, in points.
  ///
  /// A component's axis-aligned bounding box can cover thin slivers of its own
  /// enclosing frame when the page is slightly rotated. Only border-connected
  /// ink that is line-shaped (its shorter raster run is no thicker than this)
  /// is discounted as frame material; a filled printed bar or glyph block is
  /// thicker and stays interior content.
  final double frameSliverMaxThicknessPt;

  /// Largest distance from the bounding-box border at which border-connected
  /// ink is treated as a frame sliver, in points.
  ///
  /// The bound keeps a thin printed stroke that runs deep into the box from
  /// being discounted as frame material; a real frame sliver hugs the box
  /// border. The rule applies only when the candidate keeps at least
  /// [minFieldSidePt] in both dimensions after this band is removed from both
  /// sides; a smaller candidate (a glyph counter or a tiny printed fragment)
  /// keeps the unmodified ink measurement, so its surrounding printed strokes
  /// still count against the 12 % gate.
  final double frameSliverMaxDepthPt;

  /// Share of each interior side that must be backed by adjacent ink for the
  /// component to be a closed drawn frame.
  ///
  /// For a rectangular hole every side pixel has an ink neighbour, so a drawn
  /// square measures 1.0. A glyph counter's bbox corners lie outside the
  /// counter, so its side coverage stays well below the threshold.
  final double checkboxFrameCoverage;

  /// Smallest fraction of the bounding box that must be filled.
  final double minFillRatio;

  /// Largest aspect ratio (long side / short side) of a field.
  ///
  /// 80 keeps a 479 x 7.1 pt single-line field (the model's minimum value
  /// height) while still rejecting line-like noise.
  final double maxFieldAspect;

  /// Largest interior ink fraction for a text candidate.
  ///
  /// 12 %, the existing model/contract limit (T264 parity), so a field with a
  /// printed placeholder such as `TT.MM.JJJJ` is not rejected.
  final double maxFieldInkFraction;

  /// Largest interior ink fraction for a checkbox (T264 parity).
  final double maxCheckboxInkFraction;

  /// Area at or above which a text-bearing candidate is a printed region
  /// rather than a fillable field, in square points.
  ///
  /// A real large input area (for example a multiline justification field) is
  /// empty in a blank form, so it carries no ink and is unaffected. Title,
  /// header and instruction regions are large and carry printed text; their
  /// ink triggers the large-field test below.
  final double largeFieldAreaPt2;

  /// Mean dark-ink thickness across the full candidate width, in points, at
  /// or above which a large candidate is text-bearing.
  ///
  /// For a candidate of height `h` and interior ink fraction `f`, the mean
  /// thickness is `f * h` (ink area divided by the candidate width). An empty
  /// large field is `0`; a short printed label at one edge measures about
  /// `0.2`; a printed header line measures `0.6` or more. The threshold is a
  /// detector rule calibrated on synthetic fixtures, not an acceptance
  /// threshold.
  final double largeFieldInkThicknessPt;

  /// Minimum number of horizontal dark-ink runs in one raster row for
  /// large-candidate ink to count as text.
  ///
  /// Printed text breaks a row into many short runs (glyph strokes and word
  /// gaps); a solid printed placeholder produces one run per inked row, a
  /// ruling rule one, and a nested frame at most a few. This keeps a large
  /// field with a compact printed placeholder or a nested checkbox while
  /// still rejecting header/instruction text.
  final int largeFieldMinInkRunsPerRow;

  /// Page-area fraction above which a component is a background leak.
  final double decorativeAreaFraction;

  /// IoU at or above which two boxes are the same physical place.
  final double overlapIou;

  /// Containment fraction at or above which one box is nested in another.
  final double nestedContainment;

  /// Row tolerance for the deterministic reading-order sort, in points.
  final double readingOrderRowTolerancePt;

  /// Confidence below which a candidate is flagged uncertain.
  final double uncertaintyConfidence;

  /// Whether a component that is printed matter, not a fillable area, is
  /// dropped before the inventory is frozen.
  ///
  /// The rule is evidence-only: a non-checkbox component that is taller than
  /// wide, carries interior printed ink, is not almost completely white, is
  /// small, and is not a framed table/caption area is a printed symbol,
  /// pictogram counter, margin mark or stamp. It never uses a code point, a
  /// page position, a form id or a fixture constant. Checkbox-shaped
  /// components and native PDF fields are never dropped.
  final bool rejectPrintedGraphicCandidates;

  /// Largest width/height ratio of a printed-graphic candidate.
  final double printedGraphicMaxAspect;

  /// Largest white fill ratio of a printed-graphic candidate.
  final double printedGraphicMaxFillRatio;

  /// Smallest interior ink fraction of a printed-graphic candidate.
  final double printedGraphicMinInkFraction;

  /// Largest area of a printed-graphic candidate, in square points.
  final double printedGraphicMaxAreaPt2;

  /// The production configuration.
  static const FormFieldDetectorConfig production = FormFieldDetectorConfig();
}

/// One detected field rectangle and its measured evidence.
/// Measured evidence of one post-OCR reconstructed writing band.
///
/// The reconstruction stage appends a [FormFieldCandidate] whose only claim is
/// the measured band geometry and the text-role gate result. Confidence stays
/// neutral (0.5) and the candidate is [FormFieldCandidate.uncertain]; a
/// confidence model is a separate scorer-adjacent decision.
final class ReconstructionCandidateEvidence {
  /// Creates a reconstruction evidence record.
  const ReconstructionCandidateEvidence({
    required this.source,
    required this.surface,
    required this.cellRect,
    required this.cellHeightPt,
    required this.bandHeightPt,
    required this.blankRatio,
    required this.bandInkFraction,
    required this.captionBlockId,
    required this.captionText,
    required this.captionRole,
    required this.bandLineRatio,
    required this.accepted,
    required this.gateReason,
  });

  /// Evidence source token; always `post-ocr-reconstruction`.
  final String source;

  /// `table_cell` or `multiline`.
  final String surface;

  /// Enclosing background hole in page display points.
  final DisplayRect cellRect;

  /// Enclosing cell height in points.
  final double cellHeightPt;

  /// Blank writing band height in points.
  final double bandHeightPt;

  /// Blank-band height divided by cell height.
  final double blankRatio;

  /// Ink fraction measured inside the band (1 pt inset).
  final double bandInkFraction;

  /// Deterministic caption block id, or null when no block was selected.
  final String? captionBlockId;

  /// Selected caption block text, or null.
  final String? captionText;

  /// `unit`, `instruction`, `header`, `caption`, or `none`.
  final String captionRole;

  /// Band height divided by the block's median line height, or null.
  final double? bandLineRatio;

  /// Whether the text-role gate accepted this candidate.
  final bool accepted;

  /// Gate reason (`unit-evidence`, `header`, `caption`, `instruction`, ...).
  final String gateReason;

  /// A report-ready summary.
  Map<String, Object?> toJson() => <String, Object?>{
    'source': source,
    'surface': surface,
    'cellRect': <String, double>{
      'x': cellRect.x,
      'y': cellRect.y,
      'width': cellRect.width,
      'height': cellRect.height,
    },
    'cellHeightPt': cellHeightPt,
    'bandHeightPt': bandHeightPt,
    'blankRatio': blankRatio,
    'bandInkFraction': bandInkFraction,
    'captionBlockId': captionBlockId,
    'captionText': captionText,
    'captionRole': captionRole,
    'bandLineRatio': bandLineRatio,
    'accepted': accepted,
    'gateReason': gateReason,
  };
}

final class FormFieldCandidate {
  const FormFieldCandidate._({
    required this.id,
    required this.pageIndex,
    required this.rect,
    required this.normalizedRect,
    required this.kind,
    required this.evidence,
    required this.confidence,
    required this.uncertain,
    required this.fillRatio,
    required this.inkFraction,
    required this.componentAreaPx,
    required this.collapsedDuplicateCount,
    required this.surface,
    this.reconstruction,
  });

  /// Creates an evidence-only reconstructed candidate (post-OCR stage).
  ///
  /// The public constructor is private; this factory is the only way to build
  /// a candidate that is not a mask component. Every measured field comes from
  /// the reconstruction evidence; nothing is invented.
  factory FormFieldCandidate.reconstructed({
    required String id,
    required int pageIndex,
    required DisplayRect rect,
    required DisplayRect normalizedRect,
    required FieldSurface surface,
    required ReconstructionCandidateEvidence reconstruction,
  }) {
    return FormFieldCandidate._(
      id: id,
      pageIndex: pageIndex,
      rect: rect,
      normalizedRect: normalizedRect,
      kind: FormFieldKind.text,
      evidence: FormFieldCandidateEvidence.reconstructed,
      confidence: 0.5,
      uncertain: true,
      fillRatio: 0,
      inkFraction: reconstruction.bandInkFraction,
      componentAreaPx: 0,
      collapsedDuplicateCount: 0,
      surface: surface,
      reconstruction: reconstruction,
    );
  }

  /// Diagnostic reconstruction of one candidate from a serialized report.
  ///
  /// Lab and test replay tools use it to run [FieldTyping] over a captured
  /// production inventory without a raster. Production always builds
  /// candidates through [FormFieldDetector]; [FieldTyping] reads only the id,
  /// page index, kind and rect, so the mask-relative fields take neutral
  /// defaults.
  factory FormFieldCandidate.forDiagnostics({
    required String id,
    required int pageIndex,
    required DisplayRect rect,
    required FormFieldKind kind,
    FormFieldCandidateEvidence evidence = FormFieldCandidateEvidence.structural,
    double confidence = 0.9,
    bool uncertain = false,
    int componentAreaPx = 1,
    FieldSurface surface = FieldSurface.gridCell,
  }) {
    return FormFieldCandidate._(
      id: id,
      pageIndex: pageIndex,
      rect: rect,
      normalizedRect: rect,
      kind: kind,
      evidence: evidence,
      confidence: confidence,
      uncertain: uncertain,
      fillRatio: 1,
      inkFraction: 0,
      componentAreaPx: componentAreaPx,
      collapsedDuplicateCount: 0,
      surface: surface,
    );
  }

  /// Creates a synthetic candidate for deterministic unit tests.
  ///
  /// Production candidates come from [FormFieldDetector.detect]. This
  /// constructor exists so tests of downstream stages (label typing) can
  /// address controlled rectangles without a raster mask; it carries no
  /// detection evidence and is never emitted by the detector.
  factory FormFieldCandidate.synthetic({
    required String id,
    required DisplayRect rect,
    int pageIndex = 0,
    FormFieldKind kind = FormFieldKind.text,
    double pageWidthPt = 595.28,
    double pageHeightPt = 841.89,
  }) {
    return FormFieldCandidate._(
      id: id,
      pageIndex: pageIndex,
      rect: rect,
      normalizedRect: DisplayRect(
        x: rect.x / pageWidthPt,
        y: rect.y / pageHeightPt,
        width: rect.width / pageWidthPt,
        height: rect.height / pageHeightPt,
      ),
      kind: kind,
      evidence: FormFieldCandidateEvidence.structural,
      confidence: 1,
      uncertain: false,
      fillRatio: 1,
      inkFraction: 0,
      componentAreaPx: 0,
      collapsedDuplicateCount: 1,
      surface: FieldSurface.unknown,
    );
  }

  /// Stable id `f_p<page>_<ordinal>` in deterministic reading order.
  final String id;

  /// Zero-based page index.
  final int pageIndex;

  /// Bounding box in page points, rounded to 1/8 pt and inside the page.
  final DisplayRect rect;

  /// The same box normalised by page width and height, each component 0..1.
  final DisplayRect normalizedRect;

  /// Checkbox-sized square or general text-shaped rectangle.
  final FormFieldKind kind;

  /// Mask evidence supporting the component.
  final FormFieldCandidateEvidence evidence;

  /// Documented measured confidence in 0..1.
  final double confidence;

  /// Whether confidence is below the configured uncertainty threshold.
  final bool uncertain;

  /// Component pixels divided by bounding-box pixels, 0..1.
  final double fillRatio;

  /// Dark-ink fraction inside the bounding box, 0..1.
  final double inkFraction;

  /// Component pixel count.
  final int componentAreaPx;

  /// Number of overlapping/nested components collapsed into this one.
  final int collapsedDuplicateCount;

  /// Where the mask component came from (diagnostic; never a suggestion
  /// field).
  final FieldSurface surface;

  /// Measured post-OCR reconstruction evidence, or null for a detector
  /// candidate. Never used by label typing or assembly.
  final ReconstructionCandidateEvidence? reconstruction;

  /// A report-ready summary.
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'pageIndex': pageIndex,
    'kind': kind.name,
    'evidence': evidence.name,
    'surface': surface.name,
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
    'uncertain': uncertain,
    'fillRatio': fillRatio,
    'inkFraction': inkFraction,
    'componentAreaPx': componentAreaPx,
    'collapsedDuplicateCount': collapsedDuplicateCount,
    if (reconstruction != null) 'reconstruction': reconstruction!.toJson(),
  };
}

/// Frozen detection result of one page.
final class FormFieldDetection {
  FormFieldDetection._({
    required this.pageIndex,
    required this.pageWidthPt,
    required this.pageHeightPt,
    required this.reason,
    required this.pageUncertain,
    required this.maskAssessment,
    required this.rejectedComponents,
    required this.rejectedByBorder,
    required this.rejectedByMargin,
    required this.rejectedByDecorative,
    required this.rejectedBySize,
    required this.rejectedByAspect,
    required this.rejectedByFill,
    required this.rejectedByInk,
    required this.rejectedByLargeText,
    required List<FormFieldCandidate> fields,
  }) : fields = List<FormFieldCandidate>.unmodifiable(fields);

  /// Zero-based page index.
  final int pageIndex;

  /// Page width in display points.
  final double pageWidthPt;

  /// Page height in display points.
  final double pageHeightPt;

  /// Content-free page outcome.
  final FormFieldDetectionReason reason;

  /// Whether the page results are explicitly uncertain and need manual work.
  final bool pageUncertain;

  /// The mask evidence this detection was computed from.
  final FormFieldMaskAssessment maskAssessment;

  /// Total components rejected by a filter.
  final int rejectedComponents;

  /// Components rejected because they touch the raster border.
  final int rejectedByBorder;

  /// Components rejected as print margin.
  final int rejectedByMargin;

  /// Components rejected as decorative background.
  final int rejectedByDecorative;

  /// Components rejected by a side minimum.
  final int rejectedBySize;

  /// Components rejected by aspect ratio.
  final int rejectedByAspect;

  /// Components rejected by bounding-box fill.
  final int rejectedByFill;

  /// Components rejected by interior ink.
  final int rejectedByInk;

  /// Large components rejected because their interior ink is text-like.
  final int rejectedByLargeText;

  /// All candidates in deterministic order; frozen.
  final List<FormFieldCandidate> fields;

  /// Candidates classified as checkbox-shaped.
  List<FormFieldCandidate> get checkboxes =>
      List<FormFieldCandidate>.unmodifiable(
        fields.where(
          (FormFieldCandidate field) => field.kind == FormFieldKind.checkbox,
        ),
      );

  /// Candidates classified as text-shaped.
  List<FormFieldCandidate> get textFields =>
      List<FormFieldCandidate>.unmodifiable(
        fields.where(
          (FormFieldCandidate field) => field.kind == FormFieldKind.text,
        ),
      );

  /// A report-ready summary.
  Map<String, Object?> toJson() => <String, Object?>{
    'pageIndex': pageIndex,
    'pageSizePt': <String, double>{
      'width': pageWidthPt,
      'height': pageHeightPt,
    },
    'reason': reason.name,
    'pageUncertain': pageUncertain,
    'maskAssessment': maskAssessment.toJson(),
    'rejected': <String, int>{
      'total': rejectedComponents,
      'border': rejectedByBorder,
      'margin': rejectedByMargin,
      'decorative': rejectedByDecorative,
      'size': rejectedBySize,
      'aspect': rejectedByAspect,
      'fill': rejectedByFill,
      'ink': rejectedByInk,
      'largeText': rejectedByLargeText,
    },
    'fields': <Map<String, Object?>>[
      for (final FormFieldCandidate field in fields) field.toJson(),
    ],
  };
}

/// Stateless, deterministic geometry-first detector over one field mask.
final class FormFieldDetector {
  const FormFieldDetector._();

  /// Outward probe distance for a candidate's surrounding ink, in raster
  /// pixels. A hole component is adjacent to ink by construction, so one
  /// pixel is enough; a wider probe starts counting the curved stroke of a
  /// printed glyph counter as a rectangular frame.
  static const int _frameProbeGapPx = 1;

  /// Smallest component fill ratio of a closed drawn square.
  ///
  /// A printed glyph counter leaves ink in its bounding-box corners and
  /// measures about 0.8; the interior of a drawn square is one solid white
  /// rectangle and measures 1.0.
  static const double _minFramedSquareFill = 0.9;

  /// Detects field candidates for one page mask.
  ///
  /// The same call and the same thresholds are used for coloured and
  /// monochrome pages; there is no colour parameter and no branch on the
  /// background source. The returned list is unmodifiable.
  static FormFieldDetection detect(
    FormFieldMask mask, {
    FormFieldDetectorConfig config = FormFieldDetectorConfig.production,
    Iterable<DisplayRect> nativePdfFields = const <DisplayRect>[],
  }) {
    final int width = mask.widthPx;
    final int height = mask.heightPx;
    final Uint8List maskPixels = mask.pixels;
    final Uint8List provenance = mask.provenance;
    final Uint8List inkPixels = mask.inkPixels;
    final _Labeled labeled = _connectedComponents(maskPixels, width, height);

    final double pixelsPerPtX = width / mask.pageWidthPt;
    final double pixelsPerPtY = height / mask.pageHeightPt;
    final double minPixelsPerPt = math.min(pixelsPerPtX, pixelsPerPtY);
    final double pixelSlackPt = 1 / minPixelsPerPt;
    final int frameSliverThicknessPx = math.max(
      1,
      (config.frameSliverMaxThicknessPt * minPixelsPerPt).round(),
    );
    final int frameSliverDepthPx = math.max(
      1,
      (config.frameSliverMaxDepthPt * minPixelsPerPt).round(),
    );
    // A candidate whose short side is not larger than the two depth bands plus
    // one minimum field side is a glyph counter or a tiny printed fragment,
    // not the interior of an enclosing frame: the band would be the content
    // itself. Such a candidate keeps the unmodified ink measurement.
    final double frameSliverMinSidePt =
        2 * config.frameSliverMaxDepthPt + config.minFieldSidePt;
    final double pageArea = mask.pageWidthPt * mask.pageHeightPt;
    final _RejectionTracker rejected = _RejectionTracker();
    final List<_Measurement> measurements = <_Measurement>[];

    for (final _Component component in labeled.components) {
      final int boxWidthPx = component.widthPx;
      final int boxHeightPx = component.heightPx;
      final int boxAreaPx = boxWidthPx * boxHeightPx;
      final double fillRatio = component.pixelCount / boxAreaPx;

      if (component.minX == 0 ||
          component.minY == 0 ||
          component.maxX == width - 1 ||
          component.maxY == height - 1) {
        rejected.border++;
        continue;
      }

      final double leftPt = component.minX * mask.pageWidthPt / width;
      final double topPt = component.minY * mask.pageHeightPt / height;
      final double rightPt = (component.maxX + 1) * mask.pageWidthPt / width;
      final double bottomPt = (component.maxY + 1) * mask.pageHeightPt / height;
      final double widthPt = rightPt - leftPt;
      final double heightPt = bottomPt - topPt;

      if (leftPt + widthPt <= config.printMarginPt ||
          topPt + heightPt <= config.printMarginPt ||
          leftPt >= mask.pageWidthPt - config.printMarginPt ||
          topPt >= mask.pageHeightPt - config.printMarginPt) {
        rejected.margin++;
        continue;
      }

      if ((widthPt * heightPt) / pageArea >= config.decorativeAreaFraction) {
        rejected.decorative++;
        continue;
      }

      final FieldSurface componentSurface = mask.surfaceAt(
        PixelRect.fromLTRB(
          component.minX,
          component.minY,
          component.maxX + 1,
          component.maxY + 1,
        ),
      );
      // A component's axis-aligned bounding box can cover slivers of its own
      // enclosing frame, in particular when the page is slightly rotated. That
      // frame is not interior printed content. Only border-connected ink that
      // is line-shaped (a thin raster run) and hugs the box border is
      // discounted; a filled printed bar or glyph block touching the border is
      // thicker and stays interior content. A candidate too small to keep a
      // minimum field side after the two depth bands is a printed fragment,
      // not a frame interior, and keeps the unmodified measurement. Native PDF
      // rectangles carry no mask evidence and keep the untouched behavior.
      final bool borderSliverApplies =
          componentSurface != FieldSurface.native &&
          widthPt + pixelSlackPt >= frameSliverMinSidePt &&
          heightPt + pixelSlackPt >= frameSliverMinSidePt;
      final Uint8List borderInk = borderSliverApplies
          ? _borderConnectedInk(
              inkPixels,
              width,
              component,
              maxRunThicknessPx: frameSliverThicknessPx,
              maxBorderDepthPx: frameSliverDepthPx,
            )
          : Uint8List(0);
      int inkCount = 0;
      int maxInkRunsPerRow = 0;
      int photometricPixels = 0;
      int structuralPixels = 0;
      for (int y = component.minY; y <= component.maxY; y++) {
        final int row = y * width;
        bool previousInk = false;
        int rowInkRuns = 0;
        for (int x = component.minX; x <= component.maxX; x++) {
          final int index = row + x;
          // Ink is measured over the whole bounding box, including pixels that
          // are not part of the white component (printed text inside a cell).
          final bool borderConnected =
              borderInk.isNotEmpty &&
              borderInk[(y - component.minY) * component.widthPx +
                      (x - component.minX)] !=
                  0;
          final bool isInk = inkPixels[index] != 0 && !borderConnected;
          if (isInk) {
            inkCount++;
            if (!previousInk) {
              rowInkRuns++;
            }
          }
          previousInk = isInk;
          if (labeled.labels[index] != component.label) {
            continue;
          }
          final int evidenceBits = provenance[index];
          if ((evidenceBits & 1) != 0) {
            photometricPixels++;
          }
          if ((evidenceBits & 2) != 0) {
            structuralPixels++;
          }
        }
        if (rowInkRuns > maxInkRunsPerRow) {
          maxInkRunsPerRow = rowInkRuns;
        }
      }

      final double shortSidePt = math.min(widthPt, heightPt);
      final double longSidePt = math.max(widthPt, heightPt);

      // Drawn option squares are closed thin frames. Their raster interior is
      // narrower than the printed square by one stroke width, so a 4.56 pt
      // square can expose a 3.5 pt interior and miss the 4 pt checkbox floor
      // when only the component is measured. Probe the surrounding ink for a
      // closed, thin frame and use the nominal (path) side for the checkbox
      // gate. A printed glyph blob has a thick stroke and is not a frame.
      final bool probeFrame =
          shortSidePt <= config.maxCheckboxSidePt &&
          longSidePt <=
              config.maxCheckboxSidePt + config.maxCheckboxFrameThicknessPt;
      final _FrameEvidence? frame = probeFrame
          ? _probeFrame(
              inkPixels: inkPixels,
              width: width,
              height: height,
              left: component.minX,
              top: component.minY,
              right: component.maxX,
              bottom: component.maxY,
              pageWidthPt: mask.pageWidthPt,
              pageHeightPt: mask.pageHeightPt,
            )
          : null;
      final bool frameClosed =
          frame != null && frame.minCoverage >= config.checkboxFrameCoverage;
      final bool frameThin =
          frame == null ||
          frame.maxThicknessPt <= config.maxCheckboxFrameThicknessPt;
      // A structural component bounded by ink on only some sides is a band
      // between rules (an open table-row gap), not a drawn square. It keeps
      // the tighter open-frame aspect bound; borderless photometric fills and
      // closed frames keep the documented 1.35 near-square bound.
      final bool framePartial =
          frame != null && !frameClosed && frame.maxCoverage >= 0.5;
      final bool structuralOnly =
          photometricPixels == 0 && structuralPixels > 0;
      final double aspectLimit = framePartial && structuralOnly
          ? config.maxOpenFrameAspect
          : config.maxCheckboxAspect;
      final double nominalWidthPt = frameClosed
          ? widthPt + (frame.leftThicknessPt + frame.rightThicknessPt) / 2
          : widthPt;
      final double nominalHeightPt = frameClosed
          ? heightPt + (frame.topThicknessPt + frame.bottomThicknessPt) / 2
          : heightPt;
      final double nominalShortSidePt = math.min(
        nominalWidthPt,
        nominalHeightPt,
      );
      final double nominalLongSidePt = math.max(
        nominalWidthPt,
        nominalHeightPt,
      );
      final bool checkboxShaped =
          frameThin &&
          nominalShortSidePt + pixelSlackPt >= config.minCheckboxSidePt &&
          nominalLongSidePt - pixelSlackPt <= config.maxCheckboxSidePt &&
          nominalLongSidePt / nominalShortSidePt <= aspectLimit &&
          fillRatio >= config.minFillRatio &&
          (!frameClosed || fillRatio >= _minFramedSquareFill);
      // A recovered square (interior below the 4 pt floor, nominal drawn side
      // at or above it) reports the nominal drawn rect: the interior alone
      // cannot hold a checkbox value under the model's 4 pt minimum. The
      // pixel-slack term is not used here because the *emitted* rect must
      // itself satisfy the 4 pt admission rule.
      final bool recoverFrameRect =
          checkboxShaped &&
          frameClosed &&
          shortSidePt < config.minCheckboxSidePt &&
          nominalShortSidePt >= config.minCheckboxSidePt;
      final double appliedShortSidePt = checkboxShaped && frameClosed
          ? nominalShortSidePt
          : shortSidePt;
      final double appliedLongSidePt = checkboxShaped && frameClosed
          ? nominalLongSidePt
          : longSidePt;
      final double minimumSidePt = checkboxShaped
          ? config.minCheckboxSidePt
          : config.minFieldSidePt;
      if (appliedShortSidePt + pixelSlackPt < minimumSidePt) {
        rejected.size++;
        continue;
      }
      if (appliedLongSidePt / appliedShortSidePt > config.maxFieldAspect) {
        rejected.aspect++;
        continue;
      }
      if (fillRatio < config.minFillRatio) {
        rejected.fill++;
        continue;
      }

      // The nominal drawn square is the interior expanded by half the measured
      // stroke on each side, which is the printed path rectangle. It is only
      // reported for a recovered square; every other candidate keeps its
      // interior rectangle unchanged.
      final double emittedLeftPt = recoverFrameRect
          ? leftPt - frame.leftThicknessPt / 2
          : leftPt;
      final double emittedTopPt = recoverFrameRect
          ? topPt - frame.topThicknessPt / 2
          : topPt;
      final double emittedRightPt = recoverFrameRect
          ? rightPt + frame.rightThicknessPt / 2
          : rightPt;
      final double emittedBottomPt = recoverFrameRect
          ? bottomPt + frame.bottomThicknessPt / 2
          : bottomPt;
      final double emittedWidthPt = emittedRightPt - emittedLeftPt;
      final double emittedHeightPt = emittedBottomPt - emittedTopPt;
      final double inkFraction = inkCount / boxAreaPx;
      final double appliedInkLimit = checkboxShaped
          ? config.maxCheckboxInkFraction
          : config.maxFieldInkFraction;
      if (inkFraction > appliedInkLimit) {
        rejected.ink++;
        continue;
      }
      // A large, text-bearing region is a title/header/instruction area, not
      // a fillable field. The ink thickness is the interior ink area divided
      // by the candidate width (`inkFraction * heightPt`). Text-like ink
      // carries many horizontal runs in one raster row, which keeps a large
      // field carrying a compact printed placeholder (one run per inked row)
      // or a nested checkbox frame. Empty large fields and short edge labels
      // stay below the thickness floor; small date masks and checkboxes stay
      // below the area floor.
      final bool largeTextBearing =
          emittedWidthPt * emittedHeightPt >= config.largeFieldAreaPt2 &&
          inkFraction * emittedHeightPt >= config.largeFieldInkThicknessPt &&
          maxInkRunsPerRow >= config.largeFieldMinInkRunsPerRow;
      if (largeTextBearing) {
        rejected.largeText++;
        continue;
      }

      final FormFieldCandidateEvidence evidence;
      if (photometricPixels > 0 && structuralPixels > 0) {
        evidence = FormFieldCandidateEvidence.mixed;
      } else if (photometricPixels > 0) {
        evidence = FormFieldCandidateEvidence.photometric;
      } else {
        evidence = FormFieldCandidateEvidence.structural;
      }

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
          (0.45 * mask.assessment.contrast + 0.35 * fillTerm + 0.20 * cleanTerm)
              .clamp(0.0, 0.99);

      // Surface provenance is recorded once per component from the compact
      // region list; it is diagnostic and never changes a threshold.
      final FieldSurface surface = mask.surfaceAt(
        PixelRect.fromLTRB(
          component.minX,
          component.minY,
          component.maxX + 1,
          component.maxY + 1,
        ),
      );
      measurements.add(
        _Measurement(
          leftPt: emittedLeftPt,
          topPt: emittedTopPt,
          rightPt: emittedRightPt,
          bottomPt: emittedBottomPt,
          widthPt: emittedWidthPt,
          heightPt: emittedHeightPt,
          kind: checkboxShaped ? FormFieldKind.checkbox : FormFieldKind.text,
          evidence: evidence,
          confidence: confidence,
          fillRatio: fillRatio,
          inkFraction: inkFraction,
          componentAreaPx: component.pixelCount,
          scanOrder: component.label,
          uncertain: confidence < config.uncertaintyConfidence,
          surface: surface,
        ),
      );
    }

    final List<_Measurement> survivors = _collapseDuplicates(
      measurements,
      config,
    );
    // Native PDF field metadata is reliable direct structure: it is appended
    // to the frozen inventory, never used as a fallback and never allowed to
    // remove a mask candidate. A native rectangle that duplicates a detected
    // field is dropped; the mask instance wins because its geometry and
    // evidence are measured from the same render.
    int nativeOrder = 0;
    for (final DisplayRect native in nativePdfFields) {
      _validateNativeRect(native, mask.pageWidthPt, mask.pageHeightPt);
      final _Measurement nativeMeasurement = _nativeMeasurement(
        native,
        scanOrder: measurements.length + nativeOrder,
      );
      final bool duplicatesDetected = survivors.any(
        (_Measurement detected) => _nativeOverlaps(detected, nativeMeasurement),
      );
      if (!duplicatesDetected) {
        survivors.add(nativeMeasurement);
      }
      nativeOrder++;
    }
    if (config.rejectPrintedGraphicCandidates) {
      survivors.removeWhere(
        (_Measurement measurement) => _isPrintedGraphic(measurement, config),
      );
    }
    survivors.sort((_Measurement a, _Measurement b) {
      return _compareMeasurements(a, b, config);
    });
    final List<FormFieldCandidate> candidates = <FormFieldCandidate>[
      for (int i = 0; i < survivors.length; i++)
        survivors[i].toCandidate(
          id: 'f_p${mask.pageIndex}_${(i + 1).toString().padLeft(4, '0')}',
          pageIndex: mask.pageIndex,
          pageWidthPt: mask.pageWidthPt,
          pageHeightPt: mask.pageHeightPt,
        ),
    ];

    final FormFieldDetectionReason reason;
    if (candidates.isEmpty) {
      reason = mask.assessment.isInsufficientEvidence
          ? FormFieldDetectionReason.insufficientEvidence
          : FormFieldDetectionReason.noAcceptableCandidates;
    } else {
      reason = FormFieldDetectionReason.fieldCandidatesFound;
    }
    final bool anyCertain = candidates.any(
      (FormFieldCandidate candidate) => !candidate.uncertain,
    );
    final bool ambiguousBackground =
        mask.assessment.backgroundSource == FormFieldBackgroundSource.ambiguous;
    final bool pageUncertain =
        reason != FormFieldDetectionReason.fieldCandidatesFound ||
        !anyCertain ||
        ambiguousBackground;

    return FormFieldDetection._(
      pageIndex: mask.pageIndex,
      pageWidthPt: mask.pageWidthPt,
      pageHeightPt: mask.pageHeightPt,
      reason: reason,
      pageUncertain: pageUncertain,
      maskAssessment: mask.assessment,
      rejectedComponents: rejected.total,
      rejectedByBorder: rejected.border,
      rejectedByMargin: rejected.margin,
      rejectedByDecorative: rejected.decorative,
      rejectedBySize: rejected.size,
      rejectedByAspect: rejected.aspect,
      rejectedByFill: rejected.fill,
      rejectedByInk: rejected.ink,
      rejectedByLargeText: rejected.largeText,
      fields: candidates,
    );
  }

  /// Rounds one length to the nearest 1/8 pt (ties away from zero).
  static double roundToEighth(double value) => (value * 8).round() / 8;

  /// Maps a display-space rectangle to the half-open pixel span it touches.
  ///
  /// This delegates to the mask builder so the detector and the mask share one
  /// coordinate contract.
  static PixelRect pixelRectForDisplayRect({
    required DisplayRect rect,
    required int widthPx,
    required int heightPx,
    required double pageWidthPt,
    required double pageHeightPt,
  }) {
    return FormFieldMaskBuilder.pixelRectForDisplayRect(
      rect: rect,
      widthPx: widthPx,
      heightPx: heightPx,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
    );
  }

  /// Maps one half-open pixel span back to display-space points.
  static DisplayRect displayRectForPixelRect({
    required PixelRect rect,
    required int widthPx,
    required int heightPx,
    required double pageWidthPt,
    required double pageHeightPt,
  }) {
    return FormFieldMaskBuilder.displayRectForPixelRect(
      rect: rect,
      widthPx: widthPx,
      heightPx: heightPx,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
    );
  }

  static void _validateNativeRect(
    DisplayRect rect,
    double pageWidthPt,
    double pageHeightPt,
  ) {
    const double epsilon = 1e-6;
    if (!rect.x.isFinite ||
        !rect.y.isFinite ||
        !rect.width.isFinite ||
        !rect.height.isFinite ||
        rect.width <= 0 ||
        rect.height <= 0 ||
        rect.x < -epsilon ||
        rect.y < -epsilon ||
        rect.x + rect.width > pageWidthPt + epsilon ||
        rect.y + rect.height > pageHeightPt + epsilon) {
      throw ArgumentError('native PDF field rect must be inside the page');
    }
  }

  /// Whether [measurement] is printed matter rather than a fillable area.
  ///
  /// Calibrated on the T403 production inventory and cross-checked against
  /// Bafoeg/Buergergeld native widgets: every genuine non-checkbox field is
  /// wider than tall, and an empty field is almost pure white. Printed symbol
  /// counters and rotated stamps are narrow, carry printed ink and are not
  /// pure white. Framed table cells and caption bands are preserved because a
  /// printed date/number mask may sit inside them; checkboxes and native PDF
  /// fields are never filtered.
  static bool _isPrintedGraphic(
    _Measurement measurement,
    FormFieldDetectorConfig config,
  ) {
    if (measurement.kind == FormFieldKind.checkbox) {
      return false;
    }
    if (measurement.evidence == FormFieldCandidateEvidence.native) {
      return false;
    }
    switch (measurement.surface) {
      case FieldSurface.gridCell:
      case FieldSurface.bottomCaption:
      case FieldSurface.native:
      case FieldSurface.reconstructedTableCell:
      case FieldSurface.reconstructedMultiline:
        return false;
      case FieldSurface.photometric:
      case FieldSurface.hole:
      case FieldSurface.underlineBand:
      case FieldSurface.whitespaceBand:
      case FieldSurface.openFrame:
      case FieldSurface.unknown:
        break;
    }
    if (measurement.widthPt <= 0 || measurement.heightPt <= 0) {
      return false;
    }
    final double aspect = measurement.widthPt / measurement.heightPt;
    return aspect < config.printedGraphicMaxAspect &&
        measurement.fillRatio < config.printedGraphicMaxFillRatio &&
        measurement.inkFraction > config.printedGraphicMinInkFraction &&
        measurement.widthPt * measurement.heightPt <
            config.printedGraphicMaxAreaPt2;
  }

  static _Measurement _nativeMeasurement(
    DisplayRect rect, {
    required int scanOrder,
  }) {
    final double shortSide = math.min(rect.width, rect.height);
    final double longSide = math.max(rect.width, rect.height);
    final bool checkbox =
        shortSide >= 4 && longSide <= 20 && longSide / shortSide <= 1.35;
    return _Measurement(
      leftPt: rect.x,
      topPt: rect.y,
      rightPt: rect.x + rect.width,
      bottomPt: rect.y + rect.height,
      widthPt: rect.width,
      heightPt: rect.height,
      kind: checkbox ? FormFieldKind.checkbox : FormFieldKind.text,
      evidence: FormFieldCandidateEvidence.native,
      confidence: 1.0,
      fillRatio: 1.0,
      inkFraction: 0,
      componentAreaPx: 0,
      scanOrder: scanOrder,
      uncertain: false,
      surface: FieldSurface.native,
    );
  }

  /// Marks ink pixels inside [component]'s bounding box that are frame
  /// material, not interior content.
  ///
  /// A rotated enclosing frame contributes slivers to an axis-aligned box.
  /// Those slivers are line-shaped and hug the box border, whereas printed
  /// content is either away from the border or thicker than a stroke. A pixel
  /// is eligible only when both hold:
  ///
  /// * its shorter raster run (horizontal or vertical, measured inside the
  ///   box) is at most [maxRunThicknessPx] - a stroke, not a filled bar or a
  ///   glyph block, and
  /// * it lies within [maxBorderDepthPx] of the nearest box side.
  ///
  /// Eligible pixels 4-connected to the box border are marked. Ink that is
  /// connected to the frame but fails either test (a printed bar touching the
  /// stroke) stays interior content and keeps the ink gate meaningful.
  static Uint8List _borderConnectedInk(
    Uint8List ink,
    int width,
    _Component component, {
    required int maxRunThicknessPx,
    required int maxBorderDepthPx,
  }) {
    final int boxWidth = component.widthPx;
    final int boxHeight = component.heightPx;
    final int boxArea = boxWidth * boxHeight;
    final Uint8List eligible = Uint8List(boxArea);
    final Uint16List horizontalRun = Uint16List(boxArea);

    int sourceAt(int x, int y) =>
        (component.minY + y) * width + component.minX + x;

    for (int y = 0; y < boxHeight; y++) {
      int x = 0;
      while (x < boxWidth) {
        if (ink[sourceAt(x, y)] == 0) {
          x++;
          continue;
        }
        final int start = x;
        while (x < boxWidth && ink[sourceAt(x, y)] != 0) {
          x++;
        }
        final int run = x - start;
        for (int i = start; i < x; i++) {
          horizontalRun[y * boxWidth + i] = run;
        }
      }
    }

    for (int x = 0; x < boxWidth; x++) {
      final int depthFromSides = math.min(x, boxWidth - 1 - x);
      int y = 0;
      while (y < boxHeight) {
        if (ink[sourceAt(x, y)] == 0) {
          y++;
          continue;
        }
        final int start = y;
        while (y < boxHeight && ink[sourceAt(x, y)] != 0) {
          y++;
        }
        final int run = y - start;
        for (int i = start; i < y; i++) {
          final int local = i * boxWidth + x;
          final int thickness = math.min(horizontalRun[local], run);
          if (thickness > maxRunThicknessPx) {
            continue;
          }
          final int depth = math.min(
            depthFromSides,
            math.min(i, boxHeight - 1 - i),
          );
          if (depth <= maxBorderDepthPx) {
            eligible[local] = 1;
          }
        }
      }
    }

    final Uint8List marked = Uint8List(boxArea);
    final Int32List stack = Int32List(boxArea);
    int top = 0;

    void push(int x, int y) {
      if (x < 0 || y < 0 || x >= boxWidth || y >= boxHeight) {
        return;
      }
      final int local = y * boxWidth + x;
      if (marked[local] != 0 || eligible[local] == 0) {
        return;
      }
      marked[local] = 1;
      stack[top++] = local;
    }

    for (int x = 0; x < boxWidth; x++) {
      push(x, 0);
      push(x, boxHeight - 1);
    }
    for (int y = 0; y < boxHeight; y++) {
      push(0, y);
      push(boxWidth - 1, y);
    }
    while (top > 0) {
      final int local = stack[--top];
      final int x = local % boxWidth;
      final int y = local ~/ boxWidth;
      push(x - 1, y);
      push(x + 1, y);
      push(x, y - 1);
      push(x, y + 1);
    }
    return marked;
  }

  static bool _nativeOverlaps(_Measurement a, _Measurement b) {
    final double intersectionLeft = math.max(a.leftPt, b.leftPt);
    final double intersectionTop = math.max(a.topPt, b.topPt);
    final double intersectionRight = math.min(a.rightPt, b.rightPt);
    final double intersectionBottom = math.min(a.bottomPt, b.bottomPt);
    final double width = intersectionRight - intersectionLeft;
    final double height = intersectionBottom - intersectionTop;
    if (width <= 0 || height <= 0) {
      return false;
    }
    final double intersection = width * height;
    final double union =
        a.widthPt * a.heightPt + b.widthPt * b.heightPt - intersection;
    return union > 0 && intersection / union >= 0.5;
  }

  static List<_Measurement> _collapseDuplicates(
    List<_Measurement> measurements,
    FormFieldDetectorConfig config,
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
        return a.scanOrder.compareTo(b.scanOrder);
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
    FormFieldDetectorConfig config,
  ) {
    final double intersectionLeft = math.max(a.leftPt, b.leftPt);
    final double intersectionTop = math.max(a.topPt, b.topPt);
    final double intersectionRight = math.min(a.rightPt, b.rightPt);
    final double intersectionBottom = math.min(a.bottomPt, b.bottomPt);
    final double width = intersectionRight - intersectionLeft;
    final double height = intersectionBottom - intersectionTop;
    if (width <= 0 || height <= 0) {
      return false;
    }
    final double intersection = width * height;
    final double areaA = a.widthPt * a.heightPt;
    final double areaB = b.widthPt * b.heightPt;
    final double union = areaA + areaB - intersection;
    final double smaller = math.min(areaA, areaB);
    final double larger = math.max(areaA, areaB);
    // Distinct components at very different scales are distinct fields: a
    // checkbox inside a framed section must not be collapsed into the section.
    if (smaller / larger < 0.5) {
      return false;
    }
    if (intersection / union >= config.overlapIou) {
      return true;
    }
    return intersection / smaller >= config.nestedContainment;
  }

  static int _compareMeasurements(
    _Measurement a,
    _Measurement b,
    FormFieldDetectorConfig config,
  ) {
    final double tolerance = config.readingOrderRowTolerancePt;
    int result = (a.topPt / tolerance).round().compareTo(
      (b.topPt / tolerance).round(),
    );
    if (result != 0) {
      return result;
    }
    result = (a.leftPt / tolerance).round().compareTo(
      (b.leftPt / tolerance).round(),
    );
    if (result != 0) {
      return result;
    }
    result = a.topPt.compareTo(b.topPt);
    if (result != 0) {
      return result;
    }
    result = a.leftPt.compareTo(b.leftPt);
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

  static _Labeled _connectedComponents(Uint8List mask, int width, int height) {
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
    return _Labeled(labels, components);
  }

  /// Measures the ink frame directly around a component's bounding box.
  ///
  /// A drawn option square is a closed thin frame: every side of its raster
  /// interior has ink immediately outside. Coverage counts the share of each
  /// side backed by ink within [_frameProbeGapPx]; thickness counts the
  /// contiguous ink run at the side midpoint. A glyph counter is curved, so
  /// its bounding-box corners are not backed by ink and its coverage falls
  /// below a closed frame. Pure and deterministic.
  static _FrameEvidence _probeFrame({
    required Uint8List inkPixels,
    required int width,
    required int height,
    required int left,
    required int top,
    required int right,
    required int bottom,
    required double pageWidthPt,
    required double pageHeightPt,
  }) {
    bool isInk(int x, int y) =>
        x >= 0 &&
        y >= 0 &&
        x < width &&
        y < height &&
        inkPixels[y * width + x] != 0;

    double coverage(bool horizontal, bool before, int fixed, int from, int to) {
      int samples = 0;
      int backed = 0;
      for (int at = from; at <= to; at++) {
        samples++;
        for (int gap = 1; gap <= _frameProbeGapPx; gap++) {
          final int other = before ? fixed - gap : fixed + gap;
          if (horizontal ? isInk(at, other) : isInk(other, at)) {
            backed++;
            break;
          }
        }
      }
      return samples == 0 ? 0 : backed / samples;
    }

    int thicknessPx(bool horizontal, bool before, int fixed, int at) {
      int start = -1;
      for (int gap = 1; gap <= _frameProbeGapPx; gap++) {
        final int other = before ? fixed - gap : fixed + gap;
        if (horizontal ? isInk(at, other) : isInk(other, at)) {
          start = other;
          break;
        }
      }
      if (start < 0) {
        return 0;
      }
      int count = 0;
      int other = start;
      final int step = before ? -1 : 1;
      while (horizontal ? isInk(at, other) : isInk(other, at)) {
        count++;
        other += step;
      }
      return count;
    }

    final int midX = (left + right) ~/ 2;
    final int midY = (top + bottom) ~/ 2;
    final double pixelsPerPtX = width / pageWidthPt;
    final double pixelsPerPtY = height / pageHeightPt;
    return _FrameEvidence(
      topCoverage: coverage(true, true, top, left, right),
      bottomCoverage: coverage(true, false, bottom, left, right),
      leftCoverage: coverage(false, true, left, top, bottom),
      rightCoverage: coverage(false, false, right, top, bottom),
      topThicknessPt: thicknessPx(true, true, top, midX) / pixelsPerPtY,
      bottomThicknessPt: thicknessPx(true, false, bottom, midX) / pixelsPerPtY,
      leftThicknessPt: thicknessPx(false, true, left, midY) / pixelsPerPtX,
      rightThicknessPt: thicknessPx(false, false, right, midY) / pixelsPerPtX,
    );
  }
}

/// Measured thin-frame evidence around one component bounding box.
final class _FrameEvidence {
  const _FrameEvidence({
    required this.topCoverage,
    required this.bottomCoverage,
    required this.leftCoverage,
    required this.rightCoverage,
    required this.topThicknessPt,
    required this.bottomThicknessPt,
    required this.leftThicknessPt,
    required this.rightThicknessPt,
  });

  final double topCoverage;
  final double bottomCoverage;
  final double leftCoverage;
  final double rightCoverage;
  final double topThicknessPt;
  final double bottomThicknessPt;
  final double leftThicknessPt;
  final double rightThicknessPt;

  /// Strongest side coverage; a band bounded by rules top and bottom measures
  /// 1.0 here while [minCoverage] stays 0.
  double get maxCoverage {
    double value = topCoverage;
    if (bottomCoverage > value) {
      value = bottomCoverage;
    }
    if (leftCoverage > value) {
      value = leftCoverage;
    }
    if (rightCoverage > value) {
      value = rightCoverage;
    }
    return value;
  }

  /// Weakest side coverage; a closed rectangular frame measures 1.0.
  double get minCoverage {
    double value = topCoverage;
    if (bottomCoverage < value) {
      value = bottomCoverage;
    }
    if (leftCoverage < value) {
      value = leftCoverage;
    }
    if (rightCoverage < value) {
      value = rightCoverage;
    }
    return value;
  }

  /// Thickest measured side stroke; a printed glyph stroke exceeds a drawn
  /// option square's thin rule.
  double get maxThicknessPt {
    double value = topThicknessPt;
    if (bottomThicknessPt > value) {
      value = bottomThicknessPt;
    }
    if (leftThicknessPt > value) {
      value = leftThicknessPt;
    }
    if (rightThicknessPt > value) {
      value = rightThicknessPt;
    }
    return value;
  }
}

final class _Labeled {
  const _Labeled(this.labels, this.components);

  final Int32List labels;
  final List<_Component> components;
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

final class _RejectionTracker {
  int border = 0;
  int margin = 0;
  int decorative = 0;
  int size = 0;
  int aspect = 0;
  int fill = 0;
  int ink = 0;
  int largeText = 0;

  int get total =>
      border + margin + decorative + size + aspect + fill + ink + largeText;
}

final class _Measurement {
  _Measurement({
    required this.leftPt,
    required this.topPt,
    required this.rightPt,
    required this.bottomPt,
    required this.widthPt,
    required this.heightPt,
    required this.kind,
    required this.evidence,
    required this.confidence,
    required this.fillRatio,
    required this.inkFraction,
    required this.componentAreaPx,
    required this.scanOrder,
    required this.uncertain,
    required this.surface,
  });

  final double leftPt;
  final double topPt;
  final double rightPt;
  final double bottomPt;
  final double widthPt;
  final double heightPt;
  final FormFieldKind kind;
  final FormFieldCandidateEvidence evidence;
  final double confidence;
  final double fillRatio;
  final double inkFraction;
  final int componentAreaPx;
  final int scanOrder;
  final bool uncertain;
  final FieldSurface surface;
  int collapsedDuplicateCount = 0;

  FormFieldCandidate toCandidate({
    required String id,
    required int pageIndex,
    required double pageWidthPt,
    required double pageHeightPt,
  }) {
    final double roundedLeft = FormFieldDetector.roundToEighth(leftPt);
    final double roundedTop = FormFieldDetector.roundToEighth(topPt);
    final double roundedRight = FormFieldDetector.roundToEighth(rightPt);
    final double roundedBottom = FormFieldDetector.roundToEighth(bottomPt);
    final double pageMaxX = (pageWidthPt * 8).floor() / 8;
    final double pageMaxY = (pageHeightPt * 8).floor() / 8;
    double x = math.min(roundedLeft, pageMaxX);
    double y = math.min(roundedTop, pageMaxY);
    double width = roundedRight - roundedLeft;
    double height = roundedBottom - roundedTop;
    if (pageMaxX - x < 0.125) {
      x = math.max(0, pageMaxX - 0.125);
    }
    if (pageMaxY - y < 0.125) {
      y = math.max(0, pageMaxY - 0.125);
    }
    width = math.max(0.125, math.min(width, pageMaxX - x));
    height = math.max(0.125, math.min(height, pageMaxY - y));
    return FormFieldCandidate._(
      id: id,
      pageIndex: pageIndex,
      rect: DisplayRect(x: x, y: y, width: width, height: height),
      normalizedRect: DisplayRect(
        x: x / pageWidthPt,
        y: y / pageHeightPt,
        width: width / pageWidthPt,
        height: height / pageHeightPt,
      ),
      kind: kind,
      evidence: evidence,
      confidence: confidence,
      uncertain: uncertain,
      fillRatio: fillRatio,
      inkFraction: inkFraction,
      componentAreaPx: componentAreaPx,
      collapsedDuplicateCount: collapsedDuplicateCount,
      surface: surface,
    );
  }
}

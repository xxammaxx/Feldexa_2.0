// Deterministic label assignment and typing for the colour field path
// (Issue #389, PASS C).
//
// Scope. PASS A (`color_field_inventory.dart`) finds light fillable areas and
// freezes them with stable ids. PASS B (`color_text_mask.dart`) removes the
// field interiors from the original rendering so the existing on-device OCR
// can read the labels around them. This pass takes those two artefacts and
// assigns each frozen candidate a label and a type. It is additive: it does
// not change PASS A, PASS B, `type_inference.dart`, the existing gray
// pipeline, the ports, or the app. There is no I/O, no clock, no random
// source, no locale-dependent collation, no OCR call, and no new dependency.
// In particular this library has no `feldexa_ports` dependency (the package
// boundary test enforces that).
//
// Inputs. [ColorFieldInventory] from PASS A for one page and a list of
// [ColorTextObservation] values. An observation is the value-side stand-in for
// one OCR box produced from the PASS B mask: page index, page-point rectangle,
// text, confidence, and a mask-source token. Tests inject the text; this
// library never runs OCR and never constructs a port DTO. Observations are
// validated (page identity, confidence, rectangle inside the page) with
// content-free [ArgumentError]s; the text is never echoed.
//
// Label candidate. An observation is a *candidate label* for a field when
//  * its trimmed text is non-empty and its confidence is at least
//    [ColorFieldTypingConfig.minLabelConfidence] (0.5, the existing contract
//    threshold);
//  * it is not a bare printed date mask (`TT.MM.JJJJ`). A mask is evidence,
//    not a label; it may type a field through the own-label-block rule below;
//  * it is not printed inside the field. A line whose centre lies in the field
//    or whose area is more than half inside it is field content, not a label.
//
// Geometry. All coordinates are page display-space points; nothing is
// converted to pixels. A candidate label is classified into the first
// applicable position, in the design's preference order:
//  1. `left`: the label's right edge is at or before the field's left edge
//     (within [ColorFieldTypingConfig.rowTolerancePt]) and the two boxes share
//     at least [ColorFieldTypingConfig.rowOverlapFraction] of the shorter
//     height. The gap is deliberately not distance-capped: a label column is
//     separated from the field column by the label's own length, so the gap
//     says nothing about ownership (the T263 same-row rule).
//  2. `above`: the label's bottom edge is at or before the field's top edge
//     and the boxes share at least
//     [ColorFieldTypingConfig.columnOverlapFraction] of the narrower width.
//     The vertical gap must not exceed
//     [ColorFieldTypingConfig.maxGapHeightFactor] times the taller of the two
//     boxes. The threshold is relative to field height/line spacing, never a
//     pixel constant.
//  3. `right`: only for checkbox-kind candidates (the design allows a checkbox
//     label to its right); the field's right edge is at or before the label's
//     left edge and the boxes share the row overlap fraction.
//  4. `below`: the label's top edge is at or after the field's bottom edge,
//     the boxes share the column overlap fraction, and the vertical gap is
//     within the same relative threshold. This is the last choice.
//
// Checkbox orientation (T402). For a checkbox-kind candidate `right` is tried
// before `left`: the printed label of a checkbox stands to its right, while a
// same-row box to the left of a checkbox is the right-hand label of the
// preceding cell (the sf-006 `Barzahlung`/`Überweisung`/`Lastschrift` row
// shifted one cell left before this rule). A checkbox with no right-hand label
// still takes its left label; every other kind keeps the strict order above.
//
// Ranking and tie-break. Position priority is strict (left before above
// before right before below, with the checkbox right-before-left exception),
// so a field's left label wins over a heading above it. Within one position
// the order is a total order on score (descending), gap (ascending), label y,
// label x, trimmed text, label width, label height, confidence (descending).
// Input list order is never a tie-breaker, so replaying the same observations
// in another order gives the same assignment.
//
// Ambiguity. A field with two plausible labels is marked
// [ColorFieldAssignment.ambiguousLabel] when the top two labels share the
// selected position class and their scores differ by at most
// [ColorFieldTypingConfig.ambiguityScoreMargin], or when two labels in the
// selected position class force contradictory semantics (for example `date`
// and `number`). A label in a lower-priority position class does not compete:
// strict position priority already decided which label the field owns, so an
// unrelated heading above or a neighbouring row below cannot demote the
// owned label's type (T402: `Betrag`, `Unterschrift` and the checkbox row).
// The assignment confidence is multiplied by
// [ColorFieldTypingConfig.ambiguousConfidenceFactor] (0.5). The type stays
// conservative: contradictory same-position semantics never force `date`,
// `number`, or `signature`; a text-shaped field stays `text` and a checkbox
// stays `checkbox`. The best label is still reported deterministically, so the
// review flag is the signal and there is no silent guess.
//
// Label ownership. A printed label belongs to exactly one field. When several
// fields select the same best observation, only the highest-ranked field by the
// documented total order above (position class first, then score and the rest)
// keeps it, with input order as the last resort; the others stay unlabelled
// instead of silently taking their second-best label. The documented exception
// is an explicit checkbox row/column group: checkboxes that overlap each other
// on one axis may share one label. A label is never duplicated onto unrelated
// fields.
//
// Typing. Only the matched (owned) label text is classified, using the §3.1
// lexicon v1 through `SuggestionSchema.keywordLexiconV1` and the keyword→type
// truth through `TypeInference.forcedTypeForKey`, so the keyword table is not
// restated here. The §3.2 precedence is:
//  1. checkbox-kind candidate → `checkbox` (geometry, no semantics needed);
//  2. a forced keyword type: `date`, `number`, `text` (numeric-looking or
//     date-guarded), `signature`. The keyword class wins over geometry and
//     over a date mask in the same label block, exactly as §3.2 orders steps
//     2, 3 and 4: `Betrag` on a masked row stays `number`, `Unterschrift`
//     stays `signature`, `PLZ` stays `text`; the mask then only contributes
//     `date_context`;
//  3. geometry (T402): a non-checkbox field at least 2.2 × the page's
//     single-line reference height and at least 80 pt wide → `multiline`,
//     but only when no keyword class above typed the field (the §3.2
//     geometry rule; the reference is the lower median height of credible
//     OCR lines, so `Bemerkung` on an 80 pt block becomes `multiline`);
//  4. a credible date mask that belongs to the field's own label block (see
//     below) → `date`, but only when no keyword class or geometry above typed
//     the field;
//  5. neutral or unmatched label text → `text`;
//  6. no evidence at all → no type (`null`, untyped), never a guess.
// The date-guard keys `monat`, `zeitraum`, `von`, `bis` suppress a date
// keyword that appears in the same label, exactly as §3.2 requires.
//
// Own-label date mask (#335, T389H). A printed `TT.MM.JJJJ` types a field as
// `date` only when it belongs to the field's own label block:
//  * the selected label text itself carries the mask; or
//  * a mask observation's row overlaps the field's row (the mask is printed
//    inside the field or beside it on the field's own row); or
//  * a mask observation shares the selected label's line and horizontally
//    covers the field's column (the mask is printed next to the field's label
//    above or below the field).
// A mask on a neighbouring row is that row's mask. On `sf-001` the
// `TT.MM.JJJJ` beside `Geburtsdatum` sits 21.25 pt below `Vorname` and 20.1 pt
// above `Geburtsort`; it must type neither. The rule is the same ownership
// rule T389H implements in `type_inference.dart` rule 4, restated here because
// PASS C ranks and owns its labels itself; the PASS C regression test pins it
// on a coloured page.
//
// The mask is evidence, not a label. A field that owns no label is still typed
// `date` (with `date_context` and `labelText: null`) when a credible mask sits
// on the field's own row or in its label block directly above it in the field's
// column; that is the T389H case where the printed mask is the field's only
// label. A field with neither a label nor an own credible mask stays untyped.
//
// Invariants. Output ids are exactly the input inventory ids in input order
// (`output.fieldIds ⊆ input.fieldIds`, no new ids, no removed ids); OCR
// observations can never create, merge, or move a field; duplicate candidates
// are never collapsed by this pass; the input inventory and observation list
// are not modified; repeated runs on the same inputs are identical.
//
// Suitability and fallback (T389E data, no wiring). [plan] reports whether the
// colour path may run and why it must fall back to the existing production
// path. A non-applicable page (monochrome, mixed background, weak colour
// support, no form background) or a page with no candidates falls back with
// the content-free [ColorFieldPageReason]. The integration switch
// [ColorFieldTypingConfig.colorPathEnabled] defaults to `false`: until T264P
// schema provenance lands, the colour path stays behind a non-default switch.
// The switch gates the assignments themselves, not only the reported plan:
// with the production configuration every assignment is untyped, so a caller
// that ignores `plan` still gets no colour suggestions. Page suitability stays
// visible in the plan (a monochrome page reports `monochrome` even when the
// switch is also off) and remains the caller's second gate. Native PDF form
// fields are reported as primary metadata
// ([ColorTypingPlan.nativePdfFieldsPrimary]) so T389E can keep them; colour
// suggestions are additive by policy
// ([ColorTypingPlan.colorSuggestionsAdditive] is always `true`), which means
// they may never overwrite a native field whether or not one exists. This
// library never merges native fields itself.
library;

import 'dart:math' as math;

import 'color_field_inventory.dart';
import 'geometry_detector.dart';
import 'suggestion_schema.dart';
import 'type_inference.dart';

/// The documented position of an assigned label relative to its field.
enum ColorFieldLabelPosition {
  /// Printed on the field's own row, to its left (reading direction).
  left,

  /// Printed directly above the field in the field's column.
  above,

  /// Printed to the right of a checkbox-kind field.
  right,

  /// Printed directly below the field (last choice, e.g. a signature line).
  below,
}

/// The path T389E should take for one page.
enum ColorTypingPath {
  /// Run PASS A/B/C and use the colour-mask assignments.
  colorMask,

  /// Use the existing production path.
  existing,
}

/// Content-free reason for falling back to the existing path.
enum ColorTypingFallbackReason {
  /// No fallback; the colour path is applicable.
  none,

  /// The page has no chromatic form background (white/monochrome paper).
  monochrome,

  /// Competing chromatic clusters prevent one form background.
  mixedBackground,

  /// Chromatic pixels support the interior too weakly.
  lowBackgroundSupport,

  /// The page has no single form background for another reason.
  noFormBackground,

  /// A form background exists but segmentation emitted no candidate.
  noFieldCandidates,

  /// The non-default colour-path switch is off.
  disabled,
}

/// One OCR text box from the PASS B mask, injected as a value.
///
/// [rect] is in page display-space points. [confidence] is the OCR
/// confidence in `0.0 ... 1.0`. The default [maskSource] names the PASS B
/// colour text mask; tests may inject any source token but this library never
/// interprets it.
final class ColorTextObservation {
  /// Creates an observation.
  ///
  /// Throws a content-free [ArgumentError] for a negative page index, a
  /// non-finite or out-of-range confidence, or an empty source token. [rect]
  /// itself is a validated [DisplayRect].
  ColorTextObservation({
    required this.pageIndex,
    required this.rect,
    required this.text,
    required this.confidence,
    this.maskSource = 'color-text-mask',
  }) {
    if (pageIndex < 0) {
      throw ArgumentError('observation page index must be non-negative');
    }
    if (!confidence.isFinite || confidence < 0 || confidence > 1) {
      throw ArgumentError(
        'observation confidence must be finite within 0 ... 1',
      );
    }
    if (maskSource.isEmpty) {
      throw ArgumentError('observation mask source must not be empty');
    }
  }

  /// Zero-based page index this box was read from.
  final int pageIndex;

  /// Box rectangle in page display-space points.
  final DisplayRect rect;

  /// Raw OCR text; never echoed by an error in this library.
  final String text;

  /// OCR confidence in `0.0 ... 1.0`.
  final double confidence;

  /// Token naming the mask the box came from.
  final String maskSource;

  /// A report-ready summary that contains no document text.
  Map<String, Object?> toJson() => <String, Object?>{
    'pageIndex': pageIndex,
    'rect': <String, double>{
      'x': rect.x,
      'y': rect.y,
      'width': rect.width,
      'height': rect.height,
    },
    'confidence': confidence,
    'maskSource': maskSource,
  };
}

/// Thresholds for [ColorFieldTyping].
///
/// Geometric thresholds are page-point ratios relative to a field or line, not
/// pixel constants. [colorPathEnabled] is the non-default integration switch
/// (see the library documentation).
final class ColorFieldTypingConfig {
  /// Creates a configuration.
  const ColorFieldTypingConfig({
    this.minLabelConfidence = 0.5,
    this.maxGapHeightFactor = 2.5,
    this.rowOverlapFraction = 0.5,
    this.columnOverlapFraction = 0.5,
    this.rowTolerancePt = 2.0,
    this.ambiguityScoreMargin = 0.12,
    this.ambiguousConfidenceFactor = 0.5,
    this.alignmentBonus = 0.15,
    this.colorPathEnabled = false,
  }) : assert(minLabelConfidence >= 0 && minLabelConfidence <= 1),
       assert(maxGapHeightFactor > 0),
       assert(rowOverlapFraction > 0 && rowOverlapFraction <= 1),
       assert(columnOverlapFraction > 0 && columnOverlapFraction <= 1),
       assert(rowTolerancePt >= 0),
       assert(ambiguityScoreMargin >= 0),
       assert(ambiguousConfidenceFactor >= 0 && ambiguousConfidenceFactor <= 1),
       assert(alignmentBonus >= 0);

  /// Minimum OCR confidence for a label observation to be credible.
  final double minLabelConfidence;

  /// Maximum above/below gap as a factor of the taller adjacent box.
  final double maxGapHeightFactor;

  /// Minimum share of the shorter height two same-row boxes must overlap.
  final double rowOverlapFraction;

  /// Minimum share of the narrower width two same-column boxes must overlap.
  final double columnOverlapFraction;

  /// Tolerance in points for the left/right/above/below direction tests.
  final double rowTolerancePt;

  /// Score margin within which two same-position labels are ambiguous.
  final double ambiguityScoreMargin;

  /// Confidence multiplier applied when the label is ambiguous.
  final double ambiguousConfidenceFactor;

  /// Score bonus for the alignment implied by the position.
  final double alignmentBonus;

  /// The non-default integration switch for the colour path (T264P gate).
  final bool colorPathEnabled;

  /// The production configuration: the colour path is off by default.
  static const ColorFieldTypingConfig production = ColorFieldTypingConfig();

  /// The same thresholds with the colour path enabled (evaluation only).
  static const ColorFieldTypingConfig enabled = ColorFieldTypingConfig(
    colorPathEnabled: true,
  );
}

/// The assignment and type derived for one frozen PASS A candidate.
///
/// [proposedType] is one of [SuggestionSchema.proposedTypes], or `null` when
/// the field has neither a label nor an own date mask. An unlabelled checkbox
/// still carries `checkbox` because PASS A's geometry is evidence, not a guess;
/// an unlabelled field with its own credible date mask carries `date`. When the
/// colour path is switched off the assignment is entirely untyped.
final class ColorFieldAssignment {
  ColorFieldAssignment._({
    required this.id,
    required this.pageIndex,
    required this.kind,
    required this.rect,
    required this.proposedType,
    required this.labelText,
    required this.labelRect,
    required this.labelPosition,
    required this.labelConfidence,
    required this.assignmentConfidence,
    required this.labelScore,
    required this.labelGapPt,
    required this.ambiguousLabel,
    required List<String> addedCues,
  }) : addedCues = List<String>.unmodifiable(addedCues);

  /// The candidate id, unchanged from PASS A.
  final String id;

  /// Zero-based page index, unchanged from PASS A.
  final int pageIndex;

  /// The candidate's geometric kind, unchanged from PASS A.
  final ColorFieldKind kind;

  /// The candidate rectangle in page points, unchanged from PASS A.
  final DisplayRect rect;

  /// A §5.2 suggestion type, or `null` when untyped.
  final String? proposedType;

  /// The owned label's trimmed text, or `null` when no label is owned.
  final String? labelText;

  /// The owned label's rectangle, or `null`.
  final DisplayRect? labelRect;

  /// Where the label sits relative to the field, or `null`.
  final ColorFieldLabelPosition? labelPosition;

  /// The owned label's OCR confidence, or `null`.
  final double? labelConfidence;

  /// Position/gap-weighted assignment confidence in `0.0 ... 1.0`.
  ///
  /// Zero when no label is owned; halved by
  /// [ColorFieldTypingConfig.ambiguousConfidenceFactor] on ambiguity.
  final double assignmentConfidence;

  /// The deterministic ranking score of the owned label, or `null`.
  final double? labelScore;

  /// Euclidean gap between the owned label and the field, in points.
  final double? labelGapPt;

  /// Whether the review layer must disambiguate the label.
  final bool ambiguousLabel;

  /// Contract cue tokens contributed by this assignment, sorted and unique.
  final List<String> addedCues;

  /// A report-ready summary including the label text (document content).
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'pageIndex': pageIndex,
    'kind': kind.name,
    'proposedType': proposedType,
    'labelText': labelText,
    'labelPosition': labelPosition?.name,
    'labelRect': labelRect == null
        ? null
        : <String, double>{
            'x': labelRect!.x,
            'y': labelRect!.y,
            'width': labelRect!.width,
            'height': labelRect!.height,
          },
    'labelConfidence': labelConfidence,
    'assignmentConfidence': assignmentConfidence,
    'labelScore': labelScore,
    'labelGapPt': labelGapPt,
    'ambiguousLabel': ambiguousLabel,
    'addedCues': addedCues,
  };
}

/// The colour-path decision data for T389E, per page.
final class ColorTypingPlan {
  const ColorTypingPlan({
    required this.path,
    required this.reason,
    required this.nativePdfFieldsPrimary,
    required this.colorSuggestionsAdditive,
  });

  /// Which production path should run.
  final ColorTypingPath path;

  /// Content-free reason for the decision.
  final ColorTypingFallbackReason reason;

  /// Native PDF form fields are present and remain the primary metadata.
  final bool nativePdfFieldsPrimary;

  /// Colour suggestions are additive and must never overwrite native fields.
  ///
  /// This is a policy flag and is `true` whenever a plan is built; `false` must
  /// never be read as "the colour path may replace native fields". Whether
  /// native fields exist is reported by [nativePdfFieldsPrimary].
  final bool colorSuggestionsAdditive;

  /// Whether the colour path may run.
  bool get usesColorMask => path == ColorTypingPath.colorMask;

  /// Whether the existing production path must run.
  bool get fallsBackToExisting => path == ColorTypingPath.existing;

  /// A report-ready summary with no document content.
  Map<String, Object?> toJson() => <String, Object?>{
    'path': path.name,
    'reason': reason.name,
    'usesColorMask': usesColorMask,
    'fallsBackToExisting': fallsBackToExisting,
    'nativePdfFieldsPrimary': nativePdfFieldsPrimary,
    'colorSuggestionsAdditive': colorSuggestionsAdditive,
  };
}

/// The deterministic PASS C result for one page.
final class ColorFieldTypingResult {
  ColorFieldTypingResult._({
    required this.pageIndex,
    required this.pageWidthPt,
    required this.pageHeightPt,
    required this.plan,
    required List<ColorFieldAssignment> fields,
  }) : fields = List<ColorFieldAssignment>.unmodifiable(fields);

  /// Zero-based page index.
  final int pageIndex;

  /// Page width in display points.
  final double pageWidthPt;

  /// Page height in display points.
  final double pageHeightPt;

  /// The T389E decision data derived from the inventory and configuration.
  final ColorTypingPlan plan;

  /// One assignment per input candidate, in input order; frozen.
  final List<ColorFieldAssignment> fields;

  /// Number of candidates that owned a label.
  int get labeledCount => fields
      .where((ColorFieldAssignment field) => field.labelText != null)
      .length;

  /// Number of candidates marked ambiguous.
  int get ambiguousCount =>
      fields.where((ColorFieldAssignment field) => field.ambiguousLabel).length;

  /// Number of candidates without a label and without a type.
  int get untypedCount => fields
      .where((ColorFieldAssignment field) => field.proposedType == null)
      .length;

  /// A report-ready summary (contains label text).
  Map<String, Object?> toJson() => <String, Object?>{
    'pageIndex': pageIndex,
    'pageSizePt': <String, double>{
      'width': pageWidthPt,
      'height': pageHeightPt,
    },
    'plan': plan.toJson(),
    'counts': <String, int>{
      'fields': fields.length,
      'labeled': labeledCount,
      'ambiguous': ambiguousCount,
      'untyped': untypedCount,
    },
    'fields': <Map<String, Object?>>[
      for (final ColorFieldAssignment field in fields) field.toJson(),
    ],
  };
}

/// Deterministic PASS C label assignment and typing.
///
/// The class is stateless and has no I/O. See the library documentation for the
/// position rules, ownership resolution, ambiguity policy, and typing
/// precedence.
final class ColorFieldTyping {
  const ColorFieldTyping._();

  /// Assigns labels and types to every frozen candidate in [inventory].
  ///
  /// [observations] may be in any order; selection is order-independent.
  /// [nativePdfFieldsPresent] only feeds the [plan] data for T389E; it never
  /// changes the assignments.
  ///
  /// With the production configuration ([ColorFieldTypingConfig.production],
  /// the default) the colour path is switched off and every assignment is
  /// untyped: the switch gates the suggestions themselves, not only the plan.
  ///
  /// Throws a content-free [ArgumentError] for an observation from another
  /// page, a non-finite/out-of-range confidence, or a rectangle outside the
  /// page.
  static ColorFieldTypingResult assign({
    required ColorFieldInventory inventory,
    required List<ColorTextObservation> observations,
    bool nativePdfFieldsPresent = false,
    ColorFieldTypingConfig config = ColorFieldTypingConfig.production,
  }) {
    _validateObservations(inventory, observations);

    final ColorTypingPlan plan = ColorFieldTyping.plan(
      inventory: inventory,
      config: config,
      nativePdfFieldsPresent: nativePdfFieldsPresent,
    );
    if (!config.colorPathEnabled) {
      return ColorFieldTypingResult._(
        pageIndex: inventory.pageIndex,
        pageWidthPt: inventory.pageWidthPt,
        pageHeightPt: inventory.pageHeightPt,
        plan: plan,
        fields: <ColorFieldAssignment>[
          for (final ColorFieldCandidate candidate in inventory.fields)
            _untypedAssignment(candidate),
        ],
      );
    }

    final List<ColorFieldCandidate> candidates = inventory.fields;
    final double? singleLineMedianHeightPt = _singleLineMedianHeight(
      observations,
      config,
    );
    final List<List<_RankedLabel>> ranked = <List<_RankedLabel>>[
      for (final ColorFieldCandidate candidate in candidates)
        _rank(candidate, observations, config),
    ];
    final List<bool> ambiguous = <bool>[
      for (int index = 0; index < candidates.length; index++)
        _isAmbiguous(ranked[index], config),
    ];
    final List<bool> conflicting = <bool>[
      for (int index = 0; index < candidates.length; index++)
        _hasPositionConflict(ranked[index]),
    ];
    final List<_RankedLabel?> owned = _resolveOwnership(candidates, ranked);

    final List<ColorFieldAssignment> fields = <ColorFieldAssignment>[
      for (int index = 0; index < candidates.length; index++)
        _buildAssignment(
          candidate: candidates[index],
          label: owned[index],
          ambiguous: owned[index] != null && ambiguous[index],
          conflict: owned[index] != null && conflicting[index],
          observations: observations,
          singleLineMedianHeightPt: singleLineMedianHeightPt,
          config: config,
        ),
    ];

    return ColorFieldTypingResult._(
      pageIndex: inventory.pageIndex,
      pageWidthPt: inventory.pageWidthPt,
      pageHeightPt: inventory.pageHeightPt,
      plan: plan,
      fields: fields,
    );
  }

  /// Derives the T389E path decision for [inventory].
  ///
  /// Page suitability is reported before the switch: a monochrome page says
  /// `monochrome` even when the colour path is also disabled. Native PDF form
  /// fields never decide the path here; they are reported as primary evidence
  /// so the integration can keep them and treat colour suggestions as
  /// additive.
  static ColorTypingPlan plan({
    required ColorFieldInventory inventory,
    ColorFieldTypingConfig config = ColorFieldTypingConfig.production,
    bool nativePdfFieldsPresent = false,
  }) {
    ColorTypingPlan fallback(ColorTypingFallbackReason reason) {
      return ColorTypingPlan(
        path: ColorTypingPath.existing,
        reason: reason,
        nativePdfFieldsPrimary: nativePdfFieldsPresent,
        colorSuggestionsAdditive: true,
      );
    }

    if (!inventory.isApplicable) {
      return fallback(_fallbackReason(inventory.assessment.reason));
    }
    if (inventory.fields.isEmpty) {
      return fallback(ColorTypingFallbackReason.noFieldCandidates);
    }
    if (!config.colorPathEnabled) {
      return fallback(ColorTypingFallbackReason.disabled);
    }
    return ColorTypingPlan(
      path: ColorTypingPath.colorMask,
      reason: ColorTypingFallbackReason.none,
      nativePdfFieldsPrimary: nativePdfFieldsPresent,
      colorSuggestionsAdditive: true,
    );
  }

  static ColorTypingFallbackReason _fallbackReason(
    ColorFieldPageReason reason,
  ) {
    switch (reason) {
      case ColorFieldPageReason.monochrome:
        return ColorTypingFallbackReason.monochrome;
      case ColorFieldPageReason.mixedBackground:
        return ColorTypingFallbackReason.mixedBackground;
      case ColorFieldPageReason.lowBackgroundSupport:
        return ColorTypingFallbackReason.lowBackgroundSupport;
      case ColorFieldPageReason.noFieldCandidates:
        return ColorTypingFallbackReason.noFieldCandidates;
      case ColorFieldPageReason.fieldCandidatesFound:
        // Defensive: a page reporting candidates without a form background is
        // not applicable; never invent a colour path from it.
        return ColorTypingFallbackReason.noFormBackground;
    }
  }

  static void _validateObservations(
    ColorFieldInventory inventory,
    List<ColorTextObservation> observations,
  ) {
    for (final ColorTextObservation observation in observations) {
      if (observation.pageIndex != inventory.pageIndex) {
        throw ArgumentError('observation page index must match the inventory');
      }
      if (!observation.confidence.isFinite ||
          observation.confidence < 0 ||
          observation.confidence > 1) {
        throw ArgumentError(
          'observation confidence must be finite within 0 ... 1',
        );
      }
      _validateInsidePage(
        observation.rect,
        inventory.pageWidthPt,
        inventory.pageHeightPt,
      );
    }
  }

  static void _validateInsidePage(
    DisplayRect rect,
    double pageWidthPt,
    double pageHeightPt,
  ) {
    const double epsilon = 1e-6;
    final double right = rect.x + rect.width;
    final double bottom = rect.y + rect.height;
    if (rect.x < -epsilon ||
        rect.y < -epsilon ||
        right > pageWidthPt + epsilon ||
        bottom > pageHeightPt + epsilon) {
      throw ArgumentError('observation rect must be inside the page');
    }
  }

  static List<_RankedLabel> _rank(
    ColorFieldCandidate candidate,
    List<ColorTextObservation> observations,
    ColorFieldTypingConfig config,
  ) {
    final List<_RankedLabel> plausible = <_RankedLabel>[];
    for (int index = 0; index < observations.length; index++) {
      final ColorTextObservation observation = observations[index];
      final String text = observation.text.trim();
      if (text.isEmpty ||
          observation.confidence + 1e-9 < config.minLabelConfidence) {
        continue;
      }
      if (_isBareDateMask(text)) {
        continue;
      }
      if (_isInsideField(observation.rect, candidate.rect)) {
        continue;
      }
      final _RankedLabel? ranked = _classify(
        observation,
        index,
        text,
        candidate,
        config,
      );
      if (ranked != null) {
        plausible.add(ranked);
      }
    }
    plausible.sort(
      candidate.kind == ColorFieldKind.checkbox
          ? _compareCheckboxRanked
          : _compareRanked,
    );
    return plausible;
  }

  static _RankedLabel? _classify(
    ColorTextObservation observation,
    int observationIndex,
    String text,
    ColorFieldCandidate candidate,
    ColorFieldTypingConfig config,
  ) {
    final DisplayRect label = observation.rect;
    final DisplayRect field = candidate.rect;
    final double fieldRight = field.x + field.width;
    final double fieldBottom = field.y + field.height;
    final double labelRight = label.x + label.width;
    final double labelBottom = label.y + label.height;
    final double verticalOverlap = _overlap(
      label.y,
      labelBottom,
      field.y,
      fieldBottom,
    );
    final double horizontalOverlap = _overlap(
      label.x,
      labelRight,
      field.x,
      fieldRight,
    );
    final double shorterHeight = math.min(label.height, field.height);
    final double narrowerWidth = math.min(label.width, field.width);
    final double maxGap =
        config.maxGapHeightFactor * math.max(label.height, field.height);

    _RankedLabel ranked(ColorFieldLabelPosition position, double gap) {
      return _RankedLabel(
        observationIndex: observationIndex,
        text: text,
        rect: label,
        confidence: observation.confidence,
        position: position,
        gapPt: gap,
        score: 1 - _gapShare(gap, maxGap) + config.alignmentBonus,
      );
    }

    final bool isCheckbox = candidate.kind == ColorFieldKind.checkbox;

    // 1. Left on the field's own row. The per-candidate ranking gives a
    // checkbox's right-hand label priority over this left label.
    if (labelRight <= field.x + config.rowTolerancePt &&
        verticalOverlap + 1e-9 >= config.rowOverlapFraction * shorterHeight) {
      final double gap = math.max(0, field.x - labelRight);
      return ranked(ColorFieldLabelPosition.left, gap);
    }

    // 2. Directly above in the field's column.
    if (labelBottom <= field.y + config.rowTolerancePt &&
        horizontalOverlap + 1e-9 >=
            config.columnOverlapFraction * narrowerWidth) {
      final double gap = math.max(0, field.y - labelBottom);
      if (gap <= maxGap + 1e-9) {
        return ranked(ColorFieldLabelPosition.above, gap);
      }
    }

    // 3. Right of a checkbox (never of a text field).
    if (isCheckbox &&
        fieldRight <= label.x + config.rowTolerancePt &&
        verticalOverlap + 1e-9 >= config.rowOverlapFraction * shorterHeight) {
      final double gap = math.max(0, label.x - fieldRight);
      return ranked(ColorFieldLabelPosition.right, gap);
    }

    // 4. Below, the last choice.
    if (label.y >= fieldBottom - config.rowTolerancePt &&
        horizontalOverlap + 1e-9 >=
            config.columnOverlapFraction * narrowerWidth) {
      final double gap = math.max(0, label.y - fieldBottom);
      if (gap <= maxGap + 1e-9) {
        return ranked(ColorFieldLabelPosition.below, gap);
      }
    }
    return null;
  }

  static double _gapShare(double gap, double maxGap) {
    if (maxGap <= 0) {
      return gap <= 0 ? 0 : 1;
    }
    return (gap / maxGap).clamp(0.0, 1.0);
  }

  static int _compareCheckboxRanked(_RankedLabel first, _RankedLabel second) {
    return _compareRanked(first, second, checkbox: true);
  }

  /// Position priority; checkboxes rank `right` above `left` (T402).
  static int _positionPriority(
    ColorFieldLabelPosition position, {
    required bool checkbox,
  }) {
    if (!checkbox) {
      return position.index;
    }
    return switch (position) {
      ColorFieldLabelPosition.right => 0,
      ColorFieldLabelPosition.left => 1,
      ColorFieldLabelPosition.above => 2,
      ColorFieldLabelPosition.below => 3,
    };
  }

  static int _compareRanked(
    _RankedLabel first,
    _RankedLabel second, {
    bool checkbox = false,
  }) {
    int result = _positionPriority(
      first.position,
      checkbox: checkbox,
    ).compareTo(_positionPriority(second.position, checkbox: checkbox));
    if (result != 0) {
      return result;
    }
    result = second.score.compareTo(first.score);
    if (result != 0) {
      return result;
    }
    result = first.gapPt.compareTo(second.gapPt);
    if (result != 0) {
      return result;
    }
    result = first.rect.y.compareTo(second.rect.y);
    if (result != 0) {
      return result;
    }
    result = first.rect.x.compareTo(second.rect.x);
    if (result != 0) {
      return result;
    }
    result = first.text.compareTo(second.text);
    if (result != 0) {
      return result;
    }
    result = first.rect.width.compareTo(second.rect.width);
    if (result != 0) {
      return result;
    }
    result = first.rect.height.compareTo(second.rect.height);
    if (result != 0) {
      return result;
    }
    return second.confidence.compareTo(first.confidence);
  }

  static bool _isAmbiguous(
    List<_RankedLabel> ranked,
    ColorFieldTypingConfig config,
  ) {
    if (ranked.length < 2) {
      return false;
    }
    // Any two plausible labels in the selected position class with
    // contradictory semantics are ambiguous, not just the top two. A label in
    // a lower-priority position class does not compete (T402): the strict
    // position order already chose the owned label.
    if (_hasPositionConflict(ranked)) {
      return true;
    }
    final _RankedLabel best = ranked[0];
    final _RankedLabel second = ranked[1];
    return best.position == second.position &&
        (best.score - second.score).abs() <= config.ambiguityScoreMargin + 1e-9;
  }

  /// Contradictory semantics among the labels sharing [ranked]'s best
  /// position class.
  static bool _hasPositionConflict(List<_RankedLabel> ranked) {
    if (ranked.length < 2) {
      return false;
    }
    final ColorFieldLabelPosition position = ranked.first.position;
    return _hasSemanticConflict(<_RankedLabel>[
      for (final _RankedLabel label in ranked)
        if (label.position == position) label,
    ]);
  }

  static bool _hasSemanticConflict(List<_RankedLabel> ranked) {
    if (ranked.length < 2) {
      return false;
    }
    final String bestType = _semanticType(ranked[0].text);
    for (int index = 1; index < ranked.length; index++) {
      if (_semanticType(ranked[index].text) != bestType) {
        return true;
      }
    }
    return false;
  }

  /// Resolves best-label ownership; returns the owned label per candidate.
  static List<_RankedLabel?> _resolveOwnership(
    List<ColorFieldCandidate> candidates,
    List<List<_RankedLabel>> ranked,
  ) {
    final List<_RankedLabel?> owned = <_RankedLabel?>[
      for (final List<_RankedLabel> labels in ranked)
        labels.isEmpty ? null : labels.first,
    ];

    final Map<int, List<int>> byLabel = <int, List<int>>{};
    for (int index = 0; index < owned.length; index++) {
      final _RankedLabel? label = owned[index];
      if (label != null) {
        byLabel.putIfAbsent(label.observationIndex, () => <int>[]).add(index);
      }
    }

    for (final MapEntry<int, List<int>> entry in byLabel.entries) {
      final List<int> owners = entry.value;
      if (owners.length < 2) {
        continue;
      }
      final List<int> sorted = List<int>.of(owners)
        ..sort((int first, int second) {
          // The documented total order is position-primary; a left label on
          // one field's row outranks a higher-scoring above label, exactly as
          // the per-field ranking does.
          final int byRank = _compareRanked(
            ranked[first].first,
            ranked[second].first,
          );
          if (byRank != 0) {
            return byRank;
          }
          return first.compareTo(second);
        });
      if (_isAlignedCheckboxGroup(candidates, owners)) {
        // Documented exception: checkboxes in one row/column group share the
        // label (e.g. a single "Ja" heading over a checkbox row).
        continue;
      }
      for (final int loser in sorted.skip(1)) {
        owned[loser] = null;
      }
    }
    return owned;
  }

  static bool _isAlignedCheckboxGroup(
    List<ColorFieldCandidate> candidates,
    List<int> owners,
  ) {
    for (final int index in owners) {
      if (candidates[index].kind != ColorFieldKind.checkbox) {
        return false;
      }
    }
    bool rowsOverlap = true;
    bool columnsOverlap = true;
    for (
      int first = 0;
      first < owners.length && (rowsOverlap || columnsOverlap);
      first++
    ) {
      for (int second = first + 1; second < owners.length; second++) {
        final DisplayRect a = candidates[owners[first]].rect;
        final DisplayRect b = candidates[owners[second]].rect;
        if (_overlap(a.y, a.y + a.height, b.y, b.y + b.height) <= 1e-9) {
          rowsOverlap = false;
        }
        if (_overlap(a.x, a.x + a.width, b.x, b.x + b.width) <= 1e-9) {
          columnsOverlap = false;
        }
      }
    }
    return rowsOverlap || columnsOverlap;
  }

  static ColorFieldAssignment _untypedAssignment(
    ColorFieldCandidate candidate,
  ) {
    return ColorFieldAssignment._(
      id: candidate.id,
      pageIndex: candidate.pageIndex,
      kind: candidate.kind,
      rect: candidate.rect,
      proposedType: null,
      labelText: null,
      labelRect: null,
      labelPosition: null,
      labelConfidence: null,
      assignmentConfidence: 0,
      labelScore: null,
      labelGapPt: null,
      ambiguousLabel: false,
      addedCues: const <String>[],
    );
  }

  static ColorFieldAssignment _buildAssignment({
    required ColorFieldCandidate candidate,
    required _RankedLabel? label,
    required bool ambiguous,
    required bool conflict,
    required List<ColorTextObservation> observations,
    required double? singleLineMedianHeightPt,
    required ColorFieldTypingConfig config,
  }) {
    if (label == null) {
      // The mask is evidence, not a label: a field whose only evidence is its
      // own credible `TT.MM.JJJJ` is typed `date` (T389H parity). A checkbox
      // keeps its geometry type, and everything else stays untyped.
      final bool hasDateMask = _hasOwnDateMask(candidate, observations, config);
      if (!hasDateMask && candidate.kind != ColorFieldKind.checkbox) {
        return _untypedAssignment(candidate);
      }
      return ColorFieldAssignment._(
        id: candidate.id,
        pageIndex: candidate.pageIndex,
        kind: candidate.kind,
        rect: candidate.rect,
        proposedType: candidate.kind == ColorFieldKind.checkbox
            ? 'checkbox'
            : 'date',
        labelText: null,
        labelRect: null,
        labelPosition: null,
        labelConfidence: null,
        assignmentConfidence: 0,
        labelScore: null,
        labelGapPt: null,
        ambiguousLabel: false,
        addedCues: hasDateMask
            ? const <String>['date_context']
            : const <String>[],
      );
    }

    final bool hasDateMask = _ownsDateMask(
      candidate,
      label,
      observations,
      config,
    );
    final bool multilineGeometry =
        candidate.kind != ColorFieldKind.checkbox &&
        _isMultilineGeometry(candidate.rect, singleLineMedianHeightPt);
    final _Semantics semantics = _semantics(
      label.text,
      hasDateMask,
      multilineGeometry: multilineGeometry,
    );
    final String proposedType;
    if (candidate.kind == ColorFieldKind.checkbox) {
      proposedType = 'checkbox';
    } else if (ambiguous && conflict) {
      // Contradictory labels: never force a specific semantic type.
      proposedType = 'text';
    } else {
      proposedType = semantics.type;
    }

    final List<String> cues = <String>[
      ..._alignmentCues(label.position),
      ...semantics.keywordCues,
      if (semantics.hasNumericFamily) 'numeric_context',
      if (hasDateMask) 'date_context',
    ]..sort();

    final double positionWeight = switch (label.position) {
      ColorFieldLabelPosition.left => 1.0,
      ColorFieldLabelPosition.above => 0.85,
      ColorFieldLabelPosition.right => 0.8,
      ColorFieldLabelPosition.below => 0.7,
    };
    final double gapFactor =
        1 / (1 + label.gapPt / math.max(1, candidate.rect.height));
    double confidence = label.confidence * positionWeight * gapFactor;
    if (ambiguous) {
      confidence *= config.ambiguousConfidenceFactor;
    }

    return ColorFieldAssignment._(
      id: candidate.id,
      pageIndex: candidate.pageIndex,
      kind: candidate.kind,
      rect: candidate.rect,
      proposedType: proposedType,
      labelText: _displayText(label.text),
      labelRect: label.rect,
      labelPosition: label.position,
      labelConfidence: label.confidence,
      assignmentConfidence: confidence.clamp(0.0, 1.0),
      labelScore: label.score,
      labelGapPt: label.gapPt,
      ambiguousLabel: ambiguous,
      addedCues: cues.toSet().toList()..sort(),
    );
  }

  static List<String> _alignmentCues(ColorFieldLabelPosition position) {
    switch (position) {
      case ColorFieldLabelPosition.left:
        return const <String>['ocr_alignment_right'];
      case ColorFieldLabelPosition.above:
        return const <String>['ocr_alignment_below'];
      case ColorFieldLabelPosition.right:
        return const <String>[];
      case ColorFieldLabelPosition.below:
        return const <String>['label_below'];
    }
  }

  static bool _ownsDateMask(
    ColorFieldCandidate candidate,
    _RankedLabel selected,
    List<ColorTextObservation> observations,
    ColorFieldTypingConfig config,
  ) {
    if (_containsDateMask(selected.text)) {
      return true;
    }
    for (final ColorTextObservation observation in observations) {
      if (observation.confidence + 1e-9 < config.minLabelConfidence) {
        // The T389H rule only considers credible OCR lines; an unreadable
        // mask box must not type a field.
        continue;
      }
      if (!_containsDateMask(observation.text)) {
        continue;
      }
      if (observation.rect == selected.rect &&
          observation.text.trim() == selected.text) {
        continue;
      }
      if (_rowsOverlap(observation.rect, candidate.rect)) {
        return true;
      }
      if (_rowsOverlap(observation.rect, selected.rect)) {
        final double horizontalOverlap = _overlap(
          observation.rect.x,
          observation.rect.x + observation.rect.width,
          candidate.rect.x,
          candidate.rect.x + candidate.rect.width,
        );
        if (horizontalOverlap > 1e-9) {
          return true;
        }
      }
    }
    return false;
  }

  /// True when a credible mask is the field's own evidence without a label.
  ///
  /// Covers the T389H case where the printed mask is the field's only label:
  /// the mask sits on the field's row, or in the field's label block directly
  /// above it in the field's column (the same relative gap as an above label).
  /// Bare masks are never labels ([_isBareDateMask]), so this is evidence, not
  /// ownership.
  static bool _hasOwnDateMask(
    ColorFieldCandidate candidate,
    List<ColorTextObservation> observations,
    ColorFieldTypingConfig config,
  ) {
    final DisplayRect field = candidate.rect;
    for (final ColorTextObservation observation in observations) {
      if (observation.confidence + 1e-9 < config.minLabelConfidence) {
        continue;
      }
      if (!_containsDateMask(observation.text)) {
        continue;
      }
      final DisplayRect mask = observation.rect;
      if (_rowsOverlap(mask, field)) {
        return true;
      }
      final double maskBottom = mask.y + mask.height;
      if (maskBottom > field.y + config.rowTolerancePt) {
        continue;
      }
      final double horizontalOverlap = _overlap(
        mask.x,
        mask.x + mask.width,
        field.x,
        field.x + field.width,
      );
      final double narrowerWidth = math.min(mask.width, field.width);
      if (horizontalOverlap + 1e-9 <
          config.columnOverlapFraction * narrowerWidth) {
        continue;
      }
      final double gap = math.max(0, field.y - maskBottom);
      final double maxGap =
          config.maxGapHeightFactor * math.max(mask.height, field.height);
      if (gap <= maxGap + 1e-9) {
        return true;
      }
    }
    return false;
  }

  /// Lower median height of the credible OCR lines: the §3.2 single-line
  /// reference. A bare printed date mask is excluded (its height is mask
  /// typography, not the page's text line). Null when no credible line
  /// remains, in which case the geometry rule contributes nothing.
  static double? _singleLineMedianHeight(
    List<ColorTextObservation> observations,
    ColorFieldTypingConfig config,
  ) {
    final List<double> heights = <double>[
      for (final ColorTextObservation observation in observations)
        if (observation.confidence + 1e-9 >= config.minLabelConfidence &&
            !_isBareDateMask(observation.text) &&
            observation.rect.height.isFinite &&
            observation.rect.height > 0)
          observation.rect.height,
    ]..sort();
    if (heights.isEmpty) {
      return null;
    }
    return heights[(heights.length - 1) ~/ 2];
  }

  /// §3.2 geometry rule 3: tall and wide enough to hold more than one line.
  static bool _isMultilineGeometry(
    DisplayRect rect,
    double? singleLineMedianHeightPt,
  ) {
    if (singleLineMedianHeightPt == null ||
        !singleLineMedianHeightPt.isFinite ||
        singleLineMedianHeightPt <= 0) {
      return false;
    }
    return rect.height >=
            _multilineHeightFactor * singleLineMedianHeightPt - 1e-9 &&
        rect.width >= _multilineMinWidthPt - 1e-9;
  }

  static _Semantics _semantics(
    String text,
    bool hasDateMask, {
    bool multilineGeometry = false,
  }) {
    final List<String> keys = _matchedKeys(text);
    final List<String> cues = <String>[
      for (final String key in keys) 'keyword_$key',
    ];
    final Set<String> forcedTypes = <String>{
      for (final String key in keys)
        if (TypeInference.forcedTypeForKey(key) case final String type) type,
    };
    final bool dateGuarded = keys.any(_dateGuardKeys.contains);
    final String? type;
    // §3.2 precedence: the keyword class (step 2) wins over geometry (step 3)
    // and over the date mask (step 4). Geometry then types only a field that
    // no keyword class typed, and a mask only a field no geometry typed.
    if (forcedTypes.contains('date') && !dateGuarded) {
      type = 'date';
    } else if (forcedTypes.contains('number')) {
      type = 'number';
    } else if (forcedTypes.contains('text')) {
      type = 'text';
    } else if (forcedTypes.contains('signature')) {
      type = 'signature';
    } else if (multilineGeometry) {
      type = 'multiline';
    } else if (hasDateMask && !dateGuarded) {
      type = 'date';
    } else {
      type = 'text';
    }
    // `text` is forced both by the numeric-looking keys (PLZ/Telefon) and by
    // the date guards. Only the former imply digits (§3.1 numeric_context);
    // a guarded date word must not claim numeric evidence.
    final bool hasNumericFamily =
        forcedTypes.contains('number') ||
        (forcedTypes.contains('text') && !dateGuarded);
    return _Semantics(
      type: type,
      keywordCues: cues,
      hasNumericFamily: hasNumericFamily,
    );
  }

  /// The forced semantic type used for ambiguity comparisons.
  static String _semanticType(String text) => _semantics(text, false).type;

  static bool _containsDateMask(String text) {
    return _dateMaskPattern.hasMatch(_normalizeForMatching(text));
  }

  static bool _isBareDateMask(String text) {
    return _normalizeForMatching(text) == 'tt.mm.jjjj';
  }

  static bool _isInsideField(DisplayRect label, DisplayRect field) {
    final double centerX = label.x + label.width / 2;
    final double centerY = label.y + label.height / 2;
    final bool centerInside =
        centerX > field.x &&
        centerX < field.x + field.width &&
        centerY > field.y &&
        centerY < field.y + field.height;
    if (centerInside) {
      return true;
    }
    final double overlapX = _overlap(
      label.x,
      label.x + label.width,
      field.x,
      field.x + field.width,
    );
    final double overlapY = _overlap(
      label.y,
      label.y + label.height,
      field.y,
      field.y + field.height,
    );
    final double overlapArea = math.max(0, overlapX) * math.max(0, overlapY);
    final double labelArea = label.width * label.height;
    return labelArea > 0 && overlapArea > 0.5 * labelArea;
  }

  static bool _rowsOverlap(DisplayRect first, DisplayRect second) {
    return _overlap(
          first.y,
          first.y + first.height,
          second.y,
          second.y + second.height,
        ) >
        1e-9;
  }

  static double _overlap(
    double firstStart,
    double firstEnd,
    double secondStart,
    double secondEnd,
  ) {
    final double start = math.max(firstStart, secondStart);
    final double end = math.min(firstEnd, secondEnd);
    return end - start;
  }

  /// Matches lexicon v1 keys with the same folding and word boundaries as
  /// `TypeInference`, without reusing its private proximity selection.
  static List<String> _matchedKeys(String text) {
    final String normalized = _normalizeForMatching(text);
    if (normalized.isEmpty) {
      return const <String>[];
    }
    final List<String> keys = <String>[];
    int index = 0;
    while (index < normalized.length) {
      if (index > 0 && _isWordUnit(normalized.codeUnitAt(index - 1))) {
        index++;
        continue;
      }
      _Lexeme? best;
      for (final _Lexeme lexeme in _lexemes) {
        if (best != null && lexeme.normalized.length < best.normalized.length) {
          break;
        }
        if (!normalized.startsWith(lexeme.normalized, index)) {
          continue;
        }
        final int end = index + lexeme.normalized.length;
        if (end < normalized.length &&
            _isWordUnit(normalized.codeUnitAt(end))) {
          continue;
        }
        if (best == null || lexeme.normalized.length > best.normalized.length) {
          best = lexeme;
        }
      }
      if (best == null) {
        index++;
      } else {
        if (!keys.contains(best.key)) {
          keys.add(best.key);
        }
        index += best.normalized.length;
      }
    }
    return keys;
  }

  static const int _combiningDiaeresis = 0x0308;

  static String _normalizeForMatching(String text) {
    return _foldGermanUmlauts(text.trim().toLowerCase())
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll('ä', 'ae')
        .replaceAll('ö', 'oe')
        .replaceAll('ü', 'ue')
        .replaceAll('ß', 'ss');
  }

  static String _foldGermanUmlauts(String text) {
    final List<int> runes = text.runes.toList(growable: false);
    final StringBuffer buffer = StringBuffer();
    for (int index = 0; index < runes.length; index++) {
      final int rune = runes[index];
      if (index + 1 < runes.length && runes[index + 1] == _combiningDiaeresis) {
        switch (rune) {
          case 0x61 || 0x41:
            buffer.write('ae');
            index++;
            continue;
          case 0x6F || 0x4F:
            buffer.write('oe');
            index++;
            continue;
          case 0x75 || 0x55:
            buffer.write('ue');
            index++;
            continue;
        }
      }
      buffer.writeCharCode(rune);
    }
    return buffer.toString();
  }

  static bool _isWordUnit(int codeUnit) {
    return (codeUnit >= 0x30 && codeUnit <= 0x39) ||
        (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
        (codeUnit >= 0x61 && codeUnit <= 0x7A);
  }

  static String _displayText(String text) {
    final String trimmed = text.trim();
    final List<int> runes = trimmed.runes.toList();
    if (runes.length <= _maxLabelTextRunes) {
      return trimmed;
    }
    return String.fromCharCodes(runes.take(_maxLabelTextRunes)).trimRight();
  }
}

/// Maximum displayed label length in Unicode code points (§2).
const int _maxLabelTextRunes = 200;

/// §3.2 multiline height factor and minimum width, mirrored from
/// `type_inference.dart` rule 3 so the colour path applies the same geometry
/// contract (that file keeps its own private constants).
const double _multilineHeightFactor = 2.2;
const double _multilineMinWidthPt = 80;

/// §3.2 date-guard keys that suppress a date keyword in the same label.
const Set<String> _dateGuardKeys = <String>{'monat', 'zeitraum', 'von', 'bis'};

/// Printed date-mask pattern, same as `TypeInference` rule 4.
final RegExp _dateMaskPattern = RegExp(
  r'(?:^|[^a-z0-9])tt\.mm\.jjjj(?:$|[^a-z0-9])',
);

/// One lexicon entry plus its matching-folded form.
final class _Lexeme {
  const _Lexeme(this.key, this.normalized);

  final String key;
  final String normalized;
}

/// Lexicon v1 ordered by folded length (descending), then declaration order.
final List<_Lexeme> _lexemes =
    <_Lexeme>[
      for (final String key in SuggestionSchema.keywordLexiconV1)
        _Lexeme(key, ColorFieldTyping._normalizeForMatching(key)),
    ]..sort((_Lexeme first, _Lexeme second) {
      final int byLength = second.normalized.length.compareTo(
        first.normalized.length,
      );
      if (byLength != 0) {
        return byLength;
      }
      return SuggestionSchema.keywordLexiconV1
          .indexOf(first.key)
          .compareTo(SuggestionSchema.keywordLexiconV1.indexOf(second.key));
    });

final class _RankedLabel {
  const _RankedLabel({
    required this.observationIndex,
    required this.text,
    required this.rect,
    required this.confidence,
    required this.position,
    required this.gapPt,
    required this.score,
  });

  final int observationIndex;
  final String text;
  final DisplayRect rect;
  final double confidence;
  final ColorFieldLabelPosition position;
  final double gapPt;
  final double score;
}

final class _Semantics {
  const _Semantics({
    required this.type,
    required this.keywordCues,
    required this.hasNumericFamily,
  });

  final String type;
  final List<String> keywordCues;
  final bool hasNumericFamily;
}

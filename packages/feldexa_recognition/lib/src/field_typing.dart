// Deterministic label assignment and typing for the frozen field inventory
// (Issue #402 cutover; the T402 typing rules).
//
// Scope. The production path freezes one geometry-first inventory with
// [FormFieldDetector] and hands the page's OCR lines to this library. This
// library assigns each frozen candidate a label and a type. It is pure: no
// I/O, clock, random source, locale-dependent collation, OCR call, or
// dependency. In particular this library has no `feldexa_ports` dependency
// (the package boundary test enforces that).
//
// Inputs. `candidates` is the frozen [FormFieldCandidate] list for one page
// (ids, rectangles, kinds and page index) and `observations` are the OCR lines
// read from the text mask. An observation is the value-side stand-in for one
// OCR box: page-point rectangle, text and confidence. Tests inject the text;
// this library never runs OCR and never constructs a port DTO. Observations
// are validated (confidence, rectangle inside the page) with content-free
// [ArgumentError]s; the text is never echoed.
//
// Label candidate. An observation is a *candidate label* for a field when
//  * its trimmed text is non-empty and its confidence is at least
//    [FieldTypingConfig.minLabelConfidence] (0.5, the existing contract
//    threshold);
//  * it is not a bare printed date mask (`TT.MM.JJJJ`). A mask is evidence,
//    not a label; it may type a field through the own-label-block rule below;
//  * it is not printed inside the field. A line whose centre lies in the field
//    or whose area is more than half inside it is field content, not a label.
//
// Checkbox option zone. The printed option square is the field's writable
// area; its option word is the label. ML Kit often returns one line for a
// whole option row, including the square and the neighbouring options, so a
// raw observation can start left of the square's right edge. For a checkbox
// the candidate label is the part of such a line between the square's right
// edge and the next printed square on the row: words whose estimated centers
// fall in that zone (proportional character position inside the line rect)
// form the label, and the label rectangle is clipped to the zone. A word at
// or beyond the next square is that next option's label, never this
// checkbox's. This separates the field ink (the square) from the printed
// label text without a second OCR pass or a form-specific vocabulary. Text
// below an option square is the next field's writable area, so a checkbox
// never takes a `below` label; it keeps its geometry type and stays
// unlabelled when neither its zone nor its own row supplies a label.
//
// Geometry. All coordinates are page display-space points; nothing is
// converted to pixels. A candidate label is classified into the first
// applicable position, in the design's preference order:
//  1. `left`: the label's right edge is at or before the field's left edge
//     (within [FieldTypingConfig.rowTolerancePt]) and the two boxes share
//     at least [FieldTypingConfig.rowOverlapFraction] of the shorter
//     height. The gap is deliberately not distance-capped: a label column is
//     separated from the field column by the label's own length, so the gap
//     says nothing about ownership (the T263 same-row rule).
//  2. `above`: the label's bottom edge is at or before the field's top edge
//     and the boxes share at least
//     [FieldTypingConfig.columnOverlapFraction] of the narrower width.
//     The vertical gap must not exceed
//     [FieldTypingConfig.maxGapHeightFactor] times the taller of the two
//     boxes. The threshold is relative to field height/line spacing, never a
//     pixel constant.
//  3. `right`: only for checkbox-kind candidates (the design allows a checkbox
//     label to its right); the field's right edge is at or before the label's
//     left edge, the boxes share the row overlap fraction, and the label
//     starts before the next printed square on the row (the option zone).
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
// so a field's left label wins over a heading above it. One non-checkbox
// exception is the field's own inline caption: a `below` label within
// `inlineSignatureCaptionMaxGapPt` of the field's bottom edge ranks before `left` and
// `above`. A signature cell prints its prompt at the bottom edge of the blank
// signing area, and the same prompt repeats in the column above; the inline
// caption belongs to the cell it is printed in. Within one position the order
// is a total order on score (descending), gap (ascending), label y, label x,
// trimmed text, label width, label height, confidence (descending). Input
// list order is never a tie-breaker, so replaying the same observations in
// another order gives the same assignment.
//
// Ambiguity. A field with two plausible labels is marked
// [FieldAssignment.ambiguousLabel] when the top two labels share the
// selected position class and their scores differ by at most
// [FieldTypingConfig.ambiguityScoreMargin], or when two labels in the
// selected position class force contradictory semantics (for example `date`
// and `number`). Date ownership is precise: a date claim in the selected
// position class is not demoted by neutral co-labels (`Geburtsort`, a bare
// item number, page prose) that supply evidence but force no type. The
// comparison is independent of rank order: in a stacked label block the
// neutral sibling field label can outrank the printed date label while the
// date still owns the field, so ranking the date first is not required. This
// keeps a `Geburtsdatum` header from being demoted to `text` by a neutral
// `Geburtsort` label. A co-label that forces a different type (`number`,
// numeric-looking or date-guarded `text`, `signature`) still contradicts the
// date and keeps the conservative text result. Every other keyword class
// keeps the conservative comparison. A
// label in a lower-priority position class does not compete:
// strict position priority already decided which label the field owns, so an
// unrelated heading above or a neighbouring row below cannot demote the
// owned label's type (T402: `Betrag`, `Unterschrift` and the checkbox row).
// The exception is the field's own inline signature prompt: text that merely
// follows the cell further down the page is not a competing label, so the
// signature cell is not marked ambiguous or downgraded to `text`.
// The assignment confidence is multiplied by
// [FieldTypingConfig.ambiguousConfidenceFactor] (0.5). The type stays
// conservative: contradictory same-position keyword claims never force
// `date`, `number`, or `signature`; a text-shaped field stays `text` and a
// checkbox stays `checkbox`. The best label is still reported
// deterministically, so the review flag is the signal and there is no silent
// guess.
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
// truth through `keyword_lexicon.dart`, so the keyword table is not restated
// here. The §3.2 precedence is:
//  1. checkbox-kind candidate → `checkbox` (geometry, no semantics needed);
//     its printed label names the option, so it contributes no keyword or
//     `numeric_context` cue (a word inside an option name is not the value's
//     type);
//  2. a forced keyword type: `date`, `number`, `text` (numeric-looking or
//     date-guarded), `signature`. The keyword class wins over geometry and
//     over a date mask in the same label block, exactly as §3.2 orders steps
//     2, 3 and 4: `Betrag` on a masked row stays `number`, `Unterschrift`
//     stays `signature`, `PLZ` stays `text`; the mask then only contributes
//     `date_context`;
//  2a. a measurement value (T403): a measurement noun (`Quadratmeter`,
//     `Quadratmetern`, `qm`, a `...fläche` compound) or printed unit (`m 2`,
//     `m2`, `m²`) in the owned label types `number` for a single-line value
//     box, including the form's long instruction sentences. A prose question
//     (`?` or a leading question word such as `Wie`) stays `text`; a
//     multiline block stays `multiline`; a checkbox option is still
//     `checkbox` because checkbox semantics are skipped. The cue is
//     `numeric_context`, not a new keyword-lexicon entry: the public lexicon
//     v1 stays closed. The unit need not be OCR-observable: the production
//     text mask paints field interiors white before OCR, so the real
//     living-area `m 2` is erased and the label alone must type the field;
//  3. geometry (T402): a non-checkbox field at least max(2.2 × its single-line
//     reference height, 24 pt), at least 80 pt wide and less than 8x as wide
//     as high → `multiline`, but only when
//     no keyword class above typed the field (the §3.2 geometry rule; the
//     reference is the larger of the lower median height of credible OCR
//     lines and the owning label's line height, so `Bemerkung` on an 80 pt
//     block stays multiline while a normal single-line field next to fine
//     print stays `text`);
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
// above `Geburtsort`; it must type neither. The rule is the contract's
// own-label-block rule, applied here because this typing ranks and owns its
// labels itself; the regression test pins it on the committed fixture.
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
// No switch, no fallback. There is exactly one production typing path; the
// caller does not gate it. Native PDF field rectangles are direct structure
// supplied to the detector, never a replacement for a detected field.
library;

import 'dart:math' as math;

import 'document_typography.dart';
import 'form_field_detector.dart';
import 'geometry_detector.dart';
import 'keyword_lexicon.dart';
import 'label_observation.dart';
import 'suggestion_schema.dart';

/// The documented position of an assigned label relative to its field.
enum FieldLabelPosition {
  /// Printed on the field's own row, to its left (reading direction).
  left,

  /// Printed directly above the field in the field's column.
  above,

  /// Printed to the right of a checkbox-kind field.
  right,

  /// Printed directly below the field (last choice, e.g. a signature line).
  below,
}

/// Thresholds for [FieldTyping].
///
/// Geometric thresholds are page-point ratios relative to a field or line, not
/// pixel constants.
final class FieldTypingConfig {
  /// Creates a configuration.
  const FieldTypingConfig({
    this.minLabelConfidence = 0.5,
    this.maxGapHeightFactor = 2.5,
    this.rowOverlapFraction = 0.5,
    this.columnOverlapFraction = 0.5,
    this.rowTolerancePt = 2.0,
    this.ambiguityScoreMargin = 0.12,
    this.ambiguousConfidenceFactor = 0.5,
    this.alignmentBonus = 0.15,
    this.inlineSignatureCaptionMaxGapPt = 4.0,
    this.maxSameRowRightLabelGapPt = double.infinity,
    this.minLabelHeightPt = 0,
    this.maxLabelHeightPt = double.infinity,
  }) : assert(minLabelConfidence >= 0 && minLabelConfidence <= 1),
       assert(maxGapHeightFactor > 0),
       assert(rowOverlapFraction > 0 && rowOverlapFraction <= 1),
       assert(columnOverlapFraction > 0 && columnOverlapFraction <= 1),
       assert(rowTolerancePt >= 0),
       assert(ambiguityScoreMargin >= 0),
       assert(ambiguousConfidenceFactor >= 0 && ambiguousConfidenceFactor <= 1),
       assert(alignmentBonus >= 0),
       assert(inlineSignatureCaptionMaxGapPt >= 0),
       assert(maxSameRowRightLabelGapPt >= 0),
       assert(minLabelHeightPt >= 0),
       assert(maxLabelHeightPt >= minLabelHeightPt);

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

  /// Largest gap at which a `below` signature prompt is the field's own
  /// inline caption.
  ///
  /// A signature prompt printed directly at the field's bottom edge (the
  /// signature-cell layout) belongs to that field; a label further below is
  /// the ordinary last-choice `below` label. The inline prompt outranks an
  /// unrelated left or above label, so a repeated signature prompt in the
  /// same column cannot shadow it.
  final double inlineSignatureCaptionMaxGapPt;

  /// Largest same-row horizontal gap for a checkbox option word.
  ///
  /// An option word is printed immediately right of its square. `infinity`
  /// means the historical unbounded rule.
  final double maxSameRowRightLabelGapPt;

  /// Smallest credible label line height in points.
  ///
  /// Below this height an OCR line is a glyph fragment or a decoration, not a
  /// caption.
  final double minLabelHeightPt;

  /// Largest credible label line height in points.
  ///
  /// Above this height an OCR line is a title, a stamp or a rotated block, not
  /// a field caption.
  final double maxLabelHeightPt;

  /// The production configuration.
  static const FieldTypingConfig production = FieldTypingConfig();

  /// Returns this configuration with the typographic thresholds calibrated to
  /// the page's measured [DocumentTypography].
  ///
  /// A page whose text did not yield a measurement (fewer than three body
  /// lines) keeps this configuration unchanged, so sparse or synthetic pages
  /// retain the historical absolute geometry exactly. Nothing here depends on
  /// a form id, a page number, a label text or a coordinate.
  FieldTypingConfig calibrated(DocumentTypography typography) {
    if (!typography.isMeasured) {
      return this;
    }
    final double lineHeight = typography.lineHeightPt;
    return FieldTypingConfig(
      minLabelConfidence: minLabelConfidence,
      maxGapHeightFactor: maxGapHeightFactor,
      rowOverlapFraction: rowOverlapFraction,
      columnOverlapFraction: columnOverlapFraction,
      rowTolerancePt: (lineHeight * DocumentTypography.rowToleranceFactor)
          .clamp(1.0, 3.0),
      ambiguityScoreMargin: ambiguityScoreMargin,
      ambiguousConfidenceFactor: ambiguousConfidenceFactor,
      alignmentBonus: alignmentBonus,
      inlineSignatureCaptionMaxGapPt: (lineHeight * 0.6).clamp(2.0, 6.0),
      maxSameRowRightLabelGapPt:
          lineHeight * DocumentTypography.sameRowRightReachFactor,
      minLabelHeightPt: lineHeight * DocumentTypography.minLabelHeightFactor,
      maxLabelHeightPt: lineHeight * DocumentTypography.maxLabelHeightFactor,
    );
  }
}

/// The assignment and type derived for one frozen candidate.
///
/// [proposedType] is one of [SuggestionSchema.proposedTypes], or `null` when
/// the field has neither a label nor an own date mask. An unlabelled checkbox
/// still carries `checkbox` because geometry is evidence, not a guess; an
/// unlabelled field with its own credible date mask carries `date`. A detected
/// text field with no label stays untyped here; the assembly applies its
/// conservative `text` default so every frozen field stays visibly uncertain
/// instead of disappearing.
final class FieldAssignment {
  FieldAssignment._({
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
  final FormFieldKind kind;

  /// The candidate rectangle in page points, unchanged from PASS A.
  final DisplayRect rect;

  /// A §5.2 suggestion type, or `null` when untyped.
  final String? proposedType;

  /// The owned label's trimmed text, or `null` when no label is owned.
  final String? labelText;

  /// The owned label's rectangle, or `null`.
  final DisplayRect? labelRect;

  /// Where the label sits relative to the field, or `null`.
  final FieldLabelPosition? labelPosition;

  /// The owned label's OCR confidence, or `null`.
  final double? labelConfidence;

  /// Position/gap-weighted assignment confidence in `0.0 ... 1.0`.
  ///
  /// Zero when no label is owned; halved by
  /// [FieldTypingConfig.ambiguousConfidenceFactor] on ambiguity.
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

/// The deterministic typing result for one page.
final class FieldTypingResult {
  FieldTypingResult._({
    required this.pageIndex,
    required this.pageWidthPt,
    required this.pageHeightPt,
    required List<FieldAssignment> fields,
  }) : fields = List<FieldAssignment>.unmodifiable(fields);

  /// Zero-based page index.
  final int pageIndex;

  /// Page width in display points.
  final double pageWidthPt;

  /// Page height in display points.
  final double pageHeightPt;

  /// One assignment per input candidate, in input order; frozen.
  final List<FieldAssignment> fields;

  /// Number of candidates that owned a label.
  int get labeledCount =>
      fields.where((FieldAssignment field) => field.labelText != null).length;

  /// Number of candidates marked ambiguous.
  int get ambiguousCount =>
      fields.where((FieldAssignment field) => field.ambiguousLabel).length;

  /// Number of candidates without a label and without a type.
  int get untypedCount => fields
      .where((FieldAssignment field) => field.proposedType == null)
      .length;

  /// A report-ready summary (contains label text).
  Map<String, Object?> toJson() => <String, Object?>{
    'pageIndex': pageIndex,
    'pageSizePt': <String, double>{
      'width': pageWidthPt,
      'height': pageHeightPt,
    },
    'counts': <String, int>{
      'fields': fields.length,
      'labeled': labeledCount,
      'ambiguous': ambiguousCount,
      'untyped': untypedCount,
    },
    'fields': <Map<String, Object?>>[
      for (final FieldAssignment field in fields) field.toJson(),
    ],
  };
}

/// Deterministic label assignment and typing over a frozen inventory.
///
/// The class is stateless and has no I/O. See the library documentation for the
/// position rules, ownership resolution, ambiguity policy, and typing
/// precedence.
final class FieldTyping {
  const FieldTyping._();

  /// Assigns labels and types to every frozen candidate.
  ///
  /// [observations] may be in any order; selection is order-independent.
  ///
  /// Throws a content-free [ArgumentError] for a non-finite/out-of-range
  /// confidence or a rectangle outside the page.
  static FieldTypingResult assign({
    required List<FormFieldCandidate> candidates,
    required int pageIndex,
    required double pageWidthPt,
    required double pageHeightPt,
    required List<LabelObservation> observations,
    FieldTypingConfig config = FieldTypingConfig.production,
  }) {
    _validateObservations(
      observations,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
    );

    // Document-intrinsic typographic calibration (T02). The page's OCR line
    // boxes measure the body line height, character advance and line pitch;
    // the typing thresholds are then expressed in those units instead of
    // absolute points. Sparse pages keep the historical configuration.
    final DocumentTypography typography = DocumentTypography.estimate(
      observations,
    );
    final FieldTypingConfig effectiveConfig = config.calibrated(typography);

    final double? singleLineMedianHeightPt = _singleLineMedianHeight(
      observations,
      effectiveConfig,
    );
    final double sameRowLeftReachPt = _sameRowLeftReach(
      candidates,
      observations,
      typography,
      effectiveConfig,
    );
    final List<List<_RankedLabel>> ranked = <List<_RankedLabel>>[
      for (final FormFieldCandidate candidate in candidates)
        _rank(
          candidate,
          observations,
          candidates,
          effectiveConfig,
          singleLineMedianHeightPt,
          sameRowLeftReachPt,
        ),
    ];
    final List<_RankedLabel?> owned = _resolveOwnership(
      candidates,
      ranked,
      effectiveConfig,
      singleLineMedianHeightPt,
    );
    final List<bool> ambiguous = <bool>[
      for (int index = 0; index < candidates.length; index++)
        owned[index] != null &&
            _isAmbiguous(ranked[index], owned[index]!, effectiveConfig),
    ];
    final List<bool> conflicting = <bool>[
      for (int index = 0; index < candidates.length; index++)
        owned[index] != null &&
            _hasPositionConflict(ranked[index], owned[index]!, effectiveConfig),
    ];
    _shareColumnHeaders(candidates, observations, owned, effectiveConfig);
    for (int index = 0; index < owned.length; index++) {
      owned[index] = _joinTypographicContinuation(
        owned[index],
        candidates[index],
        observations,
        typography,
        effectiveConfig,
      );
    }

    final List<FieldAssignment> fields = <FieldAssignment>[
      for (int index = 0; index < candidates.length; index++)
        _buildAssignment(
          candidate: candidates[index],
          label: owned[index],
          ambiguous: owned[index] != null && ambiguous[index],
          conflict: owned[index] != null && conflicting[index],
          observations: observations,
          singleLineMedianHeightPt: singleLineMedianHeightPt,
          config: effectiveConfig,
        ),
    ];

    return FieldTypingResult._(
      pageIndex: pageIndex,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      fields: fields,
    );
  }

  static void _validateObservations(
    List<LabelObservation> observations, {
    required double pageWidthPt,
    required double pageHeightPt,
  }) {
    for (final LabelObservation observation in observations) {
      if (!observation.ocrConfidence.isFinite ||
          observation.ocrConfidence < 0 ||
          observation.ocrConfidence > 1) {
        throw ArgumentError(
          'observation confidence must be finite within 0 ... 1',
        );
      }
      _validateInsidePage(observation.rect, pageWidthPt, pageHeightPt);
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

  /// Page-measured reach for a same-row left caption.
  ///
  /// A table row's caption may sit in a left column far from its value cell
  /// (a labelled amount column is a normal table layout), while an unrelated
  /// word on a dense option row is close. The page's own left-caption gaps
  /// supply the scale: twice their median, floored at ten body line heights.
  /// This replaces the historical 40x line-height reach, which was
  /// effectively unbounded. Sparse pages keep the historical unbounded rule.
  static double _sameRowLeftReach(
    List<FormFieldCandidate> candidates,
    List<LabelObservation> observations,
    DocumentTypography typography,
    FieldTypingConfig config,
  ) {
    if (!typography.isMeasured) {
      return double.infinity;
    }
    final double floor =
        typography.lineHeightPt * DocumentTypography.sameRowLeftReachFactor;
    final List<double> gaps = <double>[];
    for (final FormFieldCandidate candidate in candidates) {
      if (candidate.kind == FormFieldKind.checkbox) {
        continue;
      }
      final DisplayRect field = candidate.rect;
      double? nearestRight;
      for (final LabelObservation observation in observations) {
        if (observation.ocrConfidence + 1e-9 < config.minLabelConfidence) {
          continue;
        }
        final String text = observation.text.trim();
        if (text.isEmpty ||
            !_hasCaptionLetter(text) ||
            _isBareDateMask(text) ||
            _isUnitAnnotation(text)) {
          continue;
        }
        final DisplayRect label = observation.rect;
        final double labelRight = label.x + label.width;
        if (labelRight > field.x + config.rowTolerancePt) {
          continue;
        }
        final double overlap = _overlap(
          label.y,
          label.y + label.height,
          field.y,
          field.y + field.height,
        );
        if (overlap + 1e-9 <
            config.rowOverlapFraction * math.min(label.height, field.height)) {
          continue;
        }
        if (nearestRight == null || labelRight > nearestRight + 1e-9) {
          nearestRight = labelRight;
        }
      }
      if (nearestRight != null) {
        gaps.add(field.x - nearestRight);
      }
    }
    if (gaps.length < 3) {
      return floor;
    }
    gaps.sort();
    return math.max(floor, _medianValue(gaps) * 2);
  }

  static List<_RankedLabel> _rank(
    FormFieldCandidate candidate,
    List<LabelObservation> observations,
    List<FormFieldCandidate> allCandidates,
    FieldTypingConfig config,
    double? singleLineMedianHeightPt,
    double sameRowLeftReachPt,
  ) {
    final List<_RankedLabel> plausible = <_RankedLabel>[];
    final bool isCheckbox = candidate.kind == FormFieldKind.checkbox;
    final bool isWritingBlock =
        !isCheckbox &&
        _isMultilineGeometry(candidate.rect, singleLineMedianHeightPt);
    // The checkbox's option label is printed between its own square and the
    // next printed square on the row. A label that starts at or beyond that
    // next square belongs to that next option, never to this checkbox.
    final double nextWritableBoundary = isCheckbox
        ? _nextWritableBoundary(candidate, allCandidates, config)
        : double.infinity;
    // After the last square only a vertically fused multi-baseline line (an
    // option fused with a neighbouring column header) is bounded by the row's
    // measured option zone. A normal single-baseline option phrase keeps the
    // historical open end, so a long option is never clipped.
    final double boundedLastOptionZoneEnd =
        isCheckbox && !nextWritableBoundary.isFinite
        ? _lastOptionZoneLimit(candidate, allCandidates, config)
        : double.infinity;
    for (int index = 0; index < observations.length; index++) {
      final LabelObservation observation = observations[index];
      final double optionZoneEnd = nextWritableBoundary.isFinite
          ? nextWritableBoundary
          : (isCheckbox &&
                    _isVerticallyFused(observation, singleLineMedianHeightPt)
                ? boundedLastOptionZoneEnd
                : double.infinity);
      final String text = observation.text.trim();
      if (text.isEmpty ||
          observation.ocrConfidence + 1e-9 < config.minLabelConfidence) {
        continue;
      }
      // A line outside the document's label type scale is not a caption: a
      // tiny fragment is ink noise and a line much taller than body text is a
      // title or a stamp. The bounds are measured from the page's own lines.
      if (observation.rect.height + 1e-9 < config.minLabelHeightPt ||
          observation.rect.height - 1e-9 > config.maxLabelHeightPt) {
        continue;
      }
      if (_isBareDateMask(text)) {
        continue;
      }
      // A numeric-only line (`11`, `21`) is the printed item number in the
      // left margin, and a private-use glyph is field ink. It is never owned
      // as a caption, but it remains same-position evidence for the
      // conservative ambiguity policy below.
      // Text inside any detected field is that field's content, never a
      // label for a neighbouring cell. The exception is a checkbox's own
      // printed square: ML Kit can return a short line whose box is mostly
      // inside the square, and the part outside the square is the option
      // label, not field content.
      bool insideField = false;
      for (final FormFieldCandidate other in allCandidates) {
        if (!_isInsideField(observation.rect, other.rect)) {
          continue;
        }
        // A fused or clean option line can cross into the next printed
        // square or cell; the option-zone split below decides which words
        // belong to this checkbox. It is not that neighbour's content.
        if (isCheckbox &&
            _optionLabelInWritableRow(
                  observation,
                  candidate,
                  optionZoneEnd,
                  config,
                ) !=
                null) {
          continue;
        }
        insideField = true;
        break;
      }
      if (insideField) {
        continue;
      }
      DisplayRect labelRect = observation.rect;
      String labelText = text;
      if (isCheckbox) {
        final _OptionLabel? option = _optionLabelInWritableRow(
          observation,
          candidate,
          optionZoneEnd,
          config,
        );
        if (option != null) {
          labelRect = option.rect;
          labelText = option.text;
        } else if (_crossesFieldRightEdge(
          observation.rect,
          candidate.rect,
          config,
        )) {
          // The line is fused with this square but carries no option word in
          // this checkbox's writable zone: it is the next option's line.
          continue;
        }
      }
      final bool ownable =
          _hasCaptionLetter(labelText) && !_isUnitAnnotation(labelText);
      final _RankedLabel? ranked = _classify(
        observation,
        index,
        labelText,
        candidate,
        allCandidates,
        config,
        labelRect: labelRect,
        optionZoneEnd: optionZoneEnd,
        ownable: ownable,
        isWritingBlock: isWritingBlock,
        sameRowLeftReachPt: sameRowLeftReachPt,
      );
      if (ranked != null) {
        plausible.add(ranked);
      }
    }
    plausible.sort(
      candidate.kind == FormFieldKind.checkbox
          ? (a, b) => _compareCheckboxRanked(a, b, config)
          : (a, b) => _compareRanked(a, b, config: config),
    );
    return plausible;
  }

  static _RankedLabel? _classify(
    LabelObservation observation,
    int observationIndex,
    String text,
    FormFieldCandidate candidate,
    List<FormFieldCandidate> allCandidates,
    FieldTypingConfig config, {
    DisplayRect? labelRect,
    double optionZoneEnd = double.infinity,
    bool ownable = true,
    bool isWritingBlock = false,
    double sameRowLeftReachPt = double.infinity,
  }) {
    final DisplayRect label = labelRect ?? observation.rect;
    // A wide heading that spans several input areas is a section/group
    // heading, not an individual field caption. Checkbox rows keep the
    // contract's shared group-label exception, handled by ownership.
    if (candidate.kind != FormFieldKind.checkbox &&
        _isGroupHeading(label, candidate, allCandidates, config)) {
      return null;
    }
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

    _RankedLabel ranked(FieldLabelPosition position, double gap) {
      return _RankedLabel(
        observationIndex: observationIndex,
        text: text,
        rect: label,
        confidence: observation.ocrConfidence,
        position: position,
        gapPt: gap,
        score: 1 - _gapShare(gap, maxGap) + config.alignmentBonus,
        ownable: ownable,
      );
    }

    final bool isCheckbox = candidate.kind == FormFieldKind.checkbox;

    // 1. Left on the field's own row. The per-candidate ranking gives a
    // checkbox's right-hand label priority over this left label.
    if (labelRight <= field.x + config.rowTolerancePt &&
        verticalOverlap + 1e-9 >= config.rowOverlapFraction * shorterHeight) {
      final double gap = math.max(0, field.x - labelRight);
      // The reach bounds a *caption*. A bare item number or a unit annotation
      // is never owned, but it stays same-position evidence for the
      // conservative ambiguity policy at any distance.
      if (gap <= sameRowLeftReachPt + 1e-9 || !ownable) {
        // A same-row word between two printed squares is another checkbox's
        // option; a word in another cell's writable column is that cell's
        // content. Neither crosses the column boundary to become this field's
        // left caption.
        final bool optionWord = _isCheckboxOptionWord(
          label,
          candidate,
          allCandidates,
          config,
        );
        final bool adjacentOption =
            optionWord &&
            isWritingBlock &&
            field.x - labelRight <=
                math.max(field.height, label.height) + config.rowTolerancePt;
        if (optionWord && !adjacentOption) {
          return null;
        }
        if (!isCheckbox &&
            _hasInterposedField(label, candidate, allCandidates, config)) {
          return null;
        }
        return ranked(FieldLabelPosition.left, gap);
      }
    }

    // 2. Directly above in the field's column.
    if (labelBottom <= field.y + config.rowTolerancePt &&
        horizontalOverlap + 1e-9 >=
            config.columnOverlapFraction * narrowerWidth) {
      final double gap = math.max(0, field.y - labelBottom);
      if (gap <= maxGap + 1e-9) {
        return ranked(FieldLabelPosition.above, gap);
      }
    }

    // 3. Right of a checkbox (never of a text field), inside the checkbox's
    // own option zone. A word printed at or beyond the next square on the row
    // is that next option's label.
    // The label's own centre must stay inside the writable option zone. A
    // clean OCR line for the next option can begin a few points before that
    // square because of glyph padding; its centre is beyond the boundary and
    // it belongs to the next option, never to this square.
    final double labelCenterX = label.x + label.width / 2;
    if (isCheckbox &&
        fieldRight <= label.x + config.rowTolerancePt &&
        labelCenterX + 1e-9 < optionZoneEnd &&
        verticalOverlap + 1e-9 >= config.rowOverlapFraction * shorterHeight) {
      final double gap = math.max(0, label.x - fieldRight);
      if (gap <= config.maxSameRowRightLabelGapPt + 1e-9) {
        return ranked(FieldLabelPosition.right, gap);
      }
    }

    // 4. Below, the last choice. A checkbox's option is never captioned below
    // its square: text under an option square belongs to the next field's
    // writable area, so a checkbox keeps its geometry type and stays
    // unlabelled (or takes the question/heading on its own row) instead of
    // adopting the neighbour's caption.
    if (!isCheckbox &&
        label.y >= fieldBottom - config.rowTolerancePt &&
        horizontalOverlap + 1e-9 >=
            config.columnOverlapFraction * narrowerWidth) {
      final double gap = math.max(0, label.y - fieldBottom);
      if (gap <= maxGap + 1e-9) {
        return ranked(FieldLabelPosition.below, gap);
      }
    }
    return null;
  }

  /// The nearest writable area to the right of [candidate] on its row.
  ///
  /// The returned x coordinate is the right edge of the checkbox's own option
  /// label zone; a label at or beyond it belongs to the next writable area.
  /// The next area is the next detected field (its own blank column) or the
  /// next printed square. For the last option of a row the zone ends at a
  /// bounded multiple of the row's measured option-zone width, so a distant
  /// column header cannot be absorbed as the option. Returns
  /// [double.infinity] only when the page has no adjacent-square gap to
  /// measure.
  static double _rightOptionBoundary(
    FormFieldCandidate candidate,
    List<FormFieldCandidate> allCandidates,
    FieldTypingConfig config,
  ) {
    final double boundary = _nextWritableBoundary(
      candidate,
      allCandidates,
      config,
    );
    return boundary.isFinite
        ? boundary
        : _lastOptionZoneLimit(candidate, allCandidates, config);
  }

  /// The next detected field or printed square to the right on the row.
  ///
  /// Returns [double.infinity] when the option is the last writable area on
  /// the row; the caller then decides whether the row's measured option zone
  /// bounds it.
  static double _nextWritableBoundary(
    FormFieldCandidate candidate,
    List<FormFieldCandidate> allCandidates,
    FieldTypingConfig config,
  ) {
    final DisplayRect field = candidate.rect;
    final double fieldRight = field.x + field.width;
    double boundary = double.infinity;
    for (final FormFieldCandidate other in allCandidates) {
      if (identical(other, candidate)) {
        continue;
      }
      final DisplayRect rect = other.rect;
      if (rect.x <= fieldRight + config.rowTolerancePt) {
        continue;
      }
      final double rowOverlap = _overlap(
        field.y,
        field.y + field.height,
        rect.y,
        rect.y + rect.height,
      );
      if (rowOverlap + 1e-9 <
          config.rowOverlapFraction * math.min(field.height, rect.height)) {
        continue;
      }
      if (rect.x < boundary) {
        boundary = rect.x;
      }
    }
    return boundary;
  }

  /// Whether [observation] spans more than one printed baseline.
  ///
  /// ML Kit can fuse an option phrase and a neighbouring column header into a
  /// box taller than the page's body line. A normal option line stays within
  /// the body type scale and is never clipped by the last-option limit.
  static bool _isVerticallyFused(
    LabelObservation observation,
    double? singleLineMedianHeightPt,
  ) {
    return singleLineMedianHeightPt != null &&
        singleLineMedianHeightPt > 0 &&
        observation.rect.height > singleLineMedianHeightPt * 1.45;
  }

  /// Bounded search limit after the last printed square on [candidate]'s row.
  ///
  /// Adjacent squares on a row delimit the document's own option zones. Their
  /// median width is measured on this row first, then on the page; the limit
  /// is [_lastOptionZoneMedianFactor] times that width. The statistic is
  /// evidence from the document, never a form-specific constant. A factor of
  /// two fits the observed long last options (e.g. 147.8 pt of option text in
  /// an 84.9 pt median zone) while excluding an adjacent column header.
  static double _lastOptionZoneLimit(
    FormFieldCandidate candidate,
    List<FormFieldCandidate> allCandidates,
    FieldTypingConfig config,
  ) {
    final double? rowMedian = _adjacentOptionZoneMedian(
      candidate,
      allCandidates,
      config,
      sameRowOnly: true,
    );
    final double? median =
        rowMedian ??
        _adjacentOptionZoneMedian(
          candidate,
          allCandidates,
          config,
          sameRowOnly: false,
        );
    if (median == null) {
      return double.infinity;
    }
    final DisplayRect field = candidate.rect;
    return field.x + field.width + median * _lastOptionZoneMedianFactor;
  }

  /// Median open gap between two adjacent squares that share a row.
  static double? _adjacentOptionZoneMedian(
    FormFieldCandidate candidate,
    List<FormFieldCandidate> allCandidates,
    FieldTypingConfig config, {
    required bool sameRowOnly,
  }) {
    final List<DisplayRect> squares = <DisplayRect>[
      for (final FormFieldCandidate other in allCandidates)
        if (other.kind == FormFieldKind.checkbox) other.rect,
    ];
    final DisplayRect field = candidate.rect;
    final List<double> gaps = <double>[];
    for (int first = 0; first < squares.length; first++) {
      for (int second = 0; second < squares.length; second++) {
        if (first == second) {
          continue;
        }
        final DisplayRect a = squares[first];
        final DisplayRect b = squares[second];
        final double gap = b.x - (a.x + a.width);
        if (gap <= config.rowTolerancePt) {
          continue;
        }
        final double rowOverlap = _overlap(
          a.y,
          a.y + a.height,
          b.y,
          b.y + b.height,
        );
        if (rowOverlap + 1e-9 <
            config.rowOverlapFraction * math.min(a.height, b.height)) {
          continue;
        }
        // Only adjacent squares delimit one option zone. A square printed
        // between the pair means the wider gap spans two zones, not one.
        bool interposed = false;
        for (final DisplayRect third in squares) {
          if (identical(third, a) || identical(third, b)) {
            continue;
          }
          if (third.x + third.width <= a.x + config.rowTolerancePt ||
              third.x >= b.x - config.rowTolerancePt) {
            continue;
          }
          final double withA = _overlap(
            a.y,
            a.y + a.height,
            third.y,
            third.y + third.height,
          );
          final double withB = _overlap(
            b.y,
            b.y + b.height,
            third.y,
            third.y + third.height,
          );
          if (withA + 1e-9 >=
                  config.rowOverlapFraction *
                      math.min(a.height, third.height) &&
              withB + 1e-9 >=
                  config.rowOverlapFraction *
                      math.min(b.height, third.height)) {
            interposed = true;
            break;
          }
        }
        if (interposed) {
          continue;
        }
        if (sameRowOnly) {
          final double aOnRow = _overlap(
            field.y,
            field.y + field.height,
            a.y,
            a.y + a.height,
          );
          final double bOnRow = _overlap(
            field.y,
            field.y + field.height,
            b.y,
            b.y + b.height,
          );
          if (aOnRow + 1e-9 <
                  config.rowOverlapFraction *
                      math.min(field.height, a.height) ||
              bOnRow + 1e-9 <
                  config.rowOverlapFraction *
                      math.min(field.height, b.height)) {
            continue;
          }
        }
        gaps.add(gap);
      }
    }
    if (gaps.isEmpty) {
      return null;
    }
    gaps.sort();
    return _medianValue(gaps);
  }

  static double _medianValue(List<double> sorted) {
    final int middle = sorted.length ~/ 2;
    if (sorted.length.isOdd) {
      return sorted[middle];
    }
    return (sorted[middle - 1] + sorted[middle]) / 2;
  }

  /// Factor applied to the measured adjacent-square gap for the last option.
  ///
  /// The last option's text is a single option phrase; a bounded multiple of
  /// the document's own inter-square gap keeps it whole while excluding a
  /// neighbouring column. It is a search limit, not a type/caption gate.
  static const double _lastOptionZoneMedianFactor = 2.0;

  /// Whether [text] is only a printed unit/currency annotation.
  ///
  /// `- in Euro -`, `in €` or `m²` names the unit of a value, not the value's
  /// caption. It remains ambiguity evidence but is never an owned label or a
  /// shared column header. A label with any other lexical content
  /// (`Betrag in Euro`) is unaffected.
  static bool _isUnitAnnotation(String text) {
    final String normalized = _normalizeForMatching(text);
    final List<String> tokens = normalized
        .split(RegExp(r'[^a-z0-9²€]+'))
        .where((String token) => token.isNotEmpty)
        .toList();
    if (tokens.isEmpty) {
      return false;
    }
    bool hasUnit = false;
    for (final String token in tokens) {
      if (_unitAnnotationWords.contains(token)) {
        hasUnit = true;
        continue;
      }
      if (_unitAnnotationStopWords.contains(token)) {
        continue;
      }
      return false;
    }
    return hasUnit;
  }

  /// Whether [text] contains a caption letter after the documented folding.
  ///
  /// A label names an input; a numeric item number (`11`), a bare private-use
  /// glyph or a punctuation fragment does not. The check is lexical and
  /// form-independent.
  static bool _hasCaptionLetter(String text) {
    return RegExp(r'[a-zà-öø-ÿ]').hasMatch(_normalizeForMatching(text));
  }

  /// Whether [label] is a wide heading over a group of same-row fields.
  ///
  /// A heading that is at least three times as wide as the field and spans at
  /// least one reading-order group member (same row, or below for an above
  /// heading) names the group, not the individual input.
  /// The threshold is a structural width ratio, not a page constant.
  static bool _isGroupHeading(
    DisplayRect label,
    FormFieldCandidate candidate,
    List<FormFieldCandidate> allCandidates,
    FieldTypingConfig config,
  ) {
    final DisplayRect field = candidate.rect;
    if (label.width <= 3.0 * math.max(field.width, 1)) {
      return false;
    }
    final bool above =
        label.y + label.height <= field.y + config.rowTolerancePt;
    final bool below =
        label.y >= field.y + field.height - config.rowTolerancePt;
    if (!above && !below) {
      return false;
    }
    for (final FormFieldCandidate other in allCandidates) {
      if (identical(other, candidate)) {
        continue;
      }
      final DisplayRect rect = other.rect;
      final double xOverlap = _overlap(
        label.x,
        label.x + label.width,
        rect.x,
        rect.x + rect.width,
      );
      if (xOverlap + 1e-9 <
          config.columnOverlapFraction * math.min(label.width, rect.width)) {
        continue;
      }
      // The heading covers a group member in reading order, even when that
      // member is not on this field's own row (a section heading over a table).
      if (above && rect.y + 1e-9 >= label.y) {
        return true;
      }
      if (below && rect.y + rect.height <= label.y + label.height + 1e-9) {
        return true;
      }
    }
    return false;
  }

  /// Whether [label] is the option word of a checkbox to its left.
  ///
  /// The label centre lies in that checkbox's writable option zone, so it is
  /// that option's caption and cannot become a left caption of this field.
  static bool _isCheckboxOptionWord(
    DisplayRect label,
    FormFieldCandidate candidate,
    List<FormFieldCandidate> allCandidates,
    FieldTypingConfig config,
  ) {
    final double centerX = label.x + label.width / 2;
    for (final FormFieldCandidate other in allCandidates) {
      if (other.kind != FormFieldKind.checkbox || identical(other, candidate)) {
        continue;
      }
      final DisplayRect square = other.rect;
      final double squareRight = square.x + square.width;
      if (squareRight > candidate.rect.x + config.rowTolerancePt ||
          centerX <= squareRight + 1e-9) {
        continue;
      }
      final double rowOverlap = _overlap(
        label.y,
        label.y + label.height,
        square.y,
        square.y + square.height,
      );
      if (rowOverlap + 1e-9 <
          config.rowOverlapFraction * math.min(label.height, square.height)) {
        continue;
      }
      if (centerX + 1e-9 < _rightOptionBoundary(other, allCandidates, config)) {
        return true;
      }
    }
    return false;
  }

  /// Whether another writable field lies between [label] and [candidate].
  ///
  /// A same-row caption to the left belongs to the cell it is printed in; an
  /// input from a neighbouring cell in the open gap is a column boundary and
  /// keeps the word from crossing into this field.
  static bool _hasInterposedField(
    DisplayRect label,
    FormFieldCandidate candidate,
    List<FormFieldCandidate> allCandidates,
    FieldTypingConfig config,
  ) {
    final double labelRight = label.x + label.width;
    final double fieldLeft = candidate.rect.x;
    final double gapWidth = fieldLeft - labelRight;
    if (gapWidth <= config.rowTolerancePt) {
      return false;
    }
    // A field that merely brushes the gap is not a column boundary; the
    // interposed writable area must occupy at least half of the opening.
    final double minCoverage = 0.5 * gapWidth;
    for (final FormFieldCandidate other in allCandidates) {
      if (identical(other, candidate) || other.kind == FormFieldKind.checkbox) {
        continue;
      }
      final DisplayRect rect = other.rect;
      final double rowOverlap = _overlap(
        label.y,
        label.y + label.height,
        rect.y,
        rect.y + rect.height,
      );
      if (rowOverlap + 1e-9 <
          config.rowOverlapFraction * math.min(label.height, rect.height)) {
        continue;
      }
      final double gapOverlap = _overlap(
        labelRight,
        fieldLeft,
        rect.x,
        rect.x + rect.width,
      );
      if (gapOverlap + 1e-9 >= minCoverage) {
        return true;
      }
    }
    return false;
  }

  /// Whether [label] is an option line on [candidate]'s own row.
  ///
  /// A line that crosses the square is fused with it; a clean line that
  /// starts in the open option zone (before the next writable area) is the
  /// option word itself. A line at/after the next writable area is the next
  /// field's content.
  static bool _isOptionRowLine(
    DisplayRect label,
    FormFieldCandidate candidate,
    double optionZoneEnd,
    FieldTypingConfig config,
  ) {
    final DisplayRect field = candidate.rect;
    final double fieldRight = field.x + field.width;
    final double rowOverlap = _overlap(
      label.y,
      label.y + label.height,
      field.y,
      field.y + field.height,
    );
    if (rowOverlap + 1e-9 <
        config.rowOverlapFraction * math.min(label.height, field.height)) {
      return false;
    }
    if (_crossesFieldRightEdge(label, field, config)) {
      return true;
    }
    return label.x + 1e-9 >= fieldRight - config.rowTolerancePt &&
        label.x + 1e-9 < optionZoneEnd;
  }

  /// Whether [label] starts left of the field's right edge and continues
  /// beyond it on the field's row, i.e. the OCR line is fused with the
  /// field's own printed square.
  static bool _crossesFieldRightEdge(
    DisplayRect label,
    DisplayRect field,
    FieldTypingConfig config,
  ) {
    final double fieldRight = field.x + field.width;
    final double labelRight = label.x + label.width;
    final double rowOverlap = _overlap(
      label.y,
      label.y + label.height,
      field.y,
      field.y + field.height,
    );
    return rowOverlap + 1e-9 >=
            config.rowOverlapFraction * math.min(label.height, field.height) &&
        label.x < fieldRight - config.rowTolerancePt &&
        labelRight > fieldRight + config.rowTolerancePt;
  }

  /// The option label of a checkbox after subtracting its writable square.
  ///
  /// ML Kit regularly returns one line for a whole option row, including the
  /// printed square and the neighbouring options. The part of the line inside
  /// the checkbox's own square is field ink, not label text; the words whose
  /// estimated centers fall between the square's right edge and the next
  /// square form this checkbox's label. The returned rectangle is clipped to
  /// that writable zone so the ordinary right-label rule can see the label.
  static _OptionLabel? _optionLabelInWritableRow(
    LabelObservation observation,
    FormFieldCandidate candidate,
    double optionZoneEnd,
    FieldTypingConfig config,
  ) {
    final DisplayRect label = observation.rect;
    final String text = observation.text;
    final double fieldRight = candidate.rect.x + candidate.rect.width;
    if (text.isEmpty || label.width <= 0) {
      return null;
    }
    // A fused line starts at/left of the square. A clean OCR line can also
    // begin just right of the square and still run across the next option;
    // that line is clipped to this checkbox's zone instead of being taken
    // whole or rejected. A line at the next square starts at/after the zone
    // end and is never this option.
    if (!_isOptionRowLine(label, candidate, optionZoneEnd, config)) {
      return null;
    }
    final bool crosses = _crossesFieldRightEdge(
      observation.rect,
      candidate.rect,
      config,
    );
    final bool extendsPastZone =
        optionZoneEnd.isFinite &&
        label.x + label.width > optionZoneEnd + config.rowTolerancePt;
    if (!crosses && !extendsPastZone) {
      return null;
    }
    final double zoneStart = math.max(fieldRight, label.x);
    final double zoneEnd = math.min(optionZoneEnd, label.x + label.width);
    if (zoneEnd - zoneStart <= 1e-9) {
      return null;
    }
    // `normalizeLabelText` removed a fused leading checkbox glyph from the
    // raw line. Those characters were the square's ink, so the clean text
    // starts after them; map it over the remainder of the line rect. Without
    // this, a short fused line estimates every word too far left.
    final int removedPrefix =
        observation.rawText.length - observation.text.length;
    final double textStartX =
        label.x + removedPrefix * (label.width / observation.rawText.length);
    final double textWidth = label.x + label.width - textStartX;
    final double charWidth = textWidth / text.length;
    if (!charWidth.isFinite || charWidth <= 0) {
      return null;
    }
    // The proportional character estimate has half a character of uncertainty
    // at a zone edge; a word whose centre lands just outside the boundary but
    // whose glyphs extend into the zone still belongs to this option (the
    // page-6 `ja` square is 1.1 pt inside the estimate).
    final double centerTolerance = charWidth / 2;
    // A clean line that starts just before the next option can be the next
    // option's word; require its centre to be strictly inside this zone. A
    // fused line keeps the half-character estimate tolerance at the edge.
    final double upperCentre = crosses
        ? zoneEnd + centerTolerance
        : zoneEnd - centerTolerance;
    int? firstStart;
    int? lastEnd;
    int index = 0;
    while (index < text.length) {
      while (index < text.length && _isLabelSpace(text.codeUnitAt(index))) {
        index++;
      }
      final int start = index;
      while (index < text.length && !_isLabelSpace(text.codeUnitAt(index))) {
        index++;
      }
      if (start == index) {
        continue;
      }
      final double center = textStartX + (start + index) / 2 * charWidth;
      if (center + centerTolerance < zoneStart || center > upperCentre) {
        continue;
      }
      firstStart ??= start;
      lastEnd = index;
    }
    if (firstStart == null || lastEnd == null) {
      return null;
    }
    String segment = normalizeLabelText(text.substring(firstStart, lastEnd))
        .trim();
    // The first word of a line that crosses the candidate's own square can
    // still carry the square glyph when normalization could not prove a
    // split. In this option context the glyph is field ink; strip it. A word
    // whose glyph was already removed by `normalizeLabelText` is left alone.
    final bool glyphAlreadyRemoved =
        observation.rawText != observation.text &&
        RegExp(r'^\s*[ODUIJNn|\\]').hasMatch(observation.rawText);
    if (firstStart == 0 && crosses && !glyphAlreadyRemoved) {
      segment = normalizeOptionLabelText(segment).trim();
    }
    if (segment.isEmpty) {
      return null;
    }
    final double x = math.max(zoneStart, textStartX + firstStart * charWidth);
    final double right = math.min(zoneEnd, textStartX + lastEnd * charWidth);
    if (right - x <= 1e-9) {
      return null;
    }
    return _OptionLabel(
      text: segment,
      rect: DisplayRect(
        x: x,
        y: label.y,
        width: right - x,
        height: label.height,
      ),
    );
  }

  static bool _isLabelSpace(int codeUnit) {
    // OCR engines emit no-break and typographic spaces between printed
    // checkbox options as well as plain blanks; they are word boundaries.
    return codeUnit == 0x20 ||
        codeUnit == 0x09 ||
        codeUnit == 0x0A ||
        codeUnit == 0x0D ||
        codeUnit == 0x00A0 ||
        codeUnit == 0x1680 ||
        (codeUnit >= 0x2000 && codeUnit <= 0x200A) ||
        codeUnit == 0x2028 ||
        codeUnit == 0x2029 ||
        codeUnit == 0x202F ||
        codeUnit == 0x205F ||
        codeUnit == 0x3000;
  }

  /// Whether [text] carries a signature keyword.
  ///
  /// Only the inline-caption ownership exception uses this: the candidate
  /// geometry is the field, and the printed prompt merely confirms that the
  /// caption below the blank signing band is the field's signature label.
  static bool _isSignatureCaption(String text) {
    for (final String key in _matchedKeys(text)) {
      if (keywordForcedType(key) == 'signature') {
        return true;
      }
    }
    return false;
  }

  /// Joins one typographic continuation line onto an owned label.
  ///
  /// A wrapped caption is printed as two OCR lines in the same column, with
  /// the second line starting in lowercase (or continuing a hyphenated word).
  /// The line boxes measure the page's line height and character advance; the
  /// continuation must be vertically adjacent within the measured line
  /// rhythm, share the label's column, and sit outside the field itself. This
  /// keeps option rows and unrelated paragraphs from merging.
  static _RankedLabel? _joinTypographicContinuation(
    _RankedLabel? label,
    FormFieldCandidate candidate,
    List<LabelObservation> observations,
    DocumentTypography typography,
    FieldTypingConfig config,
  ) {
    if (label == null) {
      return null;
    }
    final double lineHeight = typography.isMeasured
        ? typography.lineHeightPt
        : label.rect.height;
    if (!lineHeight.isFinite || lineHeight <= 0) {
      return null;
    }
    final double labelBottom = label.rect.y + label.rect.height;
    final double leftTolerance = typography.isMeasured
        ? typography.charAdvancePt * 1.5
        : label.rect.height * 0.75;
    _RankedLabel? joined;
    int? joinedIndex;
    double? joinedGap;
    for (int index = 0; index < observations.length; index++) {
      if (index == label.observationIndex) {
        continue;
      }
      final LabelObservation observation = observations[index];
      final String text = observation.text.trim();
      if (text.isEmpty ||
          observation.ocrConfidence + 1e-9 < config.minLabelConfidence) {
        continue;
      }
      if (!_startsAsContinuation(text, label.text)) {
        continue;
      }
      final DisplayRect rect = observation.rect;
      if (rect.height + 1e-9 < lineHeight * 0.6 ||
          rect.height - 1e-9 > lineHeight * 1.6) {
        continue;
      }
      if ((rect.height - label.rect.height).abs() >
          0.35 * math.max(rect.height, label.rect.height)) {
        continue;
      }
      final double gap = rect.y - labelBottom;
      if (gap < -0.2 * lineHeight || gap > 0.5 * lineHeight) {
        continue;
      }
      final double overlap = _overlap(
        label.rect.x,
        label.rect.x + label.rect.width,
        rect.x,
        rect.x + rect.width,
      );
      if ((rect.x - label.rect.x).abs() > leftTolerance &&
          overlap < 0.6 * math.min(label.rect.width, rect.width)) {
        continue;
      }
      final double verticalIntersection = _overlap(
        rect.y,
        rect.y + rect.height,
        candidate.rect.y,
        candidate.rect.y + candidate.rect.height,
      );
      final double horizontalIntersection = _overlap(
        rect.x,
        rect.x + rect.width,
        candidate.rect.x,
        candidate.rect.x + candidate.rect.width,
      );
      if (verticalIntersection > 1e-9 && horizontalIntersection > 1e-9) {
        continue; // text inside the field is content, not a continuation
      }
      if (joined != null) {
        final double existingGap = joinedGap!;
        if (gap > existingGap + 1e-9) {
          continue;
        }
        if ((gap - existingGap).abs() <= 1e-9) {
          final int existing = joinedIndex!;
          if (rect.y > observations[existing].rect.y + 1e-9) {
            continue;
          }
          if ((rect.y - observations[existing].rect.y).abs() <= 1e-9 &&
              rect.x > observations[existing].rect.x + 1e-9) {
            continue;
          }
          if ((rect.y - observations[existing].rect.y).abs() <= 1e-9 &&
              (rect.x - observations[existing].rect.x).abs() <= 1e-9 &&
              text.compareTo(observations[existing].text.trim()) >= 0) {
            continue;
          }
        }
      }
      // Only the text is joined. The owned line stays the label rectangle, so
      // a wrapped caption does not inflate the field's single-line reference
      // and cannot flip a tall field from multiline to text.
      joined = _RankedLabel(
        observationIndex: label.observationIndex,
        text: '${label.text} $text',
        rect: label.rect,
        confidence: label.confidence,
        position: label.position,
        gapPt: label.gapPt,
        score: label.score,
      );
      joinedIndex = index;
      joinedGap = gap;
    }
    return joined ?? label;
  }

  /// Whether [text] is the continuation of [previous].
  ///
  /// Lowercase starts are prose continuations; a trailing hyphen joins a word
  /// split across lines. An uppercase start is a new caption or option and is
  /// never merged.
  static bool _startsAsContinuation(String text, String previous) {
    if (_endsWithHyphen(previous)) {
      return true;
    }
    return _startsLowercase(text);
  }

  /// Whether [text] starts with a lowercase letter after trimming.
  ///
  /// German lowercase umlauts and sharp s count; an uppercase start is a new
  /// caption or option.
  static bool _startsLowercase(String text) {
    if (text.isEmpty) {
      return false;
    }
    final int first = text.runes.first;
    if (first >= 0x61 && first <= 0x7a) {
      return true;
    }
    return first == 0xe4 || first == 0xf6 || first == 0xfc || first == 0xdf;
  }

  /// Whether [text] ends in a printed word-break hyphen.
  static bool _endsWithHyphen(String text) {
    final String trimmed = text.trimRight();
    return trimmed.endsWith('-') ||
        trimmed.endsWith('\u2010') ||
        trimmed.endsWith('\u2013');
  }

  /// Whether [label] may yield to a shared [header] because it is a line of a
  /// wrapped help/instruction sentence rather than a field caption.
  ///
  /// The rule is structural, never lexical:
  ///  * the owned line starts lowercase;
  ///  * the line directly above it in the same column ends with a hyphen (a
  ///    wrapped sentence word), not an ordinary new caption;
  ///  * the chain head reached over those hyphen ends also starts lowercase
  ///    and carries several tokens (a sentence fragment). A single hyphenated
  ///    token such as `Verwandt-` is a wrapped noun and is kept;
  ///  * the shared header sits above the chain head.
  ///
  /// This lets a help band printed above a table cell fall back to its column
  /// header without treating every lowercase fragment as help text (the
  /// attempt-2 regression).
  static bool _isHelpContinuationOverride(
    _RankedLabel label,
    List<LabelObservation> observations,
    DisplayRect header,
    FieldTypingConfig config,
  ) {
    if (label.position != FieldLabelPosition.above) {
      return false;
    }
    final int? headIndex = _helpContinuationHead(
      label.observationIndex,
      observations,
      config,
    );
    if (headIndex == null) {
      return false;
    }
    final DisplayRect head = observations[headIndex].rect;
    return header.y + header.height <= head.y + config.rowTolerancePt;
  }

  /// The top line of the wrapped help chain that contains [labelIndex].
  ///
  /// Returns `null` unless the owned line is a lowercase continuation of a
  /// hyphen-ended line and the chain head is a multi-token lowercase fragment.
  static int? _helpContinuationHead(
    int labelIndex,
    List<LabelObservation> observations,
    FieldTypingConfig config,
  ) {
    if (labelIndex < 0 || labelIndex >= observations.length) {
      return null;
    }
    final LabelObservation owned = observations[labelIndex];
    if (!_startsLowercase(owned.text.trim())) {
      return null;
    }
    final Set<int> visited = <int>{labelIndex};
    LabelObservation previous = owned;
    int? head;
    for (int guard = 0; guard < 32; guard++) {
      final int? above = _lineAbove(previous, observations, config, visited);
      if (above == null || !_endsWithHyphen(observations[above].text.trim())) {
        break;
      }
      visited.add(above);
      head = above;
      previous = observations[above];
    }
    if (head == null) {
      return null;
    }
    final String headText = observations[head].text.trim();
    if (!_startsLowercase(headText)) {
      return null;
    }
    final List<String> tokens = headText
        .split(RegExp(r'\s+'))
        .where((String token) => token.isNotEmpty)
        .toList();
    return tokens.length >= 2 ? head : null;
  }

  /// The nearest credible line directly above [line] in its column.
  static int? _lineAbove(
    LabelObservation line,
    List<LabelObservation> observations,
    FieldTypingConfig config,
    Set<int> exclude,
  ) {
    final DisplayRect rect = line.rect;
    final double lineHeight = rect.height;
    int? bestIndex;
    double? bestGap;
    for (int index = 0; index < observations.length; index++) {
      if (exclude.contains(index)) {
        continue;
      }
      final LabelObservation candidate = observations[index];
      if (candidate.text.trim().isEmpty) {
        continue;
      }
      final DisplayRect other = candidate.rect;
      final double gap = rect.y - (other.y + other.height);
      if (gap < -0.2 * lineHeight || gap > 0.75 * lineHeight) {
        continue;
      }
      final double overlap = _overlap(
        rect.x,
        rect.x + rect.width,
        other.x,
        other.x + other.width,
      );
      if ((other.x - rect.x).abs() > 0.75 * lineHeight &&
          overlap + 1e-9 < 0.5 * math.min(rect.width, other.width)) {
        continue;
      }
      if (bestGap == null || gap < bestGap - 1e-9) {
        bestGap = gap;
        bestIndex = index;
        continue;
      }
      if ((gap - bestGap).abs() <= 1e-9) {
        final int incumbentIndex = bestIndex!;
        final DisplayRect incumbent = observations[incumbentIndex].rect;
        if (other.x < incumbent.x - 1e-9 ||
            ((other.x - incumbent.x).abs() <= 1e-9 &&
                candidate.text.compareTo(observations[incumbentIndex].text) <
                    0)) {
          bestIndex = index;
        }
      }
    }
    return bestIndex;
  }

  static double _gapShare(double gap, double maxGap) {
    if (maxGap <= 0) {
      return gap <= 0 ? 0 : 1;
    }
    return (gap / maxGap).clamp(0.0, 1.0);
  }

  static int _compareCheckboxRanked(
    _RankedLabel first,
    _RankedLabel second,
    FieldTypingConfig config,
  ) {
    return _compareRanked(first, second, checkbox: true, config: config);
  }

  /// Position priority; checkboxes rank `right` above `left` (T402).
  ///
  /// A non-checkbox signature cell's own inline prompt (a `below` label at
  /// its bottom edge, within
  /// [FieldTypingConfig.inlineSignatureCaptionMaxGapPt] and carrying a
  /// signature keyword) ranks before `left` and `above`: it belongs to the
  /// cell it is printed in, not to a repeated prompt in the row above.
  static int _positionPriority(
    _RankedLabel label, {
    required bool checkbox,
    required FieldTypingConfig config,
  }) {
    if (!checkbox) {
      if (label.position == FieldLabelPosition.below &&
          label.gapPt <= config.inlineSignatureCaptionMaxGapPt + 1e-9 &&
          _isSignatureCaption(label.text)) {
        return 0;
      }
      return switch (label.position) {
        FieldLabelPosition.left => 1,
        FieldLabelPosition.above => 2,
        FieldLabelPosition.right => 3,
        FieldLabelPosition.below => 4,
      };
    }
    return switch (label.position) {
      FieldLabelPosition.right => 0,
      FieldLabelPosition.left => 1,
      FieldLabelPosition.above => 2,
      FieldLabelPosition.below => 3,
    };
  }

  static int _compareRanked(
    _RankedLabel first,
    _RankedLabel second, {
    bool checkbox = false,
    required FieldTypingConfig config,
  }) {
    final int result = _positionPriority(
      first,
      checkbox: checkbox,
      config: config,
    ).compareTo(_positionPriority(second, checkbox: checkbox, config: config));
    if (result != 0) {
      return result;
    }
    return _compareRankedTail(first, second);
  }

  /// Ownership comparison: each owner uses its own kind's position priority.
  static int _compareOwnerRanked(
    List<FormFieldCandidate> candidates,
    List<List<_RankedLabel>> ranked,
    int first,
    int second,
    FieldTypingConfig config,
  ) {
    final _RankedLabel a = ranked[first].first;
    final _RankedLabel b = ranked[second].first;
    final int result =
        _positionPriority(
          a,
          checkbox: candidates[first].kind == FormFieldKind.checkbox,
          config: config,
        ).compareTo(
          _positionPriority(
            b,
            checkbox: candidates[second].kind == FormFieldKind.checkbox,
            config: config,
          ),
        );
    if (result != 0) {
      return result;
    }
    return _compareRankedTail(a, b);
  }

  static int _compareRankedTail(_RankedLabel first, _RankedLabel second) {
    int result = second.score.compareTo(first.score);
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
    _RankedLabel owned,
    FieldTypingConfig config,
  ) {
    // The field's own inline signature prompt is the owned label by geometry;
    // an unrelated paragraph further below is not a competing label. Without
    // this, the conservative conflict rule would downgrade a real signature
    // cell to `text` whenever page prose follows the cell.
    if (_isInlineSignatureCaption(owned, config)) {
      return false;
    }
    // Any two plausible lines in the owned position class with contradictory
    // semantics are ambiguous, not just the top two. A non-caption line
    // (a bare item number or glyph) is evidence here but is never owned.
    if (_hasPositionConflict(ranked, owned, config)) {
      return true;
    }
    _RankedLabel? competitor;
    for (final _RankedLabel label in ranked) {
      if (identical(label, owned) || label.position != owned.position) {
        continue;
      }
      competitor = label;
      break;
    }
    if (competitor == null) {
      return false;
    }
    return (owned.score - competitor.score).abs() <=
        config.ambiguityScoreMargin + 1e-9;
  }

  /// Whether [label] is a signature prompt at the field's bottom edge.
  ///
  /// This is the inline caption the mask rule keeps separate from the blank
  /// signing band; it owns the field and is not made ambiguous by text that
  /// merely follows the cell further down the page.
  static bool _isInlineSignatureCaption(
    _RankedLabel? label,
    FieldTypingConfig config,
  ) {
    return label != null &&
        label.position == FieldLabelPosition.below &&
        label.gapPt <= config.inlineSignatureCaptionMaxGapPt + 1e-9 &&
        _isSignatureCaption(label.text);
  }

  /// Contradictory semantics among the labels sharing [ranked]'s best
  /// position class.
  static bool _hasPositionConflict(
    List<_RankedLabel> ranked,
    _RankedLabel owned,
    FieldTypingConfig config,
  ) {
    if (_isInlineSignatureCaption(owned, config)) {
      return false;
    }
    final List<_RankedLabel> same = <_RankedLabel>[owned];
    for (final _RankedLabel label in ranked) {
      if (!identical(label, owned) && label.position == owned.position) {
        same.add(label);
      }
    }
    return _hasSemanticConflict(same);
  }

  static bool _hasSemanticConflict(List<_RankedLabel> ranked) {
    if (ranked.length < 2) {
      return false;
    }
    // Date keyword ownership: a neutral label (a stacked `Geburtsort` header,
    // a bare item number, page prose) supplies evidence but forces no type,
    // so it must not demote a `Geburtsdatum` label to text. Only a competing
    // label that forces a different type (`number`, a date-guarded or
    // numeric-looking `text`, `signature`) still contradicts the date and
    // keeps the conservative text result. The date claim is detected in the
    // whole same-position set, not only at the top rank: a neutral sibling
    // field label can outrank the printed date label in a stacked block, and
    // the owned date label may be the shared column header that rank order
    // does not select. Every other keyword class keeps the documented
    // conservative comparison below, where a neutral label reads as text and
    // can still conflict.
    bool hasDateClaim = false;
    for (final _RankedLabel label in ranked) {
      if (_semanticClaim(label.text) == 'date') {
        hasDateClaim = true;
        break;
      }
    }
    if (hasDateClaim) {
      for (final _RankedLabel label in ranked) {
        final String? claim = _semanticClaim(label.text);
        if (claim != null && claim != 'date') {
          return true;
        }
      }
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

  /// Maximum vertical gap of a shared table-column header.
  static const double _tableHeaderMaxGapPt = 300;

  /// Minimum number of aligned cells a shared table-column header must cover.
  static const int _tableHeaderMinGroupSize = 2;

  /// A header wider than this factor of a member cell is a section title.
  static const double _tableHeaderMaxWidthFactor = 2.0;

  /// Shares a printed table-column header with the aligned cells below it.
  ///
  /// Contract §2's one-label-per-field rule is relaxed only for a header that
  /// is printed above a deterministic column group: at least two candidates
  /// whose x-ranges overlap, whose gap is at most [_tableHeaderMaxGapPt], and
  /// whose width bound excludes a full-width section title. A cell that
  /// already owns a nearer label keeps it; only null cells receive the header.
  /// This is what lets a Word-table form type a `Geburtsdatum` column as
  /// `date` and a `Betrag` column as `number`.
  static void _shareColumnHeaders(
    List<FormFieldCandidate> candidates,
    List<LabelObservation> observations,
    List<_RankedLabel?> owned,
    FieldTypingConfig config,
  ) {
    final List<int> order =
        List<int>.generate(observations.length, (int i) => i)
          ..sort((int first, int second) {
            final LabelObservation a = observations[first];
            final LabelObservation b = observations[second];
            final int byY = a.rect.y.compareTo(b.rect.y);
            if (byY != 0) {
              return byY;
            }
            final int byX = a.rect.x.compareTo(b.rect.x);
            if (byX != 0) {
              return byX;
            }
            final int byText = a.text.compareTo(b.text);
            if (byText != 0) {
              return byText;
            }
            return first.compareTo(second);
          });
    for (final int observationIndex in order) {
      final LabelObservation observation = observations[observationIndex];
      final String text = observation.text.trim();
      if (text.isEmpty ||
          observation.ocrConfidence + 1e-9 < config.minLabelConfidence ||
          _isBareDateMask(text) ||
          !_hasCaptionLetter(text) ||
          _isUnitAnnotation(text)) {
        continue;
      }
      final DisplayRect header = observation.rect;
      // A printed header is outside every input area. Text inside a detected
      // field is that field's content/value, never a header for lower cells;
      // `_rank` already excludes it for the field itself.
      if (candidates.any(
        (FormFieldCandidate candidate) =>
            _isInsideField(header, candidate.rect),
      )) {
        continue;
      }
      final double headerBottom = header.y + header.height;
      final List<int> members = <int>[];
      for (int index = 0; index < candidates.length; index++) {
        final FormFieldCandidate candidate = candidates[index];
        final DisplayRect field = candidate.rect;
        if (headerBottom > field.y + config.rowTolerancePt) {
          continue;
        }
        final double overlap = _overlap(
          header.x,
          header.x + header.width,
          field.x,
          field.x + field.width,
        );
        final double narrower = math.min(header.width, field.width);
        if (overlap + 1e-9 < config.columnOverlapFraction * narrower) {
          continue;
        }
        if (header.width > _tableHeaderMaxWidthFactor * field.width) {
          continue;
        }
        if (field.y - headerBottom > _tableHeaderMaxGapPt + 1e-9) {
          continue;
        }
        members.add(index);
      }
      if (members.length < _tableHeaderMinGroupSize) {
        continue;
      }
      bool aligned = true;
      for (int first = 0; first < members.length && aligned; first++) {
        for (int second = first + 1; second < members.length; second++) {
          final DisplayRect a = candidates[members[first]].rect;
          final DisplayRect b = candidates[members[second]].rect;
          final double overlap = _overlap(
            a.x,
            a.x + a.width,
            b.x,
            b.x + b.width,
          );
          final double narrower = math.min(a.width, b.width);
          if (overlap + 1e-9 < config.columnOverlapFraction * narrower) {
            aligned = false;
            break;
          }
        }
      }
      if (!aligned) {
        continue;
      }
      for (final int index in members) {
        final _RankedLabel? existing = owned[index];
        if (existing != null &&
            !_isHelpContinuationOverride(
              existing,
              observations,
              header,
              config,
            )) {
          continue;
        }
        final DisplayRect field = candidates[index].rect;
        owned[index] = _RankedLabel(
          observationIndex: observationIndex,
          text: text,
          rect: header,
          confidence: observation.ocrConfidence,
          position: FieldLabelPosition.above,
          gapPt: field.y - headerBottom,
          score: 0.5,
        );
      }
    }
  }

  /// Resolves best-label ownership; returns the owned label per candidate.
  static List<_RankedLabel?> _resolveOwnership(
    List<FormFieldCandidate> candidates,
    List<List<_RankedLabel>> ranked,
    FieldTypingConfig config,
    double? singleLineMedianHeightPt,
  ) {
    final List<_RankedLabel?> owned = <_RankedLabel?>[
      for (final List<_RankedLabel> labels in ranked) _firstOwnable(labels),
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
          final int byRank = _compareOwnerRanked(
            candidates,
            ranked,
            first,
            second,
            config,
          );
          if (byRank != 0) {
            return byRank;
          }
          return first.compareTo(second);
        });
      if (_isAlignedCheckboxGroup(
        candidates,
        owners,
        singleLineMedianHeightPt,
      )) {
        // Contract §2 exception: checkboxes that share one heading label (a
        // single "Ja" above a checkbox row) keep it on every group member.
        continue;
      }
      // A fused option line can also be claimed as a below/left caption by a
      // multiline writing block. The aligned checkbox subgroup still owns its
      // options; the writing block falls back to its own shared header.
      final List<int> checkboxOwners = owners
          .where(
            (int index) => candidates[index].kind == FormFieldKind.checkbox,
          )
          .toList();
      if (checkboxOwners.length >= 2 &&
          _isAlignedCheckboxGroup(
            candidates,
            checkboxOwners,
            singleLineMedianHeightPt,
          )) {
        for (final int loser in owners) {
          if (candidates[loser].kind != FormFieldKind.checkbox) {
            owned[loser] = null;
          }
        }
        continue;
      }
      for (final int loser in sorted.skip(1)) {
        owned[loser] = null;
      }
    }
    return owned;
  }

  /// The highest-ranked caption that may own the field.
  ///
  /// A non-caption line stays in the ranked evidence for ambiguity, but it
  /// never becomes the emitted label.
  static _RankedLabel? _firstOwnable(List<_RankedLabel> labels) {
    for (final _RankedLabel label in labels) {
      if (label.ownable) {
        return label;
      }
    }
    return null;
  }

  static bool _isAlignedCheckboxGroup(
    List<FormFieldCandidate> candidates,
    List<int> owners,
    double? singleLineMedianHeightPt,
  ) {
    for (final int index in owners) {
      final FormFieldCandidate candidate = candidates[index];
      if (candidate.kind == FormFieldKind.checkbox) {
        continue;
      }
      // A multiline writing block immediately beside a checkbox option shares
      // that option's caption (the option names the writing area).
      if (!_isMultilineGeometry(candidate.rect, singleLineMedianHeightPt)) {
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

  static FieldAssignment _untypedAssignment(FormFieldCandidate candidate) {
    return FieldAssignment._(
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

  static FieldAssignment _buildAssignment({
    required FormFieldCandidate candidate,
    required _RankedLabel? label,
    required bool ambiguous,
    required bool conflict,
    required List<LabelObservation> observations,
    required double? singleLineMedianHeightPt,
    required FieldTypingConfig config,
  }) {
    if (label == null) {
      // The mask is evidence, not a label: a field whose only evidence is its
      // own credible `TT.MM.JJJJ` is typed `date` (T389H parity). A checkbox
      // keeps its geometry type, and everything else stays untyped.
      final bool hasDateMask = _hasOwnDateMask(candidate, observations, config);
      if (!hasDateMask && candidate.kind != FormFieldKind.checkbox) {
        return _untypedAssignment(candidate);
      }
      return FieldAssignment._(
        id: candidate.id,
        pageIndex: candidate.pageIndex,
        kind: candidate.kind,
        rect: candidate.rect,
        proposedType: candidate.kind == FormFieldKind.checkbox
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
    // The field's own label is the closest single-line reference: a small
    // page median (fine print) must not turn a normally-sized single-line
    // field into a multiline block. The page median remains the fallback for
    // an unlabelled or unusually short label.
    final double singleLineReference = math.max(
      singleLineMedianHeightPt ?? 0.0,
      label.rect.height,
    );
    final bool multilineGeometry =
        candidate.kind != FormFieldKind.checkbox &&
        _isMultilineGeometry(candidate.rect, singleLineReference);
    // The unit may be printed inside the value box, where the production
    // text mask paints the field interior white before OCR; the in-field unit
    // is therefore not observable. The owned label is: the real living-area
    // label names `Quadratmeter` in an instruction sentence. A single-line
    // non-checkbox field thus becomes numeric from the label alone, while a
    // prose question (`Wie viele Quadratmeter ...?`) stays `text`.
    final bool measurementValue =
        candidate.kind != FormFieldKind.checkbox &&
        _isMeasurementValue(
          labelText: label.text,
          multilineGeometry: multilineGeometry,
        );
    // §3.2 step 1: a checkbox-kind candidate is `checkbox` from geometry, no
    // semantics needed. Its printed label names the option, not the value's
    // type or format, so a keyword inside an option name (`Hauptmieter(in)`,
    // `... in Hoehe`, `Geburtsdatum`) must not add a numeric/date keyword or
    // `numeric_context` cue to the checkbox. Non-checkbox candidates keep the
    // full keyword evidence and typing path.
    final _Semantics? semantics = candidate.kind == FormFieldKind.checkbox
        ? null
        : _semantics(
            label.text,
            hasDateMask,
            multilineGeometry: multilineGeometry,
            measurementValue: measurementValue,
          );
    final String proposedType;
    if (candidate.kind == FormFieldKind.checkbox) {
      proposedType = 'checkbox';
    } else if (ambiguous && conflict) {
      // Contradictory labels: never force a specific semantic type.
      proposedType = 'text';
    } else {
      proposedType = semantics!.type;
    }

    final List<String> cues = <String>[
      ..._alignmentCues(label.position),
      if (semantics != null) ...semantics.keywordCues,
      if (semantics != null && semantics.hasNumericFamily) 'numeric_context',
      if (hasDateMask) 'date_context',
    ]..sort();

    final double positionWeight = switch (label.position) {
      FieldLabelPosition.left => 1.0,
      FieldLabelPosition.above => 0.85,
      FieldLabelPosition.right => 0.8,
      FieldLabelPosition.below => 0.7,
    };
    final double gapFactor =
        1 / (1 + label.gapPt / math.max(1, candidate.rect.height));
    double confidence = label.confidence * positionWeight * gapFactor;
    if (ambiguous) {
      confidence *= config.ambiguousConfidenceFactor;
    }

    return FieldAssignment._(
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

  static List<String> _alignmentCues(FieldLabelPosition position) {
    switch (position) {
      case FieldLabelPosition.left:
        return const <String>['ocr_alignment_right'];
      case FieldLabelPosition.above:
        return const <String>['ocr_alignment_below'];
      case FieldLabelPosition.right:
        return const <String>[];
      case FieldLabelPosition.below:
        return const <String>['label_below'];
    }
  }

  static bool _ownsDateMask(
    FormFieldCandidate candidate,
    _RankedLabel selected,
    List<LabelObservation> observations,
    FieldTypingConfig config,
  ) {
    if (_containsDateMask(selected.text)) {
      return true;
    }
    for (final LabelObservation observation in observations) {
      if (observation.ocrConfidence + 1e-9 < config.minLabelConfidence) {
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
    FormFieldCandidate candidate,
    List<LabelObservation> observations,
    FieldTypingConfig config,
  ) {
    final DisplayRect field = candidate.rect;
    for (final LabelObservation observation in observations) {
      if (observation.ocrConfidence + 1e-9 < config.minLabelConfidence) {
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
    List<LabelObservation> observations,
    FieldTypingConfig config,
  ) {
    final List<double> heights = <double>[
      for (final LabelObservation observation in observations)
        if (observation.ocrConfidence + 1e-9 >= config.minLabelConfidence &&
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
    final double heightThreshold = math.max(
      _multilineHeightFactor * singleLineMedianHeightPt,
      _multilineMinHeightPt,
    );
    if (rect.height < heightThreshold - 1e-9 ||
        rect.width < _multilineMinWidthPt - 1e-9) {
      return false;
    }
    // A box much wider than it is tall is a single-line input even when its
    // detected rectangle includes a few points of padding; a real multiline
    // block cannot be 8x wider than high.
    return rect.width < _multilineMaxAspectRatio * rect.height;
  }

  /// Whether this field's owned label makes it a measurement value.
  ///
  /// A measurement noun (`Quadratmeter`, `qm`, a `...fläche` compound) or a
  /// printed unit (`m 2`, `m2`, `m²`, `qm`) is numeric evidence for a
  /// single-line value box, including the form's long instruction sentences.
  /// A tall prose block is never a measurement value, and a question
  /// (`Wie viele Quadratmeter ...?`, `Wie hoch ist die Wohnfläche`) stays
  /// `text`.
  static bool _isMeasurementValue({
    required String labelText,
    required bool multilineGeometry,
  }) {
    if (multilineGeometry) {
      return false;
    }
    final bool namesMeasurement =
        _containsMeasurementWord(labelText) ||
        _containsMeasurementUnit(labelText);
    if (!namesMeasurement) {
      return false;
    }
    return !_isMeasurementQuestion(labelText);
  }

  /// A prose question about a measurement is not a value field.
  ///
  /// The instruction on the qualification form is not a question (it may start
  /// with `Falls`/`Geben`), so it remains numeric evidence. Only question
  /// punctuation or a leading question word rejects the measurement cue.
  static bool _isMeasurementQuestion(String text) {
    final String normalized = _normalizeForMatching(text);
    if (normalized.contains('?')) {
      return true;
    }
    for (final RegExpMatch match in _wordTokenPattern.allMatches(normalized)) {
      return _measurementQuestionHeads.contains(match.group(0)!);
    }
    return false;
  }

  /// A measurement noun at a word boundary, including `...fläche` compounds.
  static bool _containsMeasurementWord(String text) {
    final String normalized = _normalizeForMatching(text);
    for (final RegExpMatch match in _wordTokenPattern.allMatches(normalized)) {
      final String token = match.group(0)!;
      if (_measurementNouns.contains(token) || token.endsWith('flaeche')) {
        return true;
      }
    }
    return false;
  }

  /// A printed measurement unit at word boundaries (`m 2`, `m2`, `m²`, `qm`).
  static bool _containsMeasurementUnit(String text) {
    final String normalized = _normalizeForMatching(text);
    for (final String unit in _measurementUnits) {
      if (_containsBounded(normalized, unit)) {
        return true;
      }
    }
    return false;
  }

  static bool _containsBounded(String normalized, String lexeme) {
    int index = normalized.indexOf(lexeme);
    while (index >= 0) {
      final int end = index + lexeme.length;
      final bool leftBounded =
          index == 0 || !_isWordUnit(normalized.codeUnitAt(index - 1));
      final bool rightBounded =
          end >= normalized.length || !_isWordUnit(normalized.codeUnitAt(end));
      if (leftBounded && rightBounded) {
        return true;
      }
      index = normalized.indexOf(lexeme, index + 1);
    }
    return false;
  }

  static _Semantics _semantics(
    String text,
    bool hasDateMask, {
    bool multilineGeometry = false,
    bool measurementValue = false,
  }) {
    final List<String> keys = _matchedKeys(text);
    final List<String> cues = <String>[
      for (final String key in keys) 'keyword_$key',
    ];
    final Set<String> forcedTypes = <String>{
      for (final String key in keys)
        if (keywordForcedType(key) case final String type) type,
    };
    final bool dateGuarded = keys.any(_dateGuardKeys.contains);
    // The keyword class's own claim, or null when the label is neutral. The
    // date claim is compared with competing claims in `_hasSemanticConflict`;
    // the measurement, geometry/mask/default fallbacks below are this field's
    // type, not a label claim.
    final String? keywordType;
    // §3.2 precedence: the keyword class (step 2) wins over the measurement
    // context and over geometry (step 3) and the date mask (step 4). A
    // measurement value only types a field no keyword class typed; geometry
    // then only types a field no measurement/keyword typed, and a mask only a
    // field no geometry typed.
    if (forcedTypes.contains('date') && !dateGuarded) {
      keywordType = 'date';
    } else if (forcedTypes.contains('number')) {
      keywordType = 'number';
    } else if (forcedTypes.contains('text')) {
      keywordType = 'text';
    } else if (forcedTypes.contains('signature')) {
      keywordType = 'signature';
    } else {
      keywordType = null;
    }
    final String type;
    if (keywordType != null) {
      type = keywordType;
    } else if (measurementValue) {
      type = 'number';
    } else if (multilineGeometry) {
      type = 'multiline';
    } else if (hasDateMask && !dateGuarded) {
      type = 'date';
    } else {
      type = 'text';
    }
    // `text` is forced both by the numeric-looking keys (PLZ/Telefon) and by
    // the date guards. Only the former imply digits (§3.1 numeric_context);
    // a guarded date word must not claim numeric evidence. A measurement
    // value is digit-bearing evidence even though it has no keyword class.
    final bool hasNumericFamily =
        forcedTypes.contains('number') ||
        measurementValue ||
        (forcedTypes.contains('text') && !dateGuarded);
    return _Semantics(
      type: type,
      keywordType: keywordType,
      keywordCues: cues,
      hasNumericFamily: hasNumericFamily,
    );
  }

  /// The type claim of [text]'s keyword class, or null when it is neutral.
  static String? _semanticClaim(String text) =>
      _semantics(text, false).keywordType;

  /// The effective semantic type used for the conservative comparisons.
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

  /// Matches lexicon v1 keys with the documented folding and word boundaries.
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

/// §3.2 multiline height factor, absolute minimum height/width and aspect cap.
/// A box shorter than 24 pt cannot hold two readable text lines, and a box
/// more than 8x wider than high is a single-line input even if its detected
/// rectangle carries a few points of padding.
const double _multilineHeightFactor = 2.2;
const double _multilineMinHeightPt = 24;
const double _multilineMinWidthPt = 80;
const double _multilineMaxAspectRatio = 8;

/// §3.2 date-guard keys that suppress a date keyword in the same label.
const Set<String> _dateGuardKeys = <String>{'monat', 'zeitraum', 'von', 'bis'};

/// The §3.2 printed date-mask pattern.
final RegExp _dateMaskPattern = RegExp(
  r'(?:^|[^a-z0-9])tt\.mm\.jjjj(?:$|[^a-z0-9])',
);

/// Measurement nouns that can name a numeric area/measurement value.
///
/// `...fläche` compounds (`Wohnfläche`, `Gesamtfläche`) are matched by suffix
/// in [_containsMeasurementWord]; this set holds the invariant nouns.
const Set<String> _measurementNouns = <String>{
  'quadratmeter',
  'quadratmetern',
  'qm',
};

/// Printed measurement units. `m 2` is the qualification form's OCR spelling.
const Set<String> _measurementUnits = <String>{'qm', 'm2', 'm²', 'm 2'};

/// Printed unit/currency words that can stand alone as an annotation.
const Set<String> _unitAnnotationWords = <String>{'euro', 'eur', '€', 'cent'};

/// Prepositions/editing words that may surround a unit annotation.
const Set<String> _unitAnnotationStopWords = <String>{
  'in',
  'ca',
  'circa',
  'angabe',
  'bitte',
  'der',
  'die',
  'das',
  'und',
  'pro',
  'je',
  'zu',
  'von',
};

/// Word tokens in the folded label text.
final RegExp _wordTokenPattern = RegExp(r'[a-z0-9]+');

/// First tokens of prose questions that never stand as value labels.
const Set<String> _measurementQuestionHeads = <String>{
  'wie',
  'wieviel',
  'wieviele',
  'welche',
  'welcher',
  'welches',
  'ist',
  'sind',
  'hat',
  'haben',
  'wird',
  'werden',
  'ob',
};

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
        _Lexeme(key, FieldTyping._normalizeForMatching(key)),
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

/// A checkbox option label after the field's writable square was separated.
final class _OptionLabel {
  const _OptionLabel({required this.text, required this.rect});

  final String text;
  final DisplayRect rect;
}

final class _RankedLabel {
  const _RankedLabel({
    required this.observationIndex,
    required this.text,
    required this.rect,
    required this.confidence,
    required this.position,
    required this.gapPt,
    required this.score,
    this.ownable = true,
  });

  final int observationIndex;
  final String text;
  final DisplayRect rect;
  final double confidence;
  final FieldLabelPosition position;
  final double gapPt;
  final double score;

  /// Whether this line may own the field as its caption.
  ///
  /// Non-caption lines (bare item numbers, private-use glyphs) participate in
  /// the conservative ambiguity comparison but are never emitted.
  final bool ownable;
}

final class _Semantics {
  const _Semantics({
    required this.type,
    required this.keywordType,
    required this.keywordCues,
    required this.hasNumericFamily,
  });

  final String type;

  /// The type this label's keyword class forces, or null when it is neutral.
  final String? keywordType;

  final List<String> keywordCues;
  final bool hasNumericFamily;
}

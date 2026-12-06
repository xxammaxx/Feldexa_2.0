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
// checkbox's. When the adapter supplies real element boxes
// (`LabelObservation.words`), the split uses those boxes instead: each word
// whose centre lies in the zone belongs to the option, and a word box that
// starts inside the square loses the square glyph fused to its front. An
// empty word list is the only fallback signal and keeps the proportional
// estimate. This separates the field ink (the square) from the printed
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
// date and keeps the conservative text result. Number ownership follows the
// same rule: a neutral co-label (an option word above the page-4 amount cell,
// the `Gesamtfläche` heading beside the page-6 measurement instruction) does
// not demote a `Betrag` caption; only a competing forced type does. Every
// other keyword class keeps the conservative comparison. A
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
// Caption blocks. A block is one display unit, but its typing unit depends on
// how the lines are printed. A wrapped caption (`Monatlicher Be-` /
// `trag (in Euro)`) is typed from its joined text, because the value keyword
// may be split across the lines. A stack of complete captions
// (`Geburtsdatum,` over `Geburtsort`) keeps per-cell ownership: the place cell
// types from `Geburtsort` and stays `text`, the date cells below type from the
// date line. A shared stacked header never falls back to another cell's
// claimed line; its unclaimed cells take the top (column-name) line.
//
// Compound heads. German compounds carry the type in their last component
// (`Gesamtbetrag`, `Antragsdatum`, `Jahresmiete`). A forced-type lexicon key
// of at least four characters matches as a compound head when no whole-word
// key matches; this is the same morphological rule the label scorer applies
// to value nouns, not a new vocabulary entry. The rule is scoped to a short
// printed value caption (sentence punctuation and a token limit, mirroring the
// scorer's value-label guard): a prose instruction such as `(Falls Sie in
// Untermiete wohnen, ...)` contains a value-noun compound but asks for a
// measurement, so `Untermiete` must not add a `Miete` number claim.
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

import 'controlled_option_normalization.dart';
import 'document_typography.dart';
import 'form_field_detector.dart';
import 'geometry_detector.dart';
import 'keyword_lexicon.dart';
import 'label_observation.dart';
import 'suggestion_schema.dart';

part 'caption_blocks.dart';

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
    this.maxSameRowLabelGapPt = double.infinity,
    this.maxSameRowRightLabelGapPt = double.infinity,
    this.minLabelHeightPt = 0,
    this.maxLabelHeightPt = double.infinity,
    this.labelRepairEnabled = false,
    this.labelRepairHeaderReachPt = 140.0,
  }) : assert(minLabelConfidence >= 0 && minLabelConfidence <= 1),
       assert(maxGapHeightFactor > 0),
       assert(rowOverlapFraction > 0 && rowOverlapFraction <= 1),
       assert(columnOverlapFraction > 0 && columnOverlapFraction <= 1),
       assert(rowTolerancePt >= 0),
       assert(ambiguityScoreMargin >= 0),
       assert(ambiguousConfidenceFactor >= 0 && ambiguousConfidenceFactor <= 1),
       assert(alignmentBonus >= 0),
       assert(inlineSignatureCaptionMaxGapPt >= 0),
       assert(maxSameRowLabelGapPt >= 0),
       assert(maxSameRowRightLabelGapPt >= 0),
       assert(minLabelHeightPt >= 0),
       assert(maxLabelHeightPt >= minLabelHeightPt),
       assert(labelRepairHeaderReachPt >= 0);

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

  /// Largest same-row horizontal gap for a left caption.
  ///
  /// A printed caption is adjacent to its field; text further away on the same
  /// row is another cell's content. `infinity` means the historical unbounded
  /// rule (the production calibration uses a finite 40 x line-height reach).
  final double maxSameRowLabelGapPt;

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

  /// Whether the multiline label repair pass runs.
  ///
  /// On in [production] after the reviewed merged-HEAD E2E showed a gain with
  /// no coverage, checkbox, CER or export regression. The flag remains so a
  /// caller can disable the pass with
  /// `FieldTypingConfig(labelRepairEnabled: false)`; rollback is this flag,
  /// not a data migration.
  final bool labelRepairEnabled;

  /// Largest vertical reach of a column header above a multiline field.
  ///
  /// The default is the lab calibration (140 pt at the document body line).
  /// [calibrated] replaces it with a multiple of the measured line height on a
  /// page that has a measured type scale.
  final double labelRepairHeaderReachPt;

  /// The production configuration.
  ///
  /// The multiline label repair is enabled; pass
  /// `FieldTypingConfig(labelRepairEnabled: false)` to turn it off.
  static const FieldTypingConfig production = FieldTypingConfig(
    labelRepairEnabled: true,
  );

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
      maxSameRowLabelGapPt: lineHeight * DocumentTypography.sameRowReachFactor,
      maxSameRowRightLabelGapPt:
          lineHeight * DocumentTypography.sameRowRightReachFactor,
      minLabelHeightPt: lineHeight * DocumentTypography.minLabelHeightFactor,
      maxLabelHeightPt: lineHeight * DocumentTypography.maxLabelHeightFactor,
      labelRepairEnabled: labelRepairEnabled,
      labelRepairHeaderReachPt:
          lineHeight * DocumentTypography.labelRepairHeaderReachFactor,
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
    required this.rawLabelText,
    required this.labelRect,
    required this.labelPosition,
    required this.labelConfidence,
    required this.assignmentConfidence,
    required this.labelScore,
    required this.labelGapPt,
    required this.ambiguousLabel,
    required List<String> addedCues,
    this.labelRepairReason,
    this.labelRepairBlockId,
    this.labelRepairGapPt,
    this.labelRepairSupport,
    this.labelRepairRelation,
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
  ///
  /// For a controlled option normalization this is the normalized label
  /// (`ja`); [rawLabelText] keeps the pre-normalization observation.
  final String? labelText;

  /// The owned label's text before controlled option normalization, or `null`
  /// when no label is owned.
  ///
  /// Equal to [labelText] when no controlled rule applied. The raw OCR line
  /// itself is always retained by `LabelObservation.rawText`.
  final String? rawLabelText;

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

  /// The multiline repair rule that replaced [rawLabelText], or null.
  ///
  /// One of `local_above_caption`, `column_header`, `unit_annotation` or
  /// `inline_caption`. Null for an untouched assignment.
  final String? labelRepairReason;

  /// Deterministic id of the caption block the repair used.
  final String? labelRepairBlockId;

  /// Vertical gap in points between the repair block and the field.
  ///
  /// Null for the inline observation whose block is inside the field.
  final double? labelRepairGapPt;

  /// How the pre-repair label was supported: `exact`, `heading` or `none`.
  final String? labelRepairSupport;

  /// Where the repair block sits relative to the field: `above` or `inline`.
  final String? labelRepairRelation;

  /// A report-ready summary including the label text (document content).
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'pageIndex': pageIndex,
    'kind': kind.name,
    'proposedType': proposedType,
    'labelText': labelText,
    'rawLabelText': rawLabelText,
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
    'labelRepairReason': labelRepairReason,
    'labelRepairBlockId': labelRepairBlockId,
    'labelRepairGapPt': labelRepairGapPt,
    'labelRepairSupport': labelRepairSupport,
    'labelRepairRelation': labelRepairRelation,
  };

  /// Returns this assignment with a controlled option label applied.
  ///
  /// [rawLabelText] keeps the pre-normalization text so the raw observation is
  /// not lost.
  FieldAssignment _withControlledLabel(String normalizedText) {
    return FieldAssignment._(
      id: id,
      pageIndex: pageIndex,
      kind: kind,
      rect: rect,
      proposedType: proposedType,
      labelText: normalizedText,
      rawLabelText: rawLabelText ?? labelText,
      labelRect: labelRect,
      labelPosition: labelPosition,
      labelConfidence: labelConfidence,
      assignmentConfidence: assignmentConfidence,
      labelScore: labelScore,
      labelGapPt: labelGapPt,
      ambiguousLabel: ambiguousLabel,
      addedCues: addedCues,
      labelRepairReason: labelRepairReason,
      labelRepairBlockId: labelRepairBlockId,
      labelRepairGapPt: labelRepairGapPt,
      labelRepairSupport: labelRepairSupport,
      labelRepairRelation: labelRepairRelation,
    );
  }

  /// Returns this assignment with a multiline repair label applied.
  ///
  /// [rawLabelText] keeps the pre-repair label so the original OCR evidence is
  /// never overwritten; the assignment type and geometry stay unchanged.
  FieldAssignment _withRepairedLabel(_LabelRepair repair) {
    return FieldAssignment._(
      id: id,
      pageIndex: pageIndex,
      kind: kind,
      rect: rect,
      proposedType: proposedType,
      labelText: FieldTyping._displayText(repair.newLabel),
      rawLabelText: rawLabelText ?? labelText,
      labelRect: labelRect,
      labelPosition: labelPosition,
      labelConfidence: labelConfidence,
      assignmentConfidence: assignmentConfidence,
      labelScore: labelScore,
      labelGapPt: labelGapPt,
      ambiguousLabel: ambiguousLabel,
      addedCues: addedCues,
      labelRepairReason: repair.reason,
      labelRepairBlockId: repair.blockId,
      labelRepairGapPt: repair.gapPt,
      labelRepairSupport: repair.supportKind,
      labelRepairRelation: repair.relation,
    );
  }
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
    int? frozenPrefix,
  }) {
    if (frozenPrefix != null &&
        frozenPrefix > 0 &&
        frozenPrefix < candidates.length) {
      // The recall reconstruction stage appends candidates after the frozen
      // detector inventory. Typing the original prefix alone first keeps every
      // pre-existing assignment byte-identical; the appended candidates are
      // typed in a second pass that may compete with each other but never
      // rewrites an original field's label or type.
      final FieldTypingResult frozen = _assignCore(
        candidates: candidates.sublist(0, frozenPrefix),
        pageIndex: pageIndex,
        pageWidthPt: pageWidthPt,
        pageHeightPt: pageHeightPt,
        observations: observations,
        config: config,
      );
      final FieldTypingResult whole = _assignCore(
        candidates: candidates,
        pageIndex: pageIndex,
        pageWidthPt: pageWidthPt,
        pageHeightPt: pageHeightPt,
        observations: observations,
        config: config,
      );
      return FieldTypingResult._(
        pageIndex: pageIndex,
        pageWidthPt: pageWidthPt,
        pageHeightPt: pageHeightPt,
        fields: <FieldAssignment>[
          ...frozen.fields,
          ...whole.fields.sublist(frozenPrefix),
        ],
      );
    }
    return _assignCore(
      candidates: candidates,
      pageIndex: pageIndex,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      observations: observations,
      config: config,
    );
  }

  static FieldTypingResult _assignCore({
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

    // Group the page's OCR lines into deterministic caption blocks once. The
    // block is the label unit: a wrapped caption is not split between fields
    // and a stacked column header is not reduced to its bottom line.
    final List<_CaptionBlock> captionBlocks = _buildCaptionBlocksInternal(
      observations,
      effectiveConfig,
      singleLineHeightPt: typography.isMeasured
          ? typography.lineHeightPt
          : null,
    );
    final Map<int, _CaptionBlock> blockByLine = <int, _CaptionBlock>{
      for (final _CaptionBlock block in captionBlocks)
        for (final int index in block.lineIndices) index: block,
    };

    final double? singleLineMedianHeightPt = _singleLineMedianHeight(
      observations,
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
    _shareColumnHeaders(
      candidates,
      observations,
      owned,
      effectiveConfig,
      captionBlocks,
    );
    _shareStackedWritingCaptions(
      candidates,
      observations,
      owned,
      effectiveConfig,
      blockByLine,
    );
    for (int index = 0; index < owned.length; index++) {
      owned[index] = _joinTypographicContinuation(
        owned[index],
        candidates[index],
        observations,
        typography,
        effectiveConfig,
        blockByLine,
      );
    }

    // The multiline label repair is a last, gated pass over an already-owned
    // label. It never creates a label, never touches an unlabeled field and
    // never merges fields; see the pass documentation below.
    final List<_LabelRepair?> repairs = effectiveConfig.labelRepairEnabled
        ? _repairMultilineLabels(
            candidates: candidates,
            owned: owned,
            blocks: captionBlocks,
            config: effectiveConfig,
            pageWidthPt: pageWidthPt,
            lineHeightPt: typography.lineHeightPt,
            singleLineMedianHeightPt: singleLineMedianHeightPt,
          )
        : const <_LabelRepair?>[];

    final List<FieldAssignment> fields = <FieldAssignment>[
      for (int index = 0; index < candidates.length; index++)
        _buildTypedAssignment(
          candidate: candidates[index],
          base: _applyLabelRepair(
            _buildAssignment(
              candidate: candidates[index],
              label: owned[index],
              ambiguous: owned[index] != null && ambiguous[index],
              conflict: owned[index] != null && conflicting[index],
              observations: observations,
              singleLineMedianHeightPt: singleLineMedianHeightPt,
              config: effectiveConfig,
            ),
            index < repairs.length ? repairs[index] : null,
          ),
        ),
    ];

    return FieldTypingResult._(
      pageIndex: pageIndex,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      fields: _applyControlledOptionNormalization(fields),
    );
  }

  /// Diagnostic view of the caption blocks [assign] builds.
  ///
  /// This is not a production path: it runs the same deterministic block
  /// builder over [observations] and returns plain maps so a lab harness can
  /// see why a stacked header was split. It never changes an assignment.
  static List<Map<String, Object?>> debugCaptionBlocks(
    List<LabelObservation> observations, {
    FieldTypingConfig config = FieldTypingConfig.production,
  }) {
    final DocumentTypography typography = DocumentTypography.estimate(
      observations,
    );
    final FieldTypingConfig effective = config.calibrated(typography);
    final List<_CaptionBlock> blocks = _buildCaptionBlocksInternal(
      observations,
      effective,
      singleLineHeightPt: typography.isMeasured
          ? typography.lineHeightPt
          : null,
    );
    return <Map<String, Object?>>[
      for (final _CaptionBlock block in blocks)
        <String, Object?>{
          'lineIndices': block.lineIndices,
          'texts': <String>[
            for (final int index in block.lineIndices) observations[index].text,
          ],
          'rect': _debugRect(block.rect),
          'anchorIndex': block.anchorIndex,
          'wrapped': block.wrapped,
          'helpChain': _isHelpChainBlock(block, observations, effective),
          'lines': <Map<String, Object?>>[
            for (final int index in block.lineIndices)
              <String, Object?>{
                'index': index,
                'text': observations[index].text,
                'rect': _debugRect(observations[index].rect),
                'flowRect': _debugRect(
                  _flowRect(
                    observations[index],
                    typography.isMeasured ? typography.lineHeightPt : null,
                  ),
                ),
                'helpHead': _helpContinuationHead(
                  index,
                  observations,
                  effective,
                ),
                'headingLike': _isHeadingLikeText(observations[index].text),
              },
          ],
        },
    ];
  }

  static Map<String, Object?> _debugRect(DisplayRect rect) => <String, Object?>{
    'x': rect.x,
    'y': rect.y,
    'width': rect.width,
    'height': rect.height,
  };

  /// Applies the controlled option normalization to checkbox assignments.
  ///
  /// Neighbours come from the original assignment list, never from the
  /// progressively normalized copy, so the result is independent of input
  /// order. Only a checkbox assignment whose label passes the narrow
  /// small-square, same-row option and lexical gates changes.
  static List<FieldAssignment> _applyControlledOptionNormalization(
    List<FieldAssignment> fields,
  ) {
    final List<FieldAssignment> normalized = List<FieldAssignment>.of(fields);
    for (int index = 0; index < fields.length; index++) {
      final FieldAssignment field = fields[index];
      final String? labelText = field.labelText;
      if (field.kind != FormFieldKind.checkbox || labelText == null) {
        continue;
      }
      final List<ControlledOptionNeighbour> neighbours =
          <ControlledOptionNeighbour>[
            for (int other = 0; other < fields.length; other++)
              if (other != index &&
                  fields[other].kind == FormFieldKind.checkbox &&
                  fields[other].labelText != null)
                ControlledOptionNeighbour(
                  label: fields[other].labelText!,
                  rect: fields[other].rect,
                ),
          ];
      final ControlledOptionResult result = normalizeControlledOption(
        text: labelText,
        fieldKind: field.kind,
        fieldRect: field.rect,
        sameRowOptions: neighbours,
      );
      if (result.changed) {
        normalized[index] = field._withControlledLabel(result.normalizedText);
      }
    }
    return List<FieldAssignment>.unmodifiable(normalized);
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
      for (final LabelWord word in observation.words) {
        _validateInsidePage(word.rect, pageWidthPt, pageHeightPt);
      }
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
    FormFieldCandidate candidate,
    List<LabelObservation> observations,
    List<FormFieldCandidate> allCandidates,
    FieldTypingConfig config,
    double? singleLineMedianHeightPt,
  ) {
    final List<_RankedLabel> plausible = <_RankedLabel>[];
    final bool isCheckbox = candidate.kind == FormFieldKind.checkbox;
    final bool isWritingBlock =
        !isCheckbox &&
        _isMultilineGeometry(candidate.rect, singleLineMedianHeightPt);
    // The checkbox's option label is printed between its own square and the
    // next printed square on the row. A label that starts at or beyond that
    // next square belongs to that next option, never to this checkbox.
    final double optionZoneEnd = isCheckbox
        ? _rightOptionBoundary(candidate, allCandidates, config)
        : double.infinity;
    for (int index = 0; index < observations.length; index++) {
      final LabelObservation observation = observations[index];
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
      if (gap <= config.maxSameRowLabelGapPt + 1e-9 || !ownable) {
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
  /// The next area is the next printed square or, for the last option of a
  /// row, the next detected field (its own blank column). Returns
  /// [double.infinity] when the row has no further input.
  static double _rightOptionBoundary(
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
    // Real engine word boxes are the exact split: each word belongs to the
    // option whose writable zone holds its centre. Absent words keep the
    // proportional character estimate below (the historical line-only path).
    if (observation.words.isNotEmpty) {
      return _optionLabelFromWords(
        observation.words,
        observation: observation,
        candidate: candidate,
        zoneStart: zoneStart,
        zoneEnd: zoneEnd,
        config: config,
      );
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

  /// Builds a checkbox option label from the engine's word boxes.
  ///
  /// Only words whose centre lies in the checkbox's writable zone (between its
  /// own square and the next printed square) belong to this option; the words
  /// are joined in reading order. A word that starts inside the printed square
  /// carries the square glyph fused to its front (`Oja`); the glyph is ink and
  /// is removed with the same option-word normalizer the line path uses. A
  /// standalone square glyph word (`O`, `D`, `|`, ...) is never an option
  /// word. Returns `null` when no word lies in the zone.
  static _OptionLabel? _optionLabelFromWords(
    List<LabelWord> words, {
    required LabelObservation observation,
    required FormFieldCandidate candidate,
    required double zoneStart,
    required double zoneEnd,
    required FieldTypingConfig config,
  }) {
    final DisplayRect field = candidate.rect;
    final double fieldRight = field.x + field.width;
    final double squareCenter = field.x + field.width / 2;
    final double centreTolerance = config.rowTolerancePt;
    final List<String> parts = <String>[];
    double left = double.infinity;
    double right = -double.infinity;
    for (final LabelWord word in words) {
      final String trimmed = word.text.trim();
      if (trimmed.isEmpty || word.rect.width <= 0 || word.rect.height <= 0) {
        continue;
      }
      final double wordLeft = word.rect.x;
      final double wordRight = wordLeft + word.rect.width;
      final double wordCenter = wordLeft + word.rect.width / 2;
      // A word on another visual row of a vertically fused line (the next
      // label/help text below the option) is never this option's word.
      final double rowOverlap = _overlap(
        word.rect.y,
        word.rect.y + word.rect.height,
        field.y,
        field.y + field.height,
      );
      if (rowOverlap + 1e-9 <
          config.rowOverlapFraction *
              math.min(word.rect.height, field.height)) {
        continue;
      }
      // Words ending at or inside the square are the square's own ink.
      if (wordRight <= fieldRight + centreTolerance) {
        continue;
      }
      // A word before the zone (previous option or the square itself).
      if (wordRight <= zoneStart + 1e-9) {
        continue;
      }
      if (wordCenter > zoneEnd + 1e-9) {
        continue;
      }
      if (isCheckboxGlyphWord(trimmed)) {
        continue;
      }
      String text = trimmed;
      if (wordLeft < squareCenter) {
        // The element box starts inside the printed square: the leading glyph
        // is the square's ink, not option text.
        text = normalizeOptionLabelText(text).trim();
      }
      if (text.isEmpty) {
        continue;
      }
      parts.add(text);
      left = math.min(left, math.max(wordLeft, zoneStart));
      right = math.max(right, math.min(wordRight, zoneEnd));
    }
    if (parts.isEmpty || right - left <= 1e-9) {
      return null;
    }
    return _OptionLabel(
      text: parts.join(' '),
      rect: DisplayRect(
        x: left,
        y: observation.rect.y,
        width: right - left,
        height: observation.rect.height,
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
    Map<int, _CaptionBlock> blockByLine,
  ) {
    if (label == null) {
      return null;
    }
    // An above/group-header label is a printed caption block: every stacked
    // line joined by the deterministic continuation cues is one label unit.
    // A side label keeps its anchor option line (the legacy continuation join
    // below reads only downward from that line).
    if (label.position == FieldLabelPosition.above) {
      final _CaptionBlock? block = blockByLine[label.observationIndex];
      if (block != null && block.lineIndices.length > 1) {
        // A wrapped caption is typed from its joined text: the value keyword
        // may be split across the lines (`Monatlicher Be-` / `trag ...`).
        // A stacked header keeps its per-cell anchor line, so a neutral
        // `Geburtsort` line never inherits a `Geburtsdatum` type.
        if (!block.wrapped && label.anchorText == null) {
          return label;
        }
        return _RankedLabel(
          observationIndex: label.observationIndex,
          text: block.text,
          anchorText: block.wrapped
              ? block.text
              : (label.anchorText ?? label.text),
          rect: label.rect,
          confidence: label.confidence,
          position: label.position,
          gapPt: label.gapPt,
          score: label.score,
          ownable: label.ownable,
        );
      }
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
  ///    and carries at least three tokens (a sentence fragment). A single
  ///    hyphenated token such as `Verwandt-` is a wrapped noun and is kept;
  ///    a two-token fragment such as `monatliche Bei-` is a wrapped caption,
  ///    not an instruction, and keeps its own nearer line;
  ///  * the shared header sits above the chain head.
  ///
  /// This lets a help band printed above a table cell fall back to its column
  /// header without treating every lowercase fragment as help text (the
  /// attempt-2 regression and the 2026-12-04 two-token caption probe).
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
  /// hyphen-ended line and the chain head is a lowercase fragment of at least
  /// [_helpContinuationMinHeadTokens] tokens.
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
    return tokens.length >= _helpContinuationMinHeadTokens ? head : null;
  }

  /// Minimum token count of a wrapped help/instruction chain head.
  ///
  /// The intended Wohngeld chain head `ggf. bitte auf geson-` has four tokens;
  /// a wrapped two-token caption head such as `monatliche Bei-` is not a
  /// sentence continuation. Three is the smallest observed instruction head.
  static const int _helpContinuationMinHeadTokens = 3;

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
    // Number keyword ownership mirrors the date rule: a neutral label (a
    // stacked `Geburtsort` header, a bare item number, page prose, the option
    // word above an amount cell) supplies evidence but forces no type, so it
    // must not demote a `Gesamtbetrag`/`Betrag` caption to text. Only a
    // competing label that forces a different type still contradicts the
    // number and keeps the conservative text result. The page-4 amount header
    // is printed under the same row's neutral option words, and the page-6
    // measurement instruction sits beside its neutral `Gesamtfläche` heading.
    bool hasNumberClaim = false;
    for (final _RankedLabel label in ranked) {
      if (_semanticClaim(label.text) == 'number') {
        hasNumberClaim = true;
        break;
      }
    }
    if (hasNumberClaim) {
      for (final _RankedLabel label in ranked) {
        final String? claim = _semanticClaim(label.text);
        if (claim != null && claim != 'number') {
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
  ///
  /// The reference uses 1.35; this keeps the historical 2.0 because the
  /// existing production headers and the committed sf-001/sf-006 projections
  /// are pinned to it, and P2-1's 64 pt nearest-row cap now bounds the
  /// precision risk the looser factor exposes. A later measured change can
  /// tighten it without touching ownership.
  static const double _tableHeaderMaxWidthFactor = 2.0;

  /// Maximum row pitch between two cells one column header may span.
  static const double _tableHeaderMaxRowPitchPt = 72;

  /// Maximum gap from a header to its nearest member cell.
  ///
  /// The reference `ColumnHeaderConfig.max_nearest_gap_pt` is 64 pt: a lone
  /// heading more than one row above the first cell is a section title, not a
  /// table-column header. The outer reach stays at [_tableHeaderMaxGapPt].
  static const double _tableHeaderMaxNearestGapPt = 64;

  /// A block narrower than this share of a cell is not a column boundary.
  static const double _tableHeaderBoundaryWidthRatio = 0.60;

  /// A block whose band overlap with a cell is below this share is elsewhere.
  ///
  /// The reference uses 0.60 for the boundary band. The existing 0.50 is kept
  /// for the same pinned-projection reason as the width factor above; the
  /// width ratio itself is already the reference 0.60.
  static const double _tableHeaderBoundaryBandOverlap = 0.50;

  /// Shares a printed table-column header with the aligned cells below it.
  ///
  /// Contract §2's one-label-per-field rule is relaxed only for a header that
  /// is printed above a deterministic column group: at least two candidates
  /// whose x-ranges overlap, whose gap is at most [_tableHeaderMaxGapPt], and
  /// whose width bound excludes a full-width section title. The header is the
  /// nearest eligible caption block above the cells; a candidate further down
  /// keeps its own nearer label. A cell that already owns a nearer label keeps
  /// it; only null cells receive the header. The cell domain stops at the first
  /// intervening label block and at a row pitch beyond
  /// [_tableHeaderMaxRowPitchPt], so a header never leaks across a new section.
  /// This is what lets a Word-table form type a `Geburtsdatum` column as
  /// `date` and a `Betrag` column as `number`.
  static void _shareColumnHeaders(
    List<FormFieldCandidate> candidates,
    List<LabelObservation> observations,
    List<_RankedLabel?> owned,
    FieldTypingConfig config,
    List<_CaptionBlock> blocks,
  ) {
    // Nearest header first: when two stacked headers cover the same cell, the
    // header physically closest to the cell owns it. A far header must not win
    // merely because it is printed higher on the page.
    final List<_CaptionBlock> ordered = List<_CaptionBlock>.of(blocks)
      ..sort((_CaptionBlock a, _CaptionBlock b) {
        // A unit annotation is a fallback shared caption: it is processed
        // after every real header, so it can only replace a repaired-header
        // label, never claim a column before the header does.
        final int aUnit = _isUnitAnnotation(a.text.trim()) ? 1 : 0;
        final int bUnit = _isUnitAnnotation(b.text.trim()) ? 1 : 0;
        if (aUnit != bUnit) {
          return aUnit.compareTo(bUnit);
        }
        final double aBottom = a.rect.y + a.rect.height;
        final double bBottom = b.rect.y + b.rect.height;
        final int byBottom = bBottom.compareTo(aBottom);
        if (byBottom != 0) {
          return byBottom;
        }
        final int byY = b.rect.y.compareTo(a.rect.y);
        if (byY != 0) {
          return byY;
        }
        final int byX = a.rect.x.compareTo(b.rect.x);
        if (byX != 0) {
          return byX;
        }
        return a.text.compareTo(b.text);
      });
    for (final _CaptionBlock block in ordered) {
      final String text = block.text.trim();
      final bool unitAnnotation = _isUnitAnnotation(text);
      // A pure unit annotation is not an individual field caption. It becomes
      // the shared caption of an aligned column only when the richer header
      // above it was repaired from an OCR-merged line box: that header's text
      // is then unreliable, while the printed unit line is intact.
      final bool unitFallback =
          unitAnnotation &&
          _hasRepairedHeaderAbove(block, blocks, observations, config);
      if (text.isEmpty ||
          !_hasCaptionLetter(text) ||
          _isBareDateMask(text) ||
          (unitAnnotation && !unitFallback) ||
          (!_isHeadingLikeText(text) && block.lineIndices.length < 2)) {
        continue;
      }
      // A wrapped help/instruction chain is not a header: its lines yield to
      // the real column header above them.
      if (_isHelpChainBlock(block, observations, config)) {
        continue;
      }
      final DisplayRect header = block.rect;
      // A printed header is outside every input area. Text inside a detected
      // field is that field's content/value, never a header for lower cells.
      if (candidates.any(
        (FormFieldCandidate candidate) =>
            _isInsideField(header, candidate.rect),
      )) {
        continue;
      }
      final double headerBottom = header.y + header.height;
      final List<int> members = <int>[];
      for (int index = 0; index < candidates.length; index++) {
        final DisplayRect field = candidates[index].rect;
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
      members.sort((int first, int second) {
        final int byY = candidates[first].rect.y.compareTo(
          candidates[second].rect.y,
        );
        if (byY != 0) {
          return byY;
        }
        return first.compareTo(second);
      });
      // A header must sit in the first member row: the nearest cell may be at
      // most [_tableHeaderMaxNearestGapPt] below it. A long table (>= 3
      // aligned rows) may print its header one row pitch above the first row,
      // no further: beyond that the line is a section title, not a column
      // header (P2-1). A far header survives only when label/help/unit
      // structure in its own column band corroborates it.
      final double nearestGap = candidates[members.first].rect.y - headerBottom;
      final double nearestRowCap = members.length >= 3
          ? _tableHeaderMaxRowPitchPt
          : _tableHeaderMaxNearestGapPt;
      if (nearestGap > nearestRowCap + 1e-9 &&
          !_hasNearestRowSupport(
            block,
            candidates[members.first].rect,
            members,
            candidates,
            blocks,
            config,
          )) {
        continue;
      }
      final List<int> domain = <int>[];
      FormFieldCandidate? previous;
      for (final int index in members) {
        final FormFieldCandidate candidate = candidates[index];
        if (_hasInterveningHeaderBlock(
          block,
          candidate,
          blocks,
          observations,
          config,
        )) {
          break;
        }
        if (previous != null &&
            candidate.rect.y - (previous.rect.y + previous.rect.height) >
                _tableHeaderMaxRowPitchPt + 1e-9) {
          break;
        }
        domain.add(index);
        previous = candidate;
      }
      if (domain.length < _tableHeaderMinGroupSize) {
        continue;
      }
      bool aligned = true;
      for (int first = 0; first < domain.length && aligned; first++) {
        for (int second = first + 1; second < domain.length; second++) {
          final DisplayRect a = candidates[domain[first]].rect;
          final DisplayRect b = candidates[domain[second]].rect;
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
      final DisplayRect anchorRect = observations[block.anchorIndex].rect;
      // A block is one label unit for display, but each member keeps the
      // single block line that grounds its own type. Lines already owned by a
      // nearer cell are spent, so the page-2 `Geburtsdatum,` / `Geburtsort`
      // stack types the place cell from `Geburtsort` and the date cell from
      // `Geburtsdatum,` instead of forcing one keyword class on both (P2-2).
      final Set<int> claimedAnchors = <int>{
        for (final int index in domain)
          if (owned[index] case final _RankedLabel label)
            if (block.lineIndices.contains(label.observationIndex))
              label.observationIndex,
      };
      for (final int index in domain) {
        final _RankedLabel? existing = owned[index];
        if (unitFallback) {
          // The unit line replaces only a label assigned by the repaired
          // header above it. It never labels an unlabelled cell and never
          // overwrites a nearer field-owned caption.
          if (existing == null || !existing.repairedHeader) {
            continue;
          }
        } else if (existing != null &&
            !_isHelpContinuationOverride(
              existing,
              observations,
              anchorRect,
              config,
            )) {
          continue;
        }
        final DisplayRect field = candidates[index].rect;
        final int anchorIndex = _nearestHeaderAnchorLine(
          block,
          field,
          observations,
          claimedAnchors,
          block.wrapped ? null : block.lineIndices.first,
        );
        claimedAnchors.add(anchorIndex);
        owned[index] = _RankedLabel(
          observationIndex: anchorIndex,
          text: text,
          anchorText: block.wrapped
              ? text
              : observations[anchorIndex].text.trim(),
          rect: anchorRect,
          confidence: observations[block.anchorIndex].ocrConfidence,
          position: FieldLabelPosition.above,
          gapPt: field.y - headerBottom,
          score: 0.5,
          repairedHeader: block.inflated,
        );
      }
    }
  }

  /// Shares a caption owned by the top row of a vertically contiguous
  /// writing stack with the stack's other rows.
  ///
  /// A writing area printed once above several blank rows (one question, not
  /// one caption per row) leaves every row below the first unlabelled: the
  /// shared caption is owned by exactly one candidate. The stack itself is the
  /// evidence: identical x-band and width, a near-zero row gap, similar row
  /// height, the caption owned by the top row in the `above` position, and no
  /// other caption printed in the band between the caption and a row. Only a
  /// single printed caption line is shared; a multi-line column header stays
  /// with the table-column rule.
  static void _shareStackedWritingCaptions(
    List<FormFieldCandidate> candidates,
    List<LabelObservation> observations,
    List<_RankedLabel?> owned,
    FieldTypingConfig config,
    Map<int, _CaptionBlock> blockByLine,
  ) {
    for (int head = 0; head < candidates.length; head++) {
      final _RankedLabel? caption = owned[head];
      if (caption == null ||
          caption.position != FieldLabelPosition.above ||
          candidates[head].kind == FormFieldKind.checkbox) {
        continue;
      }
      final _CaptionBlock? block = blockByLine[caption.observationIndex];
      final String text = caption.text.trim();
      if (block == null ||
          block.lineIndices.length != 1 ||
          !_hasCaptionLetter(text) ||
          _isValueLikeText(text) ||
          _isUnitAnnotation(text) ||
          _isBareDateMask(text)) {
        continue;
      }
      final DisplayRect captionRect = caption.rect;
      final double captionBottom = captionRect.y + captionRect.height;
      if (candidates[head].rect.y - captionBottom >
          _stackCaptionMaxGapPt + 1e-9) {
        continue;
      }
      final List<int> members = <int>[head];
      int current = head;
      while (true) {
        int? next;
        double? nextGap;
        for (int index = 0; index < candidates.length; index++) {
          if (members.contains(index) ||
              owned[index] != null ||
              candidates[index].kind == FormFieldKind.checkbox) {
            continue;
          }
          final DisplayRect previous = candidates[current].rect;
          final DisplayRect candidate = candidates[index].rect;
          final double gap = candidate.y - (previous.y + previous.height);
          if (candidate.y <= previous.y ||
              gap < -_stackRowGapTolerancePt - 1e-9 ||
              gap > _stackRowGapTolerancePt + 1e-9) {
            continue;
          }
          if ((candidate.x - previous.x).abs() > config.rowTolerancePt + 1e-9 ||
              (candidate.width - previous.width).abs() >
                  config.rowTolerancePt + 1e-9) {
            continue;
          }
          final double taller = math.max(candidate.height, previous.height);
          final double shorter = math.min(candidate.height, previous.height);
          if (shorter <= 0 || taller / shorter > _stackMaxHeightRatio + 1e-9) {
            continue;
          }
          if (nextGap == null || gap < nextGap) {
            next = index;
            nextGap = gap;
          }
        }
        if (next == null) {
          break;
        }
        // A printed caption between the shared caption and this row starts a
        // new label region; the stack ends before it.
        if (_hasCaptionInColumnBand(
          observations,
          captionBottom,
          candidates[next].rect.y,
          candidates[next].rect,
          config,
        )) {
          break;
        }
        members.add(next);
        current = next;
      }
      if (members.length < 2) {
        continue;
      }
      for (final int index in members.skip(1)) {
        final DisplayRect field = candidates[index].rect;
        owned[index] = _RankedLabel(
          observationIndex: caption.observationIndex,
          text: caption.text,
          anchorText: caption.anchorText,
          rect: captionRect,
          confidence: caption.confidence,
          position: FieldLabelPosition.above,
          gapPt: field.y - captionBottom,
          score: caption.score,
        );
      }
    }
  }

  /// Whether a printed caption sits in [band] between [top] and [bottom].
  static bool _hasCaptionInColumnBand(
    List<LabelObservation> observations,
    double top,
    double bottom,
    DisplayRect band,
    FieldTypingConfig config,
  ) {
    for (final LabelObservation observation in observations) {
      final DisplayRect rect = observation.rect;
      if (rect.y < top - 0.5 || rect.y + rect.height > bottom + 0.5) {
        continue;
      }
      final String text = observation.text.trim();
      if (!_hasCaptionLetter(text) ||
          _isValueLikeText(text) ||
          _isUnitAnnotation(text) ||
          _isBareDateMask(text)) {
        continue;
      }
      final double overlap = _overlap(
        rect.x,
        rect.x + rect.width,
        band.x,
        band.x + band.width,
      );
      if (overlap + 1e-9 >=
          config.columnOverlapFraction * math.min(rect.width, band.width)) {
        return true;
      }
    }
    return false;
  }

  /// Maximum caption-to-first-row gap of a shared writing stack.
  static const double _stackCaptionMaxGapPt = 40;

  /// Maximum vertical gap (or overlap) between two rows of one stack.
  static const double _stackRowGapTolerancePt = 1.5;

  /// Maximum row-height ratio inside one writing stack.
  static const double _stackMaxHeightRatio = 1.5;

  /// The block line nearest above [field] that no closer cell has claimed.
  ///
  /// The reference anchor is the bottom line of a block, but a stacked table
  /// header may serve several cells: the nearest cell takes the bottom line
  /// and the next cell keeps the nearest remaining line. When every line is
  /// already spent, [fallbackIndex] (the stacked header's top column-name
  /// line) keeps later cells on the column's type; a wrapped block passes
  /// null because it types from the joined text instead.
  static int _nearestHeaderAnchorLine(
    _CaptionBlock block,
    DisplayRect field,
    List<LabelObservation> observations,
    Set<int> claimed,
    int? fallbackIndex,
  ) {
    final double fieldTop = field.y;
    int? nearestUnclaimed;
    double nearestUnclaimedGap = double.infinity;
    int? nearestAny;
    double nearestAnyGap = double.infinity;
    for (final int index in block.lineIndices) {
      final DisplayRect rect = observations[index].rect;
      final double bottom = rect.y + rect.height;
      if (bottom > fieldTop + 1e-9) {
        continue;
      }
      final double gap = fieldTop - bottom;
      if (gap < nearestAnyGap) {
        nearestAnyGap = gap;
        nearestAny = index;
      }
      if (!claimed.contains(index) && gap < nearestUnclaimedGap) {
        nearestUnclaimedGap = gap;
        nearestUnclaimed = index;
      }
    }
    return nearestUnclaimed ?? fallbackIndex ?? nearestAny ?? block.anchorIndex;
  }

  /// Whether label structure between a far header and its first cell
  /// corroborates it.
  ///
  /// A header more than [_tableHeaderMaxNearestGapPt] above a two-cell column
  /// is normally a section title. It stays a column header only when the page
  /// prints help/instruction prose, a unit annotation or another field in the
  /// header's own column band between the header and the bottom of the first
  /// member cell. The band test is the same column-overlap rule the header
  /// membership uses, so unrelated page content in the vertical gap (another
  /// column's field or caption) does not defeat the cap. The reviewed
  /// far-header probe and its unrelated field have no such support; the pinned
  /// help-chain and unit-annotation cases do.
  static bool _hasNearestRowSupport(
    _CaptionBlock header,
    DisplayRect firstMember,
    List<int> members,
    List<FormFieldCandidate> candidates,
    List<_CaptionBlock> blocks,
    FieldTypingConfig config,
  ) {
    final double top = header.rect.y + header.rect.height;
    final double bottom = firstMember.y + firstMember.height;
    final Set<int> memberIndices = members.toSet();
    bool inGap(DisplayRect rect) => rect.y > top + 0.5 && rect.y < bottom - 0.5;
    bool inBand(DisplayRect rect) =>
        _sharesHeaderBand(header.rect, rect, config) ||
        _sharesHeaderBand(firstMember, rect, config);
    for (int index = 0; index < candidates.length; index++) {
      if (memberIndices.contains(index)) {
        continue;
      }
      final DisplayRect rect = candidates[index].rect;
      if (inGap(rect) && inBand(rect)) {
        return true;
      }
    }
    for (final _CaptionBlock other in blocks) {
      if (identical(other, header)) {
        continue;
      }
      if (inGap(other.rect) && inBand(other.rect)) {
        return true;
      }
    }
    return false;
  }

  /// Whether [other] overlaps [band] by the column-overlap share.
  static bool _sharesHeaderBand(
    DisplayRect band,
    DisplayRect other,
    FieldTypingConfig config,
  ) {
    final double overlap = _overlap(
      band.x,
      band.x + band.width,
      other.x,
      other.x + other.width,
    );
    return overlap + 1e-9 >=
        config.columnOverlapFraction * math.min(band.width, other.width);
  }

  /// Whether an intact caption header above [unit] contains an OCR merge.
  ///
  /// A repaired header (a chain carrying an inflated line box) is still the
  /// structural column header, but its text contains merged-row recognition.
  /// An intact unit annotation in the same column band is then the trustworthy
  /// shared caption for the column's cells.
  static bool _hasRepairedHeaderAbove(
    _CaptionBlock unit,
    List<_CaptionBlock> blocks,
    List<LabelObservation> observations,
    FieldTypingConfig config,
  ) {
    final double unitTop = unit.rect.y;
    for (final _CaptionBlock block in blocks) {
      if (identical(block, unit) || !block.inflated) {
        continue;
      }
      if (block.rect.y + block.rect.height > unitTop + 0.5) {
        continue;
      }
      final String text = block.text.trim();
      if (text.isEmpty ||
          !_hasCaptionLetter(text) ||
          _isBareDateMask(text) ||
          _isUnitAnnotation(text)) {
        continue;
      }
      if (_isHelpChainBlock(block, observations, config)) {
        continue;
      }
      if (!_sharesHeaderBand(unit.rect, block.rect, config)) {
        continue;
      }
      return true;
    }
    return false;
  }

  /// Whether [block] is a label block between [header] and [field].
  ///
  /// A block that is wide enough to occupy the field's band and sits entirely
  /// between the header and the cell starts a new label region; the header
  /// must not jump over it. Help/instruction prose is not a label block and
  /// keeps the existing help-chain override.
  static bool _hasInterveningHeaderBlock(
    _CaptionBlock header,
    FormFieldCandidate field,
    List<_CaptionBlock> blocks,
    List<LabelObservation> observations,
    FieldTypingConfig config,
  ) {
    final double headerBottom = header.rect.y + header.rect.height;
    for (final _CaptionBlock block in blocks) {
      if (identical(block, header)) {
        continue;
      }
      final String boundaryText = block.text.trim();
      if (_isUnitAnnotation(boundaryText) ||
          _isBareDateMask(boundaryText) ||
          !_hasCaptionLetter(boundaryText)) {
        // A unit/currency annotation, a printed mask or a numeric fragment is
        // value evidence, not a label block: it cannot end a column.
        continue;
      }
      final double top = block.rect.y;
      final double bottom = top + block.rect.height;
      if (!(headerBottom + 0.5 < top && bottom < field.rect.y - 0.5)) {
        continue;
      }
      if (block.rect.width <
          _tableHeaderBoundaryWidthRatio * math.max(1.0, field.rect.width)) {
        continue;
      }
      final double overlap = _overlap(
        block.rect.x,
        block.rect.x + block.rect.width,
        field.rect.x,
        field.rect.x + field.rect.width,
      );
      if (overlap <
          _tableHeaderBoundaryBandOverlap *
              math.min(block.rect.width, field.rect.width)) {
        continue;
      }
      if (_isHelpChainBlock(block, observations, config)) {
        continue;
      }
      return true;
    }
    return false;
  }

  /// Splits a caption heading off a block that continues as help prose.
  ///
  /// A printed column header can share a paragraph with an instruction that
  /// wraps below it. The instruction lines are not a header, but the heading
  /// line above them still is. When a block chains into a help segment, the
  /// leading heading-like lines become their own caption block so the help
  /// continuation can keep yielding to the header without absorbing it.
  static List<List<_BlockLine>> _splitLeadingHeadingFromHelpChain(
    List<_BlockLine> chain,
    List<LabelObservation> observations,
    FieldTypingConfig config,
  ) {
    if (chain.length < 2) {
      return <List<_BlockLine>>[chain];
    }
    int? headIndex;
    for (int index = 1; index < chain.length; index++) {
      headIndex = _helpContinuationHead(
        chain[index].index,
        observations,
        config,
      );
      if (headIndex != null) {
        break;
      }
    }
    if (headIndex == null) {
      return <List<_BlockLine>>[chain];
    }
    int headPosition = -1;
    for (int index = 0; index < chain.length; index++) {
      if (chain[index].index == headIndex) {
        headPosition = index;
        break;
      }
    }
    if (headPosition <= 0) {
      return <List<_BlockLine>>[chain];
    }
    int headingEnd = 0;
    while (headingEnd < headPosition &&
        _isHeadingLikeText(chain[headingEnd].text)) {
      headingEnd++;
    }
    if (headingEnd == 0) {
      return <List<_BlockLine>>[chain];
    }
    return <List<_BlockLine>>[
      chain.sublist(0, headingEnd),
      chain.sublist(headingEnd),
    ];
  }

  /// Whether a block is a wrapped help/instruction chain, not a label block.
  ///
  /// Any lowercase line of the block that continues a hyphen-ended line and
  /// whose chain head is a lowercase fragment of at least three tokens marks
  /// the whole block as prose/instruction. A wrapped noun-phrase caption
  /// (`Verwandt-` / `schaftsverhältnis`) has a one- or two-token continuation
  /// and keeps its own label.
  static bool _isHelpChainBlock(
    _CaptionBlock block,
    List<LabelObservation> observations,
    FieldTypingConfig config,
  ) {
    for (final int index in block.lineIndices) {
      if (_helpContinuationHead(index, observations, config) != null) {
        return true;
      }
    }
    return false;
  }

  // -- deterministic caption blocks -------------------------------------

  /// Groups stacked OCR lines into one printed caption unit.
  ///
  /// The cues are geometric and text-shape based, never form-specific:
  /// vertical rhythm, horizontal continuity, line-height similarity and an
  /// explicit continuation (hyphen, comma/colon/slash, trailing connector,
  /// bullet/quote, opening parenthesis, a short centred heading, or a weak
  /// lowercase continuation with at least two words on both lines). A block
  /// is the label unit for an above/group header; a side label keeps the
  /// anchor line that names the control.
  /// The flow rectangle of one OCR line.
  ///
  /// A normal line keeps its own rectangle. Two recognition artefacts are
  /// replaced for caption flow only; the emitted label geometry is unchanged:
  ///
  ///  * A line box inflated across a neighbouring row is replaced by a
  ///    [singleLineHeightPt]-tall band centred on the box when the document's
  ///    typography is measured. ML Kit can return both the line box and its
  ///    word boxes about twice the body line height; neither box then describes
  ///    a printed line, while the measured body height does.
  ///  * Otherwise, when the word boxes are much shorter than the line box, the
  ///    union of the words is the printed line.
  static DisplayRect _flowRect(
    LabelObservation observation,
    double? singleLineHeightPt,
  ) {
    final DisplayRect rect = observation.rect;
    double x0 = rect.x;
    double y0 = rect.y;
    double x1 = rect.x + rect.width;
    double y1 = rect.y + rect.height;
    final List<double> heights = <double>[];
    if (observation.words.length >= 2) {
      final LabelWord first = observation.words.first;
      x0 = first.rect.x;
      y0 = first.rect.y;
      x1 = x0 + first.rect.width;
      y1 = y0 + first.rect.height;
      for (final LabelWord word in observation.words) {
        final DisplayRect r = word.rect;
        x0 = math.min(x0, r.x);
        y0 = math.min(y0, r.y);
        x1 = math.max(x1, r.x + r.width);
        y1 = math.max(y1, r.y + r.height);
        heights.add(r.height);
      }
    }
    final bool typographyMeasured =
        singleLineHeightPt != null &&
        singleLineHeightPt.isFinite &&
        singleLineHeightPt > 0;
    if (typographyMeasured &&
        rect.width >= rect.height &&
        rect.height > singleLineHeightPt * _captionBodyHeightMaxFactor) {
      final double height = singleLineHeightPt;
      final double y = rect.y + (rect.height - height) / 2;
      return DisplayRect(x: x0, y: y, width: x1 - x0, height: height);
    }
    if (observation.words.length < 2) {
      return rect;
    }
    heights.sort();
    final double medianWordHeight = heights[heights.length ~/ 2];
    final double unionHeight = y1 - y0;
    if (medianWordHeight <= 0 ||
        unionHeight > rect.height * 1.35 ||
        unionHeight >= rect.height * 0.85) {
      return rect;
    }
    return DisplayRect(x: x0, y: y0, width: x1 - x0, height: unionHeight);
  }

  static int _compareBlockLines(_BlockLine first, _BlockLine second) {
    int result = first.rect.y.compareTo(second.rect.y);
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
    result = second.confidence.compareTo(first.confidence);
    if (result != 0) {
      return result;
    }
    return first.index.compareTo(second.index);
  }

  /// Whether [chain] is one printed caption continued across its lines.
  ///
  /// Chaining decides the display unit; this decides the typing unit. A
  /// continuation line starts lowercase, follows a hyphenated word, starts a
  /// bullet/quote/parenthetical, or continues a connector. A stacked header
  /// such as `Geburtsdatum,` over `Geburtsort` is two complete captions, even
  /// though the shared block is displayed as one unit: the comma alone does
  /// not continue across a new uppercase caption word.
  static bool _isWrappedCaptionChain(List<_BlockLine> chain) {
    for (int index = 1; index < chain.length; index++) {
      if (!_isWrappedCaptionPair(chain[index - 1], chain[index])) {
        return false;
      }
    }
    return chain.length > 1;
  }

  static bool _isWrappedCaptionPair(_BlockLine upper, _BlockLine lower) {
    final String top = upper.text.trimRight();
    final String bottom = lower.text.trimLeft();
    if (top.isEmpty || bottom.isEmpty) {
      return false;
    }
    if (_continuesWithDash(top) || _startsLowercase(bottom)) {
      return true;
    }
    final String first = bottom.substring(0, 1);
    if (_captionBulletStarts.contains(first) ||
        _captionQuoteStarts.contains(first) ||
        bottom.startsWith('(')) {
      return true;
    }
    final List<String> words = top.split(RegExp(r'\s+'));
    final String lastWord = words.last
        .replaceAll(RegExp('$_softHyphen+\$'), '')
        .toLowerCase();
    if (_captionConnectors.contains(lastWord)) {
      return true;
    }
    return _shortCentredCaptionHeading(upper, lower);
  }

  static _CaptionBlock _makeCaptionBlock(List<_BlockLine> chain) {
    double x0 = chain.first.flowRect.x;
    double y0 = chain.first.flowRect.y;
    double x1 = chain.first.flowRect.x + chain.first.flowRect.width;
    double y1 = chain.first.flowRect.y + chain.first.flowRect.height;
    for (final _BlockLine line in chain.skip(1)) {
      x0 = math.min(x0, line.flowRect.x);
      y0 = math.min(y0, line.flowRect.y);
      x1 = math.max(x1, line.flowRect.x + line.flowRect.width);
      y1 = math.max(y1, line.flowRect.y + line.flowRect.height);
    }
    return _CaptionBlock(
      lineIndices: <int>[for (final _BlockLine line in chain) line.index],
      text: _joinCaptionText(<String>[
        for (final _BlockLine line in chain) line.text,
      ]),
      rect: DisplayRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0),
      anchorIndex: chain.last.index,
      wrapped: _isWrappedCaptionChain(chain),
      lineRects: <DisplayRect>[for (final _BlockLine line in chain) line.rect],
      inflated: chain.any((_BlockLine line) => line.inflated),
    );
  }

  static bool _canContinueCaption(
    _BlockLine upper,
    _BlockLine lower,
    FieldTypingConfig config,
    double? singleLineHeightPt,
  ) {
    if (!_hasTwoLetters(upper.text) || !_hasTwoLetters(lower.text)) {
      return false;
    }
    if (_isValueLikeText(upper.text) || _isValueLikeText(lower.text)) {
      return false;
    }
    final double upperHeight = math.max(1.0, upper.flowRect.height);
    final double lowerHeight = math.max(1.0, lower.flowRect.height);
    final double ratio =
        math.max(upperHeight, lowerHeight) / math.min(upperHeight, lowerHeight);
    if (ratio > _captionMaxHeightRatio &&
        !_bothWithinBodyBand(upperHeight, lowerHeight, singleLineHeightPt)) {
      return false;
    }
    final double gap =
        lower.flowRect.y - (upper.flowRect.y + upper.flowRect.height);
    if (gap < _captionMinGapPt) {
      return false;
    }
    if (gap >
        math.max(
          3.5,
          _captionMaxGapRatio * math.max(upperHeight, lowerHeight),
        )) {
      return false;
    }
    if (!_horizontallyContinuous(upper.flowRect, lower.flowRect)) {
      return false;
    }
    if (_strongCaptionContinuation(upper, lower)) {
      return true;
    }
    if (!_startsLowercase(lower.text)) {
      return false;
    }
    if (_captionWordCount(upper.text) < 2 ||
        _captionWordCount(lower.text) < 2) {
      return false;
    }
    return gap <= _captionWeakGapRatio * math.max(upperHeight, lowerHeight);
  }

  /// Whether both caption lines lie in the document's measured body band.
  ///
  /// A measured document has one body type scale; ML Kit's line boxes for that
  /// scale vary by more than the pairwise caption ratio (ascenders, descenders,
  /// merged rows). Inside the band the pairwise ratio is padding noise, not a
  /// type-size difference, so it must not split a stacked header.
  static bool _bothWithinBodyBand(
    double upperHeight,
    double lowerHeight,
    double? singleLineHeightPt,
  ) {
    if (singleLineHeightPt == null ||
        !singleLineHeightPt.isFinite ||
        singleLineHeightPt <= 0) {
      return false;
    }
    final double low = singleLineHeightPt * _captionBodyHeightMinFactor;
    final double high = singleLineHeightPt * _captionBodyHeightMaxFactor;
    return upperHeight >= low &&
        upperHeight <= high &&
        lowerHeight >= low &&
        lowerHeight <= high;
  }

  static bool _strongCaptionContinuation(_BlockLine upper, _BlockLine lower) {
    final String top = upper.text.trimRight();
    final String bottom = lower.text.trimLeft();
    if (top.isEmpty || bottom.isEmpty) {
      return false;
    }
    if (top.endsWith('?') || top.endsWith('.')) {
      if (bottom.startsWith('(')) {
        return true;
      }
    }
    if (top.endsWith('.')) {
      // A short final token ending in a period is an abbreviation
      // (`bzw.`, `ggf.`, `ca.`), not a sentence end; a lowercase
      // continuation belongs to the same printed caption.
      final List<String> tokens = top.split(RegExp(r'\s+'));
      final String last = tokens.last.toLowerCase();
      if (last.length <= 4 && _startsLowercase(bottom)) {
        return true;
      }
    }
    if (top.endsWith('.') || top.endsWith('?') || top.endsWith('!')) {
      return false;
    }
    if (top.endsWith(_softHyphen) || _continuesWithDash(top)) {
      return true;
    }
    if (top.endsWith(',') ||
        top.endsWith('/') ||
        top.endsWith('&') ||
        top.endsWith(':') ||
        top.endsWith(';')) {
      return true;
    }
    final List<String> words = top.split(RegExp(r'\s+'));
    final String lastWord = words.last
        .replaceAll(RegExp('$_softHyphen+\$'), '')
        .toLowerCase();
    if (_captionConnectors.contains(lastWord)) {
      return true;
    }
    final String first = bottom.substring(0, 1);
    if (_captionBulletStarts.contains(first) ||
        _captionQuoteStarts.contains(first)) {
      return true;
    }
    if (bottom.startsWith('(')) {
      return true;
    }
    return _shortCentredCaptionHeading(upper, lower);
  }

  static bool _shortCentredCaptionHeading(_BlockLine upper, _BlockLine lower) {
    if (_captionWordCount(upper.text) > _captionMaxHeadingWords) {
      return false;
    }
    if (!_startsUppercase(lower.text)) {
      return false;
    }
    final double upperRight = upper.rect.x + upper.rect.width;
    final double lowerRight = lower.rect.x + lower.rect.width;
    if (!(upper.rect.x + 1.0 <= lower.rect.x &&
        lowerRight <= upperRight - 1.0)) {
      return false;
    }
    final double upperCentre = upper.rect.x + upper.rect.width / 2;
    final double lowerCentre = lower.rect.x + lower.rect.width / 2;
    return (upperCentre - lowerCentre).abs() <=
        _captionCentreToleranceRatio * math.max(1.0, lower.rect.width);
  }

  static bool _horizontallyContinuous(DisplayRect upper, DisplayRect lower) {
    final double ratio = _blockOverlapRatio(upper, lower);
    if (ratio >= _captionMinOverlapRatio) {
      return true;
    }
    return (upper.x - lower.x).abs() <= _captionIndentTolerancePt &&
        ratio >= 0.35 &&
        math.max(upper.width, lower.width) <=
            1.9 * math.min(upper.width, lower.width);
  }

  static double _blockOverlapRatio(DisplayRect first, DisplayRect second) {
    final double overlap = _overlap(
      first.x,
      first.x + first.width,
      second.x,
      second.x + second.width,
    );
    final double narrower = math.min(first.width, second.width);
    return narrower > 0 ? overlap / narrower : 0;
  }

  /// Joins block lines for display.
  ///
  /// The Python reference's `display_text` joins with `\n`; canonical label
  /// normalization treats whitespace runs the same, and the Dart suggestion
  /// surface shows one line, so a space is the display separator. Hyphenated
  /// breaks still re-join without a space.
  static String _joinCaptionText(List<String> spans) {
    String result = spans.first.trim();
    for (int index = 1; index < spans.length; index++) {
      final String next = spans[index].trim();
      if (result.endsWith(_softHyphen)) {
        result = '${result.substring(0, result.length - 1)}$next';
      } else if (_endsWithDash(result) && _startsLowercase(next)) {
        result = '${result.substring(0, result.length - 1)}$next';
      } else {
        result = '$result $next';
      }
    }
    return result;
  }

  static bool _hasTwoLetters(String text) {
    int count = 0;
    for (final int rune in text.runes) {
      if (_isLetterRune(rune)) {
        count++;
        if (count >= 2) {
          return true;
        }
      }
    }
    return false;
  }

  static bool _isLetterRune(int rune) {
    return (rune >= 0x41 && rune <= 0x5A) ||
        (rune >= 0x61 && rune <= 0x7A) ||
        (rune >= 0xC0 && rune <= 0x24F);
  }

  static bool _startsUppercase(String text) {
    if (text.isEmpty) {
      return false;
    }
    final int first = text.runes.first;
    return (first >= 0x41 && first <= 0x5A) ||
        first == 0xC4 ||
        first == 0xD6 ||
        first == 0xDC;
  }

  static int _captionWordCount(String text) {
    return text
        .split(RegExp(r'\s+'))
        .where((String part) => part.isNotEmpty)
        .length;
  }

  /// Whether [text] is a short noun-phrase-like heading.
  ///
  /// A single-line caption heads a column only when it is heading-like; a
  /// multi-line block is a printed caption unit and may head a column on its
  /// own. A sentence or a long question stays an ordinary field caption.
  static bool _isHeadingLikeText(String text) {
    final String stripped = text.trim();
    if (!_hasTwoLetters(stripped)) {
      return false;
    }
    if (_captionWordCount(stripped) > 5 || stripped.length > 70) {
      return false;
    }
    if (stripped.endsWith(';')) {
      return false;
    }
    if (stripped.endsWith('.')) {
      // A short final token ending in a period is an abbreviation (`bzw.`,
      // `ggf.`, `ca.`), not a sentence end. It keeps a stacked column header
      // one heading instead of truncating it before the next caption line. A
      // lone abbreviation (`kA.`) is a fragment, not a caption line, so it
      // stays non-heading and cannot become a one-word column header.
      final List<String> tokens = stripped.split(RegExp(r'\s+'));
      return tokens.length >= 2 && tokens.last.toLowerCase().length <= 4;
    }
    return true;
  }

  /// Whether [text] ends in a printed word-break hyphen.
  static bool _endsWithDash(String text) {
    final String trimmed = text.trimRight();
    if (trimmed.isEmpty) {
      return false;
    }
    final int last = trimmed.runes.last;
    return last == 0x2D ||
        last == 0x2010 ||
        last == 0x2011 ||
        last == 0x2012 ||
        last == 0x2013 ||
        last == 0x2014;
  }

  /// Whether a hyphenated word continues after closing punctuation.
  ///
  /// `Höhe der (Brutto-)` continues on the next line even though the line ends
  /// in `)`. This is used only for chain eligibility, never for text joining.
  static bool _continuesWithDash(String text) {
    final String trimmed = text
        .trimRight()
        .replaceFirst(RegExp(r'[)\]}>»”]+$'), '')
        .trimRight();
    return _endsWithDash(trimmed);
  }

  static bool _isValueLikeText(String text) {
    final String value = text.trim();
    if (value.isEmpty) {
      return true;
    }
    final String folded = _normalizeForMatching(value);
    if (folded.isEmpty) {
      return true;
    }
    if (_blockDatePattern.hasMatch(value.replaceAll(' ', ''))) {
      return true;
    }
    if (_blockNumberPattern.hasMatch(value) &&
        value.replaceAll(RegExp(r'[^0-9]'), '').length >= 2) {
      return true;
    }
    if (_blockCurrencyPattern.hasMatch(folded.replaceAll(' ', ''))) {
      return true;
    }
    final String mask = value.toLowerCase().replaceAll(' ', '');
    if (_blockMaskPattern.hasMatch(mask) &&
        (_digitPattern.hasMatch(value) || _separatorCount(mask) >= 2)) {
      return true;
    }
    return false;
  }

  static int _separatorCount(String value) {
    int count = 0;
    for (final int rune in value.runes) {
      if (rune == 0x2E || rune == 0x2D || rune == 0x2F) {
        count++;
      }
    }
    return count;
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
      rawLabelText: null,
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

  /// Builds one assignment, preferring the reconstruction's local caption.
  ///
  /// A post-OCR reconstructed candidate carries the text-role gate's nearest
  /// local caption block as evidence. The global ownership pass can prefer a
  /// distant instruction paragraph or another row's option text because the
  /// reconstructed band has no original detector semantics. For an appended
  /// candidate the local caption selected by the reconstruction stage is the
  /// stronger evidence, and the original inventory is already typed and frozen
  /// by its own pass.
  static FieldAssignment _buildTypedAssignment({
    required FormFieldCandidate candidate,
    required FieldAssignment base,
  }) {
    final ReconstructionCandidateEvidence? evidence = candidate.reconstruction;
    if (evidence != null) {
      final FieldAssignment? local = _reconstructedAssignment(
        candidate,
        evidence,
      );
      if (local != null) {
        return local;
      }
      // The reconstruction's caption is the only admissible label evidence for
      // an appended band. When the role gate did not produce a trustworthy
      // caption, the global ownership pass must not lend this band an
      // unrelated distant caption. Return the null-label assignment; assembly
      // suppresses a reconstructed candidate without a label (the no-caption
      // rule). Original detector candidates never take this path.
      return _untypedAssignment(candidate);
    }
    return base;
  }

  /// Assigns an appended candidate the caption block the reconstruction stage
  /// selected, or returns null when that block is not a trustworthy caption.
  ///
  /// Only the reconstruction's own evidence is consumed. No original
  /// candidate, observation or threshold is changed.
  static FieldAssignment? _reconstructedAssignment(
    FormFieldCandidate candidate,
    ReconstructionCandidateEvidence evidence,
  ) {
    final String? caption = evidence.captionText?.trim();
    if (caption == null || caption.isEmpty) {
      return null;
    }
    if (!_isTrustworthyReconstructionCaption(
      role: evidence.captionRole,
      text: caption,
    )) {
      return null;
    }
    // The reconstruction's own surface is the measured writing geometry: a
    // `multiline` cell is a multi-line writing area, a `table_cell` is a
    // single-line cell. The page-wide >=2.2-line geometry test is a detector
    // heuristic; on an appended band it would turn a tall single-line table
    // cell (name, IBAN, household row) into a multiline field. Use only the
    // reconstructed surface here.
    final bool multilineGeometry = evidence.surface == 'multiline';
    final bool measurementValue = _isMeasurementValue(
      labelText: caption,
      multilineGeometry: multilineGeometry,
    );
    final _Semantics semantics = _semantics(
      caption,
      false,
      multilineGeometry: multilineGeometry,
      measurementValue: measurementValue,
    );
    // The caption names the value; use its own words over the keyword class.
    // A `wer` enumeration that happens to list a date noun remains a text line
    // (`wer? (Name, ..., Geburtsdatum)`), a `wann` question or a date noun is a
    // date even with a trailing qualifier, and an amount noun or currency unit
    // is numeric.
    // A printed signature prompt names a text value even when it also carries
    // a `Datum` noun (`Datum, Unterschrift/Namensangabe ...`). The signature
    // noun wins over the date noun: a signing line is never a date field.
    String proposedType = semantics.type;
    if (_isSignatureNounCaption(caption)) {
      proposedType = 'text';
    } else if (_isTextDateCaption(caption)) {
      proposedType = 'text';
    } else if (_isDateCaption(caption)) {
      proposedType = 'date';
    } else if (_isAmountCaption(caption)) {
      proposedType = 'number';
    } else if (_isWideTallHeaderBand(candidate, evidence)) {
      // A wide writing band under a short header caption that is more than
      // two and a half lines tall is a multi-line writing area, even when the
      // reconstructed cell surface was classified as a single-line table cell.
      proposedType = 'multiline';
    }
    final List<String> cues = <String>[
      ..._alignmentCues(FieldLabelPosition.above),
      ...semantics.keywordCues,
      if (semantics.hasNumericFamily) 'numeric_context',
    ]..sort();
    final String labelText = _displayText(
      _repairSignatureCaptionJoins(caption),
    );
    return FieldAssignment._(
      id: candidate.id,
      pageIndex: candidate.pageIndex,
      kind: candidate.kind,
      rect: candidate.rect,
      proposedType: proposedType,
      labelText: labelText,
      rawLabelText: labelText,
      labelRect: null,
      labelPosition: FieldLabelPosition.above,
      labelConfidence: 0.5,
      assignmentConfidence: 0.5,
      labelScore: null,
      labelGapPt: 0,
      ambiguousLabel: false,
      addedCues: cues.toSet().toList()..sort(),
    );
  }

  /// Caption roles that describe the field itself and are safe to use as its
  /// label. A `unit` block (`Euro`, `m 2`) annotates a value and never becomes
  /// its label; an unknown role or a symbol-only block is not a caption.
  static bool _isTrustworthyReconstructionCaption({
    required String role,
    required String text,
  }) {
    if (role != 'caption' && role != 'header' && role != 'instruction') {
      return false;
    }
    int letters = 0;
    for (final int rune in text.runes) {
      if ((rune >= 0x41 && rune <= 0x5A) ||
          (rune >= 0x61 && rune <= 0x7A) ||
          (rune >= 0xC0 && rune <= 0x24F)) {
        letters++;
      }
    }
    return letters >= 2;
  }

  /// Question words that ask for a date.
  static const Set<String> _dateQuestionWords = <String>{'wann'};

  /// Question words that ask for a person, place or thing before any later
  /// date noun. A caption led by one of these is a text line even when it
  /// lists a date (`wer? (Name, ..., Geburtsdatum)`).
  static const Set<String> _nonDateQuestionWords = <String>{
    'wer',
    'wen',
    'wem',
    'wo',
    'was',
    'wie',
    'welche',
    'welcher',
    'welches',
    'wohin',
    'woher',
    'warum',
    'wieso',
    'weshalb',
  };

  /// Tokens that name an amount or quantity value.
  static const Set<String> _amountCues = <String>{
    'betrag',
    'summe',
    'hoehe',
    'hoch',
    'miete',
    'zahl',
    'anzahl',
    'brutto',
    'netto',
    'insgesamt',
    'monatlich',
    'jaehrlich',
    'euro',
    'eur',
    'cent',
  };

  /// A caption that names a date word but asks for a person
  /// (`wer? (Name, Vorname, Geburtsdatum)`). The date noun is an enumeration
  /// of what identifies the named person, not the value of this field.
  static bool _isTextDateCaption(String text) {
    final List<String> tokens = _captionTokens(text);
    final String normalized = tokens.join(' ');
    final bool namesDate =
        normalized.contains('datum') || normalized.contains('geburtstag');
    if (!namesDate) {
      return false;
    }
    final Set<String> set = tokens.toSet();
    return set.contains('wer') || set.contains('wen') || set.contains('wem');
  }

  /// A caption that names a signature or name statement.
  ///
  /// The printed signature prompts are generic German form vocabulary
  /// (`Unterschrift`, `Namensangabe`, `unterschrieben`, `Unterschrift(en)`).
  /// A combined `Datum, Unterschrift ...` prompt asks for a signature and a
  /// date; its value is a signing line, not a date field, so this class wins
  /// over the date class in the reconstructed-band typing.
  static bool _isSignatureNounCaption(String text) {
    for (final String token in _captionTokens(text)) {
      if (token.startsWith('unterschrif') ||
          token.startsWith('namensangabe') ||
          token == 'unterschrieben' ||
          token == 'unterschreibt') {
        return true;
      }
    }
    return false;
  }

  /// A wide writing band under a short header caption that is taller than
  /// two and a half printed lines.
  ///
  /// The reconstructed cell surface classifies a single-line table cell from
  /// its cell height; a wide, tall blank band under a short header is a
  /// multi-line writing area even when the cell is just below that limit.
  /// Narrow table rows and question/date/amount captions are excluded by the
  /// caller's earlier type classes and by the width and height limits.
  static bool _isWideTallHeaderBand(
    FormFieldCandidate candidate,
    ReconstructionCandidateEvidence evidence,
  ) {
    if (evidence.captionRole != 'header') {
      return false;
    }
    if (candidate.normalizedRect.width < 0.4) {
      return false;
    }
    final double? lineRatio = evidence.bandLineRatio;
    return lineRatio != null && lineRatio.isFinite && lineRatio > 2.5;
  }

  /// Repairs OCR losses of the printed slash in generic form compounds.
  ///
  /// ML Kit drops the slash of `Unterschrift/Namensangabe` and can fuse a
  /// stray `U` before it (`UnterschriftUNamensangabe`,
  /// `UnterschriftU/Namensangabe`) or drop the final `t`
  /// (`UnterschrifUNamensangabe`). It also reads the slash and the following
  /// capital of a feminine/masculine agent-noun pair as one `N`
  /// (`Vertreterin/Vertreters` -> `VertreterinNertreters`). The second repair
  /// is accepted only when the recovered `V` plus the remainder is exactly the
  /// first noun's stem plus its ending, so unrelated words cannot change.
  /// The repair is label-only: it never changes a field or rectangle.
  static String _repairSignatureCaptionJoins(String text) {
    final String repaired = text.replaceAll(
      RegExp(r'Unterschrif(?:t)?U?/?(?=Namensangabe)'),
      'Unterschrift/',
    );
    return repaired.replaceAllMapped(
      RegExp(r'([A-ZÄÖÜ][a-zäöüß]{3,})inN([a-zäöüß]+)'),
      (Match match) {
        final String stem = match.group(1)!;
        final String rest = match.group(2)!;
        if ('V$rest' == '${stem}s') {
          return '${stem}in/V$rest';
        }
        return match.group(0)!;
      },
    );
  }

  /// A date caption (`Sterbedatum`, `Einzugsdatum`, or a date question).
  ///
  /// The caption's own question word decides: a `wann` question is a date even
  /// with a qualifier, and a caption led by a person/place question is not.
  static bool _isDateCaption(String text) {
    if (_isTextDateCaption(text)) {
      return false;
    }
    final List<String> tokens = _captionTokens(text);
    for (final String token in tokens) {
      if (_dateQuestionWords.contains(token)) {
        return true;
      }
      if (_nonDateQuestionWords.contains(token)) {
        break;
      }
    }
    final String normalized = tokens.join(' ');
    return normalized.contains('datum') || normalized.contains('geburtstag');
  }

  /// An amount caption (`Betrag`, `Höhe`, `monatlich`, `Euro`, `Brutto`,
  /// `Summe`, `insgesamt`), including the value-noun compounds.
  static bool _isAmountCaption(String text) {
    for (final String token in _captionTokens(text)) {
      if (_amountCues.contains(token)) {
        return true;
      }
      if (token.endsWith('betrag') ||
          token.endsWith('summe') ||
          token.endsWith('miete') ||
          token.endsWith('einkommen') ||
          token.endsWith('entgelt') ||
          token.endsWith('zahlung')) {
        return true;
      }
    }
    return false;
  }

  /// Lowercase word tokens of a caption with punctuation and umlauts folded.
  static List<String> _captionTokens(String text) {
    return _normalizeForMatching(text)
        .replaceAll(RegExp(r'[^a-z0-9€ ]+'), ' ')
        .split(RegExp(r'\s+'))
        .where((String token) => token.isNotEmpty)
        .toList(growable: false);
  }

  // -- multiline label repair (FEX-DE label repair port) ------------------

  /// Largest gap between a local above caption and the field, in points.
  static const double _repairLocalGapPt = 6.0;

  /// Maximum words in a short caption block.
  static const int _repairMaxCaptionWords = 6;

  /// Maximum words in a column-header block.
  static const int _repairMaxHeaderWords = 5;

  /// Minimum field-height / inline-caption-height ratio.
  static const double _repairMinInlineHeightRatio = 2.0;

  /// A block at least this share of the page width is a group heading.
  static const double _repairGroupWidthRatio = 0.4;

  /// Tolerance of the repair's own above/below/left/right relation test.
  static const double _repairRelationTolerancePt = 4.0;

  /// Tolerance of the repair's block-inside-field containment test.
  static const double _repairContainsTolerancePt = 2.0;

  /// Returns [field] with the repair label applied, or [field] unchanged.
  ///
  /// The repair never creates a label: an unlabeled field and a disabled or
  /// empty repair pass keep the assignment exactly as assigned.
  static FieldAssignment _applyLabelRepair(
    FieldAssignment field,
    _LabelRepair? repair,
  ) {
    if (repair == null || field.labelText == null) {
      return field;
    }
    return field._withRepairedLabel(repair);
  }

  /// Computes deterministic multiline label repairs for the owned labels.
  ///
  /// The pass only re-reads the printed caption of a field that already owns a
  /// label and has multiline geometry. It uses the same caption blocks the
  /// assignment used. A field without a credible replacement keeps its label.
  static List<_LabelRepair?> _repairMultilineLabels({
    required List<FormFieldCandidate> candidates,
    required List<_RankedLabel?> owned,
    required List<_CaptionBlock> blocks,
    required FieldTypingConfig config,
    required double pageWidthPt,
    required double lineHeightPt,
    required double? singleLineMedianHeightPt,
  }) {
    final List<_LabelRepair?> repairs = List<_LabelRepair?>.filled(
      candidates.length,
      null,
    );
    for (int index = 0; index < candidates.length; index++) {
      final FormFieldCandidate candidate = candidates[index];
      final _RankedLabel? label = owned[index];
      if (candidate.kind == FormFieldKind.checkbox || label == null) {
        continue;
      }
      final double singleLineReference = math.max(
        singleLineMedianHeightPt ?? 0.0,
        label.rect.height,
      );
      if (!_isMultilineGeometry(candidate.rect, singleLineReference)) {
        continue;
      }
      repairs[index] = _repairForField(
        candidate,
        label,
        blocks,
        config,
        pageWidthPt,
        lineHeightPt,
      );
    }
    return repairs;
  }

  /// One field's repair decision, in the documented rule order.
  static _LabelRepair? _repairForField(
    FormFieldCandidate candidate,
    _RankedLabel label,
    List<_CaptionBlock> blocks,
    FieldTypingConfig config,
    double pageWidthPt,
    double lineHeightPt,
  ) {
    final String current = label.text.trim();
    if (current.isEmpty) {
      return null;
    }
    final DisplayRect field = candidate.rect;
    final _RepairSupport support = _repairSupport(field, label, blocks);
    final _CaptionRelation? labelRelation = _repairLabelRelation(
      field,
      current,
      blocks,
    );

    // Conditional inline caption: only when the block was observed (the
    // production text mask can hide it), the field is at least twice the
    // caption height, and the current owner is a far above caption. A near
    // supported above caption stays the field's caption even when an inline
    // block exists.
    final double farGapPt = math.max(_repairLocalGapPt, 2.5 * lineHeightPt);
    if (label.position == FieldLabelPosition.above && label.gapPt >= farGapPt) {
      _CaptionBlock? inline;
      for (final _CaptionBlock block in blocks) {
        if (_repairRelation(field, block.rect) != _CaptionRelation.inline ||
            !_isRepairShortCaption(block, pageWidthPt, blocks, lineHeightPt)) {
          continue;
        }
        if (inline == null ||
            block.rect.y < inline.rect.y ||
            (block.rect.y == inline.rect.y &&
                block.anchorIndex < inline.anchorIndex)) {
          inline = block;
        }
      }
      final bool mayOverrideSupported =
          !support.supported ||
          (support.relation == _CaptionRelation.above &&
              (support.gapPt ?? double.negativeInfinity) >= farGapPt &&
              support.block != null &&
              (_isRepairProse(support.block!.text) ||
                  _isHeadingLikeText(support.block!.text)));
      if (mayOverrideSupported &&
          inline != null &&
          field.height + 1e-9 >=
              _repairMinInlineHeightRatio * inline.rect.height) {
        return _LabelRepair(
          newLabel: inline.text.trim(),
          reason: 'inline_caption',
          relation: 'inline',
          gapPt: null,
          blockId: _repairBlockId(inline),
          supportKind: support.kind,
        );
      }
    }

    // Rule 4: a label already supported by an inline or above caption is
    // never changed.
    if (support.supported) {
      return null;
    }

    final List<_RepairCandidate> candidates = <_RepairCandidate>[];
    for (final _CaptionBlock block in blocks) {
      final _CaptionRelation relation = _repairRelation(field, block.rect);
      if (relation != _CaptionRelation.above) {
        continue;
      }
      final double gap = _repairGap(field, block.rect);
      if (gap <= _repairLocalGapPt) {
        if (_isRepairShortCaption(block, pageWidthPt, blocks, lineHeightPt)) {
          candidates.add(
            _RepairCandidate(
              gap: gap,
              block: block,
              reason: 'local_above_caption',
            ),
          );
        }
        continue;
      }
      if (gap > config.labelRepairHeaderReachPt) {
        continue;
      }
      if (labelRelation == _CaptionRelation.below &&
          _isHeadingLikeText(block.text) &&
          _captionWordCount(block.text) <= _repairMaxHeaderWords &&
          !_isRepairListLike(block, blocks, lineHeightPt) &&
          !_isValueLikeText(block.text) &&
          !_isRepairProse(block.text)) {
        candidates.add(
          _RepairCandidate(gap: gap, block: block, reason: 'column_header'),
        );
      }
    }
    if (candidates.isEmpty) {
      return null;
    }
    candidates.sort((_RepairCandidate first, _RepairCandidate second) {
      final int byGap = first.gap.compareTo(second.gap);
      if (byGap != 0) {
        return byGap;
      }
      return first.block.anchorIndex.compareTo(second.block.anchorIndex);
    });
    final _RepairCandidate best = candidates.first;
    return _LabelRepair(
      newLabel: best.block.text.trim(),
      reason: best.reason,
      relation: 'above',
      gapPt: best.gap,
      blockId: _repairBlockId(best.block),
      supportKind: support.kind,
    );
  }

  static String _repairBlockId(_CaptionBlock block) =>
      'caption-block-${block.anchorIndex}';

  /// Where [block] sits relative to [field], with the repair's own tolerance.
  static _CaptionRelation _repairRelation(
    DisplayRect field,
    DisplayRect block,
  ) {
    bool contains(DisplayRect outer, DisplayRect inner) =>
        inner.x >= outer.x - _repairContainsTolerancePt &&
        inner.y >= outer.y - _repairContainsTolerancePt &&
        inner.x + inner.width <=
            outer.x + outer.width + _repairContainsTolerancePt &&
        inner.y + inner.height <=
            outer.y + outer.height + _repairContainsTolerancePt;
    final double overlapX = _overlap(
      field.x,
      field.x + field.width,
      block.x,
      block.x + block.width,
    );
    final double overlapY = _overlap(
      field.y,
      field.y + field.height,
      block.y,
      block.y + block.height,
    );
    if (contains(field, block)) {
      return _CaptionRelation.inline;
    }
    if (block.y + block.height <= field.y + _repairRelationTolerancePt &&
        overlapX > 0) {
      return _CaptionRelation.above;
    }
    if (block.y >= field.y + field.height - _repairRelationTolerancePt &&
        overlapX > 0) {
      return _CaptionRelation.below;
    }
    if (block.x + block.width <= field.x + _repairRelationTolerancePt &&
        overlapY > 0) {
      return _CaptionRelation.left;
    }
    if (block.x >= field.x + field.width - _repairRelationTolerancePt &&
        overlapY > 0) {
      return _CaptionRelation.right;
    }
    return _CaptionRelation.other;
  }

  static double _repairGap(DisplayRect field, DisplayRect block) {
    final _CaptionRelation relation = _repairRelation(field, block);
    switch (relation) {
      case _CaptionRelation.above:
        return field.y - (block.y + block.height);
      case _CaptionRelation.below:
        return block.y - (field.y + field.height);
      case _CaptionRelation.left:
        return field.x - (block.x + block.width);
      case _CaptionRelation.right:
        return block.x - (field.x + field.width);
      case _CaptionRelation.inline:
      case _CaptionRelation.other:
        return 0;
    }
  }

  /// Whether the current label is supported by its own caption block.
  ///
  /// A label that owned an inline or above [block] is supported exactly:
  /// the block is the label's own ownership evidence, at any distance the
  /// assignment itself accepted. The repair header reach is not used here, so
  /// a shared column header more than 140 pt above a lower cell still supports
  /// that cell's label. Token similarity must be 1.0, or the canonical texts
  /// must be equal; a partial overlap is not support.
  static _RepairSupport _repairSupport(
    DisplayRect field,
    _RankedLabel label,
    List<_CaptionBlock> blocks,
  ) {
    for (final _CaptionBlock block in blocks) {
      if (!block.lineIndices.contains(label.observationIndex)) {
        continue;
      }
      final _CaptionRelation relation = _repairRelation(field, block.rect);
      if (relation != _CaptionRelation.inline &&
          relation != _CaptionRelation.above) {
        return const _RepairSupport(
          supported: false,
          kind: 'none',
          similarity: 0,
          relation: null,
        );
      }
      final double similarity =
          _canonicalRepairText(label.text) == _canonicalRepairText(block.text)
          ? 1.0
          : _repairTokenSimilarity(label.text, block.text);
      if (similarity + 1e-9 >= 1.0) {
        return _RepairSupport(
          supported: true,
          kind: 'exact',
          similarity: similarity,
          relation: relation,
          block: block,
          gapPt: _repairGap(field, block.rect),
        );
      }
      return _RepairSupport(
        supported: false,
        kind: 'none',
        similarity: similarity,
        relation: relation,
        block: block,
        gapPt: _repairGap(field, block.rect),
      );
    }
    return const _RepairSupport(
      supported: false,
      kind: 'none',
      similarity: 0,
      relation: null,
    );
  }

  /// Where the current label text actually sits among the caption blocks.
  static _CaptionRelation? _repairLabelRelation(
    DisplayRect field,
    String label,
    List<_CaptionBlock> blocks,
  ) {
    double best = 0;
    _CaptionRelation? relation;
    for (final _CaptionBlock block in blocks) {
      final double similarity =
          _canonicalRepairText(label) == _canonicalRepairText(block.text)
          ? 1.0
          : _repairTokenSimilarity(label, block.text);
      if (similarity > best) {
        best = similarity;
        relation = _repairRelation(field, block.rect);
      }
    }
    return best >= 0.5 ? relation : null;
  }

  /// Canonical comparison form: folded, lower-case, punctuation collapsed.
  static String _canonicalRepairText(String text) {
    return _normalizeForMatching(text)
        .replaceAll(RegExp(r'[^0-9a-z²€]+'), ' ')
        .trim();
  }

  /// Share of the label's tokens that also occur in [caption].
  static double _repairTokenSimilarity(String label, String caption) {
    final Set<String> first = _canonicalRepairText(label)
        .split(RegExp(r'\s+'))
        .where((String token) => token.isNotEmpty)
        .toSet();
    final Set<String> second = _canonicalRepairText(caption)
        .split(RegExp(r'\s+'))
        .where((String token) => token.isNotEmpty)
        .toSet();
    if (first.isEmpty || second.isEmpty) {
      return 0;
    }
    return first.intersection(second).length / first.length;
  }

  /// Whether [block] is a measurement-unit annotation.
  static bool _isRepairListBlock(_CaptionBlock block) {
    final String firstLine = block.text.trim().split('\n').first;
    return RegExp(r'^[-\u2013\u2014\u2022]').hasMatch(firstLine) &&
        !_isUnitAnnotation(block.text);
  }

  /// Whether [block] is a list item, including a bullet-less OCR row.
  ///
  /// A bullet-less item is recognized structurally: at least three short
  /// same-column blocks stacked with a row pitch of at most 3 line heights.
  /// A wrapped header is one block (or at most two), so it does not match.
  static bool _isRepairListLike(
    _CaptionBlock block,
    List<_CaptionBlock> blocks,
    double lineHeightPt,
  ) {
    if (_isRepairListBlock(block)) {
      return true;
    }
    final double maxPitch = 3.0 * math.max(1.0, lineHeightPt);
    int siblings = 0;
    for (final _CaptionBlock other in blocks) {
      if (identical(other, block)) {
        continue;
      }
      if (!_hasCaptionLetter(other.text) ||
          _captionWordCount(other.text) > _repairMaxCaptionWords ||
          _isValueLikeText(other.text) ||
          _isRepairProse(other.text)) {
        continue;
      }
      final double overlap = _overlap(
        block.rect.x,
        block.rect.x + block.rect.width,
        other.rect.x,
        other.rect.x + other.rect.width,
      );
      final double narrower = math.min(block.rect.width, other.rect.width);
      if (narrower <= 0 || overlap < 0.5 * narrower) {
        continue;
      }
      final double ratio =
          math.max(block.rect.height, other.rect.height) /
          math.min(block.rect.height, other.rect.height);
      if (ratio > 2.5) {
        continue;
      }
      final double gap = other.rect.y >= block.rect.y
          ? other.rect.y - (block.rect.y + block.rect.height)
          : block.rect.y - (other.rect.y + other.rect.height);
      if (gap >= -2.0 && gap <= maxPitch) {
        siblings++;
        if (siblings >= 2) {
          return true;
        }
      }
    }
    return false;
  }

  /// Whether [text] is running prose, never a field caption.
  static bool _isRepairProse(String text) {
    final int words = _captionWordCount(text);
    return words > 10 ||
        (text.contains('?') && words > 5) ||
        (text.trim().endsWith('.') && words > 6);
  }

  static bool _isRepairGroupHeading(_CaptionBlock block, double pageWidthPt) {
    return pageWidthPt > 0 &&
        block.rect.width > _repairGroupWidthRatio * pageWidthPt;
  }

  /// Whether [block] is a credible short caption for a local above rule.
  static bool _isRepairShortCaption(
    _CaptionBlock block,
    double pageWidthPt,
    List<_CaptionBlock> blocks,
    double lineHeightPt,
  ) {
    return _hasCaptionLetter(block.text) &&
        _captionWordCount(block.text) <= _repairMaxCaptionWords &&
        !_isValueLikeText(block.text) &&
        !_isRepairListLike(block, blocks, lineHeightPt) &&
        !_isRepairProse(block.text) &&
        !_isRepairGroupHeading(block, pageWidthPt);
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
        rawLabelText: null,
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
    // A caption block is displayed and owned as one unit, but its semantic
    // type comes from the single anchor line nearest this cell. The joined
    // block can mix classes (a `Geburtsdatum,` / `Geburtsort` stack); reading
    // the whole text would force the date keyword onto the place cell (P2-2).
    final String typingText = label.anchorText ?? label.text;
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
          labelText: typingText,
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
            typingText,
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
      rawLabelText: _displayText(label.text),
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
    final bool compoundCaption = _isShortValueCaption(text);
    final List<String> keys = <String>[];
    int index = 0;
    while (index < normalized.length) {
      if (index > 0 && _isWordUnit(normalized.codeUnitAt(index - 1))) {
        index++;
        continue;
      }
      // German compounds carry their type in the head (last component):
      // `Gesamtbetrag`, `Antragsdatum`, `Jahresmiete`. Only a whole lexicon
      // word is matched by the loop below; a compound head adds its key here.
      final int wordEnd = _wordEnd(normalized, index);
      final String word = normalized.substring(index, wordEnd);
      if (compoundCaption &&
          !_lexemes.any((_Lexeme lexeme) => lexeme.normalized == word)) {
        final String? head = _compoundHeadKey(word);
        if (head != null && !keys.contains(head)) {
          keys.add(head);
        }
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

  /// The end index of the word starting at [start].
  static int _wordEnd(String normalized, int start) {
    int end = start;
    while (end < normalized.length && _isWordUnit(normalized.codeUnitAt(end))) {
      end++;
    }
    return end;
  }

  /// Maximum token count of a printed value caption.
  ///
  /// Mirrors the label scorer's value-label limit; a longer line is prose.
  static const int _compoundHeadMaxCaptionTokens = 8;

  /// Whether [text] is a short printed caption rather than a prose sentence.
  ///
  /// A German compound head is value-noun evidence only inside a caption
  /// (`Gesamtbetrag in Euro`, `Jahresmiete`). A form instruction
  /// (`(Falls Sie in Untermiete wohnen, ...)`) contains value-noun compounds
  /// but asks for a measurement, not for a `Miete` amount; it must not add a
  /// number claim. The guard mirrors the label scorer's value-label rule with
  /// sentence punctuation and a token limit; it is structural, not a word
  /// list.
  static bool _isShortValueCaption(String text) {
    final String trimmed = text.trim();
    if (trimmed.isEmpty || RegExp(r'[,;:!?]').hasMatch(trimmed)) {
      return false;
    }
    if (trimmed.endsWith('.')) {
      return false;
    }
    return _captionWordCount(trimmed) <= _compoundHeadMaxCaptionTokens;
  }

  /// The longest forced-type lexicon key that heads the compound [word].
  ///
  /// A key must be a proper suffix of the word and at least four characters
  /// long; that keeps short neutral fragments (`ort`, `von`) and function
  /// words out while matching printed value nouns (`betrag`, `datum`,
  /// `miete`, `summe`). Neutral keys never force a type and are ignored, and
  /// only a short value caption qualifies (see [_isShortValueCaption]).
  static String? _compoundHeadKey(String word) {
    String? best;
    int bestLength = 0;
    for (final _Lexeme lexeme in _lexemes) {
      final int length = lexeme.normalized.length;
      if (length < 4 || length >= word.length || length <= bestLength) {
        continue;
      }
      if (keywordForcedType(lexeme.key) == null) {
        continue;
      }
      if (!word.endsWith(lexeme.normalized)) {
        continue;
      }
      best = lexeme.key;
      bestLength = length;
    }
    return best;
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

// -- FEX-DE-ASSIGNMENT-PORT caption grouping (form-independent) ----------

/// Maximum vertical gap between two lines of one caption, as a factor of the
/// taller line height.
const double _captionMaxGapRatio = 0.90;

/// Smallest allowed (negative) overlap of two stacked caption lines.
const double _captionMinGapPt = -2.5;

/// Minimum horizontal overlap share for two lines of one caption.
const double _captionMinOverlapRatio = 0.55;

/// Maximum line-height ratio of two lines of one caption.
const double _captionMaxHeightRatio = 1.55;

/// Body-text height band of the measured document typography.
///
/// It mirrors `DocumentTypography.estimate`'s dominant band. Two caption lines
/// whose heights both lie inside this band are the same printed type scale even
/// when ML Kit's line boxes differ by more than [_captionMaxHeightRatio]; the
/// pairwise ratio gate would otherwise split a stacked header on box padding.
const double _captionBodyHeightMinFactor = 0.55;
const double _captionBodyHeightMaxFactor = 1.75;

/// Indent tolerance for a caption continuation that is not fully overlapped.
const double _captionIndentTolerancePt = 6.0;

/// Maximum words in a short centred heading over its continuation.
const int _captionMaxHeadingWords = 4;

/// Centre tolerance of a short heading, as a share of the lower line width.
const double _captionCentreToleranceRatio = 0.20;

/// Maximum gap of a weak lowercase continuation, as a factor of line height.
const double _captionWeakGapRatio = 0.40;

const String _softHyphen = '\u00ad';

const Set<String> _captionBulletStarts = <String>{
  '-',
  '\u2013',
  '\u2014',
  '\u2022',
};

const Set<String> _captionQuoteStarts = <String>{'\u201e', '\u201c', "'", '"'};

/// Grammatical connectors/prepositions that leave a caption open.
///
/// These are function words, not form-specific label vocabulary: a printed
/// caption ending in one of them continues on the next line.
const Set<String> _captionConnectors = <String>{
  'und',
  'oder',
  'bzw.',
  'sowie',
  'der',
  'die',
  'das',
  'zur',
  'zum',
  'des',
  'den',
  'dem',
  'in',
  'im',
  'am',
  'an',
  'auf',
  'aus',
  'bei',
  'beim',
  'für',
  'von',
  'vom',
  'vor',
  'mit',
  'nach',
  'über',
  'unter',
  'zwischen',
  'durch',
  'gegen',
  'ohne',
  'um',
  'zu',
  'per',
};

final RegExp _blockDatePattern = RegExp(r'^\d{1,2}[.\-/]\d{1,2}[.\-/]\d{2,4}$');
final RegExp _blockNumberPattern = RegExp(r'^[\d\s.,:/-]+$');
final RegExp _blockCurrencyPattern = RegExp(r'^[\d\s.,]+(?:euro|eur|€)$');
final RegExp _blockMaskPattern = RegExp(
  r'^(?:[a-z]{0,4}[.\-/]){1,4}[a-z]{0,4}$',
);
final RegExp _digitPattern = RegExp(r'\d');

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

/// The relative position of a caption block used by the label repair.
enum _CaptionRelation { inline, above, below, left, right, other }

/// One accepted multiline label replacement with its geometric evidence.
final class _LabelRepair {
  const _LabelRepair({
    required this.newLabel,
    required this.reason,
    required this.relation,
    required this.gapPt,
    required this.blockId,
    required this.supportKind,
  });

  final String newLabel;
  final String reason;
  final String relation;
  final double? gapPt;
  final String blockId;
  final String supportKind;
}

/// How the pre-repair label was supported by a near caption.
final class _RepairSupport {
  const _RepairSupport({
    required this.supported,
    required this.kind,
    required this.similarity,
    required this.relation,
    this.block,
    this.gapPt,
  });

  final bool supported;
  final String kind;
  final double similarity;
  final _CaptionRelation? relation;
  final _CaptionBlock? block;
  final double? gapPt;
}

/// One candidate replacement for a field, before the deterministic sort.
final class _RepairCandidate {
  const _RepairCandidate({
    required this.gap,
    required this.block,
    required this.reason,
  });

  final double gap;
  final _CaptionBlock block;
  final String reason;
}

/// One deterministic caption block: stacked OCR lines that form one label.
final class _CaptionBlock {
  const _CaptionBlock({
    required this.lineIndices,
    required this.text,
    required this.rect,
    required this.anchorIndex,
    required this.wrapped,
    required this.lineRects,
    required this.inflated,
  });

  /// Observation indices in reading order (top to bottom).
  final List<int> lineIndices;

  /// Display text of the block; hyphenated breaks are re-joined.
  final String text;

  /// Union rectangle of the block in page points.
  final DisplayRect rect;

  /// Observation index of the bottom line: the anchor for a field below.
  final int anchorIndex;

  /// Whether every line is a typographic continuation of one printed caption.
  ///
  /// A wrapped caption may split a word or a phrase across lines, so its type
  /// must be read from the joined text (`Monatlicher Be-` / `trag (in Euro)`).
  /// A stack of independent captions (`Geburtsdatum,` / `Geburtsort`) is only
  /// one display unit: each cell still types from its own anchor line.
  final bool wrapped;

  /// The original OCR line rectangles, top to bottom.
  final List<DisplayRect> lineRects;

  /// Whether the chain contains an OCR line box inflated across two rows.
  ///
  /// The flow rectangle repairs the chain, but the block's text is then known
  /// to contain merged-row recognition. A column header with this evidence is
  /// not trusted as the sole caption when an intact unit line is available.
  final bool inflated;
}

/// One OCR line considered by the caption block builder.
final class _BlockLine {
  const _BlockLine({
    required this.index,
    required this.text,
    required this.rect,
    required this.flowRect,
    required this.confidence,
    required this.inflated,
  });

  final int index;
  final String text;

  /// The line rectangle used for display and ownership.
  final DisplayRect rect;

  /// The word-union rectangle used only for caption-chain flow.
  ///
  /// ML Kit occasionally returns one line box inflated across a neighbouring
  /// row while its word boxes are normal. The inflated height breaks the
  /// caption chain and splits a stacked table header. The word union restores
  /// the printed line's own flow without changing the emitted label geometry.
  final DisplayRect flowRect;

  final double confidence;

  /// Whether the line box is inflated beyond the measured body scale.
  final bool inflated;
}

/// Deterministic chain-selection key for the caption block builder.
final class _ChainChoice implements Comparable<_ChainChoice> {
  const _ChainChoice({
    required this.gap,
    required this.overlap,
    required this.bottom,
    required this.text,
    required this.x,
  });

  final double gap;
  final double overlap;
  final double bottom;
  final String text;
  final double x;

  @override
  int compareTo(_ChainChoice other) {
    int result = gap.compareTo(other.gap);
    if (result != 0) {
      return result;
    }
    result = overlap.compareTo(other.overlap);
    if (result != 0) {
      return result;
    }
    result = bottom.compareTo(other.bottom);
    if (result != 0) {
      return result;
    }
    result = text.compareTo(other.text);
    if (result != 0) {
      return result;
    }
    return x.compareTo(other.x);
  }
}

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
    this.anchorText,
    this.repairedHeader = false,
  });

  final int observationIndex;
  final String text;

  /// The single printed line that grounds this label's semantic type.
  ///
  /// A caption block is one label unit for ownership and display, but its
  /// lines can name different value classes (the page-2
  /// `Geburtsdatum,` / `Geburtsort` stack). Typing reads this anchor line,
  /// not the joined display text, so a neutral line cannot inherit a date
  /// keyword from its sibling (P2-2). Null means [text] is already the line.
  final String? anchorText;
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

  /// Whether a shared column header that contains a repaired OCR merge
  /// assigned this label. The intact unit fallback may replace only such a
  /// label, never a nearer field-owned caption and never an unlabeled cell.
  final bool repairedHeader;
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

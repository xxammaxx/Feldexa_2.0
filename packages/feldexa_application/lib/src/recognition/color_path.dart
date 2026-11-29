// ignore_for_file: implementation_imports

/// T389E colour-path composition and fallback gate (issue #389).
///
/// Scope. This file is the application-level composition only. It takes one
/// already rendered upright RGBA page, the OCR observations the existing
/// recognition pipeline produced for that page, the existing heuristic
/// suggestion maps, and the page-point rectangles of any native PDF form
/// fields. It runs the additive colour passes in order:
///
///   PASS A `ColorFieldInventoryBuilder` (RGBA -> frozen field inventory)
///   PASS B `ColorTextMaskBuilder` (same RGBA + inventory -> mask)
///   PASS C `ColorFieldTyping` (inventory + injected OCR observations -> plan)
///
/// and returns the colour suggestions, the existing-suggestion merge, and the
/// [ColorTypingPlan]. OCR text is *injected* from the existing OCR stage; this
/// composition never renders again, never calls an OCR port, never reads a
/// source file, and never persists anything. PASS B's mask is built and its
/// content-free statistics are reported, but the typed labels come from the
/// OCR the existing pipeline already ran on the same page, exactly as T389E
/// requires.
///
/// Fallback gate. The production switch is
/// [ColorFieldTypingConfig.colorPathEnabled] and defaults to `false`
/// ([ColorFieldTypingConfig.production]). With the switch off the composition
/// does no colour work at all: no inventory, no mask, no typing. It returns a
/// `disabled` plan and the existing suggestion maps unchanged, so the existing
/// production path is byte-identical. With the switch on, PASS A's assessment
/// decides suitability through [ColorFieldTyping.plan]:
///
///   monochrome, mixed background, low background support, no form
///   background, no field candidates, or disabled -> existing path unchanged.
///
/// Only an applicable page with at least one candidate and the switch on uses
/// the colour assignments.
///
/// Native PDF fields. The caller supplies the page-point rectangles of the
/// native PDF form fields. They are primary metadata: this composition never
/// reads a field value, never changes or rewrites a native field, and never
/// emits a colour or heuristic suggestion over a rectangle that is the same
/// physical field. The [ColorTypingPlan.nativePdfFieldsPrimary] flag reports
/// their presence and [ColorTypingPlan.colorSuggestionsAdditive] stays true.
///
/// Replacement, conflicts, and duplicates. §6's rule that a conflict removes
/// neither candidate governs *conflicts inside one detector pass*. The
/// additive colour path is the documented cross-pass exception
/// (`recognition-output.md` §6.1, task T389E "no uncontrolled union, no
/// duplicate suggestions"): on an applicable page the colour suggestion
/// replaces the heuristic printed-field suggestion for the same field so the
/// merged list never offers one field twice and never merges the two lists.
/// "Same field" is the §6 overlap relation (IoU >= 0.5, or one rectangle
/// contains the other's centre with centres within 4 pt). The relation is also
/// used for native-field suppression. Everything else keeps §6: a
/// heuristic/heuristic overlap survives as two conflict-marked candidates
/// exactly as the existing path produced it, a colour/colour pair that is
/// merely an overlap stays conflicted, and only exact duplicates of the same
/// pass and type (IoU > 0.98) are collapsed. The defensive colour/colour
/// collapse is kept for a caller-injected inventory and counted; PASS A
/// already collapses such candidates. After the
/// merge the surviving suggestions are sorted by the §5.2 order and receive
/// contiguous `s_p<page>_<ordinal>` ids; conflict links are recomputed
/// symmetrically. The result exposes which final ids came from the colour path
/// and which from the existing path, so provenance stays separated. When the
/// colour path is off or falls back, the merge is skipped and the existing
/// maps are returned unchanged.
///
/// Determinism. Same RGBA, observations, existing maps, native rectangles, and
/// configurations produce the same result. There is no clock, randomness,
/// locale, I/O, logging, or document content in an error message.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:feldexa_recognition/src/color_field_inventory.dart';
import 'package:feldexa_recognition/src/color_field_typing.dart';
import 'package:feldexa_recognition/src/color_text_mask.dart';
import 'package:feldexa_recognition/src/confidence.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart';
import 'package:feldexa_recognition/src/suggestion_schema.dart';
import 'package:feldexa_recognition/src/type_inference.dart';

/// The rendered page plus native-field metadata the colour path consumes.
///
/// [rgba] is the single upright page rendering PASS A and PASS B share (opaque
/// non-premultiplied 8-bit RGBA, stride `4 * widthPx`, no padding). It is the
/// caller's existing page rendering; this object never renders a second one.
/// [nativePdfFields] are the page-point rectangles of native PDF form fields.
/// Only their geometry is read; values and field identities stay with the
/// caller.
final class ColorPathPageInput {
  /// Creates one colour-path page input.
  ColorPathPageInput({
    required this.rgba,
    required this.widthPx,
    required this.heightPx,
    Iterable<DisplayRect> nativePdfFields = const <DisplayRect>[],
  }) : nativePdfFields = List<DisplayRect>.unmodifiable(nativePdfFields);

  /// The single upright RGBA rendering of the page.
  final Uint8List rgba;

  /// Raster width in pixels.
  final int widthPx;

  /// Raster height in pixels.
  final int heightPx;

  /// Page-point rectangles of native PDF form fields; primary metadata.
  final List<DisplayRect> nativePdfFields;
}

/// The colour-path settings for one analysis run.
///
/// [typingConfig] carries the non-default switch. The production default is
/// [ColorFieldTypingConfig.production], i.e. the colour path is off. [pages]
/// maps a page index to its [ColorPathPageInput]; a page without an input
/// keeps the existing path only.
final class ColorPathOptions {
  /// Creates options and copies the page input map.
  ColorPathOptions({
    this.typingConfig = ColorFieldTypingConfig.production,
    this.inventoryConfig = ColorFieldInventoryConfig.production,
    this.maskConfig = ColorTextMaskConfig.production,
    Map<int, ColorPathPageInput> pages = const <int, ColorPathPageInput>{},
  }) : pages = Map<int, ColorPathPageInput>.unmodifiable(pages);

  /// PASS C configuration, including the non-default switch.
  final ColorFieldTypingConfig typingConfig;

  /// PASS A configuration.
  final ColorFieldInventoryConfig inventoryConfig;

  /// PASS B configuration.
  final ColorTextMaskConfig maskConfig;

  /// Page inputs by zero-based page index.
  final Map<int, ColorPathPageInput> pages;

  /// Whether the colour path is switched on.
  bool get enabled => typingConfig.colorPathEnabled;

  /// The production options: the colour path stays off.
  static ColorPathOptions get production => ColorPathOptions();
}

/// The result of composing one page's colour path.
///
/// [suggestions] is the final merged list: existing suggestions unchanged when
/// the path is off or falls back, otherwise the additive colour suggestions
/// with their covered heuristic suggestions removed. [plan] reports the
/// decision and the native/primary policy. [colorSuggestionIds] and
/// [existingSuggestionIds] keep the origins separate after the merge.
final class ColorPathPageResult {
  ColorPathPageResult._({
    required this.plan,
    required List<Map<String, Object?>> suggestions,
    required List<Map<String, Object?>> colorSuggestions,
    required this.existingSuggestionCount,
    required this.colorSuggestionCount,
    required this.replacedExistingCount,
    required this.suppressedNativeCount,
    required this.duplicateColorCount,
    required List<String> colorSuggestionIds,
    required List<String> existingSuggestionIds,
    required this.inventory,
    required this.mask,
    required this.typing,
  }) : suggestions = List<Map<String, Object?>>.unmodifiable(suggestions),
       colorSuggestions = List<Map<String, Object?>>.unmodifiable(
         colorSuggestions,
       ),
       colorSuggestionIds = List<String>.unmodifiable(colorSuggestionIds),
       existingSuggestionIds = List<String>.unmodifiable(existingSuggestionIds);

  /// The T389E path decision and native/primary policy.
  final ColorTypingPlan plan;

  /// Final merged suggestions, deterministic and duplicate-free.
  final List<Map<String, Object?>> suggestions;

  /// Colour suggestions before merge, in PASS A reading order.
  final List<Map<String, Object?>> colorSuggestions;

  /// Number of existing heuristic suggestions supplied.
  final int existingSuggestionCount;

  /// Number of colour suggestions produced before merge.
  final int colorSuggestionCount;

  /// Existing heuristic suggestions replaced by a colour suggestion.
  final int replacedExistingCount;

  /// Suggestions (either origin) suppressed by a native PDF field.
  final int suppressedNativeCount;

  /// Defensive colour/colour duplicates dropped.
  final int duplicateColorCount;

  /// Final ids of the colour-origin suggestions in [suggestions].
  final List<String> colorSuggestionIds;

  /// Final ids of the surviving existing-origin suggestions in [suggestions].
  final List<String> existingSuggestionIds;

  /// PASS A inventory when the gate ran it; null when disabled or not needed.
  final ColorFieldInventory? inventory;

  /// PASS B mask when the colour path ran; null on disable/fallback.
  final ColorTextMaskResult? mask;

  /// PASS C result when the colour path ran; null on disable/fallback.
  final ColorFieldTypingResult? typing;

  /// Whether the colour path produced the merged suggestions.
  bool get usesColorMask => plan.usesColorMask;

  /// Number of merged suggestions.
  int get mergedSuggestionCount => suggestions.length;

  /// A report-ready summary without label text or pixels.
  Map<String, Object?> toJson() => <String, Object?>{
    'plan': plan.toJson(),
    'counts': <String, Object?>{
      'existing': existingSuggestionCount,
      'color': colorSuggestionCount,
      'merged': mergedSuggestionCount,
      'replacedExisting': replacedExistingCount,
      'suppressedNative': suppressedNativeCount,
      'duplicateColor': duplicateColorCount,
    },
    'origins': <String, Object?>{
      'colorIds': colorSuggestionIds,
      'existingIds': existingSuggestionIds,
    },
    'assessment': inventory?.assessment.toJson(),
    'mask': mask?.toJson(),
  };
}

/// Why the colour path did not contribute its composed suggestions.
enum ColorPathFault {
  /// No fault; the composition either applied or fell back by design.
  none,

  /// The composition itself threw; the stage kept the heuristic suggestions.
  compositionFault,

  /// The composed list was rejected by the envelope validator; the page kept
  /// the heuristic suggestions instead of failing (REC-002).
  envelopeRejected,
}

/// The colour-path page payload that crosses into the off-isolate stage.
///
/// It carries only sendable values: the single RGBA rendering, its raster
/// dimensions, the native-field rectangles, and the three PASS configurations.
/// The page size, page index, OCR observations, and existing suggestion maps
/// stay in the stage task where the composition runs.
final class ColorPathStageRequest {
  /// Creates the request and copies the native-field rectangles.
  ColorPathStageRequest({
    required this.rgba,
    required this.widthPx,
    required this.heightPx,
    Iterable<DisplayRect> nativePdfFields = const <DisplayRect>[],
    this.inventoryConfig = ColorFieldInventoryConfig.production,
    this.maskConfig = ColorTextMaskConfig.production,
    this.typingConfig = ColorFieldTypingConfig.production,
  }) : nativePdfFields = List<DisplayRect>.unmodifiable(nativePdfFields);

  /// The single upright RGBA page rendering.
  final Uint8List rgba;

  /// Raster width in pixels.
  final int widthPx;

  /// Raster height in pixels.
  final int heightPx;

  /// Page-point rectangles of native PDF form fields.
  final List<DisplayRect> nativePdfFields;

  /// PASS A configuration.
  final ColorFieldInventoryConfig inventoryConfig;

  /// PASS B configuration.
  final ColorTextMaskConfig maskConfig;

  /// PASS C configuration, including the non-default switch.
  final ColorFieldTypingConfig typingConfig;
}

/// Content-free colour-path diagnostics for one page.
///
/// It reports the plan, whether the colour suggestions became the page's
/// suggestion list, whether the composition faulted, and the merge counters -
/// never a label, a pixel, or document content. It is the value that crosses
/// the worker boundary; the full [ColorPathPageResult] (inventory, mask,
/// typing rows) stays inside the stage.
final class ColorPathStageReport {
  /// Creates a report.
  const ColorPathStageReport({
    required this.plan,
    required this.applied,
    this.fault = ColorPathFault.none,
    this.colorSuggestionCount = 0,
    this.replacedExistingCount = 0,
    this.suppressedNativeCount = 0,
    this.duplicateColorCount = 0,
  });

  /// Builds the report of a completed composition.
  factory ColorPathStageReport.fromResult(ColorPathPageResult result) {
    return ColorPathStageReport(
      plan: result.plan.toJson(),
      applied: result.usesColorMask,
      colorSuggestionCount: result.colorSuggestionCount,
      replacedExistingCount: result.replacedExistingCount,
      suppressedNativeCount: result.suppressedNativeCount,
      duplicateColorCount: result.duplicateColorCount,
    );
  }

  /// The report of a composition that threw before producing a result.
  factory ColorPathStageReport.faulted(ColorPathFault fault) {
    return ColorPathStageReport(
      plan: const <String, Object?>{},
      applied: false,
      fault: fault,
    );
  }

  /// The content-free [ColorTypingPlan.toJson] decision.
  final Map<String, Object?> plan;

  /// Whether the applicable colour path produced this page's suggestion list.
  ///
  /// True when the composition ran on an applicable page (`colorMask`); the
  /// merge itself may still be a no-op when no candidate was typed. False when
  /// the switch is off, the page is unsuitable, or the composition faulted.
  final bool applied;

  /// The fault that kept the heuristic suggestions, or [ColorPathFault.none].
  final ColorPathFault fault;

  /// Number of colour suggestions produced before the merge.
  final int colorSuggestionCount;

  /// Existing heuristic suggestions replaced by a colour suggestion.
  final int replacedExistingCount;

  /// Suggestions suppressed by a native PDF field.
  final int suppressedNativeCount;

  /// Defensive colour/colour exact duplicates dropped.
  final int duplicateColorCount;

  /// The same report with [fault] recorded.
  ColorPathStageReport withFault(ColorPathFault fault) {
    return ColorPathStageReport(
      plan: plan,
      applied: applied && fault == ColorPathFault.none,
      fault: fault,
      colorSuggestionCount: colorSuggestionCount,
      replacedExistingCount: replacedExistingCount,
      suppressedNativeCount: suppressedNativeCount,
      duplicateColorCount: duplicateColorCount,
    );
  }

  /// A report-ready summary without label text or pixels.
  Map<String, Object?> toJson() => <String, Object?>{
    'plan': plan,
    'applied': applied,
    'fault': fault.name,
    'counts': <String, Object?>{
      'color': colorSuggestionCount,
      'replacedExisting': replacedExistingCount,
      'suppressedNative': suppressedNativeCount,
      'duplicateColor': duplicateColorCount,
    },
  };
}

/// The inputs of one page's colour composition inside the stage.
///
/// [existingSuggestions] are the bytes-level stage's own heuristic suggestions,
/// so the composition runs after the detector in the same worker isolate and
/// under the same deadline and cancellation.
final class ColorPathCompositionInput {
  /// Creates the composition input.
  ColorPathCompositionInput({
    required this.request,
    required this.pageIndex,
    required this.pageWidthPt,
    required this.pageHeightPt,
    required this.observations,
    required this.ocrUsed,
    required this.existingSuggestions,
  });

  /// The page payload carried by the stage task.
  final ColorPathStageRequest request;

  /// Zero-based page index.
  final int pageIndex;

  /// Page display width in points.
  final double pageWidthPt;

  /// Page display height in points.
  final double pageHeightPt;

  /// The existing OCR observations for this page.
  final List<LabelObservation> observations;

  /// Whether the existing stage actually ran OCR.
  final bool ocrUsed;

  /// The existing heuristic suggestion maps of this page.
  final List<Map<String, Object?>> existingSuggestions;
}

/// The composed suggestion list plus its content-free diagnostics.
final class ColorPathCompositionOutput {
  /// Creates the output.
  ColorPathCompositionOutput({required this.suggestions, required this.report});

  /// The page's final suggestion list (composed or the fallback list).
  final List<Map<String, Object?>> suggestions;

  /// The content-free composition diagnostics.
  final ColorPathStageReport report;
}

/// Runs one page's colour composition inside the stage.
///
/// The production value is [runColorPathComposition]; the stage takes the
/// function as a seam so a fault-injection test can substitute a composition
/// that returns a schema-invalid list and prove the page falls back to the
/// heuristic suggestions instead of failing.
typedef ColorPathCompositionRunner = ColorPathCompositionOutput Function(
  ColorPathCompositionInput input,
);

/// Composes one page's colour path for the bytes-level stage.
ColorPathCompositionOutput runColorPathComposition(
  ColorPathCompositionInput input,
) {
  final ColorPathStageRequest request = input.request;
  final ColorPathPageResult result = ColorPathComposition.compose(
    rgba: request.rgba,
    widthPx: request.widthPx,
    heightPx: request.heightPx,
    pageWidthPt: input.pageWidthPt,
    pageHeightPt: input.pageHeightPt,
    pageIndex: input.pageIndex,
    observations: input.observations,
    ocrUsed: input.ocrUsed,
    existingSuggestions: input.existingSuggestions,
    nativePdfFields: request.nativePdfFields,
    inventoryConfig: request.inventoryConfig,
    maskConfig: request.maskConfig,
    typingConfig: request.typingConfig,
  );
  return ColorPathCompositionOutput(
    suggestions: result.suggestions,
    report: ColorPathStageReport.fromResult(result),
  );
}

/// Composes PASS A/B/C with the existing OCR observations and suggestion maps.
abstract final class ColorPathComposition {
  /// Composes one page.
  ///
  /// Throws a content-free [ArgumentError] when [rgba] does not match the
  /// dimensions, when the page metrics are invalid, when an observation or a
  /// native field rectangle lies outside the page, or when an existing
  /// suggestion map has no usable rectangle. [observations] come from the
  /// existing OCR stage; this method never calls OCR.
  ///
  /// [ocrUsed] is the existing stage's OCR availability signal. When it is
  /// false no OCR-derived cue is attached to a colour suggestion.
  static ColorPathPageResult compose({
    required Uint8List rgba,
    required int widthPx,
    required int heightPx,
    required double pageWidthPt,
    required double pageHeightPt,
    required int pageIndex,
    required List<LabelObservation> observations,
    required bool ocrUsed,
    required List<Map<String, Object?>> existingSuggestions,
    Iterable<DisplayRect> nativePdfFields = const <DisplayRect>[],
    ColorFieldInventoryConfig inventoryConfig =
        ColorFieldInventoryConfig.production,
    ColorTextMaskConfig maskConfig = ColorTextMaskConfig.production,
    ColorFieldTypingConfig typingConfig = ColorFieldTypingConfig.production,
  }) {
    final List<DisplayRect> native = List<DisplayRect>.of(nativePdfFields);
    _validatePage(pageWidthPt, pageHeightPt, pageIndex);
    final List<Map<String, Object?>> existing = List<Map<String, Object?>>.of(
      existingSuggestions,
    );

    if (!typingConfig.colorPathEnabled) {
      // The production switch is off: no PASS A/B/C work, no input
      // validation beyond the page contract, and the existing maps unchanged.
      return _existingResult(plan: _disabledPlan(native), existing: existing);
    }

    for (final DisplayRect field in native) {
      _validateInsidePage(field, pageWidthPt, pageHeightPt);
    }

    final ColorFieldInventory inventory = ColorFieldInventoryBuilder.build(
      rgba: rgba,
      widthPx: widthPx,
      heightPx: heightPx,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      pageIndex: pageIndex,
      config: inventoryConfig,
    );
    final ColorTypingPlan plan = ColorFieldTyping.plan(
      inventory: inventory,
      config: typingConfig,
      nativePdfFieldsPresent: native.isNotEmpty,
    );
    if (plan.fallsBackToExisting) {
      return _existingResult(
        plan: plan,
        existing: existing,
        inventory: inventory,
      );
    }

    // PASS B: build the complementary mask from the same RGBA and inventory.
    final ColorTextMaskResult mask = ColorTextMaskBuilder.build(
      rgba: rgba,
      widthPx: widthPx,
      heightPx: heightPx,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      pageIndex: pageIndex,
      inventory: inventory,
      config: maskConfig,
    );

    // PASS C: the text is injected from the existing OCR stage, not read from
    // the mask here. The mask is the PASS B artefact and its statistics are
    // reported; OCR itself already ran once on this page.
    final List<ColorTextObservation> colorObservations = <ColorTextObservation>[
      for (final LabelObservation label in observations)
        ColorTextObservation(
          pageIndex: pageIndex,
          rect: label.rect,
          text: label.text,
          confidence: label.ocrConfidence,
          maskSource: 'existing-ocr',
        ),
    ];
    final ColorFieldTypingResult typing = ColorFieldTyping.assign(
      inventory: inventory,
      observations: colorObservations,
      nativePdfFieldsPresent: native.isNotEmpty,
      config: typingConfig,
    );
    final List<Map<String, Object?>> colorSuggestions = _colorSuggestionMaps(
      typing,
      ocrUsed: ocrUsed,
    );
    final _MergeOutcome merged = _merge(
      existing: existing,
      color: colorSuggestions,
      native: native,
      pageIndex: pageIndex,
    );

    return ColorPathPageResult._(
      plan: typing.plan,
      suggestions: merged.suggestions,
      colorSuggestions: colorSuggestions,
      existingSuggestionCount: existing.length,
      colorSuggestionCount: colorSuggestions.length,
      replacedExistingCount: merged.replacedExisting,
      suppressedNativeCount: merged.suppressedNative,
      duplicateColorCount: merged.duplicateColor,
      colorSuggestionIds: merged.colorIds,
      existingSuggestionIds: merged.existingIds,
      inventory: inventory,
      mask: mask,
      typing: typing,
    );
  }

  static ColorTypingPlan _disabledPlan(List<DisplayRect> native) {
    return ColorTypingPlan(
      path: ColorTypingPath.existing,
      reason: ColorTypingFallbackReason.disabled,
      nativePdfFieldsPrimary: native.isNotEmpty,
      colorSuggestionsAdditive: true,
    );
  }

  static ColorPathPageResult _existingResult({
    required ColorTypingPlan plan,
    required List<Map<String, Object?>> existing,
    ColorFieldInventory? inventory,
  }) {
    final List<String> ids = <String>[
      for (final Map<String, Object?> suggestion in existing)
        if (suggestion['id'] is String) suggestion['id']! as String,
    ];
    return ColorPathPageResult._(
      plan: plan,
      suggestions: existing,
      colorSuggestions: const <Map<String, Object?>>[],
      existingSuggestionCount: existing.length,
      colorSuggestionCount: 0,
      replacedExistingCount: 0,
      suppressedNativeCount: 0,
      duplicateColorCount: 0,
      colorSuggestionIds: const <String>[],
      existingSuggestionIds: ids,
      inventory: inventory,
      mask: null,
      typing: null,
    );
  }

  static void _validatePage(
    double pageWidthPt,
    double pageHeightPt,
    int pageIndex,
  ) {
    if (pageIndex < 0) {
      throw ArgumentError('page index must be non-negative');
    }
    if (!pageWidthPt.isFinite ||
        !pageHeightPt.isFinite ||
        pageWidthPt <= 0 ||
        pageHeightPt <= 0) {
      throw ArgumentError('page size must be finite and strictly positive');
    }
  }

  static void _validateInsidePage(
    DisplayRect rect,
    double pageWidthPt,
    double pageHeightPt,
  ) {
    const double epsilon = 1e-6;
    if (rect.x < -epsilon ||
        rect.y < -epsilon ||
        rect.x + rect.width > pageWidthPt + epsilon ||
        rect.y + rect.height > pageHeightPt + epsilon) {
      throw ArgumentError('rectangle must be inside the page');
    }
  }

  /// Builds the contract §2 suggestion maps from PASS C assignments.
  static List<Map<String, Object?>> _colorSuggestionMaps(
    ColorFieldTypingResult typing, {
    required bool ocrUsed,
  }) {
    final List<Map<String, Object?>> suggestions = <Map<String, Object?>>[];
    final int pageIndex = typing.pageIndex;
    for (final ColorFieldAssignment field in typing.fields) {
      final String? proposedType = field.proposedType;
      if (proposedType == null) {
        // No label and no own date mask: the colour path must not guess a
        // field type, so it emits no suggestion for this candidate.
        continue;
      }
      final Set<String> cues = <String>{
        // PASS A's own geometric evidence. The contract requires at least one
        // geometric cue per suggestion (§2.1).
        field.kind == ColorFieldKind.checkbox ? 'small_square' : 'whitespace',
        ...field.addedCues,
      };
      if (!ocrUsed) {
        cues.removeWhere(SuggestionSchema.cueRequiresOcr);
      }
      final List<String> sortedCues = cues.toList()..sort();
      final List<CueFamilyAssignment> families =
          CueFamilyAssignment.distinctFamilies(sortedCues);
      final ConfidenceAssessment confidence = ConfidenceModel.evaluate(
        ConfidenceInputs(
          supportingCueFamilies: families.length,
          credibleKeywordMatchesInferredType: _keywordMatchesInferredType(
            sortedCues,
            proposedType,
          ),
          geometryWithinTypicalBounds: false,
          skewDegrees: 0,
          contrast: Contrast.normal,
          ocrUsed: ocrUsed,
          twoIndependentOcrLinesAgree: false,
        ),
      );
      suggestions.add(<String, Object?>{
        // Provisional id; the merge renumbers the final deterministic order.
        'id': 's_p${pageIndex}_${(900000 + suggestions.length)}',
        'pageIndex': pageIndex,
        'rect': _roundedSuggestionRect(
          field.rect,
          typing.pageWidthPt,
          typing.pageHeightPt,
        ),
        'proposedType': proposedType,
        'confidence': confidence.confidence,
        'uncertainty': confidence.uncertainty,
        'labelText': _capLabel(field.labelText),
        'evidence': <String, Object?>{
          'cues': sortedCues,
          'cueAgreement': families.length,
          'skewDegrees': 0.0,
          'contrast': 'normal',
          'ocrUsed': ocrUsed,
        },
        'conflictsWith': const <String>[],
        'resolution': 'unresolved',
      });
    }
    return suggestions;
  }

  static bool _keywordMatchesInferredType(
    List<String> cues,
    String proposedType,
  ) {
    for (final String cue in cues) {
      if (!cue.startsWith('keyword_')) {
        continue;
      }
      final String key = cue.substring('keyword_'.length);
      if (TypeInference.forcedTypeForKey(key) == proposedType) {
        return true;
      }
    }
    return false;
  }

  static String? _capLabel(String? text) {
    if (text == null || text.runes.length <= 200) {
      return text;
    }
    return String.fromCharCodes(text.runes.take(200));
  }

  /// Merges colour suggestions with the existing heuristic suggestions.
  static _MergeOutcome _merge({
    required List<Map<String, Object?>> existing,
    required List<Map<String, Object?>> color,
    required List<DisplayRect> native,
    required int pageIndex,
  }) {
    final List<_Pending> existingPending = <_Pending>[];
    for (int index = 0; index < existing.length; index++) {
      existingPending.add(
        _Pending(
          rect: _rectOf(existing[index]),
          map: existing[index],
          color: false,
          order: index,
        ),
      );
    }
    final List<_Pending> colorPending = <_Pending>[];
    for (int index = 0; index < color.length; index++) {
      colorPending.add(
        _Pending(
          rect: _rectOf(color[index]),
          map: color[index],
          color: true,
          order: index,
        ),
      );
    }

    int suppressedNative = 0;
    int duplicateColor = 0;
    final List<_Pending> keptColor = <_Pending>[];
    for (final _Pending candidate in colorPending) {
      if (native.any((DisplayRect field) => sameField(candidate.rect, field))) {
        suppressedNative++;
        continue;
      }
      // PASS A already collapses same-place candidates; this guard keeps the
      // composition honest if a caller injects an inventory from elsewhere.
      // §6 permits suppressing only an exact duplicate of the same pass and
      // type (IoU > 0.98), never a mere overlap.
      if (keptColor.any(
        (_Pending kept) => exactDuplicate(kept.map, candidate.map),
      )) {
        duplicateColor++;
        continue;
      }
      keptColor.add(candidate);
    }

    int replacedExisting = 0;
    final List<_Pending> keptExisting = <_Pending>[];
    for (final _Pending candidate in existingPending) {
      if (native.any((DisplayRect field) => sameField(candidate.rect, field))) {
        suppressedNative++;
        continue;
      }
      final bool replaced = keptColor.any(
        (_Pending colour) => sameField(colour.rect, candidate.rect),
      );
      if (replaced) {
        replacedExisting++;
      } else {
        keptExisting.add(candidate);
      }
    }

    if (keptColor.isEmpty &&
        replacedExisting == 0 &&
        suppressedNative == 0 &&
        duplicateColor == 0) {
      // Nothing changed: return the caller's maps untouched.
      final List<String> ids = <String>[
        for (final Map<String, Object?> suggestion in existing)
          if (suggestion['id'] is String) suggestion['id']! as String,
      ];
      return _MergeOutcome(
        suggestions: List<Map<String, Object?>>.unmodifiable(existing),
        colorIds: const <String>[],
        existingIds: ids,
        replacedExisting: 0,
        suppressedNative: 0,
        duplicateColor: 0,
      );
    }

    final List<_Pending> survivors = <_Pending>[...keptExisting, ...keptColor];
    if (survivors.isEmpty) {
      return _MergeOutcome(
        suggestions: const <Map<String, Object?>>[],
        colorIds: const <String>[],
        existingIds: const <String>[],
        replacedExisting: replacedExisting,
        suppressedNative: suppressedNative,
        duplicateColor: duplicateColor,
      );
    }

    // Sort by the contract §5.2 order before assigning contiguous ordinals.
    // Existing ids are kept for the sort; colour candidates get a provisional
    // ordinal far above the existing range, so ties stay deterministic.
    final List<Map<String, Object?>> provisional = <Map<String, Object?>>[
      for (final _Pending pending in survivors)
        <String, Object?>{
          ...pending.map,
          'id': pending.color
              ? 's_p${pageIndex}_${(900000 + pending.order)}'
              : pending.map['id'],
          '_color': pending.color,
        },
    ];
    provisional.sort(SuggestionSchema.compareSuggestions);

    final List<Map<String, Object?>> merged = <Map<String, Object?>>[];
    final List<String> colorIds = <String>[];
    final List<String> existingIds = <String>[];
    for (int index = 0; index < provisional.length; index++) {
      final bool isColor = provisional[index]['_color'] == true;
      final Map<String, Object?> suggestion = Map<String, Object?>.of(
        provisional[index],
      )..remove('_color');
      final String id =
          's_p${pageIndex}_'
          '${(index + 1).toString().padLeft(4, '0')}';
      suggestion['id'] = id;
      suggestion['conflictsWith'] = <String>[];
      merged.add(suggestion);
      if (isColor) {
        colorIds.add(id);
      } else {
        existingIds.add(id);
      }
    }

    // Recompute conflict links symmetrically on the final ids. The same-field
    // rule already removed cross-origin pairs; surviving conflicts are the
    // existing graph after native/replacement removal.
    for (int first = 0; first < merged.length; first++) {
      final DisplayRect a = _rectOf(merged[first]);
      final List<String> conflicts = <String>[];
      for (int second = 0; second < merged.length; second++) {
        if (first == second) {
          continue;
        }
        final DisplayRect b = _rectOf(merged[second]);
        if (_conflicts(a, b)) {
          conflicts.add(merged[second]['id']! as String);
        }
      }
      conflicts.sort();
      merged[first]['conflictsWith'] = conflicts;
    }

    return _MergeOutcome(
      suggestions: List<Map<String, Object?>>.unmodifiable(merged),
      colorIds: colorIds,
      existingIds: existingIds,
      replacedExisting: replacedExisting,
      suppressedNative: suppressedNative,
      duplicateColor: duplicateColor,
    );
  }

  static DisplayRect _rectOf(Map<String, Object?> suggestion) {
    final Object? raw = suggestion['rect'];
    if (raw is Map<String, Object?>) {
      final Object? x = raw['x'];
      final Object? y = raw['y'];
      final Object? width = raw['width'];
      final Object? height = raw['height'];
      if (x is num && y is num && width is num && height is num) {
        final double w = width.toDouble();
        final double h = height.toDouble();
        if (w > 0 && h > 0) {
          try {
            return DisplayRect(
              x: x.toDouble(),
              y: y.toDouble(),
              width: w,
              height: h,
            );
          } catch (_) {
            // Fall through to the content-free error below.
          }
        }
      }
    }
    throw ArgumentError('suggestion rectangle is missing or invalid');
  }

  /// The §6 overlap relation: same physical field.
  ///
  /// True when the intersection-over-union is at least 0.5, or when one
  /// rectangle contains the other's centre and the two centres are within
  /// 4 pt. The merge uses it for native-field suppression and for the
  /// cross-pass colour/heuristic replacement; conflicts inside one pass keep
  /// the §6 rule that neither candidate is removed.
  static bool sameField(DisplayRect a, DisplayRect b) {
    if (_iou(a, b) >= 0.5) {
      return true;
    }
    return _centreContainment(a, b);
  }

  /// §6 exact duplicate: IoU > 0.98 and the same proposed type.
  ///
  /// This is the only relation that may collapse two suggestions of one
  /// detector pass. The merge applies it to the defensive colour/colour guard;
  /// a merely overlapping colour pair stays conflicted.
  static bool exactDuplicate(Map<String, Object?> a, Map<String, Object?> b) {
    if (a['proposedType'] != b['proposedType']) {
      return false;
    }
    return _iou(_rectOf(a), _rectOf(b)) > 0.98;
  }

  static bool _conflicts(DisplayRect a, DisplayRect b) {
    return _iou(a, b) >= 0.5 || _centreContainment(a, b);
  }

  static bool _centreContainment(DisplayRect a, DisplayRect b) {
    final double ax = a.x + a.width / 2;
    final double ay = a.y + a.height / 2;
    final double bx = b.x + b.width / 2;
    final double by = b.y + b.height / 2;
    final double dx = ax - bx;
    final double dy = ay - by;
    if (math.sqrt(dx * dx + dy * dy) > 4) {
      return false;
    }
    return _contains(b, ax, ay) || _contains(a, bx, by);
  }

  static bool _contains(DisplayRect rect, double x, double y) {
    return x >= rect.x &&
        y >= rect.y &&
        x <= rect.x + rect.width &&
        y <= rect.y + rect.height;
  }

  static double _roundToEighth(double value) => (value * 8).round() / 8;

  /// Rounds [rect] to the contract's 1/8 pt grid with both edges inside the
  /// page.
  ///
  /// §2 rejects a suggestion whose `x + width` (or `y + height`) exceeds the
  /// page display size, and every coordinate must be a 1/8 pt multiple.
  /// Rounding each field independently can push the right/bottom edge past the
  /// paper when the page size is not itself a multiple of 1/8 pt (595.32 pt
  /// rounds to 595.375 pt). Edges are therefore rounded and snapped inward to
  /// `floor(extent * 8) / 8`, the same rule `geometry_detector.dart` uses, so
  /// a candidate that reaches the paper edge stays schema-valid.
  static Map<String, double> _roundedSuggestionRect(
    DisplayRect rect,
    double pageWidthPt,
    double pageHeightPt,
  ) {
    const double eighth = 1 / 8;
    final double pageRight = _eighthFloor(pageWidthPt);
    final double pageBottom = _eighthFloor(pageHeightPt);
    double left = _clampEdge(_roundToEighth(rect.x), pageRight);
    double top = _clampEdge(_roundToEighth(rect.y), pageBottom);
    double right = _clampEdge(_roundToEighth(rect.x + rect.width), pageRight);
    double bottom = _clampEdge(
      _roundToEighth(rect.y + rect.height),
      pageBottom,
    );
    // A candidate narrower than one grid cell can round both edges onto the
    // same line; keep a strictly positive cell inside the page because §2 and
    // `DisplayRect` require a positive width and height.
    if (right <= left) {
      left = math.max(0, pageRight - eighth);
      right = left + eighth;
    }
    if (bottom <= top) {
      top = math.max(0, pageBottom - eighth);
      bottom = top + eighth;
    }
    return <String, double>{
      'x': left,
      'y': top,
      'width': right - left,
      'height': bottom - top,
    };
  }

  static double _eighthFloor(double value) => (value * 8).floor() / 8;

  static double _clampEdge(double value, double pageExtent) {
    if (value < 0) {
      return 0;
    }
    return value > pageExtent ? pageExtent : value;
  }

  static double _iou(DisplayRect a, DisplayRect b) {
    final double left = math.max(a.x, b.x);
    final double top = math.max(a.y, b.y);
    final double right = math.min(a.x + a.width, b.x + b.width);
    final double bottom = math.min(a.y + a.height, b.y + b.height);
    final double intersectionWidth = right - left;
    final double intersectionHeight = bottom - top;
    if (intersectionWidth <= 0 || intersectionHeight <= 0) {
      return 0;
    }
    final double intersection = intersectionWidth * intersectionHeight;
    final double union = a.width * a.height + b.width * b.height - intersection;
    return union <= 0 ? 0 : intersection / union;
  }
}

/// One suggestion during the merge: rectangle, wire map, origin, and order.
final class _Pending {
  _Pending({
    required this.rect,
    required this.map,
    required this.color,
    required this.order,
  });

  final DisplayRect rect;
  final Map<String, Object?> map;
  final bool color;
  final int order;
}

/// The deterministic merge result.
final class _MergeOutcome {
  _MergeOutcome({
    required this.suggestions,
    required this.colorIds,
    required this.existingIds,
    required this.replacedExisting,
    required this.suppressedNative,
    required this.duplicateColor,
  });

  final List<Map<String, Object?>> suggestions;
  final List<String> colorIds;
  final List<String> existingIds;
  final int replacedExisting;
  final int suppressedNative;
  final int duplicateColor;
}

// ignore_for_file: implementation_imports

/// Bytes-level geometry-first stage for one analysis page (Issue #402).
///
/// The production path has two deterministic bytes-level phases, both pure
/// functions of their task and both safe to run in a worker isolate:
///
///  1. [RasterPageStageTask.detect] — one RGBA page render in; one frozen
///     [FormFieldMask], one [FormFieldDetection] inventory and one OCR text
///     mask out. The same [FormFieldMaskBuilder] and the same
///     [FormFieldDetector] serve coloured and monochrome pages.
///  2. [RasterPageStageTask.assemble] — the frozen inventory plus the OCR
///     observations in; the §2 suggestion maps out. Typing is
///     [FieldTyping]; assembly is [FieldAssembly] over the shared
///     [ConfidenceModel], [ConflictDetector], [SuggestionSchema] and
///     [admitsValueOfType] primitives.
///
/// There is no second render, no second field detector, no colour-path switch,
/// no cross-pass merge and no legacy fallback list. OCR never creates, moves or
/// renumbers a field id: the ids come from the frozen detector inventory and
/// the suggestion ids are assigned by the §5.2 reading order.
///
/// Failure mapping: a detector/typing `PageAnalysisFailure` keeps its category;
/// any other exception describes an internal pipeline invariant and is
/// `internal` (REC-002). A failed outcome carries no partial suggestion list.
/// The stage returns failures as values so they cross an isolate boundary
/// without a `RemoteError`.
///
/// Determinism (`recognition-output.md` §5): no clock, randomness, locale,
/// I/O or global state; nothing is logged.
library;

import 'dart:typed_data';

import 'package:feldexa_recognition/src/field_assembly.dart';
import 'package:feldexa_recognition/src/field_typing.dart';
import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';
import 'package:feldexa_recognition/src/page_analysis.dart';
import 'package:feldexa_recognition/src/recall_reconstruction.dart';
import 'package:feldexa_recognition/src/text_mask.dart';

/// Hard per-page bound on one page's off-isolate stage run.
///
/// This is a fail-closed diagnostic bound, not a performance statement. The
/// production page runs the detect phase and the assemble phase as two bounded
/// worker calls, so the bound applies to each phase.
const Duration defaultPageAnalysisDeadline = Duration(seconds: 10);

/// Compile-time override for the multiline label repair pass.
///
/// [FieldTypingConfig.production] already enables the repair, so this const no
/// longer changes the default behaviour. The T403 driver still sets
/// `--dart-define=FELDEXA_LABEL_REPAIR=true` for an explicit parity build,
/// which selects the same repair-enabled config and keeps the parity procedure
/// working if the production default is ever turned off again.
const bool activeLabelRepair = bool.fromEnvironment('FELDEXA_LABEL_REPAIR');

/// Which deterministic phase a [RasterPageStageTask] carries.
enum RasterPageStagePhase { detect, reconstruct, assemble }

/// One bytes-level stage task.
///
/// A detect task takes ownership of [rgba]; an assemble task carries the frozen
/// [candidates] and the OCR [labels]. Exactly the phase's fields are meaningful.
final class RasterPageStageTask {
  /// Creates a detect task from one upright RGBA render.
  factory RasterPageStageTask.detect({
    required int pageIndex,
    required Uint8List rgba,
    required int width,
    required int height,
    required double pageWidthPt,
    required double pageHeightPt,
    Iterable<DisplayRect> nativePdfFields = const <DisplayRect>[],
  }) {
    _validatePage(pageIndex, pageWidthPt, pageHeightPt);
    if (width <= 0 || height <= 0) {
      throw ArgumentError('raster dimensions must be positive.');
    }
    if (rgba.length != width * height * 4) {
      throw ArgumentError('rgba.length must be exactly width * height * 4.');
    }
    return RasterPageStageTask._(
      phase: RasterPageStagePhase.detect,
      pageIndex: pageIndex,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      rgba: rgba,
      width: width,
      height: height,
      candidates: const <FormFieldCandidate>[],
      labels: const <LabelObservation>[],
      ocrUsed: false,
      pageContrastLow: false,
      nativePdfFields: List<DisplayRect>.unmodifiable(nativePdfFields),
    );
  }

  /// Creates an assemble task from the frozen inventory and OCR lines.
  factory RasterPageStageTask.assemble({
    required int pageIndex,
    required double pageWidthPt,
    required double pageHeightPt,
    required List<FormFieldCandidate> candidates,
    required List<LabelObservation> labels,
    required bool ocrUsed,
    required bool pageContrastLow,
  }) {
    _validatePage(pageIndex, pageWidthPt, pageHeightPt);
    return RasterPageStageTask._(
      phase: RasterPageStagePhase.assemble,
      pageIndex: pageIndex,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      rgba: Uint8List(0),
      width: 0,
      height: 0,
      candidates: List<FormFieldCandidate>.unmodifiable(candidates),
      labels: List<LabelObservation>.unmodifiable(labels),
      ocrUsed: ocrUsed,
      pageContrastLow: pageContrastLow,
      nativePdfFields: const <DisplayRect>[],
    );
  }

  /// Creates a reconstruct task from the frozen inventory, the OCR lines and
  /// the same RGBA render the detect phase used.
  ///
  /// The stage rebuilds the deterministic production [FormFieldMask] from the
  /// bytes (no second render and no second detector) and appends evidence-only
  /// writing-band candidates. It never runs OCR.
  factory RasterPageStageTask.reconstruct({
    required int pageIndex,
    required double pageWidthPt,
    required double pageHeightPt,
    required Uint8List rgba,
    required int width,
    required int height,
    required List<FormFieldCandidate> candidates,
    required List<LabelObservation> labels,
    required bool ocrUsed,
    required bool pageContrastLow,
  }) {
    _validatePage(pageIndex, pageWidthPt, pageHeightPt);
    if (width <= 0 || height <= 0) {
      throw ArgumentError('raster dimensions must be positive.');
    }
    if (rgba.length != width * height * 4) {
      throw ArgumentError('rgba.length must be exactly width * height * 4.');
    }
    return RasterPageStageTask._(
      phase: RasterPageStagePhase.reconstruct,
      pageIndex: pageIndex,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      rgba: rgba,
      width: width,
      height: height,
      candidates: List<FormFieldCandidate>.unmodifiable(candidates),
      labels: List<LabelObservation>.unmodifiable(labels),
      ocrUsed: ocrUsed,
      pageContrastLow: pageContrastLow,
      nativePdfFields: const <DisplayRect>[],
    );
  }

  const RasterPageStageTask._({
    required this.phase,
    required this.pageIndex,
    required this.pageWidthPt,
    required this.pageHeightPt,
    required this.rgba,
    required this.width,
    required this.height,
    required this.candidates,
    required this.labels,
    required this.ocrUsed,
    required this.pageContrastLow,
    required this.nativePdfFields,
  });

  /// The deterministic phase to run.
  final RasterPageStagePhase phase;

  /// Zero-based page index.
  final int pageIndex;

  /// Page display width in points after rotation.
  final double pageWidthPt;

  /// Page display height in points after rotation.
  final double pageHeightPt;

  /// Tight row-major RGBA bytes (`4 * width * height`); detect phase only.
  final Uint8List rgba;

  /// Raster width in pixels; detect phase only.
  final int width;

  /// Raster height in pixels; detect phase only.
  final int height;

  /// Frozen detector inventory; assemble phase only.
  final List<FormFieldCandidate> candidates;

  /// OCR observations; assemble phase only.
  final List<LabelObservation> labels;

  /// Whether OCR actually ran for this page.
  final bool ocrUsed;

  /// Whether the mask-level contrast is low (the §3.3 penalty input).
  final bool pageContrastLow;

  /// Native PDF form rectangles used as direct structure; detect phase only.
  final List<DisplayRect> nativePdfFields;

  static void _validatePage(
    int pageIndex,
    double pageWidthPt,
    double pageHeightPt,
  ) {
    if (pageIndex < 0) {
      throw ArgumentError('pageIndex must be non-negative.');
    }
    if (!pageWidthPt.isFinite ||
        pageWidthPt <= 0 ||
        !pageHeightPt.isFinite ||
        pageHeightPt <= 0) {
      throw ArgumentError('page size must be finite and positive.');
    }
  }
}

/// The outcome of one stage run.
///
/// A detect outcome carries [detection] and [textMask]; an assemble outcome
/// carries [suggestions]. A failed outcome carries no suggestions at all.
final class RasterPageStageOutcome {
  const RasterPageStageOutcome._({
    required this.suggestions,
    required this.failureCategory,
    required this.discardedSuggestions,
    required this.timedOut,
    required this.cancelled,
    this.detection,
    this.textMask,
    this.reconstruction,
  });

  /// A detect outcome with the frozen inventory and the OCR text mask.
  factory RasterPageStageOutcome.detected({
    required FormFieldDetection detection,
    required TextMaskResult textMask,
  }) {
    return RasterPageStageOutcome._(
      suggestions: const <Map<String, Object?>>[],
      failureCategory: null,
      discardedSuggestions: 0,
      timedOut: false,
      cancelled: false,
      detection: detection,
      textMask: textMask,
    );
  }

  /// A complete assemble outcome with the §5.2-ordered suggestion maps.
  factory RasterPageStageOutcome.complete(
    List<Map<String, Object?>> suggestions,
  ) {
    return RasterPageStageOutcome._(
      suggestions: List<Map<String, Object?>>.unmodifiable(suggestions),
      failureCategory: null,
      discardedSuggestions: 0,
      timedOut: false,
      cancelled: false,
    );
  }

  /// A reconstruct outcome with the amended inventory and diagnostics.
  factory RasterPageStageOutcome.reconstructed(
    RecallReconstructionResult reconstruction,
  ) {
    return RasterPageStageOutcome._(
      suggestions: const <Map<String, Object?>>[],
      failureCategory: null,
      discardedSuggestions: 0,
      timedOut: false,
      cancelled: false,
      reconstruction: reconstruction,
    );
  }

  /// A failed outcome with no suggestions and a content-free §4 category.
  factory RasterPageStageOutcome.failed({
    required String category,
    int discardedSuggestions = 0,
  }) {
    if (!PageAnalysisFailure.messageKeys.containsKey(category)) {
      throw ArgumentError('Unknown page analysis failure category.');
    }
    return RasterPageStageOutcome._(
      suggestions: const <Map<String, Object?>>[],
      failureCategory: category,
      discardedSuggestions: discardedSuggestions,
      timedOut: false,
      cancelled: false,
    );
  }

  /// The `internal` failure of a page whose stage run outlived its deadline.
  factory RasterPageStageOutcome.timedOut() {
    return const RasterPageStageOutcome._(
      suggestions: <Map<String, Object?>>[],
      failureCategory: PageAnalysisFailure.internal,
      discardedSuggestions: 0,
      timedOut: true,
      cancelled: false,
    );
  }

  /// A cancelled outcome: no envelope, no failure, no partial suggestion.
  factory RasterPageStageOutcome.cancelled() {
    return const RasterPageStageOutcome._(
      suggestions: <Map<String, Object?>>[],
      failureCategory: null,
      discardedSuggestions: 0,
      timedOut: false,
      cancelled: true,
    );
  }

  /// Section 2 suggestion maps; empty unless this is an assemble outcome.
  final List<Map<String, Object?>> suggestions;

  /// One of the `PageAnalysisFailure` categories, or null when complete.
  final String? failureCategory;

  /// Number of partial suggestions discarded by the failure.
  final int discardedSuggestions;

  /// Whether the per-page deadline, not the stage itself, ended this run.
  final bool timedOut;

  /// Whether a caller cancellation, not the stage itself, ended this run.
  final bool cancelled;

  /// The frozen field detection; detect outcome only.
  final FormFieldDetection? detection;

  /// The OCR text mask; detect outcome only.
  final TextMaskResult? textMask;

  /// The amended inventory; reconstruct outcome only.
  final RecallReconstructionResult? reconstruction;

  /// Whether the stage produced no terminal result.
  bool get isFailed => failureCategory != null;

  /// Whether a caller cancellation ended this run before any outcome.
  bool get isCancelled => cancelled;

  /// The §4 failure object for a failed outcome, or null when complete.
  PageAnalysisFailure? get failure {
    final String? category = failureCategory;
    if (category == null) {
      return null;
    }
    return PageAnalysisFailure.forCategory(
      category,
      suggestionCount: discardedSuggestions,
    );
  }

  @override
  String toString() =>
      'RasterPageStageOutcome(failureCategory: $failureCategory, '
      'suggestions: ${suggestions.length}, '
      'discardedSuggestions: $discardedSuggestions, timedOut: $timedOut, '
      'cancelled: $cancelled)';
}

/// The work one page phase runs on the analysing isolate.
typedef RasterPageStageWork = RasterPageStageOutcome Function(
  RasterPageStageTask task,
);

/// Runs one deterministic stage phase.
///
/// This is the public, isolate-safe bytes-level entry point: it is a pure
/// function of [task], takes and returns only sendable values, and never throws
/// for a page-level failure — failures are reported through
/// [RasterPageStageOutcome].
RasterPageStageOutcome runRasterPageStage(RasterPageStageTask task) {
  switch (task.phase) {
    case RasterPageStagePhase.detect:
      return _detect(task);
    case RasterPageStagePhase.reconstruct:
      return _reconstruct(task);
    case RasterPageStagePhase.assemble:
      return _assemble(task);
  }
}

RasterPageStageOutcome _detect(RasterPageStageTask task) {
  final FormFieldMask mask;
  final FormFieldDetection detection;
  final TextMaskResult textMask;
  try {
    mask = FormFieldMaskBuilder.build(
      rgba: task.rgba,
      widthPx: task.width,
      heightPx: task.height,
      pageWidthPt: task.pageWidthPt,
      pageHeightPt: task.pageHeightPt,
      pageIndex: task.pageIndex,
    );
    detection = FormFieldDetector.detect(
      mask,
      nativePdfFields: task.nativePdfFields,
    );
    textMask = TextMaskBuilder.build(
      rgba: task.rgba,
      mask: mask,
      fields: detection.fields,
    );
  } on PageAnalysisFailure catch (failure) {
    return RasterPageStageOutcome.failed(category: failure.category);
  } catch (_) {
    // The mask/text-mask preconditions describe an internal page/geometry
    // invariant, never a diagnosed unreadable structure.
    return RasterPageStageOutcome.failed(
      category: PageAnalysisFailure.internal,
    );
  }
  return RasterPageStageOutcome.detected(
    detection: detection,
    textMask: textMask,
  );
}

RasterPageStageOutcome _reconstruct(RasterPageStageTask task) {
  try {
    return RasterPageStageOutcome.reconstructed(
      FieldRecallReconstruction.reconstruct(
        pageIndex: task.pageIndex,
        pageWidthPt: task.pageWidthPt,
        pageHeightPt: task.pageHeightPt,
        rgba: task.rgba,
        width: task.width,
        height: task.height,
        candidates: task.candidates,
        labels: task.labels,
        ocrUsed: task.ocrUsed,
        pageContrastLow: task.pageContrastLow,
      ),
    );
  } catch (_) {
    // The stage is additive and fail-closed: any reconstruction fault leaves
    // the frozen inventory exactly as detected, never a page failure.
    return RasterPageStageOutcome.reconstructed(
      FieldRecallReconstruction.reconstruct(
        pageIndex: task.pageIndex,
        pageWidthPt: task.pageWidthPt,
        pageHeightPt: task.pageHeightPt,
        rgba: task.rgba,
        width: task.width,
        height: task.height,
        candidates: task.candidates,
        labels: const <LabelObservation>[],
        ocrUsed: false,
        pageContrastLow: task.pageContrastLow,
      ),
    );
  }
}

RasterPageStageOutcome _assemble(RasterPageStageTask task) {
  try {
    // Reconstruction appends its bands after the frozen detector inventory.
    // Type that prefix on its own first so no appended band can rewrite an
    // original field's label or type (append-only behavior, not only ids).
    final int reconstructedAt = task.candidates.indexWhere(
      (FormFieldCandidate candidate) => candidate.reconstruction != null,
    );
    final FieldTypingResult typing = FieldTyping.assign(
      candidates: task.candidates,
      pageIndex: task.pageIndex,
      pageWidthPt: task.pageWidthPt,
      pageHeightPt: task.pageHeightPt,
      observations: task.labels,
      frozenPrefix: reconstructedAt > 0 ? reconstructedAt : null,
      config: activeLabelRepair
          ? const FieldTypingConfig(labelRepairEnabled: true)
          : FieldTypingConfig.production,
    );
    final List<Map<String, Object?>> suggestions = FieldAssembly.assemble(
      pageIndex: task.pageIndex,
      candidates: task.candidates,
      typing: typing,
      ocrUsed: task.ocrUsed,
      pageContrastLow: task.pageContrastLow,
    );
    return RasterPageStageOutcome.complete(suggestions);
  } catch (_) {
    return RasterPageStageOutcome.failed(
      category: PageAnalysisFailure.internal,
    );
  }
}

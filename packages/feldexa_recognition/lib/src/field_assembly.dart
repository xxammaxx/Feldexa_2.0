// Assembly of typed fields into §2 suggestion maps (Issue #402 cutover).
//
// One frozen [FormFieldCandidate] inventory in, one deterministic list of
// §2 suggestion maps out. The assembly keeps the shared contract primitives:
// [ConfidenceModel] for §3.3 confidence/uncertainty, [ConflictDetector] for
// §6 symmetric conflicts, [admitsValueOfType] for the #340 value-fit
// admission, and [SuggestionSchema] for the type ordinals and cue vocabulary.
//
// There is no second proposal generator here: every suggestion comes from one
// frozen detector candidate and its typing assignment. A candidate whose
// rectangle cannot hold a value of its type is not offered (the detector
// output itself is unchanged). A text-shaped candidate without a label is
// still offered as `text` with the geometry as its only evidence and the
// ordinary lower confidence; it never disappears merely because OCR is
// unavailable or found no label. No candidate is ever merged, replaced,
// suppressed or renumbered by another source.
//
// Geometric cue derivation. The mask/detector evidence is described with the
// contract's geometric cues: a checkbox is `small_square`, a rectangular
// (high fill-ratio) text area is `box`, and every other blank area is
// `whitespace`. Typing adds only OCR-dependent cues when OCR actually ran, so
// an OCR-unavailable page never emits a cue the §2.1 rule forbids.

import 'confidence.dart';
import 'conflicts.dart';
import 'field_typing.dart';
import 'fillable_geometry.dart';
import 'form_field_detector.dart';
import 'geometry_detector.dart' show DisplayRect;
import 'keyword_lexicon.dart';
import 'suggestion_schema.dart';

/// Deterministic assembly of typed fields into §2 suggestion maps.
abstract final class FieldAssembly {
  /// Smallest fill ratio at which a text field is described as a `box`.
  static const double _boxFillRatio = 0.85;

  /// Assembles one page's suggestions.
  ///
  /// [typing] is the assignment result for [candidates] in the same order.
  /// [pageContrastLow] is the mask-level contrast signal: a low-contrast page
  /// applies the §3.3 low-contrast penalty to every suggestion.
  static List<Map<String, Object?>> assemble({
    required int pageIndex,
    required List<FormFieldCandidate> candidates,
    required FieldTypingResult typing,
    required bool ocrUsed,
    required bool pageContrastLow,
  }) {
    if (typing.fields.length != candidates.length) {
      throw ArgumentError('typing assignments must match the candidate list');
    }
    final List<_Draft> drafts = <_Draft>[];
    for (int index = 0; index < candidates.length; index++) {
      final FormFieldCandidate candidate = candidates[index];
      final FieldAssignment assignment = typing.fields[index];
      if (candidate.reconstruction != null && assignment.labelText == null) {
        // The recall reconstruction appends only evidence-backed candidates.
        // A reconstructed band that no trustworthy local caption reached is
        // not a field: it has no printed caption and no value type, so it is
        // suppressed here (the spec's no-caption rule). Original detector
        // candidates are never suppressed this way.
        continue;
      }
      final String proposedType = _proposedType(candidate, assignment);
      if (!admitsValueOfType(
        rect: candidate.rect,
        proposedType: proposedType,
      )) {
        continue;
      }
      final Set<String> cueSet = <String>{
        ..._geometricCues(candidate),
        ...assignment.addedCues.where(
          (String cue) => ocrUsed || !SuggestionSchema.cueRequiresOcr(cue),
        ),
      };
      // §3.1: `signature_area` is the geometric cue of a signature-typed
      // field. Typing decides the type from the label/geometry; the assembly
      // must emit the cue the §2 contract requires for that type.
      if (proposedType == 'signature') {
        cueSet.add('signature_area');
      }
      final List<String> cues = cueSet.toList()..sort();
      final int families = CueFamilyAssignment.distinctFamilies(cues).length;
      // One contrast input per page, and the same value is emitted as
      // `evidence.contrast`: the §3.3 penalty is a page signal, so a candidate
      // that is merely `uncertain` must not look like a low-contrast page.
      final ConfidenceAssessment confidence = ConfidenceModel.evaluate(
        ConfidenceInputs(
          supportingCueFamilies: families,
          credibleKeywordMatchesInferredType: keywordMatchesType(
            cues,
            proposedType,
          ),
          geometryWithinTypicalBounds: !candidate.uncertain,
          skewDegrees: 0,
          contrast: pageContrastLow ? Contrast.low : Contrast.normal,
          ocrUsed: ocrUsed,
          twoIndependentOcrLinesAgree: false,
        ),
      );
      drafts.add(
        _Draft(
          rect: candidate.rect,
          proposedType: proposedType,
          confidence: confidence.confidence,
          uncertainty: confidence.uncertainty,
          cueAgreement: families,
          cues: cues,
          labelText: assignment.labelText,
          contrast: pageContrastLow ? 'low' : 'normal',
          insertion: index,
        ),
      );
    }
    drafts.sort(_compareDrafts);
    return _materialize(drafts, pageIndex, ocrUsed: ocrUsed);
  }

  /// The conservative type default: geometry is evidence, not a hallucination.
  static String _proposedType(
    FormFieldCandidate candidate,
    FieldAssignment assignment,
  ) {
    final String? typed = assignment.proposedType;
    if (typed != null) {
      return typed;
    }
    return candidate.kind == FormFieldKind.checkbox ? 'checkbox' : 'text';
  }

  static List<String> _geometricCues(FormFieldCandidate candidate) {
    if (candidate.kind == FormFieldKind.checkbox) {
      return const <String>['small_square'];
    }
    return candidate.fillRatio >= _boxFillRatio
        ? const <String>['box']
        : const <String>['whitespace'];
  }

  static List<Map<String, Object?>> _materialize(
    List<_Draft> drafts,
    int pageIndex, {
    required bool ocrUsed,
  }) {
    final List<Map<String, Object?>> suggestions = <Map<String, Object?>>[];
    final List<ConflictItem> conflictItems = <ConflictItem>[];
    for (int index = 0; index < drafts.length; index++) {
      final _Draft draft = drafts[index];
      final String id =
          's_p${pageIndex}_'
          '${(index + 1).toString().padLeft(4, '0')}';
      conflictItems.add(
        ConflictItem(id: id, rect: draft.rect, type: draft.proposedType),
      );
      suggestions.add(<String, Object?>{
        'id': id,
        'pageIndex': pageIndex,
        'rect': <String, Object?>{
          'x': draft.rect.x,
          'y': draft.rect.y,
          'width': draft.rect.width,
          'height': draft.rect.height,
        },
        'proposedType': draft.proposedType,
        'confidence': draft.confidence,
        'uncertainty': draft.uncertainty,
        'labelText': draft.labelText,
        'evidence': <String, Object?>{
          'cues': draft.cues,
          'cueAgreement': draft.cueAgreement,
          'skewDegrees': 0.0,
          'contrast': draft.contrast,
          'ocrUsed': ocrUsed,
        },
        'conflictsWith': const <String>[],
        'resolution': 'unresolved',
      });
    }
    if (suggestions.isEmpty) {
      return suggestions;
    }
    final ConflictGraph graph = ConflictDetector.detect(conflictItems);
    for (final Map<String, Object?> suggestion in suggestions) {
      final String id = suggestion['id']! as String;
      suggestion['conflictsWith'] = graph.conflictsWith[id]!;
    }
    return suggestions;
  }

  static int _compareDrafts(_Draft a, _Draft b) {
    int result = _roundToEighth(a.rect.y).compareTo(_roundToEighth(b.rect.y));
    if (result != 0) {
      return result;
    }
    result = _roundToEighth(a.rect.x).compareTo(_roundToEighth(b.rect.x));
    if (result != 0) {
      return result;
    }
    result = _typeOrdinal(a.proposedType)
        .compareTo(_typeOrdinal(b.proposedType));
    if (result != 0) {
      return result;
    }
    return a.insertion.compareTo(b.insertion);
  }

  static int _typeOrdinal(String type) {
    final int index = SuggestionSchema.proposedTypes.indexOf(type);
    return index < 0 ? SuggestionSchema.proposedTypes.length : index;
  }

  static double _roundToEighth(double value) => (value * 8).round() / 8;
}

/// One typed, scored candidate before ids and conflicts are assigned.
final class _Draft {
  const _Draft({
    required this.rect,
    required this.proposedType,
    required this.confidence,
    required this.uncertainty,
    required this.cueAgreement,
    required this.cues,
    required this.labelText,
    required this.contrast,
    required this.insertion,
  });

  final DisplayRect rect;
  final String proposedType;
  final double confidence;
  final double uncertainty;
  final int cueAgreement;
  final List<String> cues;
  final String? labelText;

  /// The page-level contrast the §3.3 model received, emitted verbatim.
  final String contrast;

  /// Zero-based frozen inventory order, used only as the final tie-break.
  final int insertion;
}

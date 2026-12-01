// Shared OCR label observation (extracted from the removed T053 inference).
//
// This is the OCR-boundary DTO consumed by the production stage and the field
// typing. It carries no inference logic: the label proximity and typing rules
// live in `field_typing.dart`.

import 'geometry_detector.dart' show DisplayRect;

/// One OCR label observation with its display rectangle and confidence.
///
/// [text] is the raw OCR text; matching normalizes it, while a returned
/// `labelText` keeps the trimmed original spelling for display. [rect] is in
/// page display-space points and must be finite and strictly positive.
/// [ocrConfidence] must be finite and in `0.0 ... 1.0`; observations below
/// `0.5` are ignored as non-credible.
final class LabelObservation {
  /// Creates a label observation.
  ///
  /// Throws a content-free [ArgumentError] for a non-finite or out-of-range
  /// confidence. The error never includes [text].
  LabelObservation({
    required this.text,
    required this.rect,
    required this.ocrConfidence,
  }) {
    if (!ocrConfidence.isFinite || ocrConfidence < 0 || ocrConfidence > 1) {
      throw ArgumentError('label confidence must be finite and within 0 ... 1');
    }
  }

  /// Raw OCR label text; never logged by this library.
  final String text;

  /// Label rectangle in page display-space points.
  final DisplayRect rect;

  /// OCR confidence in `0.0 ... 1.0`.
  final double ocrConfidence;
}

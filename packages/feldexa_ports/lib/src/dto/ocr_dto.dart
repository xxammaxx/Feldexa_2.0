// T013 `OcrPort` request and result DTOs.
//
// Owner: `packages/feldexa_ports/lib/src/dto/ocr_dto.dart` (T013).
// Normative source: `contracts/ports.md` §2.3 and §2.10.
//
// The canonical `Rect` used for source-page display points comes from
// `feldexa_core`; this file must not redeclare it. OCR text is document content
// and is never echoed in an error or in `toString()`.

import 'package:feldexa_core/feldexa_core.dart';

import 'raster_dto.dart';
import 'validation.dart';

/// One OCR request (`contracts/ports.md` §2.3).
final class OcrRequest {
  /// Creates an OCR request.
  ///
  /// [pageIndex] must be non-negative, [languageHint] a compact language tag
  /// such as `de`, and the page display size positive and finite. The size is
  /// part of the request because the adapter must map its recognized
  /// rectangles from raster pixels into display points, and the analysis
  /// raster may be a derived image (the text mask) that no raster adapter
  /// rendered itself. Invalid values throw a safe [ArgumentError].
  factory OcrRequest({
    required RasterImage image,
    required int pageIndex,
    required String languageHint,
    required double pageWidthPt,
    required double pageHeightPt,
  }) {
    final int checkedPageIndex = requireNonNegativeInt(pageIndex, 'pageIndex');
    final String checkedLanguage = requireLanguageTag(
      languageHint,
      'languageHint',
    );
    final double checkedWidth = requireFinitePositive(
      pageWidthPt,
      'pageWidthPt',
    );
    final double checkedHeight = requireFinitePositive(
      pageHeightPt,
      'pageHeightPt',
    );
    return OcrRequest._(
      image: image,
      pageIndex: checkedPageIndex,
      languageHint: checkedLanguage,
      pageWidthPt: checkedWidth,
      pageHeightPt: checkedHeight,
    );
  }

  const OcrRequest._({
    required this.image,
    required this.pageIndex,
    required this.languageHint,
    required this.pageWidthPt,
    required this.pageHeightPt,
  });

  /// The analysis raster to recognize.
  final RasterImage image;

  /// Zero-based page index of [image].
  final int pageIndex;

  /// Recognition language hint, `de` in production.
  final String languageHint;

  /// Source-page display width of [image] in points (after `/Rotate`).
  final double pageWidthPt;

  /// Source-page display height of [image] in points (after `/Rotate`).
  final double pageHeightPt;

  @override
  String toString() {
    return 'OcrRequest(pageIndex: $pageIndex, languageHint: $languageHint, '
        'pageSizePt: $pageWidthPt x $pageHeightPt)';
  }
}

/// One recognized word/element inside a line (`contracts/ports.md` §2.10).
///
/// Word boxes are the engine's own element geometry: ML Kit `Text.Element`
/// rectangles mapped into the same source-page display points as the line.
/// They are additive evidence, not a second recognition pass. A page whose
/// adapter cannot provide them returns an empty [OcrLine.words] list and every
/// consumer keeps its line-only estimate.
final class OcrWord {
  /// Creates a recognized word.
  ///
  /// [confidence] must be finite and between 0 and 1. Invalid values throw a
  /// safe [ArgumentError] that does not echo the word text.
  factory OcrWord({
    required Rect rect,
    required String text,
    required double confidence,
  }) {
    final double checkedConfidence = requireUnitInterval(
      confidence,
      'confidence',
    );
    return OcrWord._(rect: rect, text: text, confidence: checkedConfidence);
  }

  const OcrWord._({
    required this.rect,
    required this.text,
    required this.confidence,
  });

  /// Bounding rectangle in source-page display points.
  final Rect rect;

  /// Recognized word text; document content, never logged.
  final String text;

  /// Best-effort confidence in the inclusive 0–1 interval.
  final double confidence;

  @override
  String toString() {
    return 'OcrWord(textLength: ${text.length}, confidence: $confidence)';
  }
}

/// One recognized text line (`contracts/ports.md` §2.10).
///
/// [rect] is in source-page display points and [confidence] is a best-effort
/// value in the inclusive 0–1 interval. [words] carries the engine's
/// element geometry when it is available; it is empty otherwise.
final class OcrLine {
  /// Creates a recognized line.
  ///
  /// [confidence] must be finite and between 0 and 1. Invalid values throw a
  /// safe [ArgumentError] that does not echo the line text.
  factory OcrLine({
    required Rect rect,
    required String text,
    required double confidence,
    Iterable<OcrWord> words = const <OcrWord>[],
  }) {
    final double checkedConfidence = requireUnitInterval(
      confidence,
      'confidence',
    );
    return OcrLine._(
      rect: rect,
      text: text,
      confidence: checkedConfidence,
      words: freezeList<OcrWord>(words),
    );
  }

  const OcrLine._({
    required this.rect,
    required this.text,
    required this.confidence,
    required this.words,
  });

  /// Bounding rectangle in source-page display points.
  final Rect rect;

  /// Recognized text; document content, never logged.
  final String text;

  /// Best-effort confidence in the inclusive 0–1 interval.
  final double confidence;

  /// Recognized words inside the line, in reading order.
  ///
  /// Empty when the adapter provides no element geometry. An empty list is the
  /// explicit fallback signal: consumers then estimate word positions from the
  /// line box.
  final List<OcrWord> words;

  @override
  String toString() {
    return 'OcrLine(textLength: ${text.length}, words: ${words.length}, '
        'confidence: $confidence)';
  }
}

/// One recognized text block (`contracts/ports.md` §2.3).
///
/// [rect] is in source-page display points, and [lines] refines the block
/// without changing its text.
final class OcrBlock {
  /// Creates a recognized block.
  ///
  /// [confidence] must be finite and between 0 and 1. Invalid values throw a
  /// safe [ArgumentError] that does not echo block text.
  factory OcrBlock({
    required Rect rect,
    required String text,
    required double confidence,
    Iterable<OcrLine> lines = const <OcrLine>[],
  }) {
    final double checkedConfidence = requireUnitInterval(
      confidence,
      'confidence',
    );
    return OcrBlock._(
      rect: rect,
      text: text,
      confidence: checkedConfidence,
      lines: freezeList<OcrLine>(lines),
    );
  }

  const OcrBlock._({
    required this.rect,
    required this.text,
    required this.confidence,
    required this.lines,
  });

  /// Bounding rectangle in source-page display points.
  final Rect rect;

  /// Recognized block text; document content, never logged.
  final String text;

  /// Best-effort confidence in the inclusive 0–1 interval.
  final double confidence;

  /// Recognized lines inside the block, in reading order.
  final List<OcrLine> lines;

  @override
  String toString() {
    return 'OcrBlock(textLength: ${text.length}, lines: ${lines.length}, '
        'confidence: $confidence)';
  }
}

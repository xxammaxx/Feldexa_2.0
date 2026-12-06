// Document-intrinsic typographic calibration (T02, issue #439).
//
// The recognition pipeline receives OCR line rectangles in page points. It
// has no font-size or line-height estimate: absolute constants like the 2 pt
// row tolerance and the 2.5 x box-height reach are unrelated to the document's
// own type scale. This file measures that scale from the OCR observations
// themselves, so the typing rules can be expressed in typographic units.
//
// The estimator is pure and deterministic. It never reads a form id, a page
// number, a coordinate, a vocabulary or a label. Every value is a statistic of
// the line boxes and their text lengths on the page being typed:
//
//  * `lineHeightPt`  - robust median height of single-line body text;
//  * `charAdvancePt` - median horizontal advance per non-space rune;
//
// The photometric page adaptation (`_measureImage`/`_contrastTerm` in
// form_field_mask.dart) is a different, already existing mechanism and is not
// duplicated here.

import 'geometry_detector.dart' show DisplayRect;
import 'label_observation.dart';

/// Document-intrinsic typographic scale measured from OCR line boxes.
final class DocumentTypography {
  const DocumentTypography._({
    required this.lineHeightPt,
    required this.charAdvancePt,
    required this.sampleCount,
  });

  /// The fallback used when the page has no usable text lines.
  ///
  /// Its values reproduce the pre-calibration absolute geometry, so a page
  /// without text keeps the previous behaviour exactly.
  static const DocumentTypography fallback = DocumentTypography._(
    lineHeightPt: 8,
    charAdvancePt: 4,
    sampleCount: 0,
  );

  /// Robust median height of single-line body text in page points.
  final double lineHeightPt;

  /// Median horizontal advance per non-space rune in page points.
  final double charAdvancePt;

  /// Number of body lines the estimate is based on.
  ///
  /// Zero means the fallback values are in use.
  final int sampleCount;

  /// Whether the scale was measured from at least three body lines.
  bool get isMeasured => sampleCount >= 3;

  /// Median factor applied to the measured line height for row tolerance.
  static const double rowToleranceFactor = 0.3;

  /// Median factor applied to the measured line height for same-row reach.
  ///
  /// The historical bounded-by-config rule: a left caption within 40 body
  /// line heights is the field's own. The 2026-12-04 FEX-DE-03 attempt replaced
  /// this with a page-median statistic, but that dropped legitimate far captions
  /// on mixed and sparse measured pages (independent review P1); the rule is
  /// restored here unchanged from base `d92ab98`.
  static const double sameRowReachFactor = 40.0;

  /// Factor applied to the measured line height for a checkbox option word.
  ///
  /// A printed option word sits 1.97–9.48 pt (median 3.48 pt) right of its
  /// square at a 7.44 pt body line, i.e. at most ~1.3 line heights. Two and a
  /// half line heights keeps the ordinary option and rejects text that has
  /// crossed the option zone into another column.
  static const double sameRowRightReachFactor = 2.5;

  /// Factor applied to the measured line height for the smallest label line.
  static const double minLabelHeightFactor = 0.45;

  /// Factor applied to the measured line height for the tallest label line.
  static const double maxLabelHeightFactor = 2.4;

  /// Factor applied to the measured line height for a column-header reach.
  ///
  /// The multiline label repair's lab calibration is 140 pt at the form's
  /// 7.44 pt body line; 19 line heights keeps that reach on the measured page
  /// instead of a page-independent absolute constant.
  static const double labelRepairHeaderReachFactor = 19.0;

  /// Measures the document typography from [observations].
  ///
  /// Lines outside the body-text height band (titles, rotated stamps,
  /// isolated artefacts) do not contribute to the line height, and a page
  /// with fewer than two usable lines returns [fallback].
  static DocumentTypography estimate(List<LabelObservation> observations) {
    final List<_LineSample> samples = <_LineSample>[
      for (final LabelObservation observation in observations)
        if (_isUsable(observation)) _LineSample.of(observation),
    ];
    if (samples.length < 2) {
      return fallback;
    }

    final List<double> heights = <double>[
      for (final _LineSample sample in samples) sample.height,
    ]..sort();
    final double roughMedian = _median(heights);
    // Keep the dominant body band. A 10 pt title or a 50 pt vertical stamp is
    // not body typography; the band is deliberately wide enough for bold and
    // table rows of the same document.
    final List<_LineSample> body = <_LineSample>[
      for (final _LineSample sample in samples)
        if (sample.height >= roughMedian * 0.55 &&
            sample.height <= roughMedian * 1.75)
          sample,
    ];
    if (body.length < 2) {
      return fallback;
    }
    // `_median` assumes sorted input. The body samples arrive in observation
    // order, so sort their heights before taking the median.
    final List<double> bodyHeights = <double>[
      for (final _LineSample sample in body) sample.height,
    ]..sort();
    final double lineHeight = _median(bodyHeights);

    final List<double> charAdvances = <double>[
      for (final _LineSample sample in body)
        if (sample.nonSpaceCount > 0) sample.width / sample.nonSpaceCount,
    ]..sort();
    final double charAdvance = charAdvances.isEmpty
        ? lineHeight * 0.5
        : _median(charAdvances);

    return DocumentTypography._(
      lineHeightPt: lineHeight,
      charAdvancePt: charAdvance,
      sampleCount: body.length,
    );
  }

  static bool _isUsable(LabelObservation observation) {
    final DisplayRect rect = observation.rect;
    return observation.ocrConfidence >= 0.5 &&
        rect.height.isFinite &&
        rect.height > 0 &&
        rect.width.isFinite &&
        rect.width > 0 &&
        observation.text.trim().isNotEmpty;
  }

  static double _median(List<double> sorted) {
    if (sorted.isEmpty) {
      return 0;
    }
    final int middle = sorted.length ~/ 2;
    if (sorted.length.isOdd) {
      return sorted[middle];
    }
    return (sorted[middle - 1] + sorted[middle]) / 2;
  }
}

/// One line reduced to the measurements the estimator needs.
final class _LineSample {
  const _LineSample({
    required this.height,
    required this.width,
    required this.nonSpaceCount,
  });

  factory _LineSample.of(LabelObservation observation) {
    final DisplayRect rect = observation.rect;
    int nonSpace = 0;
    for (final int rune in observation.text.runes) {
      if (rune != 0x20 && rune != 0x09 && rune != 0x0A && rune != 0x0D) {
        nonSpace++;
      }
    }
    return _LineSample(
      height: rect.height,
      width: rect.width,
      nonSpaceCount: nonSpace,
    );
  }

  final double height;
  final double width;
  final int nonSpaceCount;
}

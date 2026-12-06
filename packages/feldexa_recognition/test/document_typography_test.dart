// T02 document-intrinsic typographic estimator unit tests.
@TestOn('vm')
library;

import 'package:feldexa_recognition/src/document_typography.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the estimator measures line height and character advance', () {
    final List<LabelObservation> observations = <LabelObservation>[
      LabelObservation(
        text: 'Hallo Welt',
        rect: DisplayRect(x: 10, y: 10, width: 39.6, height: 8),
        ocrConfidence: 0.95,
      ),
      LabelObservation(
        text: 'Zweite Zeile',
        rect: DisplayRect(x: 10, y: 20, width: 48.4, height: 8),
        ocrConfidence: 0.95,
      ),
      LabelObservation(
        text: 'Dritte Zeile',
        rect: DisplayRect(x: 10, y: 30, width: 44, height: 8),
        ocrConfidence: 0.95,
      ),
    ];
    final DocumentTypography typography = DocumentTypography.estimate(
      observations,
    );
    expect(typography.isMeasured, isTrue);
    expect(typography.lineHeightPt, 8);
    expect(typography.charAdvancePt, closeTo(4.0, 0.6));
    // Deterministic: the same input gives the same scale.
    final DocumentTypography again = DocumentTypography.estimate(observations);
    expect(again.lineHeightPt, typography.lineHeightPt);
    expect(again.charAdvancePt, typography.charAdvancePt);
  });

  test('the body median is independent of observation order', () {
    LabelObservation line(double height, double y) => LabelObservation(
      text: 'Zeile',
      rect: DisplayRect(x: 10, y: y, width: 30, height: height),
      ocrConfidence: 0.95,
    );
    final DocumentTypography typography = DocumentTypography.estimate(
      <LabelObservation>[line(6, 10), line(10, 20), line(7, 30), line(9, 40)],
    );
    expect(typography.isMeasured, isTrue);
    // Sorted body heights are 6, 7, 9, 10; the even median is 8.
    expect(typography.lineHeightPt, 8);
  });
}

// #402 bytes-level stage tests: one mask/detector detect phase and one
// typing/assembly phase.
@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:feldexa_application/src/recognition/raster_page_stage.dart';
import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';
import 'package:feldexa_recognition/src/page_analysis.dart';
import 'package:flutter_test/flutter_test.dart';

const double _pageWidthPt = 144;
const double _pageHeightPt = 144;
const int _widthPx = 400;
const int _heightPx = 400;

Uint8List _page({bool withField = true}) {
  final Uint8List rgba = Uint8List(_widthPx * _heightPx * 4);
  for (int i = 0; i < _widthPx * _heightPx; i++) {
    final int offset = i * 4;
    rgba[offset] = 196; // ocher form background
    rgba[offset + 1] = 157;
    rgba[offset + 2] = 86;
    rgba[offset + 3] = 255;
  }
  if (withField) {
    for (int y = 100; y < 180; y++) {
      for (int x = 100; x < 300; x++) {
        final int offset = (y * _widthPx + x) * 4;
        rgba[offset] = 255;
        rgba[offset + 1] = 255;
        rgba[offset + 2] = 255;
      }
    }
  }
  return rgba;
}

RasterPageStageTask _detectTask({
  bool withField = true,
  Iterable<DisplayRect> native = const <DisplayRect>[],
}) {
  return RasterPageStageTask.detect(
    pageIndex: 0,
    rgba: _page(withField: withField),
    width: _widthPx,
    height: _heightPx,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
    nativePdfFields: native,
  );
}

void main() {
  test('detect phase freezes the inventory and the OCR text mask', () {
    final RasterPageStageOutcome outcome = runRasterPageStage(_detectTask());
    expect(outcome.isFailed, isFalse);
    final FormFieldDetection detection = outcome.detection!;
    expect(detection.fields, hasLength(1));
    expect(detection.fields.single.kind, FormFieldKind.text);
    expect(detection.fields.single.id, 'f_p0_0001');
    expect(detection.pageUncertain, isFalse);
    final textMask = outcome.textMask!;
    expect(textMask.widthPx, _widthPx);
    expect(textMask.heightPx, _heightPx);
    expect(textMask.grayBytes.length, _widthPx * _heightPx);
    expect(textMask.inventoryFieldIds, <String>['f_p0_0001']);
  });

  test('detect phase on a blank page produces an empty inventory', () {
    final RasterPageStageOutcome outcome = runRasterPageStage(
      _detectTask(withField: false),
    );
    expect(outcome.detection!.fields, isEmpty);
    expect(outcome.detection!.pageUncertain, isTrue);
    expect(outcome.textMask!.maskedFieldCount, 0);
  });

  test('native PDF fields are appended as direct structure', () {
    final RasterPageStageOutcome outcome = runRasterPageStage(
      _detectTask(
        withField: false,
        native: <DisplayRect>[
          DisplayRect(x: 20, y: 20, width: 100, height: 16),
        ],
      ),
    );
    final FormFieldDetection detection = outcome.detection!;
    expect(detection.fields, hasLength(1));
    expect(detection.fields.single.evidence, FormFieldCandidateEvidence.native);
    expect(detection.pageUncertain, isFalse);
  });

  test('assemble phase types the frozen inventory and applies value-fit', () {
    final RasterPageStageOutcome detected = runRasterPageStage(_detectTask());
    final FormFieldDetection detection = detected.detection!;
    final RasterPageStageOutcome assembled = runRasterPageStage(
      RasterPageStageTask.assemble(
        pageIndex: 0,
        pageWidthPt: _pageWidthPt,
        pageHeightPt: _pageHeightPt,
        candidates: detection.fields,
        labels: <LabelObservation>[
          LabelObservation(
            text: 'Betrag',
            rect: DisplayRect(x: 50, y: 20, width: 40, height: 10),
            ocrConfidence: 0.95,
          ),
        ],
        ocrUsed: true,
        pageContrastLow: false,
      ),
    );
    expect(assembled.isFailed, isFalse);
    expect(assembled.suggestions, hasLength(1));
    expect(assembled.suggestions.single['proposedType'], 'number');
    expect(assembled.suggestions.single['labelText'], 'Betrag');
  });

  test('assemble phase keeps an unlabelled text field with no OCR', () {
    final FormFieldDetection detection = runRasterPageStage(_detectTask())
        .detection!;
    final RasterPageStageOutcome assembled = runRasterPageStage(
      RasterPageStageTask.assemble(
        pageIndex: 0,
        pageWidthPt: _pageWidthPt,
        pageHeightPt: _pageHeightPt,
        candidates: detection.fields,
        labels: const <LabelObservation>[],
        ocrUsed: false,
        pageContrastLow: false,
      ),
    );
    expect(assembled.suggestions, hasLength(1));
    expect(assembled.suggestions.single['proposedType'], 'text');
    expect(assembled.suggestions.single['labelText'], isNull);
    expect(
      (assembled.suggestions.single['evidence']!
          as Map<String, Object?>)['ocrUsed'],
      isFalse,
    );
  });

  test('a malformed task is rejected at construction, content-free', () {
    expect(
      () => RasterPageStageTask.detect(
        pageIndex: 0,
        rgba: Uint8List(3),
        width: 1,
        height: 1,
        pageWidthPt: 1,
        pageHeightPt: 1,
      ),
      throwsArgumentError,
    );
  });

  test('an assemble fault fails closed as internal without suggestions', () {
    final FormFieldDetection detection = runRasterPageStage(_detectTask())
        .detection!;
    final RasterPageStageOutcome outcome = runRasterPageStage(
      RasterPageStageTask.assemble(
        pageIndex: 0,
        pageWidthPt: _pageWidthPt,
        pageHeightPt: _pageHeightPt,
        candidates: detection.fields,
        labels: <LabelObservation>[
          LabelObservation(
            text: 'outside',
            rect: DisplayRect(x: 1000, y: 1000, width: 10, height: 10),
            ocrConfidence: 0.9,
          ),
        ],
        ocrUsed: true,
        pageContrastLow: false,
      ),
    );
    expect(outcome.isFailed, isTrue);
    expect(outcome.failure!.category, PageAnalysisFailure.internal);
    expect(outcome.suggestions, isEmpty);
  });
}

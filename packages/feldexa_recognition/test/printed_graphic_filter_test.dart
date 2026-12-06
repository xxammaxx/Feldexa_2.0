// Detector-level printed-graphic filter.
//
// A blank form's printed symbols, pictograms, margin marks and stamps can
// leave a narrow white counter that looks like a tall text field. The filter
// uses measured component evidence only: kind, aspect, white fill, interior
// ink, area and surface provenance. These tests pin the general rule and its
// negative cases: a genuine narrow field, an empty rotated/tall field, a
// checkbox and the disabled configuration must all survive.
@TestOn('vm')
library;

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:flutter_test/flutter_test.dart';

import 'support/synthetic_form_page.dart';

const List<int> _ocher = <int>[196, 157, 86];
const List<int> _white = <int>[255, 255, 255];
const List<int> _ink = <int>[24, 24, 24];

SyntheticFormPage _page() => SyntheticFormPage(dpi: 200, background: _ocher);

FormFieldDetection _detect(
  SyntheticFormPage page, {
  FormFieldDetectorConfig config = FormFieldDetectorConfig.production,
}) {
  final FormFieldMask mask = FormFieldMaskBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: page.pageWidthPt,
    pageHeightPt: page.pageHeightPt,
    pageIndex: 0,
  );
  return FormFieldDetector.detect(mask, config: config);
}

void main() {
  test('a genuine narrow empty field survives', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 100, 12, 32, _white);
    final FormFieldDetection detection = _detect(page);
    expect(detection.fields, hasLength(1));
    expect(detection.fields.single.kind, FormFieldKind.text);
  });

  test('an empty tall/rotated writing area survives', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 100, 10, 60, _white);
    final FormFieldDetection detection = _detect(page);
    expect(detection.fields, hasLength(1));
    expect(detection.fields.single.kind, FormFieldKind.text);
  });

  test('a checkbox survives the printed-graphic filter', () {
    final SyntheticFormPage page = _page()..fillRectPt(100, 100, 9, 9, _white);
    final FormFieldDetection detection = _detect(page);
    expect(detection.fields, hasLength(1));
    expect(detection.fields.single.kind, FormFieldKind.checkbox);
  });

  test('a native PDF field survives even when narrow and tall', () {
    final SyntheticFormPage page = _page();
    final FormFieldMask mask = FormFieldMaskBuilder.build(
      rgba: page.rgba,
      widthPx: page.widthPx,
      heightPx: page.heightPx,
      pageWidthPt: page.pageWidthPt,
      pageHeightPt: page.pageHeightPt,
      pageIndex: 0,
    );
    final FormFieldDetection detection = FormFieldDetector.detect(
      mask,
      nativePdfFields: <DisplayRect>[
        DisplayRect(x: 100, y: 100, width: 10, height: 40),
      ],
    );
    expect(detection.fields, hasLength(1));
    expect(detection.fields.single.kind, FormFieldKind.text);
    expect(detection.fields.single.evidence, FormFieldCandidateEvidence.native);
  });

  test('a printed symbol counter is dropped', () {
    // A narrow white counter crossed by a printed stroke: tall, not pure
    // white, interior ink, small area. It is printed matter, not a field.
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 100, 9, 23, _white)
      ..drawLinePt(104, 103, 104, 120, 1, _ink);
    final FormFieldDetection production = _detect(page);
    expect(production.fields, isEmpty);

    final FormFieldDetection unfiltered = _detect(
      page,
      config: const FormFieldDetectorConfig(
        rejectPrintedGraphicCandidates: false,
      ),
    );
    expect(unfiltered.fields, hasLength(1));
  });
}

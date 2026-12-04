// FEX-DE-02B frame-guard host tests: a reconstructed open frame is only
// written when its fill stays clear of the *final* mask union.
//
// The pass is disabled in production until the §8.3 precision gate passes, so
// every test here enables it explicitly. The final union is the structural
// mask the builder writes plus the photometric components the detector also
// receives; a fill that would 4-connect to either is rejected, while a clean
// U-frame still reconstructs. All fixtures are deterministic synthetic pages
// and the production mask builder/detector run unchanged: no second pipeline.

@TestOn('vm')
library;

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/synthetic_form_page.dart';

const List<int> _white = <int>[255, 255, 255];
const List<int> _ink = <int>[28, 28, 28];
const List<int> _grey = <int>[230, 230, 230];

const FormFieldMaskConfig _reconstruction = FormFieldMaskConfig(
  openFrameReconstruction: true,
);

SyntheticFormPage _page({List<int> background = _white}) =>
    SyntheticFormPage(dpi: 200, background: background);

/// Two vertical rules joined by a bottom rule; the top is open.
void _drawOpenFrame(
  SyntheticFormPage page, {
  double left = 100,
  double top = 100,
  double width = 150,
  double height = 150,
}) {
  final double right = left + width;
  final double bottom = top + height;
  page
    ..drawLinePt(left, top, left, bottom, 1.5, _ink)
    ..drawLinePt(right, top, right, bottom, 1.5, _ink)
    ..drawLinePt(left, bottom, right, bottom, 1.5, _ink);
}

double _xPt(SyntheticFormPage page, num px) => px / page.pixelsPerPtX;
double _yPt(SyntheticFormPage page, num px) => px / page.pixelsPerPtY;

/// Fills an exact half-open pixel span, so adversarial one-pixel gaps and
/// bridges are not rounded away by the point-space painter.
void _fillPx(
  SyntheticFormPage page,
  int left,
  int top,
  int right,
  int bottom, [
  List<int> color = _white,
]) {
  page.fillRectPt(
    _xPt(page, left),
    _yPt(page, top),
    _xPt(page, right - left),
    _yPt(page, bottom - top),
    color,
  );
}

FormFieldMask _build(
  SyntheticFormPage page, {
  FormFieldMaskConfig config = _reconstruction,
}) {
  return FormFieldMaskBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: page.pageWidthPt,
    pageHeightPt: page.pageHeightPt,
    pageIndex: 0,
    config: config,
  );
}

FormFieldDetection _detect(
  SyntheticFormPage page, {
  FormFieldMaskConfig config = _reconstruction,
}) {
  return FormFieldDetector.detect(_build(page, config: config));
}

List<MaskRegion> _openFrameRegions(FormFieldMask mask) => mask.regions
    .where((MaskRegion region) => region.surface == FieldSurface.openFrame)
    .toList();

void _expectRegion(
  MaskRegion region,
  int left,
  int top,
  int width,
  int height,
) {
  expect(region.rectPx.left, left);
  expect(region.rectPx.top, top);
  expect(region.rectPx.width, width);
  expect(region.rectPx.height, height);
}

void _expectRect(
  FormFieldCandidate field, {
  required double x,
  required double y,
  required double width,
  required double height,
}) {
  expect(field.rect.x, x, reason: 'rect.x of ${field.id}');
  expect(field.rect.y, y, reason: 'rect.y of ${field.id}');
  expect(field.rect.width, width, reason: 'rect.width of ${field.id}');
  expect(field.rect.height, height, reason: 'rect.height of ${field.id}');
}

/// Asserts that enabling reconstruction adds no fill and keeps every baseline
/// candidate with its exact box, kind and surface.
void _expectBaselineOnly(SyntheticFormPage page) {
  final FormFieldMask baselineMask = _build(
    page,
    config: FormFieldMaskConfig.production,
  );
  final FormFieldMask enabledMask = _build(page);
  final FormFieldDetection baseline = FormFieldDetector.detect(baselineMask);
  final FormFieldDetection enabled = FormFieldDetector.detect(enabledMask);

  expect(baseline.fields, isNotEmpty, reason: 'fixture has no baseline');
  expect(
    _openFrameRegions(enabledMask),
    isEmpty,
    reason: 'a fill was written although it touches the final mask union',
  );
  expect(
    enabledMask.fingerprint,
    baselineMask.fingerprint,
    reason: 'a rejected reconstruction must leave the mask byte-identical',
  );
  for (final FormFieldCandidate field in baseline.fields) {
    final List<FormFieldCandidate> matches = enabled.fields
        .where(
          (FormFieldCandidate candidate) =>
              candidate.rect == field.rect && candidate.kind == field.kind,
        )
        .toList();
    expect(
      matches,
      hasLength(1),
      reason:
          'enabled reconstruction loses or moves baseline ${field.id} '
          '(${field.kind.name} ${field.rect}, ${field.surface.name})',
    );
    expect(matches.single.surface, field.surface);
  }
  expect(
    enabled.fields,
    hasLength(baseline.fields.length),
    reason: 'enabled reconstruction adds a candidate the baseline did not have',
  );
}

void main() {
  test('reconstruction stays disabled by default', () {
    expect(const FormFieldMaskConfig().openFrameReconstruction, isFalse);
  });

  test('a fill that would touch a photometric field is rejected', () {
    final SyntheticFormPage page = _page(background: _grey);
    _drawOpenFrame(page);
    page.fillRectPt(140, 160, 80, 18, _white);

    final FormFieldMask baselineMask = _build(
      page,
      config: FormFieldMaskConfig.production,
    );
    final FormFieldDetection baseline = FormFieldDetector.detect(baselineMask);
    expect(baseline.fields, hasLength(1));
    final FormFieldCandidate field = baseline.fields.single;
    expect(field.surface, FieldSurface.photometric);
    expect(field.kind, FormFieldKind.text);
    _expectRect(field, x: 140.0, y: 160.125, width: 79.875, height: 18.0);

    final FormFieldMask enabledMask = _build(page);
    final FormFieldDetection enabled = FormFieldDetector.detect(enabledMask);
    // The documented defect is checked first: on the unfixed guard the fill
    // merges with the photometric component and the baseline candidate is
    // replaced by one merged `openFrame` box.
    expect(
      enabled.fields,
      hasLength(1),
      reason: 'the baseline field must survive untouched',
    );
    final FormFieldCandidate kept = enabled.fields.single;
    expect(
      kept.rect,
      field.rect,
      reason:
          'baseline box must not move or resize '
          '(baseline ${field.rect}, enabled ${kept.rect})',
    );
    expect(kept.kind, field.kind);
    expect(kept.surface, FieldSurface.photometric);
    expect(
      _openFrameRegions(enabledMask),
      isEmpty,
      reason: 'the fill covers a photometric component and must be rejected',
    );
  });

  test('a clean U-frame still reconstructs exactly once, same geometry', () {
    final SyntheticFormPage page = _page(background: _grey);
    _drawOpenFrame(page);

    final FormFieldMask mask = _build(page);
    final List<MaskRegion> frames = _openFrameRegions(mask);
    expect(frames, hasLength(1));
    _expectRegion(frames.single, 281, 276, 412, 417);

    final FormFieldDetection detection = FormFieldDetector.detect(mask);
    expect(detection.fields, hasLength(1));
    final FormFieldCandidate field = detection.fields.single;
    expect(field.kind, FormFieldKind.text);
    expect(field.surface, FieldSurface.openFrame);
    expect(field.evidence, FormFieldCandidateEvidence.structural);
    expect(field.inkFraction, lessThan(0.01));
    _expectRect(field, x: 101.125, y: 99.375, width: 148.25, height: 150.0);
  });

  test('a fill between two opposite components is rejected', () {
    final SyntheticFormPage page = _page(background: _grey);
    _drawOpenFrame(page);
    page
      ..fillRectPt(110, 150, 10, 10, _white)
      ..fillRectPt(230, 150, 10, 10, _white);

    final FormFieldDetection baseline = _detect(
      page,
      config: FormFieldMaskConfig.production,
    );
    expect(baseline.fields, hasLength(2));
    _expectRect(
      baseline.fields[0],
      x: 110.125,
      y: 150.125,
      width: 9.75,
      height: 10.0,
    );
    _expectRect(
      baseline.fields[1],
      x: 230.0,
      y: 150.125,
      width: 10.0,
      height: 10.0,
    );
    // A fill touching both components would join them into one candidate.
    _expectBaselineOnly(page);
  });

  test('a candidate already overlapping the frame keeps its baseline box', () {
    final SyntheticFormPage page = _page(background: _grey);
    // Painted first, so the frame ink splits it into an interior and an
    // exterior photometric component.
    _fillPx(page, 660, 380, 721, 421);
    _drawOpenFrame(page);

    final FormFieldDetection baseline = _detect(
      page,
      config: FormFieldMaskConfig.production,
    );
    expect(baseline.fields, hasLength(2));
    _expectRect(
      baseline.fields[0],
      x: 237.5,
      y: 136.75,
      width: 11.875,
      height: 14.75,
    );
    _expectRect(
      baseline.fields[1],
      x: 251.25,
      y: 136.75,
      width: 8.25,
      height: 14.75,
    );
    _expectBaselineOnly(page);
  });

  test(
    'a one-pixel orthogonal bridge is a connection and rejects the fill',
    () {
      final SyntheticFormPage page = _page(background: _grey);
      _drawOpenFrame(page);
      // Rows 240..275: the last row is orthogonally adjacent to the fill's top
      // row 276, i.e. a one-pixel contact.
      _fillPx(page, 340, 240, 381, 276);

      final FormFieldDetection baseline = _detect(
        page,
        config: FormFieldMaskConfig.production,
      );
      expect(baseline.fields, hasLength(1));
      _expectRect(
        baseline.fields.single,
        x: 122.375,
        y: 86.375,
        width: 14.75,
        height: 13.0,
      );
      _expectBaselineOnly(page);
    },
  );

  test('a one-pixel gap keeps the fill and the component separate', () {
    final SyntheticFormPage page = _page(background: _grey);
    _drawOpenFrame(page);
    // Rows 240..274: row 275 stays blank, so the nearest component is one
    // pixel away and not connected.
    _fillPx(page, 340, 240, 381, 275);

    final FormFieldMask mask = _build(page);
    final List<MaskRegion> frames = _openFrameRegions(mask);
    expect(frames, hasLength(1));
    _expectRegion(frames.single, 281, 276, 412, 417);
    expect(
      mask.regions.where(
        (MaskRegion region) => region.surface == FieldSurface.photometric,
      ),
      hasLength(1),
    );

    final FormFieldDetection detection = FormFieldDetector.detect(mask);
    expect(detection.fields, hasLength(2));
    final List<FormFieldCandidate> open = detection.fields
        .where(
          (FormFieldCandidate field) => field.surface == FieldSurface.openFrame,
        )
        .toList();
    expect(open, hasLength(1));
    _expectRect(
      open.single,
      x: 101.125,
      y: 99.375,
      width: 148.25,
      height: 150.0,
    );
    final List<FormFieldCandidate> photometric = detection.fields
        .where(
          (FormFieldCandidate field) =>
              field.surface == FieldSurface.photometric,
        )
        .toList();
    expect(photometric, hasLength(1));
    _expectRect(
      photometric.single,
      x: 122.375,
      y: 86.375,
      width: 14.75,
      height: 12.625,
    );
  });

  test('diagonal-only contact is not connectivity', () {
    final SyntheticFormPage page = _page(background: _grey);
    _drawOpenFrame(page);
    // A 3 px wide white bar above the right rule: its bottom-left pixel
    // (693, 275) is only diagonally adjacent to the fill's corner (692, 276).
    // A 4-connectivity guard must keep both components.
    _fillPx(page, 693, 240, 696, 276);

    final FormFieldMask mask = _build(page);
    final List<MaskRegion> frames = _openFrameRegions(mask);
    expect(frames, hasLength(1));
    _expectRegion(frames.single, 281, 276, 412, 417);

    final FormFieldDetection detection = FormFieldDetector.detect(mask);
    expect(detection.fields, hasLength(1));
    expect(detection.fields.single.surface, FieldSurface.openFrame);
    _expectRect(
      detection.fields.single,
      x: 101.125,
      y: 99.375,
      width: 148.25,
      height: 150.0,
    );
  });

  test('a rejected frame does not suppress an independent clean frame', () {
    final SyntheticFormPage page = _page(background: _grey);
    _drawOpenFrame(page);
    _drawOpenFrame(page, left: 350);
    page.fillRectPt(390, 160, 80, 18, _white);

    final FormFieldMask mask = _build(page);
    final List<MaskRegion> frames = _openFrameRegions(mask);
    expect(
      frames,
      hasLength(1),
      reason: 'only the clean frame is reconstructed',
    );
    _expectRegion(frames.single, 281, 276, 412, 417);

    final FormFieldDetection detection = FormFieldDetector.detect(mask);
    expect(detection.fields, hasLength(2));
    final List<FormFieldCandidate> open = detection.fields
        .where(
          (FormFieldCandidate field) => field.surface == FieldSurface.openFrame,
        )
        .toList();
    expect(open, hasLength(1));
    _expectRect(
      open.single,
      x: 101.125,
      y: 99.375,
      width: 148.25,
      height: 150.0,
    );
    final List<FormFieldCandidate> photometric = detection.fields
        .where(
          (FormFieldCandidate field) =>
              field.surface == FieldSurface.photometric,
        )
        .toList();
    expect(photometric, hasLength(1));
    _expectRect(
      photometric.single,
      x: 390.125,
      y: 160.125,
      width: 79.875,
      height: 18.0,
    );
  });

  test('paint order does not change which frame is reconstructed', () {
    final SyntheticFormPage first = _page(background: _grey);
    _drawOpenFrame(first);
    _drawOpenFrame(first, left: 350);
    first.fillRectPt(390, 160, 80, 18, _white);

    final SyntheticFormPage second = _page(background: _grey);
    second.fillRectPt(390, 160, 80, 18, _white);
    _drawOpenFrame(second, left: 350);
    _drawOpenFrame(second);

    expect(second.rgba, orderedEquals(first.rgba));
    final FormFieldMask firstMask = _build(first);
    final FormFieldMask secondMask = _build(second);
    expect(secondMask.fingerprint, firstMask.fingerprint);
    expect(
      _openFrameRegions(secondMask)
          .map((MaskRegion region) => region.rectPx.toString())
          .toList(),
      _openFrameRegions(firstMask)
          .map((MaskRegion region) => region.rectPx.toString())
          .toList(),
    );
  });

  test('repeated builds are byte-identical', () {
    final SyntheticFormPage page = _page(background: _grey);
    _drawOpenFrame(page);
    _drawOpenFrame(page, left: 350);
    page.fillRectPt(390, 160, 80, 18, _white);

    final FormFieldMask first = _build(page);
    final FormFieldMask second = _build(page);
    expect(first.fingerprint, second.fingerprint);
    expect(first.pixels, orderedEquals(second.pixels));
    expect(first.regions.length, second.regions.length);
    expect(
      FormFieldDetector.detect(first).toJson().toString(),
      FormFieldDetector.detect(second).toJson().toString(),
    );
  });
}

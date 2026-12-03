// FEX-DE-02 host tests: open / partially broken frame reconstruction.
//
// The pass is disabled in production until the §8.3 precision gate passes, so
// every test enables it explicitly and the default-off behavior is pinned
// separately. The fixtures are deterministic synthetic pages; the same mask
// and detector run, no second pipeline exists.

@TestOn('vm')
library;

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/form_field_fixtures.dart'
    show
        FormFixtureRaster,
        formFixturePageHeightPt,
        formFixturePageWidthPt,
        loadFormFixtureRaster;
import 'support/synthetic_form_page.dart';

const List<int> _white = <int>[255, 255, 255];
const List<int> _ink = <int>[28, 28, 28];

const FormFieldMaskConfig _reconstruction = FormFieldMaskConfig(
  openFrameReconstruction: true,
);

FormFieldMask _build(
  SyntheticFormPage page, {
  FormFieldMaskConfig config = _reconstruction,
  int pageIndex = 0,
}) {
  return FormFieldMaskBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: page.pageWidthPt,
    pageHeightPt: page.pageHeightPt,
    pageIndex: pageIndex,
    config: config,
  );
}

FormFieldDetection _detect(
  SyntheticFormPage page, {
  FormFieldMaskConfig config = _reconstruction,
}) {
  return FormFieldDetector.detect(_build(page, config: config));
}

/// A U-shaped field open at the top: two vertical rules and a bottom rule.
SyntheticFormPage _openFrame({
  int dpi = 200,
  double left = 100,
  double top = 100,
  double width = 40,
  double height = 40,
}) {
  final SyntheticFormPage page = SyntheticFormPage(
    dpi: dpi,
    background: _white,
  );
  final double right = left + width;
  final double bottom = top + height;
  page
    ..drawLinePt(left, top, left, bottom, 1.5, _ink)
    ..drawLinePt(right, top, right, bottom, 1.5, _ink)
    ..drawLinePt(left, bottom, right, bottom, 1.5, _ink);
  return page;
}

void main() {
  test('three-sided U-frame becomes one openFrame candidate', () {
    final SyntheticFormPage page = _openFrame();
    final FormFieldMask mask = _build(page);
    final FormFieldDetection detection = FormFieldDetector.detect(mask);

    expect(
      mask.regions.where(
        (MaskRegion region) => region.surface == FieldSurface.openFrame,
      ),
      hasLength(1),
    );
    expect(detection.fields, hasLength(1));
    final FormFieldCandidate field = detection.fields.single;
    expect(field.evidence, FormFieldCandidateEvidence.structural);
    expect(field.kind, FormFieldKind.text);
    expect(field.surface, FieldSurface.openFrame);
    // Interior spans the inner rule edges and the free vertical ends.
    expect(field.rect.x, closeTo(101.5, 2.5));
    expect(field.rect.y, closeTo(100, 2.5));
    expect(field.rect.width, closeTo(37, 3));
    expect(field.rect.height, closeTo(38.5, 3));
    expect(field.inkFraction, lessThan(0.01));
  });

  test('reconstruction is off by default: the U-frame yields no candidate', () {
    final SyntheticFormPage page = _openFrame();
    final FormFieldMask mask = _build(
      page,
      config: FormFieldMaskConfig.production,
    );
    final FormFieldDetection detection = FormFieldDetector.detect(mask);

    expect(
      mask.regions.where(
        (MaskRegion region) => region.surface == FieldSurface.openFrame,
      ),
      isEmpty,
    );
    expect(detection.fields, isEmpty);
    expect(detection.reason, FormFieldDetectionReason.insufficientEvidence);
  });

  test('a closed frame keeps the hole path and adds no open-frame region', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: _white,
    )..strokeRectPt(100, 100, 40, 40, 1.5, _ink);
    final FormFieldMask mask = _build(page);
    final FormFieldDetection detection = FormFieldDetector.detect(mask);

    expect(
      mask.regions.where(
        (MaskRegion region) => region.surface == FieldSurface.openFrame,
      ),
      isEmpty,
    );
    expect(detection.fields, hasLength(1));
    expect(detection.fields.single.surface, FieldSurface.hole);
    expect(detection.fields.single.rect.width, closeTo(38.5, 2));
    expect(detection.fields.single.rect.height, closeTo(38.5, 2));
  });

  test('a two-sided L-shape is not reconstructed', () {
    final SyntheticFormPage page =
        SyntheticFormPage(dpi: 200, background: _white)
          ..drawLinePt(100, 100, 100, 140, 1.5, _ink)
          ..drawLinePt(100, 140, 140, 140, 1.5, _ink);
    final FormFieldDetection detection = _detect(page);

    expect(detection.fields, isEmpty);
  });

  test('a U-frame holding a printed placeholder is not reconstructed', () {
    final SyntheticFormPage page = _openFrame()
      ..fillRectPt(113, 114, 12, 8, _ink);
    final FormFieldMask mask = _build(page);
    final FormFieldDetection detection = FormFieldDetector.detect(mask);

    expect(
      mask.regions.where(
        (MaskRegion region) => region.surface == FieldSurface.openFrame,
      ),
      isEmpty,
    );
    expect(
      detection.fields.where(
        (FormFieldCandidate field) => field.surface == FieldSurface.openFrame,
      ),
      isEmpty,
    );
  });

  test('a one-side scan dropout is reconstructed exactly once', () {
    final SyntheticFormPage page =
        SyntheticFormPage(dpi: 200, background: _white)
          ..drawLinePt(100, 100, 100, 140, 1.5, _ink)
          ..drawLinePt(140, 100, 140, 140, 1.5, _ink)
          ..drawLinePt(100, 140, 140, 140, 1.5, _ink)
          // Top rule with a 4 pt gap in the middle: wider than the base run
          // bridge, inside 3 x the ~1.5 pt measured stroke.
          ..drawLinePt(100, 100, 118, 100, 1.5, _ink)
          ..drawLinePt(122, 100, 140, 100, 1.5, _ink);
    final FormFieldMask mask = _build(page);
    final FormFieldDetection detection = FormFieldDetector.detect(mask);

    expect(
      mask.regions.where(
        (MaskRegion region) => region.surface == FieldSurface.openFrame,
      ),
      hasLength(1),
    );
    expect(detection.fields, hasLength(1));
    final FormFieldCandidate field = detection.fields.single;
    expect(field.surface, FieldSurface.openFrame);
    expect(field.rect.x, closeTo(101.5, 2.5));
    expect(field.rect.y, closeTo(101.5, 2.5));
    expect(field.rect.width, closeTo(37, 3));
    expect(field.rect.height, closeTo(37, 3));
  });

  test('the dropout tolerance follows the measured stroke, not a constant', () {
    final SyntheticFormPage page =
        SyntheticFormPage(dpi: 200, background: _white)
          ..drawLinePt(100, 100, 100, 140, 1.5, _ink)
          ..drawLinePt(140, 100, 140, 140, 1.5, _ink)
          ..drawLinePt(100, 140, 140, 140, 1.5, _ink)
          // A 4 pt gap is inside 3 x the ~1.5 pt measured stroke.
          ..drawLinePt(100, 100, 118, 100, 1.5, _ink)
          ..drawLinePt(122, 100, 140, 100, 1.5, _ink);
    final FormFieldDetection tolerant = _detect(page);
    expect(
      tolerant.fields.where(
        (FormFieldCandidate field) => field.surface == FieldSurface.openFrame,
      ),
      hasLength(1),
    );
    // Tightening the search window below the measured-stroke multiple rejects
    // the same page: the tolerance is a measurement, not a fixture constant.
    final FormFieldDetection strict = _detect(
      page,
      config: const FormFieldMaskConfig(
        openFrameReconstruction: true,
        openFrameMaxGapStrokeFactor: 1.0,
      ),
    );
    expect(
      strict.fields.where(
        (FormFieldCandidate field) => field.surface == FieldSurface.openFrame,
      ),
      isEmpty,
    );
  });

  test('a decorative page-sized U-shape is not a field', () {
    final SyntheticFormPage page =
        SyntheticFormPage(dpi: 150, background: _white)
          ..drawLinePt(50, 50, 50, 750, 1.5, _ink)
          ..drawLinePt(550, 50, 550, 750, 1.5, _ink)
          ..drawLinePt(50, 750, 550, 750, 1.5, _ink);
    final FormFieldDetection detection = _detect(page);

    expect(detection.fields, isEmpty);
  });

  test('a scaled glyph counter is not an open frame', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 150,
      background: _white,
    )..strokeEllipsePt(300, 200, 8, 12, 2.2, _ink);
    final FormFieldDetection detection = _detect(page);

    expect(detection.fields, isEmpty);
  });

  test(
    'surface provenance is recorded for photometric and underline fields',
    () {
      final SyntheticFormPage coloured = SyntheticFormPage(
        dpi: 150,
        background: <int>[196, 157, 86],
      )..fillRectPt(190, 148, 300, 18, _white);
      expect(_detect(coloured).fields.single.surface, FieldSurface.photometric);

      final SyntheticFormPage ruled = SyntheticFormPage(
        dpi: 150,
        background: _white,
      )..drawLinePt(190, 166, 490, 166, 2, _ink);
      expect(_detect(ruled).fields.single.surface, FieldSurface.underlineBand);
    },
  );

  test('equal bytes produce an equal mask and detection', () {
    final SyntheticFormPage page = _openFrame();
    final FormFieldMask first = _build(page);
    final FormFieldMask second = _build(page);
    final FormFieldDetection firstDetection = FormFieldDetector.detect(first);
    final FormFieldDetection secondDetection = FormFieldDetector.detect(second);

    expect(first.fingerprint, second.fingerprint);
    expect(first.pixels, orderedEquals(second.pixels));
    expect(
      firstDetection.toJson().toString(),
      secondDetection.toJson().toString(),
    );
  });

  test(
    'enabled reconstruction never shifts a committed fixture candidate',
    () async {
      for (final String fixtureId in <String>['sf-001', 'sf-006']) {
        for (int pageIndex = 0; pageIndex < 2; pageIndex++) {
          final FormFixtureRaster raster = await loadFormFixtureRaster(
            fixtureId,
            pageIndex,
          );
          final FormFieldMask baselineMask = FormFieldMaskBuilder.build(
            rgba: raster.rgba,
            widthPx: raster.widthPx,
            heightPx: raster.heightPx,
            pageWidthPt: formFixturePageWidthPt,
            pageHeightPt: formFixturePageHeightPt,
            pageIndex: pageIndex,
          );
          final FormFieldMask enabledMask = FormFieldMaskBuilder.build(
            rgba: raster.rgba,
            widthPx: raster.widthPx,
            heightPx: raster.heightPx,
            pageWidthPt: formFixturePageWidthPt,
            pageHeightPt: formFixturePageHeightPt,
            pageIndex: pageIndex,
            config: _reconstruction,
          );
          final FormFieldDetection baseline = FormFieldDetector.detect(
            baselineMask,
          );
          final FormFieldDetection enabled = FormFieldDetector.detect(
            enabledMask,
          );
          for (final FormFieldCandidate field in baseline.fields) {
            final Iterable<FormFieldCandidate> matches = enabled.fields.where(
              (FormFieldCandidate candidate) =>
                  candidate.rect == field.rect && candidate.kind == field.kind,
            );
            expect(
              matches,
              isNotEmpty,
              reason:
                  '$fixtureId/$pageIndex loses or moves ${field.id} '
                  '(${field.rect}) when reconstruction is enabled',
            );
          }
        }
      }
    },
  );
}

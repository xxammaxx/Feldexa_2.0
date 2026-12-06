// FEX-DE-SCAN-QUALITY host tests: the production mask and detector under
// realistic scan conditions.
//
// Every scenario is a deterministic synthetic page rendered at a real scan
// resolution, optionally rotated, sheared, unevenly lit, vignetted, shadowed,
// broken by dropout or JPEG-compressed. The ground-truth field rectangles are
// mapped with exactly the transform applied to the raster, and the frozen
// greedy one-to-one rule (IoU >= 0.5) scores the detector output.
//
// These synthetic transforms complement the committed-fixture and real-scan
// tests; they are not a substitute for real scans. They pin that geometric
// and text evidence still separate under a controlled distortion, and they
// record the measured tolerance envelope in the task report.
//
// Rotation is not deskewed: the mask contract assigns page rotation to the
// renderer, so detector boxes under rotation are axis-aligned envelopes of the
// rotated field. The tolerance below is measured against those envelopes.

@TestOn('vm')
// ignore_for_file: avoid_print
library;

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:flutter_test/flutter_test.dart';

import 'support/scan_degradation.dart';
import 'support/synthetic_form_page.dart';

const List<int> _ocher = <int>[196, 157, 86];
const List<int> _navy = <int>[25, 35, 90];
const List<int> _green = <int>[44, 110, 74];
const List<int> _white = <int>[255, 255, 255];
const List<int> _ink = <int>[28, 28, 28];
const List<int> _paper = <int>[250, 250, 250];

/// One synthetic page and its declared field/label rectangles in points.
final class Scene {
  const Scene({required this.page, required this.fields, required this.labels});

  final SyntheticFormPage page;
  final List<DisplayRect> fields;
  final List<DisplayRect> labels;
}

void _labelRun(SyntheticFormPage page, double x, double y) {
  for (int i = 0; i < 6; i++) {
    page.fillRectPt(x + i * 10, y, 8, 8, _ink);
  }
}

/// Five declared fields on a coloured form: four text fields (one framed, one
/// large) and one checkbox, each with a printed label run on its left.
Scene colouredScene(
  int dpi, {
  List<int> background = _ocher,
  List<int> fieldColour = _white,
}) {
  final SyntheticFormPage page = SyntheticFormPage(
    dpi: dpi,
    background: background,
  );
  final List<DisplayRect> fields = <DisplayRect>[
    DisplayRect(x: 200, y: 120, width: 300, height: 18),
    DisplayRect(x: 200, y: 176, width: 300, height: 18),
    DisplayRect(x: 200, y: 232, width: 120, height: 18),
    DisplayRect(x: 200, y: 290, width: 300, height: 60),
    DisplayRect(x: 200, y: 380, width: 12, height: 12),
  ];
  final List<DisplayRect> labels = <DisplayRect>[];
  for (final DisplayRect field in fields) {
    _labelRun(page, 60, field.y + 5);
    labels.add(DisplayRect(x: 60, y: field.y + 5, width: 58, height: 8));
  }
  for (final DisplayRect field in fields) {
    page.fillRectPt(field.x, field.y, field.width, field.height, fieldColour);
  }
  page.strokeRectPt(200, 176, 300, 18, 1.2, _ink);
  return Scene(page: page, fields: fields, labels: labels);
}

/// Five declared fields on a monochrome page: two underline bands, one framed
/// box and one framed checkbox, each with a printed label run on its left.
Scene structuralScene(
  int dpi, {
  double lineThickness = 1.2,
  List<int> lineColour = _ink,
}) {
  final SyntheticFormPage page = SyntheticFormPage(
    dpi: dpi,
    background: _paper,
  );
  page.drawLinePt(200, 138, 500, 138, lineThickness, lineColour);
  page.drawLinePt(200, 200, 500, 200, lineThickness, lineColour);
  page.strokeRectPt(200, 240, 300, 40, lineThickness, lineColour);
  page.strokeRectPt(200, 320, 10, 10, lineThickness, lineColour);
  _labelRun(page, 60, 120);
  _labelRun(page, 60, 182);
  _labelRun(page, 60, 250);
  _labelRun(page, 60, 322);
  return Scene(
    page: page,
    fields: <DisplayRect>[
      DisplayRect(x: 200, y: 114, width: 300, height: 24),
      DisplayRect(x: 200, y: 176, width: 300, height: 24),
      DisplayRect(x: 201, y: 241, width: 298, height: 38),
      DisplayRect(x: 201, y: 321, width: 8, height: 8),
    ],
    labels: <DisplayRect>[
      DisplayRect(x: 60, y: 120, width: 58, height: 8),
      DisplayRect(x: 60, y: 182, width: 58, height: 8),
      DisplayRect(x: 60, y: 250, width: 58, height: 8),
      DisplayRect(x: 60, y: 322, width: 58, height: 8),
    ],
  );
}

/// A 300 x 100 pt frame crossed by five solid printed bars that are
/// 4-connected to the left stroke. The bars are printed content, not frame
/// material, so the border-sliver rule must not discount them into an empty
/// field.
Scene printedBarsTouchingFrameScene(int dpi) {
  final SyntheticFormPage page = SyntheticFormPage(
    dpi: dpi,
    background: _paper,
  );
  page.strokeRectPt(200, 200, 300, 100, 1.2, _ink);
  for (final double y in <double>[210, 230, 250, 270, 290]) {
    page.fillRectPt(201, y, 149, 6, _ink);
  }
  return Scene(
    page: page,
    fields: const <DisplayRect>[],
    labels: const <DisplayRect>[],
  );
}

/// Ten rows of solid glyph blocks touching the left stroke of a frame. The
/// blocks are thick printed ink; they must keep the interior-ink gate closed.
Scene printedTextTouchingFrameScene(int dpi) {
  final SyntheticFormPage page = SyntheticFormPage(
    dpi: dpi,
    background: _paper,
  );
  page.strokeRectPt(200, 200, 300, 100, 1.2, _ink);
  for (int row = 0; row < 10; row++) {
    for (int i = 0; i < 6; i++) {
      page.fillRectPt(201 + i * 10, 205 + row * 9, 8, 8, _ink);
    }
  }
  return Scene(
    page: page,
    fields: const <DisplayRect>[],
    labels: const <DisplayRect>[],
  );
}

/// Overwrites a raster rectangle with paper colour (used to cut an exact
/// pixel dropout into a printed rule).
void _clearPaperPixels(
  SyntheticFormPage page,
  int leftPx,
  int topPx,
  int widthPx,
  int heightPx,
) {
  for (int y = topPx; y < topPx + heightPx; y++) {
    for (int x = leftPx; x < leftPx + widthPx; x++) {
      page.setPixel(x, y, _paper);
    }
  }
}

FormFieldMask _mask(SyntheticFormPage page) => FormFieldMaskBuilder.build(
  rgba: page.rgba,
  widthPx: page.widthPx,
  heightPx: page.heightPx,
  pageWidthPt: page.pageWidthPt,
  pageHeightPt: page.pageHeightPt,
  pageIndex: 0,
);

FormFieldDetection _detect(SyntheticFormPage page) =>
    FormFieldDetector.detect(_mask(page));

List<DisplayRect> _detected(SyntheticFormPage page) =>
    _detect(page).fields.map((FormFieldCandidate field) => field.rect).toList();

ScanQualityScore _score(
  Scene scene,
  SyntheticFormPage page, {
  PageTransform? transform,
}) {
  final List<DisplayRect> groundTruth = transform == null
      ? scene.fields
      : scene.fields
            .map(
              (DisplayRect rect) => transformedEnvelope(
                rect,
                transform,
                pageWidthPt: page.pageWidthPt,
                pageHeightPt: page.pageHeightPt,
              ),
            )
            .toList();
  return scoreScan(groundTruth: groundTruth, detected: _detected(page));
}

/// Asserts that every declared field survived with the measured tolerance,
/// that no new field appeared, and that the printed labels still carry ink.
void _expectSeparated(
  String reason,
  Scene scene,
  SyntheticFormPage page, {
  PageTransform? transform,
  required double minimumIou,
  required double maximumCenterOffsetPt,
  int minimumLabelInkHits = 3,
}) {
  final FormFieldMask mask = _mask(page);
  final FormFieldDetection detection = FormFieldDetector.detect(mask);
  final ScanQualityScore score = _score(scene, page, transform: transform);
  expect(score.falseNegatives, 0, reason: '$reason: a declared field was lost');
  expect(score.falsePositives, 0, reason: '$reason: a new field appeared');
  expect(
    detection.fields,
    hasLength(scene.fields.length),
    reason: '$reason: field count',
  );
  expect(
    score.minimumIou,
    greaterThanOrEqualTo(minimumIou),
    reason: '$reason: lowest matched IoU',
  );
  expect(
    score.maximumCenterOffsetPt,
    lessThanOrEqualTo(maximumCenterOffsetPt),
    reason: '$reason: largest centre offset',
  );
  for (final DisplayRect label in scene.labels) {
    final DisplayRect box = transform == null
        ? label
        : transformedEnvelope(
            label,
            transform,
            pageWidthPt: page.pageWidthPt,
            pageHeightPt: page.pageHeightPt,
          );
    expect(
      _inkHits(mask, box),
      greaterThanOrEqualTo(minimumLabelInkHits),
      reason: '$reason: printed label destroyed',
    );
    expect(
      mask.isFieldPixel(
        page.pixelX(box.x + box.width / 2),
        page.pixelY(box.y + box.height / 2),
      ),
      isFalse,
      reason: '$reason: a label centre became a field',
    );
  }
}

/// Samples the six glyph-block centres of a label run and counts ink hits.
int _inkHits(FormFieldMask mask, DisplayRect box) {
  int hits = 0;
  for (int i = 0; i < 6; i++) {
    final double x = box.x + i * 10 + 4;
    final double y = box.y + 4;
    if (mask.inkPixels[(y / mask.pageHeightPt * mask.heightPx).floor().clamp(
                  0,
                  mask.heightPx - 1,
                ) *
                mask.widthPx +
            (x / mask.pageWidthPt * mask.widthPx).floor().clamp(
              0,
              mask.widthPx - 1,
            )] !=
        0) {
      hits++;
    }
  }
  return hits;
}

void main() {
  test('150/200/300 dpi: one coloured form, one mask, five stable fields', () {
    for (final int dpi in <int>[150, 200, 300]) {
      final Scene scene = colouredScene(dpi);
      final FormFieldDetection detection = _detect(scene.page);
      expect(
        detection.fields.map((FormFieldCandidate f) => f.kind).toList(),
        <FormFieldKind>[
          FormFieldKind.text,
          FormFieldKind.text,
          FormFieldKind.text,
          FormFieldKind.text,
          FormFieldKind.checkbox,
        ],
        reason: '$dpi dpi kinds',
      );
      _expectSeparated(
        '$dpi dpi',
        scene,
        scene.page,
        minimumIou: 0.85,
        maximumCenterOffsetPt: 1.0,
      );
    }
  });

  test('ocher, navy and green form backgrounds use the same separation', () {
    for (final List<int> background in <List<int>>[_ocher, _navy, _green]) {
      final Scene scene = colouredScene(200, background: background);
      _expectSeparated(
        'background ${background.join("-")}',
        scene,
        scene.page,
        minimumIou: 0.85,
        maximumCenterOffsetPt: 1.0,
      );
    }
  });

  test('rotation +/-1 and +/-3 degrees keeps all fields separable', () {
    for (final double degrees in <double>[-3, -1, 1, 3]) {
      final Scene scene = colouredScene(200);
      final PageTransform transform = rotation(degrees);
      final SyntheticFormPage warped = warpPage(
        scene.page,
        transform,
        fill: _ocher,
      );
      _expectSeparated(
        '$degrees degrees',
        scene,
        warped,
        transform: transform,
        minimumIou: 0.85,
        maximumCenterOffsetPt: 2,
      );
    }
  });

  test('shear and perspective keep all fields separable', () {
    final List<PageTransform> warps = <PageTransform>[
      const ShearTransform(shearX: 0.02, shearY: 0),
      const ShearTransform(shearX: 0.035, shearY: 0.01),
      const PerspectiveTransform(topScale: 0.98, bottomScale: 1.02),
      CombinedTransform(<PageTransform>[
        rotation(1.5),
        const ShearTransform(shearX: 0.02, shearY: 0),
      ]),
    ];
    for (int i = 0; i < warps.length; i++) {
      final Scene scene = colouredScene(200);
      final SyntheticFormPage warped = warpPage(
        scene.page,
        warps[i],
        fill: _ocher,
      );
      _expectSeparated(
        'warp $i',
        scene,
        warped,
        transform: warps[i],
        minimumIou: 0.8,
        maximumCenterOffsetPt: 2.5,
      );
    }
  });

  test('uneven illumination, vignetting and shadows keep the fields', () {
    final List<(String, double Function(double, double))> lights =
        <(String, double Function(double, double))>[
          ('gradient', linearGradient()),
          ('vignette', vignette()),
          ('shadow-gain-0.75', shadowBand(gain: 0.75)),
          ('shadow-gain-0.60', shadowBand(gain: 0.60)),
          ('shadow-gain-0.50', shadowBand(gain: 0.50)),
          (
            'gradient+vignette',
            multiplyGains(<double Function(double, double)>[
              linearGradient(left: 0.8, right: 1.15),
              vignette(strength: 0.25),
            ]),
          ),
        ];
    for (final (String name, double Function(double, double) light) in lights) {
      final Scene scene = colouredScene(200);
      _expectSeparated(
        name,
        scene,
        withIllumination(scene.page, light),
        minimumIou: 0.85,
        maximumCenterOffsetPt: 1.5,
      );
    }
  });

  test('monochrome structure survives at 150 and 200 dpi', () {
    for (final int dpi in <int>[150, 200]) {
      final Scene scene = structuralScene(dpi);
      _expectSeparated(
        'monochrome $dpi dpi',
        scene,
        scene.page,
        minimumIou: 0.8,
        maximumCenterOffsetPt: 2,
      );
    }
  });

  test('8 % raster dropout keeps every structural field', () {
    final Scene scene = structuralScene(200);
    _expectSeparated(
      'dropout 0.08',
      scene,
      withDropout(scene.page, background: _paper, blockFraction: 0.08),
      minimumIou: 0.8,
      maximumCenterOffsetPt: 2,
      minimumLabelInkHits: 2,
    );
  });

  test('12 % dropout keeps rules and the framed box; 8 pt checkbox is lost', () {
    // Measured envelope: at 12 % random dropout the two rules merge back to one
    // component each and the 300 x 40 pt framed box survives; the 8 pt checkbox
    // loses too much of its 1.2 pt frame and is not reconstructed
    // (`openFrameReconstruction` stays off by default).
    final Scene full = structuralScene(200);
    final Scene withoutCheckbox = Scene(
      page: full.page,
      fields: full.fields.sublist(0, 3),
      labels: full.labels.sublist(0, 3),
    );
    _expectSeparated(
      'dropout 0.12',
      withoutCheckbox,
      withDropout(full.page, background: _paper, blockFraction: 0.12),
      minimumIou: 0.8,
      maximumCenterOffsetPt: 2,
      minimumLabelInkHits: 2,
    );
  });

  test('faded 120 grey rules on 250 paper still carry every field', () {
    final Scene scene = structuralScene(200, lineColour: <int>[120, 120, 120]);
    _expectSeparated(
      'faded grey rules',
      scene,
      scene.page,
      minimumIou: 0.8,
      maximumCenterOffsetPt: 2,
    );
  });

  test('JPEG quality 70 and 40 preserve colour and monochrome fields', () {
    for (final int quality in <int>[70, 40]) {
      final Scene colour = colouredScene(200);
      _expectSeparated(
        'jpeg colour $quality',
        colour,
        jpegRoundTrip(colour.page, quality: quality),
        minimumIou: 0.85,
        maximumCenterOffsetPt: 1.5,
        minimumLabelInkHits: 2,
      );
      final Scene mono = structuralScene(200);
      _expectSeparated(
        'jpeg monochrome $quality',
        mono,
        jpegRoundTrip(mono.page, quality: quality),
        minimumIou: 0.8,
        maximumCenterOffsetPt: 2,
        minimumLabelInkHits: 2,
      );
    }
  });

  test('contrast 1.3:1 and above separates every field', () {
    for (final double ratio in <double>[1.3, 1.6, 2.2]) {
      final List<int> background = <int>[180, 180, 180];
      final List<int> fieldColour = greyForContrast(background, ratio);
      final Scene scene = colouredScene(
        200,
        background: background,
        fieldColour: fieldColour,
      );
      _expectSeparated(
        'contrast ${contrastRatio(background, fieldColour).toStringAsFixed(2)}:1',
        scene,
        scene.page,
        minimumIou: 0.85,
        maximumCenterOffsetPt: 1.5,
      );
    }
    for (final double blend in <double>[0.5, 0.7, 0.9]) {
      final List<int> fieldColour = blendToWhite(_ocher, blend);
      final Scene scene = colouredScene(200, fieldColour: fieldColour);
      _expectSeparated(
        'ocher blend ${contrastRatio(_ocher, fieldColour).toStringAsFixed(2)}:1',
        scene,
        scene.page,
        minimumIou: 0.85,
        maximumCenterOffsetPt: 1.5,
      );
    }
  });

  test('below the photometric floor no field is invented', () {
    final List<int> background = <int>[180, 180, 180];
    final List<int> fieldColour = greyForContrast(background, 1.1);
    final Scene scene = colouredScene(
      200,
      background: background,
      fieldColour: fieldColour,
    );
    final ScanQualityScore score = _score(scene, scene.page);
    expect(
      score.falsePositives,
      0,
      reason: 'below-threshold contrast must not invent a field',
    );
    expect(
      _detect(scene.page).fields.length,
      lessThanOrEqualTo(scene.fields.length),
      reason: 'no more candidates than declared fields',
    );
  });

  test('printed bars touching a frame are not a new field', () {
    for (final int dpi in <int>[150, 200, 300]) {
      final Scene scene = printedBarsTouchingFrameScene(dpi);
      expect(
        _detect(scene.page).fields,
        isEmpty,
        reason: '$dpi dpi: solid printed bars touching the frame',
      );
    }
  });

  test('printed text touching a frame is not a new field', () {
    for (final int dpi in <int>[150, 200, 300]) {
      final Scene scene = printedTextTouchingFrameScene(dpi);
      expect(
        _detect(scene.page).fields,
        isEmpty,
        reason: '$dpi dpi: printed glyph blocks touching the frame',
      );
    }
  });

  test('+1 degree framed field stays accepted under the sliver rule', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: _paper,
    );
    page.strokeRectPt(200, 240, 300, 40, 1.2, _ink);
    final PageTransform transform = rotation(1);
    final SyntheticFormPage warped = warpPage(page, transform, fill: _paper);
    final DisplayRect groundTruth = transformedEnvelope(
      DisplayRect(x: 201, y: 241, width: 298, height: 38),
      transform,
      pageWidthPt: page.pageWidthPt,
      pageHeightPt: page.pageHeightPt,
    );
    final List<DisplayRect> detected = _detected(warped);
    expect(detected, hasLength(1), reason: '+1 degree framed field');
    final ScanQualityScore score = scoreScan(
      groundTruth: <DisplayRect>[groundTruth],
      detected: detected,
    );
    expect(score.falseNegatives, 0, reason: '+1 degree framed field lost');
    expect(score.falsePositives, 0, reason: '+1 degree extra field');
    expect(
      score.minimumIou,
      greaterThanOrEqualTo(0.9),
      reason: '+1 degree framed field IoU',
    );
    expect(
      score.maximumCenterOffsetPt,
      lessThanOrEqualTo(2),
      reason: '+1 degree framed field centre',
    );
  });

  test('3-4 px centre dropout keeps the underline field', () {
    for (final (int dpi, int gapPx) in <(int, int)>[(150, 3), (300, 4)]) {
      final SyntheticFormPage page = SyntheticFormPage(
        dpi: dpi,
        background: _paper,
      );
      page.drawLinePt(200, 138, 500, 138, 1.2, _ink);
      final int gapLeft = page.pixelX(350) - gapPx ~/ 2;
      final int lineTop = page.pixelY(138) - 2;
      _clearPaperPixels(page, gapLeft, lineTop, gapPx, 5);
      final Scene scene = Scene(
        page: page,
        fields: <DisplayRect>[
          DisplayRect(x: 200, y: 114, width: 300, height: 24),
        ],
        labels: const <DisplayRect>[],
      );
      final FormFieldDetection detection = _detect(page);
      expect(
        detection.fields,
        hasLength(1),
        reason: '$dpi dpi: $gapPx px centre gap',
      );
      final ScanQualityScore score = _score(scene, page);
      expect(score.falseNegatives, 0, reason: '$dpi dpi: gap lost a field');
      expect(score.falsePositives, 0, reason: '$dpi dpi: gap added a field');
      expect(
        score.minimumIou,
        greaterThanOrEqualTo(0.95),
        reason: '$dpi dpi: gap field IoU',
      );
      expect(
        score.maximumCenterOffsetPt,
        lessThanOrEqualTo(1),
        reason: '$dpi dpi: gap field centre',
      );
    }
  });

  test('detection and mask output are deterministic under degradation', () {
    final Scene scene = colouredScene(200);
    final SyntheticFormPage degraded = jpegRoundTrip(
      withIllumination(scene.page, shadowBand(gain: 0.8)),
      quality: 60,
    );
    final FormFieldMask first = _mask(degraded);
    final FormFieldMask second = _mask(degraded);
    expect(first.fingerprint, second.fingerprint);
    expect(first.pixels, orderedEquals(second.pixels));
    expect(
      FormFieldDetector.detect(first).toJson().toString(),
      FormFieldDetector.detect(second).toJson().toString(),
    );
  });
}

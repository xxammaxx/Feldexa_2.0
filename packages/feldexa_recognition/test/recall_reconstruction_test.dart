// Post-OCR recall reconstruction stage tests.
//
// RED first, then GREEN: every case below failed to compile before
// `FieldRecallReconstruction` existed, and the negatives pin the fail-closed
// and suppression behavior. Synthetic pages only; no product fixture, scorer,
// ground truth or threshold is read.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';
import 'package:feldexa_recognition/src/raster.dart' show rasterScale;
import 'package:feldexa_recognition/src/recall_reconstruction.dart';
import 'package:flutter_test/flutter_test.dart';

const double _pageWidthPt = 300;
const double _pageHeightPt = 200;

/// A white RGBA page with black ink drawing helpers.
final class _Page {
  _Page()
    : widthPx = (_pageWidthPt * rasterScale).round(),
      heightPx = (_pageHeightPt * rasterScale).round() {
    rgba = Uint8List(widthPx * heightPx * 4)
      ..fillRange(0, widthPx * heightPx * 4, 255);
  }

  final int widthPx;
  final int heightPx;
  late final Uint8List rgba;

  double get scaleX => widthPx / _pageWidthPt;
  double get scaleY => heightPx / _pageHeightPt;

  int _px(double pt, double scale) => (pt * scale).round();

  void blackRect(DisplayRect rect) {
    final int left = _px(rect.x, scaleX);
    final int top = _px(rect.y, scaleY);
    final int right = _px(rect.x + rect.width, scaleX);
    final int bottom = _px(rect.y + rect.height, scaleY);
    for (int y = math.max(0, top); y < math.min(heightPx, bottom); y++) {
      for (int x = math.max(0, left); x < math.min(widthPx, right); x++) {
        final int offset = (y * widthPx + x) * 4;
        rgba[offset] = 0;
        rgba[offset + 1] = 0;
        rgba[offset + 2] = 0;
        rgba[offset + 3] = 255;
      }
    }
  }

  void frame(DisplayRect rect, {double strokePt = 0.72}) {
    final double s = strokePt;
    blackRect(DisplayRect(x: rect.x, y: rect.y, width: rect.width, height: s));
    blackRect(
      DisplayRect(
        x: rect.x,
        y: rect.y + rect.height - s,
        width: rect.width,
        height: s,
      ),
    );
    blackRect(DisplayRect(x: rect.x, y: rect.y, width: s, height: rect.height));
    blackRect(
      DisplayRect(
        x: rect.x + rect.width - s,
        y: rect.y,
        width: s,
        height: rect.height,
      ),
    );
  }

  List<FormFieldCandidate> detectInventory() {
    final FormFieldMask mask = FormFieldMaskBuilder.build(
      rgba: rgba,
      widthPx: widthPx,
      heightPx: heightPx,
      pageWidthPt: _pageWidthPt,
      pageHeightPt: _pageHeightPt,
      pageIndex: 0,
    );
    return FormFieldDetector.detect(mask).fields;
  }
}

/// A framed cell with a printed caption bar near its top.
void _frameCell(
  _Page page,
  DisplayRect cell, {
  required double captionTopPt,
  required double captionHeightPt,
  double captionInsetPt = 8,
}) {
  page.frame(cell);
  page.blackRect(
    DisplayRect(
      x: cell.x + captionInsetPt,
      y: cell.y + captionTopPt,
      width: cell.width - 2 * captionInsetPt,
      height: captionHeightPt,
    ),
  );
}

LabelObservation _label(
  String text,
  double x,
  double y, {
  double width = 60,
  double height = 7,
  List<LabelWord> words = const <LabelWord>[],
}) {
  return LabelObservation(
    text: text,
    rect: DisplayRect(x: x, y: y, width: width, height: height),
    ocrConfidence: 0.95,
    words: words,
  );
}

RecallReconstructionResult _run(
  _Page page, {
  List<LabelObservation> labels = const <LabelObservation>[],
  List<FormFieldCandidate> inventory = const <FormFieldCandidate>[],
  bool ocrUsed = true,
}) {
  return FieldRecallReconstruction.reconstruct(
    pageIndex: 0,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
    rgba: page.rgba,
    width: page.widthPx,
    height: page.heightPx,
    candidates: inventory,
    labels: labels,
    ocrUsed: ocrUsed,
    pageContrastLow: false,
  );
}

FormFieldCandidate _standIn(String id, DisplayRect rect) {
  return FormFieldCandidate.reconstructed(
    id: id,
    pageIndex: 0,
    rect: rect,
    normalizedRect: rect,
    surface: FieldSurface.reconstructedTableCell,
    reconstruction: ReconstructionCandidateEvidence(
      source: 'test-stand-in',
      surface: 'table_cell',
      cellRect: rect,
      cellHeightPt: rect.height,
      bandHeightPt: rect.height,
      blankRatio: 1,
      bandInkFraction: 0,
      captionBlockId: null,
      captionText: null,
      captionRole: 'none',
      bandLineRatio: null,
      accepted: false,
      gateReason: 'none',
    ),
  );
}

void main() {
  test(
    'framed cell with printed caption and blank band yields one candidate',
    () {
      final _Page page = _Page();
      final DisplayRect cell = DisplayRect(
        x: 50,
        y: 40,
        width: 200,
        height: 40,
      );
      _frameCell(page, cell, captionTopPt: 4, captionHeightPt: 4);
      final RecallReconstructionResult result = _run(
        page,
        labels: <LabelObservation>[_label('Name', 60, 41)],
      );
      expect(result.reconstructed, hasLength(1));
      final FormFieldCandidate candidate = result.reconstructed.single;
      expect(candidate.id, 'r_p0_0001');
      expect(candidate.kind, FormFieldKind.text);
      expect(candidate.confidence, 0.5);
      expect(candidate.uncertain, isTrue);
      expect(candidate.surface, FieldSurface.reconstructedMultiline);
      expect(candidate.evidence, FormFieldCandidateEvidence.reconstructed);
      expect(
        candidate.rect,
        DisplayRect(x: 53.0, y: 47.875, width: 194.0, height: 29.125),
      );
      expect(candidate.reconstruction?.source, 'post-ocr-reconstruction');
      expect(candidate.reconstruction?.captionRole, 'header');
      expect(candidate.reconstruction?.gateReason, 'header');
      expect(candidate.reconstruction?.accepted, isTrue);
    },
  );

  test('inventory ids, rects, kinds and order are preserved', () {
    final _Page page = _Page();
    final DisplayRect cell = DisplayRect(x: 50, y: 40, width: 200, height: 40);
    _frameCell(page, cell, captionTopPt: 4, captionHeightPt: 4);
    final List<FormFieldCandidate> inventory = page.detectInventory();
    final RecallReconstructionResult result = _run(
      page,
      labels: <LabelObservation>[_label('Name', 60, 41)],
      inventory: inventory,
    );
    expect(result.candidates.length, greaterThanOrEqualTo(inventory.length));
    for (int index = 0; index < inventory.length; index++) {
      expect(identical(result.candidates[index], inventory[index]), isTrue);
    }
    final List<String> outputIds = result.candidates
        .take(inventory.length)
        .map((FormFieldCandidate item) => item.id)
        .toList();
    expect(
      outputIds,
      inventory.map((FormFieldCandidate item) => item.id).toList(),
    );
  });

  test('single-word header over a tall band is suppressed', () {
    final _Page page = _Page();
    final DisplayRect cell = DisplayRect(x: 50, y: 20, width: 200, height: 150);
    _frameCell(page, cell, captionTopPt: 4, captionHeightPt: 4);
    final RecallReconstructionResult result = _run(
      page,
      labels: <LabelObservation>[_label('Name', 60, 21)],
    );
    expect(result.reconstructed, isEmpty);
    expect(
      result.evidence.suppressed.map((RecallSuppression item) => item.reason),
      contains('role-gate'),
    );
  });

  test('multi-word header over the same tall band is kept', () {
    final _Page page = _Page();
    final DisplayRect cell = DisplayRect(x: 50, y: 20, width: 200, height: 150);
    _frameCell(page, cell, captionTopPt: 4, captionHeightPt: 4);
    final RecallReconstructionResult result = _run(
      page,
      labels: <LabelObservation>[_label('Name und Vorname', 60, 21)],
    );
    expect(result.reconstructed, hasLength(1));
    expect(result.reconstructed.single.reconstruction?.captionRole, 'header');
    expect(result.reconstructed.single.reconstruction?.gateReason, 'header');
  });

  test('pure unit annotation is kept as unit evidence', () {
    final _Page page = _Page();
    final DisplayRect cell = DisplayRect(x: 50, y: 40, width: 200, height: 40);
    _frameCell(page, cell, captionTopPt: 4, captionHeightPt: 4);
    final RecallReconstructionResult result = _run(
      page,
      labels: <LabelObservation>[_label('Euro', 200, 41)],
    );
    expect(result.reconstructed, hasLength(1));
    expect(
      result.reconstructed.single.reconstruction?.gateReason,
      'unit-evidence',
    );
    expect(result.reconstructed.single.reconstruction?.captionRole, 'unit');
  });

  test('instruction caption is kept', () {
    final _Page page = _Page();
    final DisplayRect cell = DisplayRect(x: 50, y: 40, width: 200, height: 40);
    _frameCell(page, cell, captionTopPt: 4, captionHeightPt: 4);
    final RecallReconstructionResult result = _run(
      page,
      labels: <LabelObservation>[
        _label(
          'Wenn ja Anschrift Strasse Hausnummer Postleitzahl Ort und Land',
          55,
          41,
          width: 140,
        ),
      ],
    );
    expect(result.reconstructed, hasLength(1));
    expect(
      result.reconstructed.single.reconstruction?.captionRole,
      'instruction',
    );
  });

  test('no caption block suppresses the band', () {
    final _Page page = _Page();
    final DisplayRect cell = DisplayRect(x: 50, y: 40, width: 200, height: 40);
    _frameCell(page, cell, captionTopPt: 4, captionHeightPt: 4);
    final RecallReconstructionResult result = _run(
      page,
      labels: <LabelObservation>[_label('Name', 260, 10)],
    );
    expect(result.reconstructed, isEmpty);
    expect(
      result.evidence.suppressed.map((RecallSuppression item) => item.reason),
      contains('no-caption'),
    );
  });

  test('inventory containment suppresses the band', () {
    final _Page page = _Page();
    final DisplayRect cell = DisplayRect(x: 50, y: 40, width: 200, height: 40);
    _frameCell(page, cell, captionTopPt: 4, captionHeightPt: 4);
    final RecallReconstructionResult result = _run(
      page,
      labels: <LabelObservation>[_label('Name', 60, 41)],
      inventory: <FormFieldCandidate>[_standIn('f_p0_0001', cell)],
    );
    expect(result.reconstructed, isEmpty);
    expect(
      result.evidence.suppressed.map((RecallSuppression item) => item.reason),
      contains('inventory-overlap'),
    );
  });

  test('inventory checkbox centre inside the band suppresses it', () {
    final _Page page = _Page();
    final DisplayRect cell = DisplayRect(x: 50, y: 40, width: 200, height: 40);
    _frameCell(page, cell, captionTopPt: 4, captionHeightPt: 4);
    // The band geometry is deterministic; place a partially overlapping
    // checkbox so its centre is inside the band but most of it is outside.
    final RecallReconstructionResult baseline = _run(
      page,
      labels: <LabelObservation>[_label('Name', 60, 41)],
    );
    final DisplayRect band = baseline.reconstructed.single.rect;
    final _Page checkboxPage = _Page();
    checkboxPage.frame(
      DisplayRect(
        x: band.x + band.width / 2 - 7,
        y: band.y + 1 - 7,
        width: 14,
        height: 14,
      ),
      strokePt: 1,
    );
    final List<FormFieldCandidate> checkboxes = checkboxPage
        .detectInventory()
        .where((FormFieldCandidate item) => item.kind == FormFieldKind.checkbox)
        .toList();
    expect(checkboxes, isNotEmpty);
    final RecallReconstructionResult result = _run(
      page,
      labels: <LabelObservation>[_label('Name', 60, 41)],
      inventory: checkboxes,
    );
    expect(result.reconstructed, isEmpty);
    expect(
      result.evidence.suppressed.map((RecallSuppression item) => item.reason),
      contains('checkbox-contained'),
    );
  });

  test('two reconstructed bands at IoU >= 0.5 keep one', () {
    final _Page page = _Page();
    final DisplayRect outer = DisplayRect(
      x: 50,
      y: 30,
      width: 200,
      height: 130,
    );
    final DisplayRect inner = DisplayRect(
      x: 60,
      y: 40,
      width: 180,
      height: 110,
    );
    page.frame(outer);
    page.frame(inner);
    page.blackRect(DisplayRect(x: 56, y: 32, width: 188, height: 3));
    final RecallReconstructionResult result = _run(
      page,
      labels: <LabelObservation>[_label('Name und Vorname', 70, 29)],
    );
    expect(result.reconstructed, hasLength(1));
    expect(
      result.evidence.suppressed.map((RecallSuppression item) => item.reason),
      contains('reconstruction-duplicate'),
    );
  });

  test('same input replayed twice is byte-identical', () {
    final _Page page = _Page();
    final DisplayRect cell = DisplayRect(x: 50, y: 40, width: 200, height: 40);
    _frameCell(page, cell, captionTopPt: 4, captionHeightPt: 4);
    final List<LabelObservation> labels = <LabelObservation>[
      _label('Name', 60, 41),
    ];
    final String first = jsonEncode(_run(page, labels: labels).toJson());
    final String second = jsonEncode(_run(page, labels: labels).toJson());
    expect(second, first);
  });

  test('missing OCR fails closed without throwing', () {
    final _Page page = _Page();
    final DisplayRect cell = DisplayRect(x: 50, y: 40, width: 200, height: 40);
    _frameCell(page, cell, captionTopPt: 4, captionHeightPt: 4);
    final RecallReconstructionResult noOcr = _run(page, ocrUsed: false);
    expect(noOcr.reconstructed, isEmpty);
    expect(noOcr.candidates, isEmpty);
    final RecallReconstructionResult noLabels = _run(
      page,
      labels: const <LabelObservation>[],
    );
    expect(noLabels.reconstructed, isEmpty);
    expect(noLabels.evidence.ocrUsed, isTrue);
  });

  test('a merged side-by-side caption line selects the band-column span', () {
    final _Page page = _Page();
    final DisplayRect cell = DisplayRect(x: 30, y: 80, width: 120, height: 40);
    _frameCell(page, cell, captionTopPt: 4, captionHeightPt: 4);
    // ML Kit joins two printed signature captions into one line. The left
    // span lies over the writing band; the right span belongs to the
    // neighbouring column.
    final List<LabelWord> words = <LabelWord>[
      LabelWord(
        text: 'Datum,',
        rect: DisplayRect(x: 35, y: 84, width: 20, height: 4),
      ),
      LabelWord(
        text: 'Unterschrift/Namensangabe',
        rect: DisplayRect(x: 57, y: 84, width: 80, height: 4),
      ),
      LabelWord(
        text: 'Person',
        rect: DisplayRect(x: 139, y: 84, width: 25, height: 4),
      ),
      LabelWord(
        text: 'Datum,',
        rect: DisplayRect(x: 185, y: 84, width: 20, height: 4),
      ),
      LabelWord(
        text: 'Unterschrift/Namensangabe',
        rect: DisplayRect(x: 207, y: 84, width: 80, height: 4),
      ),
    ];
    final RecallReconstructionResult result = _run(
      page,
      labels: <LabelObservation>[
        _label(
          'Datum, Unterschrift/Namensangabe Person '
          'Datum, Unterschrift/Namensangabe',
          35,
          84,
          width: 252,
          height: 4,
          words: words,
        ),
      ],
    );
    expect(result.reconstructed, hasLength(1));
    expect(
      result.reconstructed.single.reconstruction?.captionText,
      'Datum, Unterschrift/Namensangabe Person',
    );
  });

  test('a normal caption line is not split into spans', () {
    final _Page page = _Page();
    final DisplayRect cell = DisplayRect(x: 30, y: 80, width: 120, height: 40);
    _frameCell(page, cell, captionTopPt: 4, captionHeightPt: 4);
    // Word gaps stay below the line-height-derived threshold.
    final List<LabelWord> words = <LabelWord>[
      LabelWord(
        text: 'Datum,',
        rect: DisplayRect(x: 35, y: 84, width: 20, height: 4),
      ),
      LabelWord(
        text: 'Unterschrift/Namensangabe',
        rect: DisplayRect(x: 57, y: 84, width: 80, height: 4),
      ),
      LabelWord(
        text: 'Person',
        rect: DisplayRect(x: 141, y: 84, width: 25, height: 4),
      ),
    ];
    final RecallReconstructionResult result = _run(
      page,
      labels: <LabelObservation>[
        _label(
          'Datum, Unterschrift/Namensangabe Person',
          35,
          84,
          width: 131,
          height: 4,
          words: words,
        ),
      ],
    );
    expect(result.reconstructed, hasLength(1));
    expect(
      result.reconstructed.single.reconstruction?.captionText,
      'Datum, Unterschrift/Namensangabe Person',
    );
  });
}

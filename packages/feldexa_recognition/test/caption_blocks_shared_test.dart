// Shared caption-block grouping regression pin.
//
// The grouping rules were private to `FieldTyping`. They are now exposed by
// `CaptionBlocks` so the post-OCR recall stage reads the exact same blocks.
// These assertions pin the current grouping on the frozen T403 OCR lines and
// on a small synthetic pair; the extraction changed no behavior.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:feldexa_recognition/src/field_typing.dart'
    show CaptionBlock, CaptionBlocks;
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/package_root.dart';

List<LabelObservation> _t403Page(int pageIndex) {
  final Map<String, Object?> data = jsonDecode(
    File('${packageRoot.path}/test/fixtures/recall/t403_ocr_lines.json')
        .readAsStringSync(),
  ) as Map<String, Object?>;
  final List<Map<String, Object?>> lines = (data['lines']! as List<Object?>)
      .cast<Map<String, Object?>>();
  return <LabelObservation>[
    for (final Map<String, Object?> line in lines)
      if ((line['pageIndex']! as num).toInt() == pageIndex)
        LabelObservation(
          text: line['text']! as String,
          rect: _rect(line['rect']! as Map<String, Object?>),
          ocrConfidence: (line['confidence']! as num).toDouble(),
        ),
  ];
}

DisplayRect _rect(Map<String, Object?> value) => DisplayRect(
  x: (value['x']! as num).toDouble(),
  y: (value['y']! as num).toDouble(),
  width: (value['width']! as num).toDouble(),
  height: (value['height']! as num).toDouble(),
);

LabelObservation _label(String text, double x, double y, double width) =>
    LabelObservation(
      text: text,
      rect: DisplayRect(x: x, y: y, width: width, height: 7),
      ocrConfidence: 0.95,
    );

void main() {
  test('T403 page 4 header stack keeps its line grouping', () {
    final List<CaptionBlock> blocks = CaptionBlocks.build(_t403Page(3));
    final CaptionBlock header = blocks.firstWhere(
      (CaptionBlock block) => block.text.contains('Höhe der (Brutto-)'),
    );
    expect(header.lineIndices, hasLength(7));
    expect(header.text, contains('Einnahmen bzw.'));
    expect(header.text, contains('künfte'));
    expect(header.text, contains('Werbungskosten'));
    expect(header.text, contains('Kinderbetreuungskosten'));
    expect(header.medianLineHeight, greaterThan(0));
  });

  test(
    'T403 page 4 stacked caption blocks keep their text and line height',
    () {
      final List<CaptionBlock> blocks = CaptionBlocks.build(_t403Page(3));
      final CaptionBlock applicant = blocks.firstWhere(
        (CaptionBlock block) =>
            block.text == 'Antragsteller(in) (Name, Vorname)',
      );
      expect(applicant.lineIndices, hasLength(2));
      expect(applicant.medianLineHeight, closeTo(7.74, 0.01));
      final CaptionBlock heading = blocks.firstWhere(
        (CaptionBlock block) => block.text == 'Haushaltsmitglieder',
      );
      expect(heading.lineIndices, hasLength(1));
      expect(heading.medianLineHeight, closeTo(7.56, 0.01));
    },
  );

  test('grouping is deterministic', () {
    final List<LabelObservation> labels = _t403Page(3);
    final List<Map<String, Object?>> first = <Map<String, Object?>>[
      for (final CaptionBlock block in CaptionBlocks.build(labels))
        block.toJson(),
    ];
    final List<Map<String, Object?>> second = <Map<String, Object?>>[
      for (final CaptionBlock block in CaptionBlocks.build(labels))
        block.toJson(),
    ];
    expect(jsonEncode(second), jsonEncode(first));
  });

  test('synthetic hyphen continuation stays one block', () {
    final List<CaptionBlock> blocks = CaptionBlocks.build(<LabelObservation>[
      _label('Verwandt-', 40, 40, 60),
      _label('schaftsverhältnis', 40, 48, 80),
    ]);
    expect(blocks, hasLength(1));
    expect(blocks.single.text, 'Verwandtschaftsverhältnis');
    expect(blocks.single.wrapped, isTrue);
  });

  test('synthetic distant lines stay separate blocks', () {
    final List<CaptionBlock> blocks = CaptionBlocks.build(<LabelObservation>[
      _label('Name', 40, 40, 60),
      _label('Geburtsdatum', 40, 120, 80),
    ]);
    expect(blocks, hasLength(2));
  });
}

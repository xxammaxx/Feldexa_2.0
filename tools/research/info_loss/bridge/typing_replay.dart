
// Lab-only replay of the production typing stage on one captured page.
// ignore_for_file: depend_on_referenced_packages, implementation_imports

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:feldexa_recognition/src/field_typing.dart';
import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart' show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';

Future<void> main(List<String> args) async {
  if (args.length != 5) {
    stderr.writeln('usage: typing_replay rgba width height pageJson outJson');
    exit(2);
  }
  final path = args[0];
  final width = int.parse(args[1]);
  final height = int.parse(args[2]);
  final input = jsonDecode(File(args[3]).readAsStringSync()) as Map<String, Object?>;
  final bytes = await File(path).readAsBytes();
  final rgba = Uint8List.fromList(bytes);
  final mask = FormFieldMaskBuilder.build(
    rgba: rgba,
    widthPx: width,
    heightPx: height,
    pageWidthPt: 595.32,
    pageHeightPt: 841.92,
    pageIndex: 3,
  );
  final detection = FormFieldDetector.detect(mask);
  final expected = (input['candidates'] as List<Object?>? ?? const <Object?>[])
      .cast<Map<String, Object?>>();
  int sameRect = 0;
  for (final field in detection.fields) {
    for (final candidate in expected) {
      if (candidate['id'] != field.id) continue;
      final r = candidate['rect'] as Map<String, Object?>;
      if ((r['x'] as num).toDouble() == field.rect.x &&
          (r['y'] as num).toDouble() == field.rect.y &&
          (r['width'] as num).toDouble() == field.rect.width &&
          (r['height'] as num).toDouble() == field.rect.height) {
        sameRect++;
      }
    }
  }
  final labels = (input['labels'] as List<Object?>? ?? const <Object?>[])
      .cast<Map<String, Object?>>();
  final observations = <LabelObservation>[
    for (final raw in labels)
      LabelObservation(
        text: raw['rawText'] as String,
        rect: _rect(raw['rect'] as Map<String, Object?>),
        ocrConfidence: (raw['confidence'] as num).toDouble(),
        words: <LabelWord>[
          for (final word in (raw['words'] as List<Object?>? ?? const <Object?>[])
              .cast<Map<String, Object?>>())
            LabelWord(
              text: word['text'] as String,
              rect: _rect(word['rect'] as Map<String, Object?>),
            ),
        ],
      ),
  ];
  final result = FieldTyping.assign(
    candidates: detection.fields,
    pageIndex: 3,
    pageWidthPt: 595.32,
    pageHeightPt: 841.92,
    observations: observations,
  );
  final out = <String, Object?>{
    'detectedFields': detection.fields.length,
    'capturedFields': expected.length,
    'sameRect': sameRect,
    'fields': <Map<String, Object?>>[
      for (final field in result.fields) field.toJson(),
    ],
  };
  await File(args[4]).writeAsString(const JsonEncoder.withIndent(' ').convert(out));
}

DisplayRect _rect(Map<String, Object?> r) => DisplayRect(
  x: (r['x'] as num).toDouble(),
  y: (r['y'] as num).toDouble(),
  width: (r['width'] as num).toDouble(),
  height: (r['height'] as num).toDouble(),
);

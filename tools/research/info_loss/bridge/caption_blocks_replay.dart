// Lab-only dump of FieldTyping's caption blocks for captured observations.
// ignore_for_file: depend_on_referenced_packages, implementation_imports

import 'dart:convert';
import 'dart:io';

import 'package:feldexa_recognition/src/field_typing.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln('usage: caption_blocks_replay page.json out.json');
    exit(2);
  }
  final input =
      jsonDecode(File(args[0]).readAsStringSync()) as Map<String, Object?>;
  final raw = (input['labels'] as List<Object?>).cast<Map<String, Object?>>();
  final observations = <LabelObservation>[
    for (final label in raw)
      LabelObservation(
        text: label['rawText'] as String,
        rect: _rect(label['rect'] as Map<String, Object?>),
        ocrConfidence: (label['confidence'] as num).toDouble(),
        words: <LabelWord>[
          for (final word
              in (label['words'] as List<Object?>? ?? const <Object?>[])
                  .cast<Map<String, Object?>>())
            LabelWord(
              text: word['text'] as String,
              rect: _rect(word['rect'] as Map<String, Object?>),
            ),
        ],
      ),
  ];
  final blocks = FieldTyping.debugCaptionBlocks(observations);
  await File(args[1]).writeAsString(
    const JsonEncoder.withIndent(' ').convert({'blocks': blocks}),
  );
}

DisplayRect _rect(Map<String, Object?> r) => DisplayRect(
  x: (r['x'] as num).toDouble(),
  y: (r['y'] as num).toDouble(),
  width: (r['width'] as num).toDouble(),
  height: (r['height'] as num).toDouble(),
);

// Lab-only replay of the production typing stage on one captured page.
// ignore_for_file: depend_on_referenced_packages, implementation_imports

import 'dart:convert';
import 'dart:io';

import 'package:feldexa_recognition/src/field_typing.dart';
import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';

Future<void> main(List<String> args) async {
  if (args.length < 2 || args.length > 4) {
    stderr.writeln(
      'usage: typing_replay pageJson outJson [pageWidthPt pageHeightPt]',
    );
    exit(2);
  }
  final input =
      jsonDecode(File(args[0]).readAsStringSync()) as Map<String, Object?>;
  final double pageWidthPt = args.length >= 3 ? double.parse(args[2]) : 595.32;
  final double pageHeightPt = args.length == 4 ? double.parse(args[3]) : 841.92;
  final int pageIndex = (input['pageIndex'] as num?)?.toInt() ?? 0;
  final candidates = <FormFieldCandidate>[
    for (final raw
        in (input['candidates'] as List<Object?>? ?? const <Object?>[])
            .cast<Map<String, Object?>>())
      FormFieldCandidate.forDiagnostics(
        id: raw['id'] as String,
        pageIndex: pageIndex,
        rect: _rect(raw['rect'] as Map<String, Object?>),
        kind: (raw['kind'] as String) == 'checkbox'
            ? FormFieldKind.checkbox
            : FormFieldKind.text,
      ),
  ];
  final observations = <LabelObservation>[
    for (final raw
        in (input['labels'] as List<Object?>? ?? const <Object?>[])
            .cast<Map<String, Object?>>())
      LabelObservation(
        text: raw['rawText'] as String,
        rect: _rect(raw['rect'] as Map<String, Object?>),
        ocrConfidence: (raw['confidence'] as num).toDouble(),
        words: <LabelWord>[
          for (final word
              in (raw['words'] as List<Object?>? ?? const <Object?>[])
                  .cast<Map<String, Object?>>())
            LabelWord(
              text: word['text'] as String,
              rect: _rect(word['rect'] as Map<String, Object?>),
            ),
        ],
      ),
  ];
  final result = FieldTyping.assign(
    candidates: candidates,
    pageIndex: pageIndex,
    pageWidthPt: pageWidthPt,
    pageHeightPt: pageHeightPt,
    observations: observations,
  );
  final out = <String, Object?>{
    'pageIndex': pageIndex,
    'candidates': candidates.length,
    'fields': <Map<String, Object?>>[
      for (final field in result.fields) field.toJson(),
    ],
  };
  await File(args[1])
      .writeAsString(const JsonEncoder.withIndent(' ').convert(out));
}

DisplayRect _rect(Map<String, Object?> r) => DisplayRect(
  x: (r['x'] as num).toDouble(),
  y: (r['y'] as num).toDouble(),
  width: (r['width'] as num).toDouble(),
  height: (r['height'] as num).toDouble(),
);

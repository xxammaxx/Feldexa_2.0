// Debug-only OCR label sink for the production analysis path.
//
// The production analysis never emits OCR text: `_OcrStage` keeps the
// `LabelObservation`s in memory and `FieldTyping` consumes them. A real-device
// label-loss investigation needs the exact observations the production path
// produced on one page, so this library exposes a single optional sink.
//
// Inertness: [debugOcrLabelSink] is null in every normal run and the analysis
// only builds a sink payload when it is installed. No app, export or scoring
// path reads it. A test harness installs a callback, receives the per-page
// observations (and the exact gray8 OCR input when it asks for it), and writes
// them into its own run file.
//
// The payload carries document text. It must never be logged, persisted by the
// app, or shipped in an error. Only an explicit test harness may read it.
//
// ignore_for_file: implementation_imports

import 'dart:typed_data';

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/label_observation.dart';

/// One page's production OCR observations, as the analysis stage consumes them.
final class DebugOcrLabelPage {
  /// Creates one debug payload. [labels] are already serialized to plain maps
  /// (`rawText`, `text`, `rect`, `confidence`, `words`).
  const DebugOcrLabelPage({
    required this.pageIndex,
    required this.ocrUsed,
    required this.labels,
    required this.candidates,
    required this.ocrInput,
    required this.ocrInputBytes,
  });

  /// Zero-based page index.
  final int pageIndex;

  /// Whether OCR actually produced this page's labels.
  final bool ocrUsed;

  /// The label observations in the stage's canonical order.
  final List<Map<String, Object?>> labels;

  /// The frozen detector inventory of the same page (`id`, `kind`, `rect`).
  final List<Map<String, Object?>> candidates;

  /// OCR input raster description (width, height, format, byte length).
  final Map<String, Object?> ocrInput;

  /// The exact gray8 bytes handed to the OCR port for this page.
  final Uint8List? ocrInputBytes;
}

/// Receives the production OCR observations of one page.
typedef DebugOcrLabelSink = void Function(DebugOcrLabelPage page);

/// Installed only by a debug/test harness; null in production runs.
DebugOcrLabelSink? debugOcrLabelSink;

/// Builds the debug payload for [pageIndex] from the stage's observations.
///
/// The analysis calls this only when a sink is installed, so a normal run does
/// no serialization work.
DebugOcrLabelPage buildDebugOcrLabels({
  required int pageIndex,
  required bool ocrUsed,
  required List<LabelObservation> labels,
  required List<FormFieldCandidate> candidates,
  required Uint8List? ocrInputBytes,
  required int ocrInputWidth,
  required int ocrInputHeight,
}) {
  return DebugOcrLabelPage(
    pageIndex: pageIndex,
    ocrUsed: ocrUsed,
    ocrInput: <String, Object?>{
      'width': ocrInputWidth,
      'height': ocrInputHeight,
      'format': 'gray8',
      'byteLength': ocrInputBytes?.length,
    },
    labels: <Map<String, Object?>>[
      for (final LabelObservation label in labels) _labelJson(label),
    ],
    candidates: <Map<String, Object?>>[
      for (final FormFieldCandidate candidate in candidates)
        <String, Object?>{
          'id': candidate.id,
          'kind': candidate.kind.name,
          'rect': <String, Object?>{
            'x': candidate.rect.x,
            'y': candidate.rect.y,
            'width': candidate.rect.width,
            'height': candidate.rect.height,
          },
        },
    ],
    ocrInputBytes: ocrInputBytes,
  );
}

Map<String, Object?> _labelJson(LabelObservation label) => <String, Object?>{
  'rawText': label.rawText,
  'text': label.text,
  'rect': <String, Object?>{
    'x': label.rect.x,
    'y': label.rect.y,
    'width': label.rect.width,
    'height': label.rect.height,
  },
  'confidence': label.ocrConfidence,
  'words': <Map<String, Object?>>[
    for (final LabelWord word in label.words)
      <String, Object?>{
        'text': word.text,
        'rect': <String, Object?>{
          'x': word.rect.x,
          'y': word.rect.y,
          'width': word.rect.width,
          'height': word.rect.height,
        },
      },
  ],
};

// Lab-only bridge: it imports workspace packages without a pubspec entry.
// ignore_for_file: depend_on_referenced_packages

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/text_mask.dart';

/// Lab-only bridge: runs the *existing* production mask and detector on an
/// externally rendered RGBA page and writes the resulting gray text-mask plus
/// the frozen detector inventory. It performs no OCR and changes no product
/// code.
Future<void> main(List<String> args) async {
  if (args.length != 9) {
    stderr.writeln(
      'usage: mask_bridge rgba width height pageWidthPt '
      'pageHeightPt pageIndex outTextMask.pgm outFieldMask.pgm outFields.json',
    );
    exit(2);
  }
  final path = args[0];
  final width = int.parse(args[1]);
  final height = int.parse(args[2]);
  final pageWidthPt = double.parse(args[3]);
  final pageHeightPt = double.parse(args[4]);
  final pageIndex = int.parse(args[5]);
  final textOut = args[6];
  final fieldOut = args[7];
  final fieldsJson = args[8];
  final bytes = await File(path).readAsBytes();
  if (bytes.length != width * height * 4) {
    stderr.writeln('rgba length ${bytes.length} != ${width * height * 4}');
    exit(3);
  }
  final rgba = Uint8List.fromList(bytes);

  final mask = FormFieldMaskBuilder.build(
    rgba: rgba,
    widthPx: width,
    heightPx: height,
    pageWidthPt: pageWidthPt,
    pageHeightPt: pageHeightPt,
    pageIndex: pageIndex,
  );
  // Lab control: keep raw candidates when the caller measures the
  // printed-graphic rule itself. Production uses the default configuration.
  final bool keepPrintedGraphics =
      Platform.environment['MASK_BRIDGE_KEEP_PRINTED_GRAPHICS'] == '1';
  final detection = FormFieldDetector.detect(
    mask,
    config: keepPrintedGraphics
        ? const FormFieldDetectorConfig(rejectPrintedGraphicCandidates: false)
        : FormFieldDetectorConfig.production,
  );
  final text = TextMaskBuilder.build(
    rgba: rgba,
    mask: mask,
    fields: detection.fields,
  );

  await _writePgm(textOut, text.widthPx, text.heightPx, text.grayBytes);
  await _writePgm(fieldOut, mask.widthPx, mask.heightPx, mask.pixels);
  await File(fieldsJson).writeAsString(
    const JsonEncoder.withIndent(' ').convert({
      'pageIndex': detection.pageIndex,
      'pageSizePt': {
        'width': detection.pageWidthPt,
        'height': detection.pageHeightPt,
      },
      'reason': detection.reason.name,
      'pageUncertain': detection.pageUncertain,
      'mask': {
        'evidence': mask.assessment.evidence.name,
        'reason': mask.assessment.reason.name,
        'maskPixels': mask.fieldPixelCount,
        'backgroundSource': mask.assessment.backgroundSource.name,
      },
      'maskRegions': [
        for (final region in mask.regions)
          {
            'surface': region.surface.name,
            'rectPx': {
              'left': region.rectPx.left,
              'top': region.rectPx.top,
              'right': region.rectPx.right,
              'bottom': region.rectPx.bottom,
            },
          },
      ],
      'maskedFieldCount': text.maskedFieldCount,
      'maskedPixelCount': text.maskedPixelCount,
      'inventoryFingerprint': text.inventoryFingerprint,
      'contrastLow': text.contrastLowBound,
      'contrastHigh': text.contrastHighBound,
      'contrastStretched': text.contrastStretched,
      'invertedAreaCount': text.invertedAreaCount,
      'darkTileCount': text.darkTileCount,
      'fields': [for (final f in detection.fields) f.toJson()],
    }),
  );
}

Future<void> _writePgm(
  String path,
  int width,
  int height,
  Uint8List pixels,
) async {
  final header = ascii.encode('P5\n$width $height\n255\n');
  final sink = File(path).openWrite();
  sink.add(header);
  sink.add(pixels);
  await sink.close();
}

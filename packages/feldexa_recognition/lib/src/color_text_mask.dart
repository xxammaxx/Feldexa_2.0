// Complementary colour text mask (Issue #389, PASS B).
//
// Scope. PASS A answers where the light fillable areas are. PASS B turns the
// same single upright RGBA rendering, plus the frozen PASS A inventory for the
// page, into one 8-bit grayscale image that the existing on-device OCR can read
// as black text on white paper: the field interiors are painted white, the
// remaining page is luminance-normalised, and genuinely dark background bands
// (for example a coloured letterhead) are inverted locally so their light
// print becomes dark on white. This library is additive to
// [color_field_inventory.dart]; it does not change the inventory, the existing
// gray pipeline, the ports, or the app. It is pure: the result depends only on
// its arguments. There is no I/O, no clock, no random source, no OCR call, and
// no new dependency.
//
// Input contract. `rgba` is the same non-premultiplied, opaque, row-major
// 8-bit RGBA buffer PASS A consumed (stride `4 * widthPx`, no padding, alpha
// 255). `inventory` must have been built for the same `pageIndex` and the same
// page size, and its rectangles are the only areas this pass masks. All page
// coordinates are display-space points; the pixel mapping is the single
// documented [ColorTextMaskBuilder.pixelRectForDisplayRect] used both for
// masking and for the round-trip inverse.
//
// Algorithm.
//  1. Validation. Dimensions, buffer length, opaque alpha, page metrics, page
//     index, inventory page identity, inventory page size, every candidate
//     page index, and every candidate rectangle inside the page are checked.
//     All failures are content-free [ArgumentError]s; no pixel, text, or
//     document content is echoed.
//  2. Field masking. Every inventory rectangle is mapped to the half-open
//     pixel span that covers it (`floor` at the top-left, `ceil` at the
//     bottom-right, clamped to the page) and flagged interior. Interior pixels
//     become white; everything outside is untouched.
//  3. Luminance of the rest. Non-interior pixels are converted with the same
//     Rec. 601 integer luminance used by `GrayRaster.fromRgba8888`
//     (`(299 R + 587 G + 114 B + 500) ~/ 1000`).
//  4. Robust contrast normalisation. A nearest-rank percentile stretch over
//     the **non-field** luminance histogram maps the 1st percentile to 0 and
//     the form face to 255. The form face is the luminance of the PASS A form
//     background when one was found (the paper the OCR should read), capped by
//     the 99th percentile; without a form background it is the dominant
//     luminance mode of the non-field raw pixels, which is the white paper on
//     a white page and the form colour on a full-colour page. The form face
//     anchors white only while it is at least
//     [ColorTextMaskConfig.darkBackgroundLuminance]: below that it is itself a
//     dark band that step 5 inverts, so the bright end (the 99th percentile —
//     paper margin or light knockout print) is the anchor instead. Brighter
//     pixels — the white paper margin around a coloured form — are clamped to
//     255. Field pixels are excluded from the histogram and stay white. When
//     the span between the two anchors is below
//     [ColorTextMaskConfig.minimumContrastSpan] the stretch is skipped (no
//     noise amplification) and the raw luminance is kept; the applied bounds
//     and the skipped flag are reported. This is a stretch, never a global
//     binary threshold.
//  5. Local dark-band normalisation. The stretched page is tiled
//     ([ColorTextMaskConfig.darkTilePx], edges included). A tile is a dark
//     background tile only when at least half of its pixels are non-field and
//     at least [ColorTextMaskConfig.darkTileShare] of those are darker than
//     [ColorTextMaskConfig.darkBackgroundLuminance]. The darkness test uses
//     the **raw** luminance, so the threshold stays the physical luminance of
//     the config and a mid-grey surface is not re-classified by the stretch.
//     Connected dark-tile components smaller than
//     [ColorTextMaskConfig.minimumDarkBandAreaFraction] of the page are dark
//     print/labels rather than a background band, so they are left alone.
//     Every non-field pixel in an accepted component is inverted
//     (`255 - value`), so a dark header becomes white with dark print. Tiles
//     are local by construction; the page is never inverted globally, and
//     field interiors are never inverted.
//  6. Output. [ColorTextMaskResult] carries the immutable gray bytes, raster
//     and page dimensions, page index, the frozen inventory identity, and
//     content-free statistics (masked field pixels, masked field count,
//     inverted area, dark tile count, percentile bounds, stretch flag). No
//     text, no labels, no OCR results.
//
// OCR hand-off. This package deliberately has no `feldexa_ports` dependency
// (enforced by `page_analysis_test.dart`), so the helper returns the immutable
// gray8 input shape [ColorTextMaskOcrInput] instead of constructing the port
// DTO. Its fields line up one-to-one with the existing `RasterImage`
// constructor in `feldexa_ports/lib/src/dto/raster_dto.dart`:
//
// ```dart
// RasterImage(
//   bytes: input.copyBytes(),
//   width: input.width,
//   height: input.height,
//   bytesPerRow: input.bytesPerRow,
//   format: RasterFormat.gray8,
//   evidence: evidence,
// )
// ```
//
// T389E composes that call and the real `OcrPort.recognize`; this file never
// calls OCR. `copyBytes()` copies the mask bytes; the port DTO does not wrap
// them. `toGrayRaster()` reuses the package's existing [GrayRaster] for
// host-side consumers that already work in that shape (it copies as well).
//
// The port composition needs one more step that this package cannot perform:
// production resolves a `RasterImage`'s page size **by object identity**
// (`raster.pageSizeOf(image)`), so a freshly constructed image throws
// `UnsupportedOperationException` until T389E registers a page-size resolver
// backed by this result's [ColorTextMaskResult.pageWidthPt] and
// [ColorTextMaskResult.pageHeightPt]. See `toOcrInput()`.
//
// Limits. The normalisation is global per page (one anchor pair), not an
// adaptive local contrast map; a page with both a very dark and a very light
// half may clip one of them. The white anchor is the form face (or the page's
// dominant luminance without a form): when a bright paper margin is the
// page-wide dominant luminance and a coloured form is *not* recognised by
// PASS A, the form face can still become the black anchor. The form face
// anchors white only at or above
// [ColorTextMaskConfig.darkBackgroundLuminance]; below that the anchor is the
// bright end, which leaves the dark-band boundary intact: a dark form with
// *dark* print (for example L = 120 with black text) is still inverted
// physically correctly, so its print is raised, not lowered — the mask does
// not improve already-low contrast. Dark-band detection is tile-based, so a
// band boundary can move by one tile, a dark region smaller than a tile or
// thinner than the off-pixel share is not inverted, and the
// [ColorTextMaskConfig.minimumDarkBandAreaFraction] gate measures the
// component's **tile area**, not its dark pixel count, so a label can be
// accepted up to one tile ring above its printed footprint (on small pages
// this inflates the effective share; the boundary is pinned by a test). No
// deskew, no second rendering, no field creation, no line detection, and no
// OCR model change.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'color_field_inventory.dart';
import 'geometry_detector.dart';
import 'raster.dart';

/// Thresholds and raster constants for [ColorTextMaskBuilder].
///
/// The percentile values describe a robust luminance distribution, the dark
/// band values describe a locally dark background, and the tile size is in
/// raster pixels because it is a raster-noise-aware decision, not page
/// geometry.
final class ColorTextMaskConfig {
  /// Creates a configuration.
  const ColorTextMaskConfig({
    this.percentileLow = 0.01,
    this.percentileHigh = 0.99,
    this.minimumContrastSpan = 16,
    this.darkBackgroundLuminance = 140,
    this.darkTilePx = 24,
    this.darkTileShare = 0.5,
    this.minimumTileCoverage = 0.5,
    this.minimumDarkBandAreaFraction = 0.01,
  }) : assert(percentileLow >= 0 && percentileLow < percentileHigh),
       assert(percentileHigh <= 1),
       assert(minimumContrastSpan >= 0 && minimumContrastSpan <= 255),
       assert(darkBackgroundLuminance >= 0 && darkBackgroundLuminance <= 255),
       assert(darkTilePx > 0 && darkTilePx <= 512),
       assert(darkTileShare > 0 && darkTileShare <= 1),
       assert(minimumTileCoverage > 0 && minimumTileCoverage <= 1),
       assert(
         minimumDarkBandAreaFraction > 0 && minimumDarkBandAreaFraction <= 1,
       );

  /// Lower percentile mapped to 0 by the contrast stretch (the ink anchor).
  final double percentileLow;

  /// Upper percentile of the white anchor of the contrast stretch.
  ///
  /// The anchor itself is the form face (see the library doc); this percentile
  /// bounds it by the observed bright population, so a mis-estimated form
  /// colour cannot sit above the page's actual highlights. When the form face
  /// is below [darkBackgroundLuminance] it is itself a dark band, so this
  /// percentile becomes the anchor unpinned (not the raw mode: on a
  /// majority-dark page the mode is the form).
  final double percentileHigh;

  /// Smallest `high - low` anchor span that justifies a stretch.
  ///
  /// A flatter distribution would only amplify raster noise, so the stretch is
  /// skipped and the raw luminance is kept when the span is smaller.
  final int minimumContrastSpan;

  /// Luminance below which a pixel counts toward a dark background tile.
  final int darkBackgroundLuminance;

  /// Edge length of one dark-band classification tile, in raster pixels.
  final int darkTilePx;

  /// Share of a tile's non-field pixels that must be dark for inversion.
  final double darkTileShare;

  /// Share of a tile that must be non-field before it can be classified.
  ///
  /// Tiles that are mostly field interior are skipped, so a white field inside
  /// a dark header cannot trigger inversion.
  final double minimumTileCoverage;

  /// Smallest connected dark-tile component, as a share of the page pixels,
  /// that is treated as a dark background band.
  ///
  /// A solid dark label or glyph block can make a tile majority-dark; such a
  /// component is usually well below this threshold (a 35 x 8 pt label is
  /// 0.06 % of an A4 page), while a letterhead band is several percent. The
  /// gate keeps dark *print* from being mistaken for a dark *background*.
  ///
  /// The share is measured on the component's **tile area**, not on its count
  /// of dark pixels, so a small page can accept a label whose printed
  /// footprint is below the share but whose tile footprint (up to one tile
  /// beyond each edge) crosses it. That boundary is pinned by a test.
  final double minimumDarkBandAreaFraction;

  /// The production configuration.
  static const ColorTextMaskConfig production = ColorTextMaskConfig();
}

/// The OCR-ready gray8 input shape derived from a [ColorTextMaskResult].
///
/// This is a value object, not a port DTO: `feldexa_recognition` must not
/// depend on `feldexa_ports` (enforced by the package boundary test). The
/// fields are exactly the constructor arguments the app supplies to
/// `RasterImage` for `RasterFormat.gray8`:
///
/// ```dart
/// RasterImage(
///   bytes: input.copyBytes(),
///   width: input.width,
///   height: input.height,
///   bytesPerRow: input.bytesPerRow,
///   format: RasterFormat.gray8,
///   evidence: evidence,
/// )
/// ```
final class ColorTextMaskOcrInput {
  ColorTextMaskOcrInput._(this._bytes, this.width, this.height);

  /// Copies and validates a gray8 buffer with `width * height` bytes.
  ///
  /// Throws a content-free [ArgumentError] for non-positive dimensions, a
  /// dimension above [maxRasterExtentPx], a total above [maxRasterPixels], or
  /// a buffer whose length is not exactly `width * height` (one byte per
  /// pixel, stride [bytesPerRow], no row padding). The pixel bound mirrors
  /// [GrayRaster] and is unreachable while both dimensions are capped at
  /// [maxRasterExtentPx]; it states the shared invariant. The constructor
  /// always copies, so later changes to [bytes] cannot affect this value.
  factory ColorTextMaskOcrInput.gray8({
    required Uint8List bytes,
    required int width,
    required int height,
  }) {
    if (width <= 0) {
      throw ArgumentError.value(width, 'width', 'must be strictly positive');
    }
    if (height <= 0) {
      throw ArgumentError.value(height, 'height', 'must be strictly positive');
    }
    if (width > maxRasterExtentPx) {
      throw ArgumentError.value(
        width,
        'width',
        'must not exceed $maxRasterExtentPx',
      );
    }
    if (height > maxRasterExtentPx) {
      throw ArgumentError.value(
        height,
        'height',
        'must not exceed $maxRasterExtentPx',
      );
    }
    // Both dimensions are now at most [maxRasterExtentPx], so this product is
    // exact; mirror the total-pixel bound of [GrayRaster] so both gray8 entry
    // points state the same invariant.
    if (width * height > maxRasterPixels) {
      throw ArgumentError.value(
        '$width x $height',
        'width x height',
        'exceeds the supported $maxRasterPixels pixels',
      );
    }
    final int expected = width * height;
    if (bytes.length != expected) {
      throw ArgumentError.value(
        bytes.length,
        'bytes.length',
        'expected exactly $expected for a ${width}x$height gray8 image',
      );
    }
    return ColorTextMaskOcrInput._(Uint8List.fromList(bytes), width, height);
  }

  final Uint8List _bytes;

  /// Image width in pixels; always positive.
  final int width;

  /// Image height in pixels; always positive.
  final int height;

  /// Bytes per row for a tightly packed gray8 image; equals [width].
  int get bytesPerRow => width;

  /// The layout token the app maps to `RasterFormat.gray8`.
  String get format => 'gray8';

  /// An unmodifiable view of the tightly packed gray bytes.
  ///
  /// Use [copyBytes] when a mutable buffer is required by the port DTO.
  Uint8List get bytes => _bytes.asUnmodifiableView();

  /// A fresh mutable copy for `RasterImage(bytes: copyBytes(), ...)`.
  Uint8List copyBytes() => Uint8List.fromList(_bytes);

  /// Copies the same bytes and dimensions into the package's existing
  /// [GrayRaster] (one byte per pixel, no padding).
  GrayRaster toGrayRaster() =>
      GrayRaster.fromGrayBytes(width: width, height: height, bytes: _bytes);

  /// A report-ready summary (dimensions and layout only; no pixel content).
  Map<String, Object?> toJson() => <String, Object?>{
    'width': width,
    'height': height,
    'bytesPerRow': bytesPerRow,
    'format': format,
    'byteLength': _bytes.length,
  };
}

/// The result of one PASS B text-mask build.
///
/// The value is immutable: the gray bytes are a defensive copy exposed only as
/// an unmodifiable view, and the inventory identity is a frozen list of ids
/// plus a deterministic geometry fingerprint. It contains no document text.
final class ColorTextMaskResult {
  ColorTextMaskResult._({
    required this.pageIndex,
    required this.pageWidthPt,
    required this.pageHeightPt,
    required this.widthPx,
    required this.heightPx,
    required Uint8List grayBytes,
    required List<String> inventoryFieldIds,
    required this.inventoryFingerprint,
    required this.maskedFieldCount,
    required this.maskedPixelCount,
    required this.invertedAreaCount,
    required this.darkTileCount,
    required this.contrastLowBound,
    required this.contrastHighBound,
    required this.contrastStretched,
    required this.nonFieldPixelCount,
  }) : // The bytes are held in a private field so the public getter can expose
       // an unmodifiable view; a public initializing formal would leak a
       // mutable buffer.
       // ignore: prefer_initializing_formals
       _grayBytes = grayBytes,
       inventoryFieldIds = List<String>.unmodifiable(inventoryFieldIds);

  /// Zero-based page index of the page this mask was built for.
  final int pageIndex;

  /// Page width in display points.
  final double pageWidthPt;

  /// Page height in display points.
  final double pageHeightPt;

  /// Raster width in pixels.
  final int widthPx;

  /// Raster height in pixels.
  final int heightPx;

  final Uint8List _grayBytes;

  /// The ids of the inventory fields this mask was built from, in inventory
  /// order.
  final List<String> inventoryFieldIds;

  /// Deterministic identity of the frozen inventory: page index, field count,
  /// and id/geometry tuples. Content-free.
  final String inventoryFingerprint;

  /// Number of inventory fields that were masked (all validated fields map to
  /// at least one pixel).
  final int maskedFieldCount;

  /// Number of distinct pixels painted white because they are field interior.
  final int maskedPixelCount;

  /// Number of non-field pixels inverted by the local dark-band step.
  final int invertedAreaCount;

  /// Number of raster tiles classified as dark background.
  final int darkTileCount;

  /// Lower luminance bound applied by the contrast stretch.
  ///
  /// When [contrastStretched] is false this is 0 and the raw luminance was
  /// kept.
  final int contrastLowBound;

  /// Upper luminance bound applied by the contrast stretch.
  ///
  /// When [contrastStretched] is false this is 255 and the raw luminance was
  /// kept.
  final int contrastHighBound;

  /// Whether the percentile stretch was applied.
  final bool contrastStretched;

  /// Number of pixels outside the masked field interiors.
  final int nonFieldPixelCount;

  /// An unmodifiable view of the tightly packed gray mask bytes.
  ///
  /// One byte per pixel, row-major, stride [widthPx], no padding. Field
  /// interiors are 255; the rest is normalised so text is dark on a light
  /// background, with dark bands locally inverted.
  Uint8List get grayBytes => _grayBytes.asUnmodifiableView();

  /// Returns the mask luminance at ([x], [y]).
  ///
  /// Throws [RangeError] outside the raster.
  int luminanceAt(int x, int y) {
    if (x < 0 || x >= widthPx) {
      throw RangeError.range(x, 0, widthPx - 1, 'x');
    }
    if (y < 0 || y >= heightPx) {
      throw RangeError.range(y, 0, heightPx - 1, 'y');
    }
    return _grayBytes[y * widthPx + x];
  }

  /// Copies the mask into the immutable gray8 input shape the existing OCR port
  /// consumes. The returned bytes are a fresh copy, not a view of the mask;
  /// OCR is not called here.
  ///
  /// T389E must compose the port DTO itself (including `evidence` and
  /// `RasterFormat.gray8`) and, for the newly built `RasterImage`, supply a
  /// **page-size resolver**: production looks `pageWidthPt`/`pageHeightPt` up
  /// by object identity (`raster.pageSizeOf(image)`), so a freshly built image
  /// throws until the resolver is registered from [pageWidthPt] /
  /// [pageHeightPt].
  ColorTextMaskOcrInput toOcrInput() {
    return ColorTextMaskOcrInput.gray8(
      bytes: _grayBytes,
      width: widthPx,
      height: heightPx,
    );
  }

  /// Copies the mask into the package's existing [GrayRaster].
  GrayRaster toGrayRaster() {
    return GrayRaster.fromGrayBytes(
      width: widthPx,
      height: heightPx,
      bytes: _grayBytes,
    );
  }

  /// A report-ready summary with no document content.
  Map<String, Object?> toJson() => <String, Object?>{
    'pageIndex': pageIndex,
    'pageSizePt': <String, double>{
      'width': pageWidthPt,
      'height': pageHeightPt,
    },
    'widthPx': widthPx,
    'heightPx': heightPx,
    'inventoryFingerprint': inventoryFingerprint,
    'inventoryFieldIds': inventoryFieldIds,
    'maskedFieldCount': maskedFieldCount,
    'maskedPixelCount': maskedPixelCount,
    'invertedAreaCount': invertedAreaCount,
    'darkTileCount': darkTileCount,
    'contrastLowBound': contrastLowBound,
    'contrastHighBound': contrastHighBound,
    'contrastStretched': contrastStretched,
    'nonFieldPixelCount': nonFieldPixelCount,
    'ocrInput': <String, Object?>{
      'width': widthPx,
      'height': heightPx,
      'bytesPerRow': widthPx,
      'format': 'gray8',
      'byteLength': _grayBytes.length,
    },
  };
}

/// Builds the PASS B complementary text mask.
final class ColorTextMaskBuilder {
  const ColorTextMaskBuilder._();

  /// Builds one normalized gray text mask for [inventory]'s page.
  ///
  /// Throws a content-free [ArgumentError] for a non-positive or oversized
  /// raster dimension, a buffer length other than `4 * widthPx * heightPx`, a
  /// non-opaque alpha byte, non-finite/non-positive page metrics, a negative
  /// page index, an inventory built for another page index or page size, a
  /// candidate carrying another page index, or a candidate rectangle outside
  /// the page. The input buffer and inventory are not modified.
  static ColorTextMaskResult build({
    required Uint8List rgba,
    required int widthPx,
    required int heightPx,
    required double pageWidthPt,
    required double pageHeightPt,
    required int pageIndex,
    required ColorFieldInventory inventory,
    ColorTextMaskConfig config = ColorTextMaskConfig.production,
  }) {
    _validatePageRaster(
      widthPx: widthPx,
      heightPx: heightPx,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      pageIndex: pageIndex,
    );
    final int pixelCount = widthPx * heightPx;
    if (rgba.length != pixelCount * 4) {
      throw ArgumentError.value(
        rgba.length,
        'rgba.length',
        'expected exactly ${pixelCount * 4} for a ${widthPx}x$heightPx '
            'RGBA raster (four bytes per pixel, no padding)',
      );
    }
    if (inventory.pageIndex != pageIndex) {
      throw ArgumentError('inventory page index does not match the page');
    }
    _checkPageSizeMatches(
      inventory.pageWidthPt,
      inventory.pageHeightPt,
      pageWidthPt,
      pageHeightPt,
    );

    // Alpha is validated over the whole buffer, including field interiors, so
    // a translucent render cannot slip through the masked regions.
    for (int offset = 3; offset < rgba.length; offset += 4) {
      if (rgba[offset] != 255) {
        throw ArgumentError(
          'rgba alpha must be 255 (opaque); composite onto white first',
        );
      }
    }

    // Field spans first, so the luminance histogram can exclude them. The
    // spans are also the only pixels painted white.
    final Uint8List fieldPixels = Uint8List(pixelCount);
    final List<PixelRect> fieldRects = <PixelRect>[];
    for (final ColorFieldCandidate candidate in inventory.fields) {
      if (candidate.pageIndex != pageIndex) {
        throw ArgumentError('field page index does not match the page');
      }
      final PixelRect span = pixelRectForDisplayRect(
        rect: candidate.rect,
        widthPx: widthPx,
        heightPx: heightPx,
        pageWidthPt: pageWidthPt,
        pageHeightPt: pageHeightPt,
      );
      fieldRects.add(span);
      for (int y = span.top; y < span.bottom; y++) {
        final int row = y * widthPx;
        for (int x = span.left; x < span.right; x++) {
          fieldPixels[row + x] = 1;
        }
      }
    }
    int maskedPixelCount = 0;
    for (int i = 0; i < pixelCount; i++) {
      if (fieldPixels[i] != 0) {
        maskedPixelCount++;
      }
    }

    // Luminance of the non-field page; the histogram excludes field interiors.
    final Int32List histogram = Int32List(256);
    final Uint8List rawLuminance = Uint8List(pixelCount);
    int nonFieldPixelCount = 0;
    for (int i = 0; i < pixelCount; i++) {
      if (fieldPixels[i] != 0) {
        rawLuminance[i] = 255;
        continue;
      }
      final int offset = i * 4;
      final int luminance = _luminance601(
        rgba[offset],
        rgba[offset + 1],
        rgba[offset + 2],
      );
      rawLuminance[i] = luminance;
      histogram[luminance]++;
      nonFieldPixelCount++;
    }

    int contrastLowBound = 0;
    int contrastHighBound = 255;
    bool contrastStretched = false;
    if (nonFieldPixelCount > 0) {
      final int low = _percentile(
        histogram,
        nonFieldPixelCount,
        config.percentileLow,
      );
      // The white anchor is the form face, not the brightest percentile. On a
      // coloured form with a white paper margin the 99th percentile is the
      // margin; using it would make the form face the black anchor and erase
      // its dark print. The percentile remains an upper bound so a
      // mis-estimated form colour cannot sit above the page's highlights.
      //
      // A form face below the dark-background luminance is itself a dark band
      // that step 5 inverts, so it cannot anchor white: with a dark form, a
      // black logotype and light knockout print, anchoring at the form would
      // stretch the form to white, the raw-threshold tiles would still see it
      // as dark, and the local inversion would map form and print both to 0.
      // The bright end is the anchor instead. It is the 99th percentile, not
      // the mode, because on a majority-dark page the mode is the form.
      final int brightAnchor = _percentile(
        histogram,
        nonFieldPixelCount,
        config.percentileHigh,
      );
      final int formFace = _formFaceLuminance(inventory, histogram);
      final int high = formFace >= config.darkBackgroundLuminance
          ? math.min(brightAnchor, formFace)
          : brightAnchor;
      contrastLowBound = low;
      contrastHighBound = high;
      contrastStretched = high - low >= config.minimumContrastSpan;
      if (!contrastStretched) {
        contrastLowBound = 0;
        contrastHighBound = 255;
      }
    }

    final Uint8List output = Uint8List(pixelCount);
    if (contrastStretched) {
      final int span = contrastHighBound - contrastLowBound;
      for (int i = 0; i < pixelCount; i++) {
        if (fieldPixels[i] != 0) {
          output[i] = 255;
          continue;
        }
        final int shifted = rawLuminance[i] - contrastLowBound;
        if (shifted <= 0) {
          output[i] = 0;
        } else if (shifted >= span) {
          output[i] = 255;
        } else {
          output[i] = (shifted * 255 + span ~/ 2) ~/ span;
        }
      }
    } else {
      for (int i = 0; i < pixelCount; i++) {
        output[i] = fieldPixels[i] != 0 ? 255 : rawLuminance[i];
      }
    }

    // Local dark-background tiles: invert every non-field pixel in a tile whose
    // non-field majority is dark. This is never a global inversion and never
    // touches field interiors.
    final int tile = config.darkTilePx;
    final int tilesX = (widthPx + tile - 1) ~/ tile;
    final int tilesY = (heightPx + tile - 1) ~/ tile;
    final Uint8List darkTiles = Uint8List(tilesX * tilesY);
    for (int tileY = 0; tileY < tilesY; tileY++) {
      final int top = tileY * tile;
      final int bottom = math.min(heightPx, top + tile);
      for (int tileX = 0; tileX < tilesX; tileX++) {
        final int left = tileX * tile;
        final int right = math.min(widthPx, left + tile);
        final int tilePixels = (right - left) * (bottom - top);
        if (tilePixels <= 0) {
          continue;
        }
        int nonField = 0;
        int dark = 0;
        for (int y = top; y < bottom; y++) {
          final int row = y * widthPx;
          for (int x = left; x < right; x++) {
            final int index = row + x;
            if (fieldPixels[index] != 0) {
              continue;
            }
            nonField++;
            // The configured threshold is a physical luminance, so it is
            // compared with the raw value: the stretch must not turn a
            // mid-grey surface (or the page-relative dark side of a flat page)
            // into a dark band.
            if (rawLuminance[index] < config.darkBackgroundLuminance) {
              dark++;
            }
          }
        }
        if (nonField == 0 ||
            nonField < config.minimumTileCoverage * tilePixels ||
            dark < config.darkTileShare * nonField) {
          continue;
        }
        darkTiles[tileY * tilesX + tileX] = 1;
      }
    }

    // A dark tile component is a background band only when it covers enough of
    // the page. This is what separates a letterhead from a solid dark label or
    // glyph block, which can also make one tile majority-dark.
    final Uint8List acceptedTiles = Uint8List(tilesX * tilesY);
    final Uint8List visited = Uint8List(tilesX * tilesY);
    final Int32List stack = Int32List(tilesX * tilesY);
    final List<int> members = <int>[];
    final int minimumBandPixels =
        (config.minimumDarkBandAreaFraction * pixelCount).ceil();
    for (int start = 0; start < darkTiles.length; start++) {
      if (darkTiles[start] == 0 || visited[start] != 0) {
        continue;
      }
      members.clear();
      int top = 0;
      stack[top++] = start;
      visited[start] = 1;
      int componentArea = 0;
      while (top > 0) {
        final int index = stack[--top];
        members.add(index);
        final int tileY = index ~/ tilesX;
        final int tileX = index % tilesX;
        final int left = tileX * tile;
        final int right = math.min(widthPx, left + tile);
        final int topY = tileY * tile;
        final int bottomY = math.min(heightPx, topY + tile);
        componentArea += (right - left) * (bottomY - topY);
        for (final List<int> delta in const <List<int>>[
          <int>[-1, 0],
          <int>[1, 0],
          <int>[0, -1],
          <int>[0, 1],
        ]) {
          final int nextX = tileX + delta[0];
          final int nextY = tileY + delta[1];
          if (nextX < 0 || nextX >= tilesX || nextY < 0 || nextY >= tilesY) {
            continue;
          }
          final int next = nextY * tilesX + nextX;
          if (darkTiles[next] != 0 && visited[next] == 0) {
            visited[next] = 1;
            stack[top++] = next;
          }
        }
      }
      if (componentArea >= minimumBandPixels) {
        for (final int index in members) {
          acceptedTiles[index] = 1;
        }
      }
    }

    int invertedAreaCount = 0;
    int darkTileCount = 0;
    for (int tileY = 0; tileY < tilesY; tileY++) {
      for (int tileX = 0; tileX < tilesX; tileX++) {
        if (acceptedTiles[tileY * tilesX + tileX] == 0) {
          continue;
        }
        darkTileCount++;
        final int top = tileY * tile;
        final int bottom = math.min(heightPx, top + tile);
        final int left = tileX * tile;
        final int right = math.min(widthPx, left + tile);
        for (int y = top; y < bottom; y++) {
          final int row = y * widthPx;
          for (int x = left; x < right; x++) {
            final int index = row + x;
            if (fieldPixels[index] != 0) {
              continue;
            }
            output[index] = 255 - output[index];
            invertedAreaCount++;
          }
        }
      }
    }

    return ColorTextMaskResult._(
      pageIndex: pageIndex,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      widthPx: widthPx,
      heightPx: heightPx,
      grayBytes: output,
      inventoryFieldIds: <String>[
        for (final ColorFieldCandidate candidate in inventory.fields)
          candidate.id,
      ],
      inventoryFingerprint: _fingerprint(inventory),
      maskedFieldCount: fieldRects.length,
      maskedPixelCount: maskedPixelCount,
      invertedAreaCount: invertedAreaCount,
      darkTileCount: darkTileCount,
      contrastLowBound: contrastLowBound,
      contrastHighBound: contrastHighBound,
      contrastStretched: contrastStretched,
      nonFieldPixelCount: nonFieldPixelCount,
    );
  }

  /// Maps one display-space rectangle to the half-open pixel span that covers
  /// it.
  ///
  /// `left = floor(x * widthPx / pageWidthPt)` and
  /// `right = ceil((x + width) * widthPx / pageWidthPt)` (the same on the
  /// y-axis), so every pixel touched by the rectangle is included. A rectangle
  /// thinner than one pixel still covers its containing pixel. The result is
  /// clamped to the raster. Coordinates exactly on a pixel boundary pass the
  /// rounding tolerance of one thousandth of a pixel, which keeps int-index
  /// round-trips stable.
  ///
  /// Throws a content-free [ArgumentError] for invalid page/raster dimensions,
  /// a non-finite rectangle, or a rectangle outside the page (tolerance: one
  /// raster pixel per axis).
  static PixelRect pixelRectForDisplayRect({
    required DisplayRect rect,
    required int widthPx,
    required int heightPx,
    required double pageWidthPt,
    required double pageHeightPt,
  }) {
    _validatePageRaster(
      widthPx: widthPx,
      heightPx: heightPx,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      pageIndex: 0,
    );
    final double toleranceX = pageWidthPt / widthPx;
    final double toleranceY = pageHeightPt / heightPx;
    if (rect.x < -toleranceX ||
        rect.y < -toleranceY ||
        rect.x + rect.width > pageWidthPt + toleranceX ||
        rect.y + rect.height > pageHeightPt + toleranceY) {
      throw ArgumentError('field rect must lie inside the page');
    }
    final double scaleX = widthPx / pageWidthPt;
    final double scaleY = heightPx / pageHeightPt;
    int left = _clampInt(_floorScaled(rect.x * scaleX), 0, widthPx - 1);
    int right = _clampInt(
      _ceilScaled((rect.x + rect.width) * scaleX),
      left + 1,
      widthPx,
    );
    int top = _clampInt(_floorScaled(rect.y * scaleY), 0, heightPx - 1);
    int bottom = _clampInt(
      _ceilScaled((rect.y + rect.height) * scaleY),
      top + 1,
      heightPx,
    );
    return PixelRect(
      left: left,
      top: top,
      width: right - left,
      height: bottom - top,
    );
  }

  /// Maps one half-open pixel span back to display-space points.
  ///
  /// This is the documented inverse of [pixelRectForDisplayRect]: pixel edges
  /// map to `edge * pageWidthPt / widthPx` and likewise on the y-axis. Mapping
  /// the result forward again returns the same span.
  ///
  /// Throws a content-free [ArgumentError] for invalid page/raster dimensions
  /// or a span outside the raster.
  static DisplayRect displayRectForPixelRect({
    required PixelRect rect,
    required int widthPx,
    required int heightPx,
    required double pageWidthPt,
    required double pageHeightPt,
  }) {
    _validatePageRaster(
      widthPx: widthPx,
      heightPx: heightPx,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      pageIndex: 0,
    );
    if (rect.right > widthPx || rect.bottom > heightPx) {
      throw ArgumentError('pixel rect must lie inside the raster');
    }
    return DisplayRect(
      x: rect.left * pageWidthPt / widthPx,
      y: rect.top * pageHeightPt / heightPx,
      width: rect.width * pageWidthPt / widthPx,
      height: rect.height * pageHeightPt / heightPx,
    );
  }

  static void _validatePageRaster({
    required int widthPx,
    required int heightPx,
    required double pageWidthPt,
    required double pageHeightPt,
    required int pageIndex,
  }) {
    if (pageIndex < 0) {
      throw ArgumentError('page index must be non-negative');
    }
    if (!pageWidthPt.isFinite ||
        !pageHeightPt.isFinite ||
        pageWidthPt <= 0 ||
        pageHeightPt <= 0) {
      throw ArgumentError('page size must be finite and strictly positive');
    }
    if (widthPx <= 0 || heightPx <= 0) {
      throw ArgumentError('raster dimensions must be strictly positive');
    }
    if (widthPx > maxRasterExtentPx || heightPx > maxRasterExtentPx) {
      throw ArgumentError(
        'raster dimensions must not exceed $maxRasterExtentPx pixels',
      );
    }
  }

  static void _checkPageSizeMatches(
    double inventoryWidthPt,
    double inventoryHeightPt,
    double pageWidthPt,
    double pageHeightPt,
  ) {
    final double toleranceX = pageWidthPt * 1e-9 + 1e-9;
    final double toleranceY = pageHeightPt * 1e-9 + 1e-9;
    if ((inventoryWidthPt - pageWidthPt).abs() > toleranceX ||
        (inventoryHeightPt - pageHeightPt).abs() > toleranceY) {
      throw ArgumentError('inventory page size does not match the page');
    }
  }

  static int _clampInt(int value, int minimum, int maximum) {
    if (value < minimum) {
      return minimum;
    }
    if (value > maximum) {
      return maximum;
    }
    return value;
  }

  static int _floorScaled(double value) {
    return (value + 1e-9).floor();
  }

  static int _ceilScaled(double value) {
    return (value - 1e-9).ceil();
  }

  /// The luminance the contrast stretch maps to white: the mask's paper.
  ///
  /// With a PASS A form background that is the form face. Without one it is
  /// the dominant luminance mode of the non-field raw pixels, which is the
  /// white paper on a white page and the form colour on a full-colour page.
  static int _formFaceLuminance(
    ColorFieldInventory inventory,
    Int32List histogram,
  ) {
    if (inventory.hasFormBackground) {
      return _luminance601(
        inventory.assessment.backgroundRed,
        inventory.assessment.backgroundGreen,
        inventory.assessment.backgroundBlue,
      );
    }
    return _dominantLuminance(histogram);
  }

  /// The dominant luminance mode of a histogram.
  ///
  /// The peak bucket is refined by a narrow weighted mean (± 3 levels) so
  /// raster noise spreads a flat background over a few buckets without moving
  /// the anchor by a bucket.
  static int _dominantLuminance(Int32List histogram) {
    int peak = 0;
    int best = -1;
    for (int value = 0; value < histogram.length; value++) {
      if (histogram[value] > best) {
        best = histogram[value];
        peak = value;
      }
    }
    if (best <= 0) {
      return 255;
    }
    final int from = math.max(0, peak - 3);
    final int to = math.min(255, peak + 3);
    int weighted = 0;
    int samples = 0;
    for (int value = from; value <= to; value++) {
      weighted += value * histogram[value];
      samples += histogram[value];
    }
    return (weighted + samples ~/ 2) ~/ samples;
  }

  static int _percentile(Int32List histogram, int count, double percentile) {
    if (count <= 0) {
      return 255;
    }
    int rank = (percentile * count).ceil();
    if (rank < 1) {
      rank = 1;
    }
    if (rank > count) {
      rank = count;
    }
    int accumulated = 0;
    for (int value = 0; value < histogram.length; value++) {
      accumulated += histogram[value];
      if (accumulated >= rank) {
        return value;
      }
    }
    return 255;
  }

  static int _luminance601(int red, int green, int blue) {
    return (299 * red + 587 * green + 114 * blue + 500) ~/ 1000;
  }

  static String _fingerprint(ColorFieldInventory inventory) {
    final StringBuffer buffer = StringBuffer()
      ..write('p')
      ..write(inventory.pageIndex)
      ..write('|')
      ..write(inventory.fields.length);
    for (final ColorFieldCandidate candidate in inventory.fields) {
      buffer
        ..write('|')
        ..write(candidate.id)
        ..write('@')
        ..write(candidate.rect.x.toStringAsFixed(6))
        ..write(',')
        ..write(candidate.rect.y.toStringAsFixed(6))
        ..write(',')
        ..write(candidate.rect.width.toStringAsFixed(6))
        ..write(',')
        ..write(candidate.rect.height.toStringAsFixed(6));
    }
    return buffer.toString();
  }
}

"""Reduced-scope Python mirror of the production mask concept.

This module is **not** a port of ``form_field_mask.dart`` /
``text_mask.dart`` and must not replace them. It mirrors the separation the
production pipeline uses so the pre-processing lab can measure whether a
transform preserves the evidence those components consume:

* a *field mask*: photometric evidence (light, neutral areas on a measured
  background) plus structural evidence (enclosed blank holes, blank bands above
  standalone rules), combined per the production rule
  (photometric-authoritative on a coloured form, otherwise unioned);
* a *text mask*: field interiors painted white, a robust non-field luminance
  stretch, and local inversion of dark background tile bands.

Deliberately out of scope (and named in the report): whitespace-band evidence,
open-frame reconstruction, bottom-caption/grid exceptions beyond a printed-cell
drop, and the detector inventory (shape/aspect/id rules). The mirror therefore
produces a *subset* mask; it is used only to compare transform preservation,
never as ground truth or as a production claim.
"""
from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Iterable

import cv2
import numpy as np

__all__ = [
    "MaskConfig",
    "TextMaskConfig",
    "ImageMaskStats",
    "FieldMask",
    "TextMask",
    "measure_image_stats",
    "build_field_mask",
    "build_text_mask",
    "luminance601",
]


def luminance601(rgb: np.ndarray) -> np.ndarray:
    red, green, blue = (rgb[:, :, index].astype(np.int32) for index in range(3))
    return np.clip((299 * red + 587 * green + 114 * blue + 500) // 1000, 0, 255).astype(
        np.uint8
    )


@dataclass(frozen=True)
class MaskConfig:
    """Subset of ``FormFieldMaskConfig`` used by the mirror."""

    print_margin_pt: float = 18.0
    background_band_fraction: float = 0.02
    form_chroma_min: int = 12
    form_background_min_share: float = 0.25
    form_cluster_coherence_distance: float = 48.0
    form_cluster_coherence_min: float = 0.80
    luminance_contrast_min: float = 14.0
    absolute_light_luminance_min: float = 170.0
    neutral_saturation_cap: float = 60.0
    min_neutral_saturation_tolerance: float = 12.0
    saturation_margin: float = 20.0
    background_distance_min: float = 18.0
    morphology_radius_px: int = 1
    ink_luminance_ceiling: float = 128.0
    ink_margin_below_background: float = 20.0
    ring_band_pt: float = 2.0
    ring_background_tolerance: float = 60.0
    ring_background_min_fraction: float = 0.60
    structural_min_line_length_pt: float = 8.0
    max_line_thickness_pt: float = 2.2
    max_underline_length_fraction: float = 0.75
    underline_band_height_pt: float = 24.0
    min_enclosed_hole_area_pt2: float = 9.0
    grid_neighbour_probe_pt: float = 3.0
    grid_neighbour_min_sides: int = 2
    grid_cell_ink_min_fraction: float = 0.005
    small_hole_max_area_pt2: float = 400.0
    small_hole_row_span_min_fraction: float = 0.75
    line_gap_bridge_px: int = 2


@dataclass(frozen=True)
class TextMaskConfig:
    """Subset of ``TextMaskConfig`` used by the mirror."""

    percentile_low: float = 0.01
    percentile_high: float = 0.99
    minimum_contrast_span: int = 16
    dark_background_luminance: int = 140
    dark_tile_px: int = 24
    dark_tile_share: float = 0.5
    minimum_tile_coverage: float = 0.5
    minimum_dark_band_area_fraction: float = 0.01


@dataclass(frozen=True)
class ImageMaskStats:
    paper_rgb: tuple[int, int, int]
    background_rgb: tuple[int, int, int]
    background_luminance: float
    background_saturation: float
    source: str  # "paper" | "colouredForm" | "ambiguous"
    form_background_share: float
    form_cluster_coherence: float
    luminance: np.ndarray


@dataclass(frozen=True)
class FieldMask:
    mask: np.ndarray
    ink: np.ndarray
    provenance: np.ndarray
    stats: ImageMaskStats
    evidence: str
    photometric_count: int
    structural_count: int
    hole_count: int
    underline_count: int
    reason: str

    @property
    def mask_pixels(self) -> int:
        return int(np.count_nonzero(self.mask))


@dataclass(frozen=True)
class TextMask:
    gray: np.ndarray
    contrast_low: int
    contrast_high: int
    contrast_stretched: bool
    inverted_pixels: int
    dark_tile_count: int
    field_pixels: int


def _histogram_median(values: np.ndarray) -> int:
    if values.size == 0:
        return 0
    histogram = np.bincount(values.astype(np.uint8), minlength=256)
    target = values.size // 2
    cumulative = np.cumsum(histogram)
    index = int(np.searchsorted(cumulative, target, side="right"))
    return min(255, max(0, index))


def _percentile(histogram: np.ndarray, count: int, percentile: float) -> int:
    if count <= 0:
        return 255
    rank = max(1, min(count, int(math.ceil(percentile * count))))
    cumulative = np.cumsum(histogram)
    index = int(np.searchsorted(cumulative, rank, side="left"))
    return min(255, max(0, index))


def measure_image_stats(
    rgb: np.ndarray, page_width_pt: float, page_height_pt: float, config: MaskConfig
) -> ImageMaskStats:
    height, width = rgb.shape[:2]
    if page_width_pt <= 0 or page_height_pt <= 0:
        raise ValueError("page size must be positive")
    shorter = min(width, height)
    band = int(round(shorter * config.background_band_fraction))
    band = max(1, min(band, max(1, (shorter - 1) // 2)))
    inset_x = max(0, int(round(config.print_margin_pt / page_width_pt * width)))
    inset_y = max(0, int(round(config.print_margin_pt / page_height_pt * height)))
    inset_x = min(inset_x, width // 2)
    inset_y = min(inset_y, height // 2)

    border_rows = np.concatenate(
        [np.arange(0, min(band, height)), np.arange(max(0, height - band), height)]
    )
    border_cols = np.concatenate(
        [np.arange(0, min(band, width)), np.arange(max(0, width - band), width)]
    )
    border_mask = np.zeros((height, width), dtype=bool)
    border_mask[border_rows, :] = True
    border_mask[:, border_cols] = True
    interior_mask = np.zeros((height, width), dtype=bool)
    interior_mask[inset_y : height - inset_y, inset_x : width - inset_x] = True

    red = rgb[:, :, 0]
    green = rgb[:, :, 1]
    blue = rgb[:, :, 2]
    maximum = np.maximum(np.maximum(red, green), blue).astype(np.int16)
    minimum = np.minimum(np.minimum(red, green), blue).astype(np.int16)
    saturation = maximum - minimum
    luminance = luminance601(rgb)

    paper_rgb = (
        _histogram_median(red[border_mask]),
        _histogram_median(green[border_mask]),
        _histogram_median(blue[border_mask]),
    )
    paper_luminance = float(_histogram_median(luminance[border_mask]))
    interior_count = int(np.count_nonzero(interior_mask))
    chromatic = interior_mask & (saturation > config.form_chroma_min)
    form_count = int(np.count_nonzero(chromatic))
    form_share = form_count / interior_count if interior_count else 0.0
    source = "paper"
    background_rgb = paper_rgb
    background_luminance = paper_luminance
    coherence = 0.0
    if form_count > 0:
        cluster = (
            _histogram_median(red[chromatic]),
            _histogram_median(green[chromatic]),
            _histogram_median(blue[chromatic]),
        )
        tolerance = config.form_cluster_coherence_distance ** 2
        delta = (
            (red[chromatic].astype(np.float32) - cluster[0]) ** 2
            + (green[chromatic].astype(np.float32) - cluster[1]) ** 2
            + (blue[chromatic].astype(np.float32) - cluster[2]) ** 2
        )
        coherence = float(np.count_nonzero(delta <= tolerance)) / form_count
        if (
            form_share >= config.form_background_min_share
            and coherence >= config.form_cluster_coherence_min
        ):
            source = "colouredForm"
            background_rgb = cluster
            background_luminance = float(
                (299 * cluster[0] + 587 * cluster[1] + 114 * cluster[2] + 500) // 1000
            )
        elif form_share >= config.form_background_min_share:
            source = "ambiguous"
    background_saturation = float(max(background_rgb) - min(background_rgb))
    return ImageMaskStats(
        paper_rgb=paper_rgb,
        background_rgb=background_rgb,
        background_luminance=background_luminance,
        background_saturation=background_saturation,
        source=source,
        form_background_share=form_share,
        form_cluster_coherence=coherence,
        luminance=luminance,
    )


def _ink_ceiling(stats: ImageMaskStats, config: MaskConfig) -> int:
    return int(
        max(
            0,
            min(
                int(round(config.ink_luminance_ceiling)),
                max(32, int(round(stats.background_luminance - config.ink_margin_below_background))),
            ),
        )
    )


def _open(mask: np.ndarray, radius: int) -> np.ndarray:
    if radius <= 0:
        return mask.astype(np.uint8)
    kernel = cv2.getStructuringElement(
        cv2.MORPH_ELLIPSE, (2 * radius + 1, 2 * radius + 1)
    )
    source = mask.astype(np.uint8)
    return cv2.morphologyEx(source, cv2.MORPH_OPEN, kernel)


def _photometric_mask(
    rgb: np.ndarray, stats: ImageMaskStats, config: MaskConfig, pixels_per_pt: float
) -> np.ndarray:
    height, width = rgb.shape[:2]
    red = rgb[:, :, 0].astype(np.int32)
    green = rgb[:, :, 1].astype(np.int32)
    blue = rgb[:, :, 2].astype(np.int32)
    maximum = np.maximum(np.maximum(red, green), blue)
    minimum = np.minimum(np.minimum(red, green), blue)
    saturation = maximum - minimum

    light_min = min(
        255,
        int(
            round(
                max(
                    stats.background_luminance + config.luminance_contrast_min,
                    config.absolute_light_luminance_min,
                )
            )
        ),
    )
    neutral_limit = min(
        int(round(config.neutral_saturation_cap)),
        max(
            int(round(config.min_neutral_saturation_tolerance)),
            int(round(stats.background_saturation - config.saturation_margin)),
        ),
    )
    background = np.array(stats.background_rgb, dtype=np.int32)
    distance = (
        (red - background[0]) ** 2
        + (green - background[1]) ** 2
        + (blue - background[2]) ** 2
    )
    candidate = (
        (saturation <= neutral_limit)
        & (stats.luminance.astype(np.int32) >= light_min)
        & (distance >= int(round(config.background_distance_min ** 2)))
    )
    opened = _open(candidate, config.morphology_radius_px)
    if not np.any(opened):
        return opened

    # Drop components that touch the raster border or whose ring does not
    # match the measured background and has no dark frame around it.
    count, labels, component_stats, _ = cv2.connectedComponentsWithStats(
        opened, connectivity=8
    )
    kept = np.zeros_like(opened)
    ring_band = max(1, int(round(config.ring_band_pt * pixels_per_pt)))
    tolerance = config.ring_background_tolerance ** 2
    background_distance_map = distance.astype(np.float32)
    ink = stats.luminance < _ink_ceiling(stats, config)
    for label in range(1, count):
        left, top, component_width, component_height, _area = component_stats[label]
        right = left + component_width
        bottom = top + component_height
        if left <= 0 or top <= 0 or right >= width or bottom >= height:
            continue
        pad = ring_band
        x0, y0 = max(0, left - pad), max(0, top - pad)
        x1, y1 = min(width, right + pad), min(height, bottom + pad)
        local = labels[y0:y1, x0:x1] == label
        kernel = cv2.getStructuringElement(
            cv2.MORPH_ELLIPSE, (2 * ring_band + 1, 2 * ring_band + 1)
        )
        ring = cv2.dilate(local.astype(np.uint8), kernel).astype(bool) & ~local
        ring_count = int(np.count_nonzero(ring))
        if ring_count == 0:
            continue
        ring_match = (
            np.count_nonzero(ring & (background_distance_map[y0:y1, x0:x1] <= tolerance))
            / ring_count
        )
        if ring_match >= config.ring_background_min_fraction:
            kept[labels == label] = 1
            continue
        # A thin dark frame around a light interior is a framed field.
        frame_pixels = 2 * (component_width + component_height) + 4
        local_ink = ink[y0:y1, x0:x1]
        boundary = np.zeros_like(local_ink)
        boundary[0, :] = True
        boundary[-1, :] = True
        boundary[:, 0] = True
        boundary[:, -1] = True
        frame_share = (
            np.count_nonzero(local_ink & boundary) / max(1, frame_pixels)
        )
        if frame_share >= 0.5:
            kept[labels == label] = 1
    return kept


def _spans_bounding_box(
    labels: np.ndarray,
    label: int,
    left: int,
    top: int,
    width: int,
    height: int,
    min_fraction: float,
) -> bool:
    """Production rectangularity test: 90 % row and column span."""
    if height <= 0 or width <= 0:
        return False
    local = labels[top : top + height, left : left + width] == label
    row_fraction = float(np.mean(local.sum(axis=1) >= 0.9 * width))
    column_fraction = float(np.mean(local.sum(axis=0) >= 0.9 * height))
    return row_fraction >= min_fraction and column_fraction >= min_fraction


def _grid_sides(
    labels: np.ndarray,
    label: int,
    left: int,
    top: int,
    right: int,
    bottom: int,
    probe: int,
) -> int:
    height, width = labels.shape
    sides = 0
    if left - 1 - probe >= 0:
        samples = labels[top:bottom, left - 1 - probe]
        sides += int(
            np.count_nonzero((samples > 0) & (samples != label)) >= 0.5 * (bottom - top)
        )
    if right + probe < width:
        samples = labels[top:bottom, right + probe]
        sides += int(
            np.count_nonzero((samples > 0) & (samples != label)) >= 0.5 * (bottom - top)
        )
    if top - 1 - probe >= 0:
        samples = labels[top - 1 - probe, left:right]
        sides += int(
            np.count_nonzero((samples > 0) & (samples != label)) >= 0.5 * (right - left)
        )
    if bottom + probe < height:
        samples = labels[bottom + probe, left:right]
        sides += int(
            np.count_nonzero((samples > 0) & (samples != label)) >= 0.5 * (right - left)
        )
    return sides


def _structural_mask(
    ink: np.ndarray,
    luminance: np.ndarray,
    stats: ImageMaskStats,
    config: MaskConfig,
    page_width_pt: float,
    page_height_pt: float,
) -> tuple[np.ndarray, int, int]:
    height, width = ink.shape
    pixels_per_pt_x = width / page_width_pt
    pixels_per_pt_y = height / page_height_pt
    min_pixels_per_pt = min(pixels_per_pt_x, pixels_per_pt_y)
    min_line_px = max(2, int(round(config.structural_min_line_length_pt * min_pixels_per_pt)))
    max_thickness_px = max(1, int(round(config.max_line_thickness_pt * min_pixels_per_pt)))
    band_height_px = max(1, int(round(config.underline_band_height_pt * min_pixels_per_pt)))
    max_underline_px = max(
        min_line_px,
        int(round(config.max_underline_length_fraction * page_width_pt * pixels_per_pt_x)),
    )
    min_hole_area_px = max(
        1,
        int(
            math.ceil(
                config.min_enclosed_hole_area_pt2
                * pixels_per_pt_x
                * pixels_per_pt_y
            )
        ),
    )
    probe_px = max(1, int(round(config.grid_neighbour_probe_pt * min_pixels_per_pt)))
    output = np.zeros((height, width), dtype=np.uint8)

    # Enclosed holes: blank components not connected to the raster border.
    blank_labels_count, blank_labels, blank_stats, _ = cv2.connectedComponentsWithStats(
        (~ink).astype(np.uint8), connectivity=4
    )
    border_labels = set(
        np.concatenate(
            [
                blank_labels[0, :],
                blank_labels[-1, :],
                blank_labels[:, 0],
                blank_labels[:, -1],
            ]
        ).tolist()
    )
    hole_count = 0
    for label in range(1, blank_labels_count):
        if label in border_labels:
            continue
        left, top, component_width, component_height, pixel_count = (
            int(value) for value in blank_stats[label]
        )
        if pixel_count < min_hole_area_px:
            continue
        right, bottom = left + component_width, top + component_height
        grid = (
            _grid_sides(
                blank_labels, label, left, top, right, bottom, probe_px
            )
            >= config.grid_neighbour_min_sides
        )
        if grid:
            local = blank_labels[top:bottom, left:right] == label
            ink_fraction = (
                np.count_nonzero(ink[top:bottom, left:right] & local)
                / pixel_count
            )
            if ink_fraction >= config.grid_cell_ink_min_fraction:
                continue
        area_pt2 = pixel_count / (pixels_per_pt_x * pixels_per_pt_y)
        if area_pt2 <= config.small_hole_max_area_pt2:
            if not _spans_bounding_box(
                blank_labels,
                label,
                left,
                top,
                component_width,
                component_height,
                config.small_hole_row_span_min_fraction,
            ):
                continue
        output[top:bottom, left:right][blank_labels[top:bottom, left:right] == label] = 1
        hole_count += 1

    # Standalone horizontal rules contribute the blank band above them.
    source = ink.astype(np.uint8)
    if config.line_gap_bridge_px > 0:
        source = cv2.morphologyEx(
            source,
            cv2.MORPH_CLOSE,
            np.ones((1, 2 * config.line_gap_bridge_px + 1), np.uint8),
        )
    horizontal = cv2.morphologyEx(
        source, cv2.MORPH_OPEN, np.ones((1, min_line_px), np.uint8)
    )
    ink_count, ink_labels, ink_stats, _ = cv2.connectedComponentsWithStats(
        ink.astype(np.uint8), connectivity=8
    )
    rule_count, rule_labels, rule_stats, _ = cv2.connectedComponentsWithStats(
        horizontal, connectivity=8
    )
    underline_count = 0
    for label in range(1, rule_count):
        left, top, rule_width, rule_height, _ = (
            int(value) for value in rule_stats[label]
        )
        if rule_width < min_line_px or rule_width > max_underline_px:
            continue
        if rule_height > max_thickness_px + 1:
            continue
        centre_x = left + rule_width // 2
        centre_y = top + rule_height // 2
        ink_label = int(ink_labels[centre_y, centre_x])
        if ink_label <= 0:
            continue
        if ink_stats[ink_label, cv2.CC_STAT_HEIGHT] > max_thickness_px + 2:
            continue
        band_top = max(0, top - band_height_px)
        region = output[band_top:top, left : left + rule_width]
        allowed = (~ink[band_top:top, left : left + rule_width]) & (
            luminance[band_top:top, left : left + rule_width]
            >= _ink_ceiling(stats, config)
        )
        region[allowed] = 1
        underline_count += 1
    return output, hole_count, underline_count


def build_field_mask(
    rgb: np.ndarray,
    page_width_pt: float,
    page_height_pt: float,
    config: MaskConfig | None = None,
) -> FieldMask:
    config = config or MaskConfig()
    stats = measure_image_stats(rgb, page_width_pt, page_height_pt, config)
    pixels_per_pt = min(rgb.shape[1] / page_width_pt, rgb.shape[0] / page_height_pt)
    ink_ceiling = _ink_ceiling(stats, config)
    ink = stats.luminance < ink_ceiling
    photometric = _photometric_mask(rgb, stats, config, pixels_per_pt)
    structural, hole_count, underline_count = _structural_mask(
        ink,
        stats.luminance,
        stats,
        config,
        page_width_pt,
        page_height_pt,
    )
    photometric_count = int(np.count_nonzero(photometric))
    structural_count = int(np.count_nonzero(structural))
    coloured = stats.source == "colouredForm"
    use_structural = (not coloured) or photometric_count == 0
    provenance = np.zeros_like(photometric, dtype=np.uint8)
    provenance[photometric.astype(bool)] |= 1
    if use_structural:
        provenance[structural.astype(bool)] |= 2
    combined = provenance > 0
    mask = _open(combined, config.morphology_radius_px)
    has_photo = photometric_count > 0
    has_struct = structural_count > 0 and use_structural
    if has_photo and has_struct:
        evidence = "mixed"
    elif has_photo:
        evidence = "photometric"
    elif has_struct:
        evidence = "structural"
    else:
        evidence = "none"
    mask_pixels = int(np.count_nonzero(mask))
    if mask_pixels == 0:
        reason = "insufficientEvidence"
    elif stats.source == "ambiguous":
        reason = "ambiguousBackground"
    else:
        reason = "fieldAreasFound"
    return FieldMask(
        mask=mask,
        ink=ink,
        provenance=provenance,
        stats=stats,
        evidence=evidence,
        photometric_count=photometric_count,
        structural_count=structural_count,
        hole_count=hole_count,
        underline_count=underline_count,
        reason=reason,
    )


def _dominant_luminance(histogram: np.ndarray) -> int:
    if histogram.sum() <= 0:
        return 255
    peak = int(np.argmax(histogram))
    low = max(0, peak - 3)
    high = min(255, peak + 3)
    weights = histogram[low : high + 1]
    values = np.arange(low, high + 1)
    total = int(weights.sum())
    if total <= 0:
        return peak
    return int(round(float((values * weights).sum()) / total))


def build_text_mask(
    rgb: np.ndarray,
    field_mask: np.ndarray,
    stats: ImageMaskStats,
    config: TextMaskConfig | None = None,
) -> TextMask:
    config = config or TextMaskConfig()
    height, width = field_mask.shape
    if rgb.shape[:2] != (height, width):
        raise ValueError("field mask and image dimensions differ")
    field_pixels = field_mask.astype(bool)
    raw_luminance = luminance601(rgb)
    raw_luminance = np.where(field_pixels, 255, raw_luminance).astype(np.uint8)
    non_field = ~field_pixels
    non_field_count = int(np.count_nonzero(non_field))
    histogram = np.bincount(raw_luminance[non_field], minlength=256)
    low = _percentile(histogram, non_field_count, config.percentile_low)
    bright_anchor = _percentile(histogram, non_field_count, config.percentile_high)
    form_face = (
        int(round(stats.background_luminance))
        if stats.source == "colouredForm"
        else _dominant_luminance(histogram)
    )
    high = min(bright_anchor, form_face) if form_face >= config.dark_background_luminance else bright_anchor
    stretched = (high - low) >= config.minimum_contrast_span
    if stretched:
        span = high - low
        shifted = raw_luminance.astype(np.int32) - low
        output = np.clip((shifted * 255 + span // 2) // span, 0, 255).astype(np.uint8)
        output = np.where(field_pixels, 255, output).astype(np.uint8)
    else:
        low, high = 0, 255
        output = raw_luminance.copy()

    tile = config.dark_tile_px
    tiles_y = (height + tile - 1) // tile
    tiles_x = (width + tile - 1) // tile
    dark_tiles = np.zeros((tiles_y, tiles_x), dtype=np.uint8)
    for tile_y in range(tiles_y):
        top = tile_y * tile
        bottom = min(height, top + tile)
        for tile_x in range(tiles_x):
            left = tile_x * tile
            right = min(width, left + tile)
            local_fields = field_pixels[top:bottom, left:right]
            tile_pixels = local_fields.size
            non_field_local = tile_pixels - int(np.count_nonzero(local_fields))
            if non_field_local == 0:
                continue
            local_raw = raw_luminance[top:bottom, left:right]
            dark = int(
                np.count_nonzero((local_raw < config.dark_background_luminance) & ~local_fields)
            )
            if (
                non_field_local >= config.minimum_tile_coverage * tile_pixels
                and dark >= config.dark_tile_share * non_field_local
            ):
                dark_tiles[tile_y, tile_x] = 1
    accepted = np.zeros_like(dark_tiles)
    count, labels, component_stats, _ = cv2.connectedComponentsWithStats(
        dark_tiles, connectivity=4
    )
    minimum_band_pixels = int(
        math.ceil(config.minimum_dark_band_area_fraction * height * width)
    )
    for label in range(1, count):
        tile_left, tile_top, tile_width, tile_height, _ = (
            int(value) for value in component_stats[label]
        )
        area = 0
        for tile_y in range(tile_top, tile_top + tile_height):
            for tile_x in range(tile_left, tile_left + tile_width):
                if labels[tile_y, tile_x] != label:
                    continue
                left = tile_x * tile
                right = min(width, left + tile)
                top = tile_y * tile
                bottom = min(height, top + tile)
                area += (right - left) * (bottom - top)
        if area >= minimum_band_pixels:
            accepted[labels == label] = 1
    inverted_pixels = 0
    dark_tile_count = 0
    for tile_y in range(tiles_y):
        top = tile_y * tile
        bottom = min(height, top + tile)
        for tile_x in range(tiles_x):
            if accepted[tile_y, tile_x] == 0:
                continue
            dark_tile_count += 1
            left = tile_x * tile
            right = min(width, left + tile)
            local_fields = field_pixels[top:bottom, left:right]
            local = output[top:bottom, left:right]
            local[~local_fields] = 255 - local[~local_fields]
            inverted_pixels += int(np.count_nonzero(~local_fields))
    return TextMask(
        gray=output,
        contrast_low=int(low),
        contrast_high=int(high),
        contrast_stretched=bool(stretched),
        inverted_pixels=inverted_pixels,
        dark_tile_count=dark_tile_count,
        field_pixels=int(np.count_nonzero(field_pixels)),
    )

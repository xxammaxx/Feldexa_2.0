"""Metrics for the pre-processing lab.

The evaluation answers four independent questions:

1. **Photometric quality** - SSIM to the input, global contrast, and
   low-frequency paper variation (shadow/illumination).
2. **Print preservation** - how much ink remains inside known text boxes and
   how continuous long horizontal/vertical ink runs stay.
3. **Mask-concept preservation** - how far the Python field-mask/text-mask
   mirror (``masks.py``) moves from the input's own masks.
4. **Geometric proxy** - printed line segments against known vector/GT boxes:
   edge recall, framed-box recall, checkbox recall and edge precision.

No product prediction is used as ground truth. Text boxes come from the PDF
text layer; field boxes come from the corpus GT (AcroForm widgets + vector
verification) or the vector extraction; both are independent of this lab.
"""
from __future__ import annotations

import math
from dataclasses import dataclass, field
from typing import Iterable, Sequence

import cv2
import numpy as np
from skimage.metrics import structural_similarity

from .masks import (
    FieldMask,
    MaskConfig,
    TextMask,
    TextMaskConfig,
    build_field_mask,
    build_text_mask,
    luminance601,
)

__all__ = [
    "PixelBox",
    "PageContext",
    "OtsuInk",
    "LineStats",
    "GeometryStats",
    "ssim",
    "otsu_ink",
    "contrast_stats",
    "low_frequency_range",
    "line_stats",
    "text_box_metrics",
    "block_ink_fraction",
    "mask_metrics",
    "text_mask_metrics",
    "geometric_proxy",
    "evaluate_image",
    "make_box_mask",
]


@dataclass(frozen=True)
class PixelBox:
    x0: float
    y0: float
    x1: float
    y1: float

    def __post_init__(self) -> None:
        if self.x1 <= self.x0 or self.y1 <= self.y0:
            raise ValueError("box must have positive width and height")

    @property
    def width(self) -> float:
        return self.x1 - self.x0

    @property
    def height(self) -> float:
        return self.y1 - self.y0

    @property
    def area(self) -> float:
        return self.width * self.height

    def clipped(self, width: int, height: int) -> "PixelBox":
        return PixelBox(
            max(0.0, min(self.x0, width - 1.0)),
            max(0.0, min(self.y0, height - 1.0)),
            max(0.0, min(self.x1, width)),
            max(0.0, min(self.y1, height)),
        )


@dataclass(frozen=True)
class OtsuInk:
    threshold: float
    ink: np.ndarray


def otsu_ink(gray: np.ndarray) -> OtsuInk:
    source = np.clip(np.rint(gray), 0, 255).astype(np.uint8)
    threshold, _ = cv2.threshold(source, 0, 255, cv2.THRESH_BINARY + cv2.THRESH_OTSU)
    if threshold >= 255.0 or np.count_nonzero(source < threshold) == 0:
        # A flat page has no bimodal separation; fall back to a fixed dark
        # threshold instead of declaring every pixel ink or none.
        threshold = 128.0
    return OtsuInk(float(threshold), source < threshold)


def ssim(candidate: np.ndarray, reference: np.ndarray) -> float:
    if candidate.shape != reference.shape:
        raise ValueError("SSIM inputs must have the same shape")
    return float(
        structural_similarity(
            reference, candidate, data_range=255, gaussian_weights=False
        )
    )


def _percentiles(values: np.ndarray, points: Sequence[float]) -> list[float]:
    return [round(float(value), 3) for value in np.percentile(values, points)]


def contrast_stats(gray: np.ndarray) -> dict:
    values = gray.astype(np.float32)
    p1, p5, p50, p95, p99 = _percentiles(values, [1, 5, 50, 95, 99])
    return {
        "mean": round(float(values.mean()), 3),
        "std": round(float(values.std()), 3),
        "rms_contrast": round(float(values.std()) / 255.0, 6),
        "p1": p1,
        "p5": p5,
        "p50": p50,
        "p95": p95,
        "p99": p99,
        "p95_minus_p5": round(p95 - p5, 3),
    }


def low_frequency_range(gray: np.ndarray, max_dim: int = 64) -> float:
    """p95-p5 of a heavily decimated page: shading, not text."""
    height, width = gray.shape
    factor = max(1, int(math.ceil(max(height, width) / float(max_dim))))
    small = cv2.resize(
        gray,
        (max(1, width // factor), max(1, height // factor)),
        interpolation=cv2.INTER_AREA,
    ).astype(np.float32)
    p5, p95 = np.percentile(small, [5, 95])
    return round(float(p95 - p5), 3)


@dataclass(frozen=True)
class LineStats:
    ink_pixels: int
    long_run_pixels: int
    line_ink_share: float
    horizontal_segments: int
    vertical_segments: int
    max_horizontal_run_px: int
    max_vertical_run_px: int


def _runs(binary: np.ndarray, *, horizontal: bool) -> tuple[np.ndarray, int]:
    if binary.ndim != 2:
        raise ValueError("binary mask must be 2-D")
    height, width = binary.shape
    length = width if horizontal else height
    runs = np.zeros(length + 1, dtype=np.int32)
    if horizontal:
        for row in range(height):
            values = binary[row].astype(np.int8)
            if not values.any():
                continue
            edges = np.diff(np.concatenate(([0], values, [0])))
            starts = np.flatnonzero(edges == 1)
            ends = np.flatnonzero(edges == -1)
            for start, end in zip(starts, ends):
                runs[end - start] += 1
    else:
        for column in range(width):
            values = binary[:, column].astype(np.int8)
            if not values.any():
                continue
            edges = np.diff(np.concatenate(([0], values, [0])))
            starts = np.flatnonzero(edges == 1)
            ends = np.flatnonzero(edges == -1)
            for start, end in zip(starts, ends):
                runs[end - start] += 1
    max_run = int(np.flatnonzero(runs)[-1]) if np.any(runs) else 0
    return runs, max_run


def line_stats(
    gray: np.ndarray,
    *,
    min_length_px: int,
    max_thickness_px: int,
) -> LineStats:
    ink = otsu_ink(gray).ink.astype(np.uint8)
    kernel_h = np.ones((1, max(2, int(min_length_px))), np.uint8)
    kernel_v = np.ones((max(2, int(min_length_px)), 1), np.uint8)
    horizontal = cv2.morphologyEx(ink, cv2.MORPH_OPEN, kernel_h)
    vertical = cv2.morphologyEx(ink, cv2.MORPH_OPEN, kernel_v)
    long_mask = (horizontal | vertical).astype(bool)
    ink_pixels = int(np.count_nonzero(ink))
    long_pixels = int(np.count_nonzero(long_mask))
    horizontal_count = 0
    vertical_count = 0
    for orientation, image in (("h", horizontal), ("v", vertical)):
        count, _labels, stats, _ = cv2.connectedComponentsWithStats(
            image, connectivity=8
        )
        for label in range(1, count):
            width = int(stats[label, cv2.CC_STAT_WIDTH])
            height = int(stats[label, cv2.CC_STAT_HEIGHT])
            if orientation == "h" and height <= max_thickness_px + 1 and width >= min_length_px:
                horizontal_count += 1
            if orientation == "v" and width <= max_thickness_px + 1 and height >= min_length_px:
                vertical_count += 1
    _h_runs, max_h = _runs(horizontal.astype(bool), horizontal=True)
    _v_runs, max_v = _runs(vertical.astype(bool), horizontal=False)
    return LineStats(
        ink_pixels=ink_pixels,
        long_run_pixels=long_pixels,
        line_ink_share=round(long_pixels / ink_pixels, 6) if ink_pixels else 0.0,
        horizontal_segments=horizontal_count,
        vertical_segments=vertical_count,
        max_horizontal_run_px=max_h,
        max_vertical_run_px=max_v,
    )


def make_box_mask(shape: tuple[int, int], boxes: Iterable[PixelBox]) -> np.ndarray:
    height, width = shape
    mask = np.zeros((height, width), dtype=bool)
    for box in boxes:
        clipped = box.clipped(width, height)
        x0 = max(0, int(math.floor(clipped.x0)))
        y0 = max(0, int(math.floor(clipped.y0)))
        x1 = min(width, int(math.ceil(clipped.x1)))
        y1 = min(height, int(math.ceil(clipped.y1)))
        if x1 > x0 and y1 > y0:
            mask[y0:y1, x0:x1] = True
    return mask


def block_ink_fraction(gray: np.ndarray, box: PixelBox) -> float:
    height, width = gray.shape
    clipped = box.clipped(width, height)
    x0 = max(0, int(math.floor(clipped.x0)))
    y0 = max(0, int(math.floor(clipped.y0)))
    x1 = min(width, int(math.ceil(clipped.x1)))
    y1 = min(height, int(math.ceil(clipped.y1)))
    if x1 <= x0 or y1 <= y0:
        return 0.0
    patch = gray[y0:y1, x0:x1]
    threshold = otsu_ink(patch).threshold
    return float(np.mean(patch < threshold))


def text_box_metrics(
    reference_gray: np.ndarray,
    candidate_gray: np.ndarray,
    text_boxes: Sequence[PixelBox],
    blank_boxes: Sequence[PixelBox] = (),
) -> dict:
    if not text_boxes:
        return {
            "text_box_count": 0,
            "reference_text_ink_fraction": None,
            "candidate_text_ink_fraction": None,
            "text_ink_retention": None,
            "text_lost_box_fraction": None,
            "blank_false_ink_delta": None,
            "blank_false_ink_max": None,
        }
    reference_ink = otsu_ink(reference_gray).ink
    candidate_ink = otsu_ink(candidate_gray).ink
    text_mask = make_box_mask(reference_gray.shape, text_boxes)
    reference_fraction = float(np.count_nonzero(reference_ink & text_mask)) / max(
        1, np.count_nonzero(text_mask)
    )
    candidate_fraction = float(np.count_nonzero(candidate_ink & text_mask)) / max(
        1, np.count_nonzero(text_mask)
    )
    ratios: list[float] = []
    lost = 0
    usable = 0
    for box in text_boxes:
        clipped = box.clipped(reference_gray.shape[1], reference_gray.shape[0])
        x0, y0 = int(math.floor(clipped.x0)), int(math.floor(clipped.y0))
        x1, y1 = int(math.ceil(clipped.x1)), int(math.ceil(clipped.y1))
        if x1 <= x0 or y1 <= y0:
            continue
        ref_patch = reference_ink[y0:y1, x0:x1]
        cand_patch = candidate_ink[y0:y1, x0:x1]
        ref_share = float(ref_patch.mean())
        if ref_share < 0.01:
            continue
        usable += 1
        cand_share = float(cand_patch.mean())
        ratios.append(cand_share / ref_share)
        if cand_share < 0.25 * ref_share:
            lost += 1
    blank_deltas: list[float] = []
    if blank_boxes:
        for box in blank_boxes:
            clipped = box.clipped(reference_gray.shape[1], reference_gray.shape[0])
            x0, y0 = int(math.floor(clipped.x0)), int(math.floor(clipped.y0))
            x1, y1 = int(math.ceil(clipped.x1)), int(math.ceil(clipped.y1))
            if x1 <= x0 or y1 <= y0:
                continue
            ref_share = float(reference_ink[y0:y1, x0:x1].mean())
            cand_share = float(candidate_ink[y0:y1, x0:x1].mean())
            blank_deltas.append(cand_share - ref_share)
    return {
        "text_box_count": len(text_boxes),
        "reference_text_ink_fraction": round(reference_fraction, 6),
        "candidate_text_ink_fraction": round(candidate_fraction, 6),
        "text_ink_retention": round(float(np.median(ratios)), 6) if ratios else None,
        "text_lost_box_fraction": round(lost / usable, 6) if usable else None,
        "blank_false_ink_delta": round(float(np.mean(blank_deltas)), 6)
        if blank_deltas
        else None,
        "blank_false_ink_max": round(float(np.max(blank_deltas)), 6)
        if blank_deltas
        else None,
    }


def mask_metrics(reference_mask: np.ndarray, candidate_mask: np.ndarray) -> dict:
    reference = reference_mask.astype(bool)
    candidate = candidate_mask.astype(bool)
    reference_count = int(np.count_nonzero(reference))
    candidate_count = int(np.count_nonzero(candidate))
    intersection = int(np.count_nonzero(reference & candidate))
    union = reference_count + candidate_count - intersection
    return {
        "reference_pixels": reference_count,
        "candidate_pixels": candidate_count,
        "iou": round(intersection / union, 6) if union else 1.0,
        "recall": round(intersection / reference_count, 6)
        if reference_count
        else (1.0 if candidate_count == 0 else 0.0),
        "precision": round(intersection / candidate_count, 6)
        if candidate_count
        else (1.0 if reference_count == 0 else 0.0),
        "intersection_pixels": intersection,
    }


def _polarity(gray: np.ndarray, text_mask: np.ndarray) -> dict:
    inside = gray[text_mask]
    outside = gray[~text_mask]
    if inside.size == 0 or outside.size == 0:
        return {"text_p10": None, "background_p90": None, "polarity": None}
    text_p10 = float(np.percentile(inside, 10))
    background_p90 = float(np.percentile(outside, 90))
    return {
        "text_p10": round(text_p10, 3),
        "background_p90": round(background_p90, 3),
        "polarity": round(background_p90 - text_p10, 3),
    }


def text_mask_metrics(
    reference: TextMask,
    candidate: TextMask,
    text_boxes: Sequence[PixelBox],
    field_boxes: Sequence[PixelBox] = (),
) -> dict:
    reference_gray = reference.gray
    candidate_gray = candidate.gray
    text_mask = make_box_mask(reference_gray.shape, text_boxes)
    ref_dark = reference_gray < 128
    cand_dark = candidate_gray < 128
    ref_dark_text = ref_dark & text_mask
    ref_text_count = int(np.count_nonzero(ref_dark_text))
    if ref_text_count:
        recall = int(np.count_nonzero(ref_dark_text & cand_dark)) / ref_text_count
        lost = int(np.count_nonzero(ref_dark_text & ~cand_dark)) / ref_text_count
    else:
        recall = None
        lost = None
    exclusion = text_mask | make_box_mask(reference_gray.shape, field_boxes)
    outside = ~exclusion
    reference_light = (reference_gray >= 200) & outside
    reference_light_count = int(np.count_nonzero(reference_light))
    if reference_light_count:
        false_dark = int(np.count_nonzero(reference_light & cand_dark)) / reference_light_count
    else:
        false_dark = None
    reference_polarity = _polarity(reference_gray, text_mask)
    candidate_polarity = _polarity(candidate_gray, text_mask)
    return {
        "ssim": round(ssim(candidate_gray, reference_gray), 6),
        "text_dark_recall": round(recall, 6) if recall is not None else None,
        "text_dark_lost_fraction": round(lost, 6) if lost is not None else None,
        "background_false_dark_fraction": round(false_dark, 6)
        if false_dark is not None
        else None,
        "reference_polarity": reference_polarity["polarity"],
        "candidate_polarity": candidate_polarity["polarity"],
        "reference_contrast_low": reference.contrast_low,
        "reference_contrast_high": reference.contrast_high,
        "candidate_contrast_low": candidate.contrast_low,
        "candidate_contrast_high": candidate.contrast_high,
        "candidate_inverted_pixels": candidate.inverted_pixels,
        "candidate_dark_tile_count": candidate.dark_tile_count,
        "false_inversion": (
            candidate_polarity["polarity"] is not None
            and reference_polarity["polarity"] is not None
            and reference_polarity["polarity"] > 0
            and candidate_polarity["polarity"] <= 0
        ),
    }


@dataclass(frozen=True)
class _Segment:
    x0: float
    y0: float
    x1: float
    y1: float
    orientation: str
    thickness: float


def _detect_segments(
    gray: np.ndarray,
    *,
    min_length_px: int,
    max_thickness_px: int,
) -> list[_Segment]:
    ink = otsu_ink(gray).ink.astype(np.uint8)
    segments: list[_Segment] = []
    for orientation, kernel in (
        ("h", np.ones((1, max(2, min_length_px)), np.uint8)),
        ("v", np.ones((max(2, min_length_px), 1), np.uint8)),
    ):
        opened = cv2.morphologyEx(ink, cv2.MORPH_OPEN, kernel)
        count, _labels, stats, _ = cv2.connectedComponentsWithStats(
            opened, connectivity=8
        )
        for label in range(1, count):
            left, top, width, height = (
                int(stats[label, cv2.CC_STAT_LEFT]),
                int(stats[label, cv2.CC_STAT_TOP]),
                int(stats[label, cv2.CC_STAT_WIDTH]),
                int(stats[label, cv2.CC_STAT_HEIGHT]),
            )
            if orientation == "h" and height > max_thickness_px + 1:
                continue
            if orientation == "v" and width > max_thickness_px + 1:
                continue
            segments.append(
                _Segment(
                    float(left),
                    float(top),
                    float(left + width),
                    float(top + height),
                    orientation,
                    float(height if orientation == "h" else width),
                )
            )
    return segments


@dataclass(frozen=True)
class GeometryStats:
    box_count: int
    printable_box_count: int
    total_sides: int
    matched_sides: int
    boxes_with_three_sides: int
    boxes_with_four_sides: int
    checkbox_count: int
    checkbox_recall: float | None
    edge_recall: float | None
    edge_precision: float | None
    extra_segments: int
    median_side_offset_px: float | None
    segment_count: int


def geometric_proxy(
    gray: np.ndarray,
    field_boxes: Sequence[PixelBox],
    *,
    tolerance_px: float,
    min_length_px: int,
    max_thickness_px: int,
    checkbox_boxes: Sequence[PixelBox] = (),
    frame_reference_gray: np.ndarray | None = None,
) -> GeometryStats:
    height, width = gray.shape
    segments = _detect_segments(
        gray, min_length_px=min_length_px, max_thickness_px=max_thickness_px
    )
    reference = gray if frame_reference_gray is None else frame_reference_gray
    reference_ink = otsu_ink(reference).ink

    def perimeter_coverage(box: PixelBox) -> float:
        clipped = box.clipped(width, height)
        x0, y0 = int(round(clipped.x0)), int(round(clipped.y0))
        x1, y1 = int(round(clipped.x1)), int(round(clipped.y1))
        band = max(1, int(round(tolerance_px)))
        x0c, x1c = max(0, x0 - band), min(width, x1 + band + 1)
        y0c, y1c = max(0, y0 - band), min(height, y1 + band + 1)
        if x1c <= x0c or y1c <= y0c:
            return 0.0
        patch = reference_ink[y0c:y1c, x0c:x1c]
        local_x0, local_x1 = x0 - x0c, min(patch.shape[1], x1 - x0c)
        local_y0, local_y1 = y0 - y0c, min(patch.shape[0], y1 - y0c)
        if local_x1 <= local_x0 or local_y1 <= local_y0:
            return 0.0
        top = patch[max(0, local_y0 - band) : local_y0 + band + 1, local_x0:local_x1]
        bottom = patch[local_y1 - band : local_y1 + band + 1, local_x0:local_x1]
        left = patch[local_y0:local_y1, max(0, local_x0 - band) : local_x0 + band + 1]
        right = patch[local_y0:local_y1, local_x1 - band : local_x1 + band + 1]
        coverage = []
        for part in (top, bottom):
            if part.size:
                coverage.append(float(np.count_nonzero(part.any(axis=0))) / part.shape[1])
        for part in (left, right):
            if part.size:
                coverage.append(float(np.count_nonzero(part.any(axis=1))) / part.shape[0])
        return max(coverage) if coverage else 0.0

    printable: list[PixelBox] = []
    for box in field_boxes:
        if perimeter_coverage(box) >= 0.3:
            printable.append(box)
    if not printable and checkbox_boxes:
        printable = list(checkbox_boxes)

    matched_segments: set[int] = set()
    matched_sides = 0
    total_sides = 0
    three = 0
    four = 0
    offsets: list[float] = []
    used_boxes = printable
    for box in used_boxes:
        clipped = box.clipped(width, height)
        sides = [
            ("h", clipped.y0, clipped.x0, clipped.x1),
            ("h", clipped.y1, clipped.x0, clipped.x1),
            ("v", clipped.x0, clipped.y0, clipped.y1),
            ("v", clipped.x1, clipped.y0, clipped.y1),
        ]
        box_matches = 0
        for orientation, coordinate, start, end in sides:
            total_sides += 1
            best_index = -1
            best_offset = float("inf")
            span = max(1e-6, end - start)
            for index, segment in enumerate(segments):
                if segment.orientation != orientation:
                    continue
                if orientation == "h":
                    segment_coordinate = (segment.y0 + segment.y1) / 2.0
                    overlap = max(0.0, min(segment.x1, end) - max(segment.x0, start))
                else:
                    segment_coordinate = (segment.x0 + segment.x1) / 2.0
                    overlap = max(0.0, min(segment.y1, end) - max(segment.y0, start))
                if overlap / span < 0.5:
                    continue
                offset = abs(segment_coordinate - coordinate)
                if offset <= tolerance_px and offset < best_offset:
                    best_offset = offset
                    best_index = index
            if best_index >= 0:
                box_matches += 1
                matched_sides += 1
                matched_segments.add(best_index)
                offsets.append(best_offset)
        if box_matches >= 3:
            three += 1
        if box_matches >= 4:
            four += 1

    extra = 0
    expanded = [
        box.clipped(width, height)
        for box in used_boxes
    ]
    for index, segment in enumerate(segments):
        if index in matched_segments:
            continue
        centre_x = (segment.x0 + segment.x1) / 2.0
        centre_y = (segment.y0 + segment.y1) / 2.0
        for box in expanded:
            if (
                box.x0 - tolerance_px <= centre_x <= box.x1 + tolerance_px
                and box.y0 - tolerance_px <= centre_y <= box.y1 + tolerance_px
            ):
                extra += 1
                break

    checkbox_matched = 0
    for box in checkbox_boxes:
        clipped = box.clipped(width, height)
        sides = [
            ("h", clipped.y0, clipped.x0, clipped.x1),
            ("h", clipped.y1, clipped.x0, clipped.x1),
            ("v", clipped.x0, clipped.y0, clipped.y1),
            ("v", clipped.x1, clipped.y0, clipped.y1),
        ]
        box_matches = 0
        for orientation, coordinate, start, end in sides:
            span = max(1e-6, end - start)
            for segment in segments:
                if segment.orientation != orientation:
                    continue
                if orientation == "h":
                    segment_coordinate = (segment.y0 + segment.y1) / 2.0
                    overlap = max(0.0, min(segment.x1, end) - max(segment.x0, start))
                else:
                    segment_coordinate = (segment.x0 + segment.x1) / 2.0
                    overlap = max(0.0, min(segment.y1, end) - max(segment.y0, start))
                if overlap / span >= 0.5 and abs(segment_coordinate - coordinate) <= tolerance_px:
                    box_matches += 1
                    break
        if box_matches >= 4:
            checkbox_matched += 1

    edge_recall = matched_sides / total_sides if total_sides else None
    edge_precision = (
        matched_sides / (matched_sides + extra)
        if (matched_sides + extra)
        else None
    )
    return GeometryStats(
        box_count=len(field_boxes),
        printable_box_count=len(printable),
        total_sides=total_sides,
        matched_sides=matched_sides,
        boxes_with_three_sides=three,
        boxes_with_four_sides=four,
        checkbox_count=len(checkbox_boxes),
        checkbox_recall=(
            round(checkbox_matched / len(checkbox_boxes), 6)
            if checkbox_boxes
            else None
        ),
        edge_recall=round(edge_recall, 6) if edge_recall is not None else None,
        edge_precision=round(edge_precision, 6)
        if edge_precision is not None
        else None,
        extra_segments=extra,
        median_side_offset_px=(
            round(float(np.median(offsets)), 3) if offsets else None
        ),
        segment_count=len(segments),
    )


@dataclass
class PageContext:
    """Reference image and independent ground truth for one rendered page."""

    image: np.ndarray
    page_width_pt: float
    page_height_pt: float
    dpi: float
    text_boxes: tuple[PixelBox, ...] = ()
    field_boxes: tuple[PixelBox, ...] = ()
    checkbox_boxes: tuple[PixelBox, ...] = ()
    blank_boxes: tuple[PixelBox, ...] = ()
    mask_config: MaskConfig = field(default_factory=MaskConfig)
    text_config: TextMaskConfig = field(default_factory=TextMaskConfig)

    def __post_init__(self) -> None:
        if self.image.ndim == 2:
            self.rgb = np.repeat(self.image[:, :, None], 3, axis=2)
        elif self.image.ndim == 3 and self.image.shape[2] == 3:
            self.rgb = self.image
        else:
            raise ValueError("PageContext image must be gray or RGB uint8")
        self.gray = luminance601(self.rgb)
        self.field_mask = build_field_mask(
            self.rgb, self.page_width_pt, self.page_height_pt, self.mask_config
        )
        self.text_mask = build_text_mask(
            self.rgb, self.field_mask.mask, self.field_mask.stats, self.text_config
        )
        self.min_length_px = max(2, int(round(8.0 * self.dpi / 72.0)))
        self.max_thickness_px = max(1, int(round(3.0 * self.dpi / 72.0)))
        self.tolerance_px = max(1.0, 2.0 * self.dpi / 72.0)


def evaluate_image(
    candidate: np.ndarray,
    context: PageContext,
    *,
    geometry: bool = True,
) -> dict:
    if candidate.ndim == 2:
        candidate_rgb = np.repeat(candidate[:, :, None], 3, axis=2)
    else:
        candidate_rgb = candidate[:, :, :3]
    if candidate_rgb.shape != context.rgb.shape:
        raise ValueError("candidate and reference shapes differ")
    candidate_gray = luminance601(candidate_rgb)
    candidate_field_mask = build_field_mask(
        candidate_rgb, context.page_width_pt, context.page_height_pt, context.mask_config
    )
    candidate_text_mask = build_text_mask(
        candidate_rgb,
        candidate_field_mask.mask,
        candidate_field_mask.stats,
        context.text_config,
    )
    lines = line_stats(
        candidate_gray,
        min_length_px=context.min_length_px,
        max_thickness_px=context.max_thickness_px,
    )
    geometry_stats = (
        geometric_proxy(
            candidate_gray,
            context.field_boxes,
            tolerance_px=context.tolerance_px,
            min_length_px=context.min_length_px,
            max_thickness_px=context.max_thickness_px,
            checkbox_boxes=context.checkbox_boxes,
            frame_reference_gray=context.gray,
        )
        if geometry
        else None
    )
    result = {
        "ssim_to_reference": round(ssim(candidate_gray, context.gray), 6),
        "contrast": contrast_stats(candidate_gray),
        "low_frequency_range": low_frequency_range(candidate_gray),
        "lines": {
            "ink_pixels": lines.ink_pixels,
            "line_ink_share": lines.line_ink_share,
            "horizontal_segments": lines.horizontal_segments,
            "vertical_segments": lines.vertical_segments,
            "max_horizontal_run_px": lines.max_horizontal_run_px,
            "max_vertical_run_px": lines.max_vertical_run_px,
        },
        "text": text_box_metrics(
            context.gray,
            candidate_gray,
            context.text_boxes,
            context.blank_boxes,
        ),
        "field_mask": {
            **mask_metrics(context.field_mask.mask, candidate_field_mask.mask),
            "evidence": candidate_field_mask.evidence,
            "reason": candidate_field_mask.reason,
            "background_source": candidate_field_mask.stats.source,
            "hole_count": candidate_field_mask.hole_count,
            "underline_count": candidate_field_mask.underline_count,
        },
        "text_mask": text_mask_metrics(
            context.text_mask,
            candidate_text_mask,
            context.text_boxes,
            context.field_boxes,
        ),
    }
    if geometry_stats is not None:
        result["geometry"] = {
            "box_count": geometry_stats.box_count,
            "printable_box_count": geometry_stats.printable_box_count,
            "total_sides": geometry_stats.total_sides,
            "matched_sides": geometry_stats.matched_sides,
            "boxes_with_three_sides": geometry_stats.boxes_with_three_sides,
            "boxes_with_four_sides": geometry_stats.boxes_with_four_sides,
            "checkbox_count": geometry_stats.checkbox_count,
            "checkbox_recall": geometry_stats.checkbox_recall,
            "edge_recall": geometry_stats.edge_recall,
            "edge_precision": geometry_stats.edge_precision,
            "extra_segments": geometry_stats.extra_segments,
            "median_side_offset_px": geometry_stats.median_side_offset_px,
            "segment_count": geometry_stats.segment_count,
        }
    return result

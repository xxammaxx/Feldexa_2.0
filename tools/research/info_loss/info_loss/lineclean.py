"""Deterministic ruling-line removal for the control raster.

The control keeps all text and removes long, thin, horizontal or vertical
ruling lines. It never uses PDF coordinates, labels or ground truth; only the
raster's own ink geometry. A line survives opening only when it is at least
``min_length_pt`` long and its connected component is no thicker than
``max_thickness_pt``. No colour, threshold or morphology decision depends on a
clock, a random source or the page content beyond the pixels.
"""
from __future__ import annotations

from dataclasses import dataclass

import numpy as np
from scipy import ndimage


@dataclass(frozen=True)
class LineCleanResult:
    gray: np.ndarray
    stats: dict


def otsu_threshold(gray: np.ndarray) -> int:
    hist = np.bincount(gray.ravel(), minlength=256).astype(np.float64)
    total = gray.size
    sum_all = float(np.dot(np.arange(256), hist))
    sum_background = 0.0
    weight_background = 0.0
    best = -1.0
    threshold = 128
    for value in range(256):
        weight_background += hist[value]
        if weight_background == 0:
            continue
        weight_foreground = total - weight_background
        if weight_foreground == 0:
            break
        sum_background += value * hist[value]
        mean_background = sum_background / weight_background
        mean_foreground = (sum_all - sum_background) / weight_foreground
        variance = weight_background * weight_foreground * (mean_background - mean_foreground) ** 2
        if variance > best:
            best = variance
            threshold = value
    return threshold


def _thin_components(mask: np.ndarray, *, min_length: int, max_thickness: int, horizontal: bool) -> np.ndarray:
    structure = (
        np.ones((1, min_length), dtype=bool)
        if horizontal
        else np.ones((min_length, 1), dtype=bool)
    )
    opened = ndimage.binary_opening(mask, structure=structure)
    labels, count = ndimage.label(opened, structure=np.ones((3, 3), dtype=bool))
    if count == 0:
        return opened
    keep = np.zeros_like(opened)
    for index, slice_ in enumerate(ndimage.find_objects(labels), start=1):
        if slice_ is None:
            continue
        height = slice_[0].stop - slice_[0].start
        width = slice_[1].stop - slice_[1].start
        thin = height <= max_thickness if horizontal else width <= max_thickness
        long_enough = width >= min_length if horizontal else height >= min_length
        if thin and long_enough:
            keep |= labels == index
    return keep


def remove_ruling_lines(
    gray: np.ndarray,
    *,
    dpi: float = 200.0,
    min_length_pt: float = 14.0,
    max_thickness_pt: float = 2.8,
) -> LineCleanResult:
    """Return a copy of ``gray`` with long thin rules painted white."""
    if gray.ndim != 2 or gray.dtype != np.uint8:
        raise ValueError("gray must be a 2-D uint8 array")
    threshold = otsu_threshold(gray)
    ink = gray <= threshold
    min_length = max(8, int(round(min_length_pt * dpi / 72.0)))
    max_thickness = max(1, int(round(max_thickness_pt * dpi / 72.0)))
    horizontal = _thin_components(
        ink, min_length=min_length, max_thickness=max_thickness, horizontal=True
    )
    vertical = _thin_components(
        ink, min_length=min_length, max_thickness=max_thickness, horizontal=False
    )
    lines = horizontal | vertical
    clean = gray.copy()
    clean[lines] = 255
    return LineCleanResult(
        gray=clean,
        stats={
            "dpi": dpi,
            "otsuThreshold": threshold,
            "minLengthPx": min_length,
            "maxThicknessPx": max_thickness,
            "inkPixels": int(ink.sum()),
            "linePixels": int(lines.sum()),
            "darkPixelsBefore": int((gray < 128).sum()),
            "darkPixelsAfter": int((clean < 128).sum()),
        },
    )


def ink_retention(
    before: np.ndarray,
    after: np.ndarray,
    rects: list[tuple[int, int, int, int]],
    *,
    threshold: int = 128,
) -> tuple[int, int, float | None]:
    """Dark pixels of ``before`` still dark in ``after`` inside each pixel rect."""
    total = 0
    kept = 0
    for x0, y0, x1, y1 in rects:
        x0 = max(0, x0)
        y0 = max(0, y0)
        x1 = min(before.shape[1], x1)
        y1 = min(before.shape[0], y1)
        if x1 <= x0 or y1 <= y0:
            continue
        original = before[y0:y1, x0:x1] < threshold
        result = after[y0:y1, x0:x1] < threshold
        total += int(original.sum())
        kept += int((original & result).sum())
    return kept, total, (kept / total if total else None)

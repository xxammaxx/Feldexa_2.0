"""Raster field-geometry prototype (OpenCV + NumPy).

The prototype mirrors the evidence a production raster path has: one grayscale
page render, the PDF text layer for label anchors (production supplies the
same anchors through OCR), and page points. It detects five general surfaces:

* a closed thin near-square hole -> a drawn option square (checkbox/radio);
* an enclosed table cell -> the blank writing band below its printed caption;
* a standalone writing rule -> the blank band directly above it;
* a tall low-ink enclosed area -> a multiline area;
* a compact text run followed by a long blank band -> a borderless field.

No form id, page coordinate, threshold fixture or product prediction is used.
All thresholds are page-point layout constants or raster-noise constants.
"""
from __future__ import annotations

import shutil
import subprocess
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Sequence

import cv2
import numpy as np

from .pdf_geometry import Word

__all__ = [
    "DetectorConfig",
    "RuleSegment",
    "DetectedField",
    "render_pdf",
    "binarize",
    "detect_rules",
    "detect_page_fields",
    "detect_document_fields",
    "page_px",
]

SURFACE_PRIORITY = {
    "checkbox": 0,
    "table_cell": 1,
    "shaded_band": 1,
    "multiline": 2,
    "writing_line": 3,
    "whitespace": 4,
    "open_frame": 5,
}


@dataclass(frozen=True)
class DetectorConfig:
    """General layout constants in points plus raster-noise constants."""

    dpi: float = 200.0
    print_margin_pt: float = 18.0
    min_checkbox_side_pt: float = 4.0
    max_checkbox_side_pt: float = 14.0
    max_checkbox_aspect: float = 1.35
    min_checkbox_fill: float = 0.75
    checkbox_frame_coverage: float = 0.80
    max_checkbox_frame_thickness_pt: float = 3.2
    checkbox_stroke_spread_pt: float = 0.8
    checkbox_expand_pt: float = 1.2
    min_cell_width_pt: float = 18.0
    min_cell_height_pt: float = 7.0
    max_cell_height_pt: float = 170.0
    caption_gap_pt: float = 2.0
    caption_blank_run_pt: float = 2.5
    max_band_ink_fraction: float = 0.045
    min_band_width_pt: float = 12.0
    min_band_height_pt: float = 6.0
    tall_cell_height_pt: float = 34.0
    wide_cell_width_pt: float = 120.0
    rule_min_length_pt: float = 20.0
    rule_max_thickness_pt: float = 2.0
    writing_band_min_height_pt: float = 10.0
    writing_band_max_height_pt: float = 24.0
    writing_band_gap_pt: float = 1.5
    whitespace_min_width_pt: float = 80.0
    whitespace_min_height_pt: float = 12.0
    shaded_min_height_pt: float = 12.0
    whitespace_max_height_pt: float = 34.0
    whitespace_label_gap_pt: float = 2.0
    dedupe_iou: float = 0.5


@dataclass(frozen=True)
class RuleSegment:
    """One morphologically opened printed line, in display points."""

    kind: str  # "h" | "v"
    x0: float
    y0: float
    x1: float
    y1: float

    @property
    def length_pt(self) -> float:
        return (self.x1 - self.x0) if self.kind == "h" else (self.y1 - self.y0)


@dataclass
class DetectedField:
    """One prototype candidate in display points."""

    page_index: int
    x: float
    y: float
    w: float
    h: float
    kind: str  # "text" | "checkbox"
    surface: str  # table_cell | writing_line | whitespace | multiline | open_frame | checkbox
    evidence: dict[str, float | int | str] = field(default_factory=dict)

    def as_tuple(self) -> tuple[float, float, float, float]:
        return (self.x, self.y, self.w, self.h)


def page_px(width_pt: float, height_pt: float, dpi: float) -> tuple[int, int]:
    return (int(round(width_pt * dpi / 72.0)), int(round(height_pt * dpi / 72.0)))


def render_pdf(pdf_path: str | Path, out_dir: str | Path, dpi: float = 200.0) -> list[Path]:
    """Render every page to a grayscale PNG with poppler, deterministically."""
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    prefix = out_dir / "page"
    expected = sorted(out_dir.glob("page-*.png"))
    if expected:
        return expected
    if shutil.which("pdftoppm") is None:
        raise RuntimeError("pdftoppm is required for the raster prototype")
    command = [
        "pdftoppm",
        "-r",
        f"{dpi:g}",
        "-png",
        "-gray",
        str(pdf_path),
        str(prefix),
    ]
    subprocess.run(command, check=True, capture_output=True, text=True)
    return sorted(out_dir.glob("page-*.png"))


def binarize(gray: np.ndarray) -> np.ndarray:
    """Return a 0/255 ink mask (255 = printed ink)."""
    blurred = cv2.GaussianBlur(gray, (3, 3), 0)
    _, otsu = cv2.threshold(blurred, 0, 255, cv2.THRESH_BINARY_INV + cv2.THRESH_OTSU)
    adaptive = cv2.adaptiveThreshold(
        blurred, 255, cv2.ADAPTIVE_THRESH_MEAN_C, cv2.THRESH_BINARY_INV, 31, 12
    )
    # Union: faint printed rules survive on grey scans, isolated noise is removed
    # by the one-pixel opening below.
    ink = cv2.bitwise_or(otsu, adaptive)
    ink = cv2.morphologyEx(ink, cv2.MORPH_OPEN, np.ones((2, 2), np.uint8))
    return ink


def detect_rules(ink: np.ndarray, width_pt: float, height_pt: float, dpi: float, config: DetectorConfig) -> list[RuleSegment]:
    scale = dpi / 72.0
    h_len = max(8, int(round(config.rule_min_length_pt * scale)))
    v_len = max(8, int(round(8.0 * scale)))
    horizontal = cv2.morphologyEx(
        ink, cv2.MORPH_OPEN, cv2.getStructuringElement(cv2.MORPH_RECT, (h_len, 1))
    )
    vertical = cv2.morphologyEx(
        ink, cv2.MORPH_OPEN, cv2.getStructuringElement(cv2.MORPH_RECT, (1, v_len))
    )
    rules: list[RuleSegment] = []
    for kind, image in (("h", horizontal), ("v", vertical)):
        count, _labels, stats, _centroids = cv2.connectedComponentsWithStats(image, connectivity=8)
        for index in range(1, count):
            x, y, w, h, _area = stats[index]
            if kind == "h":
                if w / scale < config.rule_min_length_pt or h / scale > config.rule_max_thickness_pt:
                    continue
            else:
                if h / scale < 8.0 or w / scale > config.rule_max_thickness_pt:
                    continue
            rules.append(
                RuleSegment(
                    kind=kind,
                    x0=x / scale,
                    y0=y / scale,
                    x1=(x + w) / scale,
                    y1=(y + h) / scale,
                )
            )
    return rules


def _background_components(ink: np.ndarray) -> tuple[int, np.ndarray, np.ndarray]:
    background = (ink == 0).astype(np.uint8)
    count, labels, stats, _centroids = cv2.connectedComponentsWithStats(background, connectivity=4)
    return count, labels, stats


def _hole_rect(stats: np.ndarray, index: int, scale: float) -> tuple[float, float, float, float]:
    x, y, w, h, _area = stats[index]
    return (x / scale, y / scale, w / scale, h / scale)


def _side_thicknesses_pt(
    ink: np.ndarray, stats: np.ndarray, index: int, scale: float
) -> tuple[float, float, float, float]:
    """Stroke thickness measured on the four mid-rays of one hole, in points."""
    x, y, w, h, _area = stats[index]
    height, width = ink.shape
    cx, cy = x + w // 2, y + h // 2
    values: list[float] = []
    for dx, dy in ((-1, 0), (1, 0), (0, -1), (0, 1)):
        run = 0
        if dx:
            px = x - 1 if dx < 0 else x + w
            while 0 <= px < width and ink[cy, px] > 0:
                run += 1
                px += dx
        else:
            py = y - 1 if dy < 0 else y + h
            while 0 <= py < height and ink[py, cx] > 0:
                run += 1
                py += dy
        values.append(run / scale)
    return tuple(values)  # type: ignore[return-value]


def _is_checkbox_hole(
    labels: np.ndarray,
    ink: np.ndarray,
    stats: np.ndarray,
    index: int,
    scale: float,
    config: DetectorConfig,
) -> tuple[bool, dict[str, float], float]:
    """Classify one enclosed hole as a drawn option square.

    The gate uses the *nominal drawn side* (white interior plus the measured
    stroke on both sides), exactly as a thin printed square appears after
    rasterisation. A 6-7 pt drawn option square can leave only a 3 pt white
    interior on a bold print; the nominal side keeps it a checkbox without
    lowering the minimum drawn size.
    """
    x, y, w, h, area = stats[index]
    wpt, hpt = w / scale, h / scale
    thicknesses = _side_thicknesses_pt(ink, stats, index, scale)
    thickness = sum(thicknesses) / len(thicknesses)
    spread = max(thicknesses) - min(thicknesses)
    nominal_w = wpt + 2 * thickness
    nominal_h = hpt + 2 * thickness
    if not (
        config.min_checkbox_side_pt <= nominal_w <= config.max_checkbox_side_pt
        and config.min_checkbox_side_pt <= nominal_h <= config.max_checkbox_side_pt
    ):
        return False, {}, 0.0
    aspect = max(nominal_w, nominal_h) / max(1e-9, min(nominal_w, nominal_h))
    if aspect > config.max_checkbox_aspect:
        return False, {}, 0.0
    fill = area / max(1, w * h)
    if fill < config.min_checkbox_fill:
        return False, {}, 0.0
    # A drawn square below the reliable 6 pt nominal size must be a clean
    # rectangle; glyph counters at 8-9 pt text offer only a 4-6 pt oval hole.
    if nominal_w < 6.0 and fill < 0.90:
        return False, {}, 0.0
    if max(thicknesses) > config.max_checkbox_frame_thickness_pt:
        return False, {}, 0.0
    if spread > config.checkbox_stroke_spread_pt:
        return False, {}, 0.0
    height, width = ink.shape
    bands = [
        ink[max(0, y - 2) : max(0, y - 1), max(0, x) : min(width, x + w)],
        ink[min(height, y + h + 1) : min(height, y + h + 2), max(0, x) : min(width, x + w)],
        ink[max(0, y) : min(height, y + h), max(0, x - 2) : max(0, x - 1)],
        ink[max(0, y) : min(height, y + h), min(width, x + w + 1) : min(width, x + w + 2)],
    ]
    sides = sum(
        1
        for band in bands
        if band.size and float((band > 0).mean()) >= config.checkbox_frame_coverage
    )
    if sides < 4:
        return False, {}, 0.0
    expansion = max(config.checkbox_expand_pt, thickness)
    return True, {
        "fill": round(fill, 3),
        "thickness_pt": round(thickness, 2),
        "stroke_spread_pt": round(spread, 2),
        "nominal_side_pt": round(nominal_w, 2),
    }, expansion


def _interior_ink(ink: np.ndarray, rect_pt: tuple[float, float, float, float], scale: float, pad_pt: float = 2.0) -> tuple[np.ndarray, tuple[int, int, int, int]]:
    x, y, w, h = rect_pt
    x0 = int(round(x * scale)) + int(round(pad_pt * scale))
    y0 = int(round(y * scale)) + int(round(pad_pt * scale))
    x1 = int(round((x + w) * scale)) - int(round(pad_pt * scale))
    y1 = int(round((y + h) * scale)) - int(round(pad_pt * scale))
    x0, y0 = max(0, x0), max(0, y0)
    x1, y1 = min(ink.shape[1], x1), min(ink.shape[0], y1)
    if x1 <= x0 or y1 <= y0:
        return np.zeros((0, 0), np.uint8), (x0, y0, x1, y1)
    return ink[y0:y1, x0:x1], (x0, y0, x1, y1)


def _caption_split(
    ink: np.ndarray,
    rect_pt: tuple[float, float, float, float],
    scale: float,
    config: DetectorConfig,
) -> tuple[float, float, float, float] | None:
    """Return the largest blank band inside a cell, in points.

    A ruled cell usually carries a printed caption at the top and a blank
    writing area below it. The writing area is the largest maximal run of
    ink-free raster rows inside the cell; the bottom-most run wins a tie.
    """
    x, y, w, h = rect_pt
    sub, (px0, py0, px1, py1) = _interior_ink(ink, rect_pt, scale)
    if sub.size == 0:
        return None
    # Thin internal ticks (segmented digit boxes) cover a small share of a
    # row, so they do not break a writing band. Caption glyph rows do.
    rows = (sub > 0).mean(axis=1) <= 0.08
    min_height_px = int(round(config.min_band_height_pt * scale))
    runs: list[tuple[int, int]] = []
    start = None
    for row_index, blank in enumerate(rows):
        if blank and start is None:
            start = row_index
        elif not blank and start is not None:
            runs.append((start, row_index - 1))
            start = None
    if start is not None:
        runs.append((start, len(rows) - 1))
    candidates = [
        (end - begin + 1, begin)
        for begin, end in runs
        if end - begin + 1 >= min_height_px
    ]
    if not candidates:
        return None
    # Longest run; for equal length prefer the lower one (writing area below a
    # caption).
    candidates.sort(key=lambda item: (item[0], item[1]))
    height_px, top_px = candidates[-1]
    band_top = (py0 + top_px) / scale
    band_bottom = (py0 + top_px + height_px) / scale
    band_left = px0 / scale
    band_width = (px1 - px0) / scale
    if band_bottom - band_top < config.min_band_height_pt:
        return None
    return (band_left, band_top, band_width, band_bottom - band_top)


def _blank_row_band(
    ink: np.ndarray,
    rect_pt: tuple[float, float, float, float],
    scale: float,
    config: DetectorConfig,
    max_row_density: float = 0.08,
) -> tuple[float, float, float, float] | None:
    """Largest blank band by *row ink density*.

    Unlike :func:`_caption_split`, a row carrying only thin vertical ticks
    (a segmented digit box) still counts as blank, because the ticks cover a
    small share of the width.
    """
    x, y, w, h = rect_pt
    sub, (px0, py0, px1, py1) = _interior_ink(ink, rect_pt, scale)
    if sub.size == 0:
        return None
    densities = (sub > 0).mean(axis=1)
    rows = densities <= max_row_density
    min_height_px = int(round(config.min_band_height_pt * scale))
    runs: list[tuple[int, int]] = []
    start = None
    for row_index, blank in enumerate(rows):
        if blank and start is None:
            start = row_index
        elif not blank and start is not None:
            runs.append((start, row_index - 1))
            start = None
    if start is not None:
        runs.append((start, len(rows) - 1))
    candidates = [(end - begin + 1, begin) for begin, end in runs if end - begin + 1 >= min_height_px]
    if not candidates:
        return None
    candidates.sort(key=lambda item: (item[0], item[1]))
    height_px, top_px = candidates[-1]
    return (
        px0 / scale,
        (py0 + top_px) / scale,
        (px1 - px0) / scale,
        height_px / scale,
    )


def _right_band(
    ink: np.ndarray,
    rect_pt: tuple[float, float, float, float],
    scale: float,
    config: DetectorConfig,
) -> tuple[float, float, float, float] | None:
    """Return a blank band to the right of a left-side caption, in points."""
    sub, (px0, py0, px1, py1) = _interior_ink(ink, rect_pt, scale)
    if sub.size == 0:
        return None
    columns = sub.any(axis=0)
    if not columns.any():
        return None
    last_ink_col = int(np.where(columns)[0][-1])
    ink_right = (px0 + last_ink_col + 1) / scale
    x, y, w, h = rect_pt
    band_left = ink_right + config.whitespace_label_gap_pt
    band_right = px1 / scale
    if band_right - band_left < config.whitespace_min_width_pt:
        return None
    band_top = py0 / scale
    band_height = (py1 - py0) / scale
    if band_height < config.whitespace_min_height_pt:
        return None
    if band_height > config.writing_band_max_height_pt * 2.0:
        return None
    return (band_left, band_top, band_right - band_left, band_height)


def _band_ink_fraction(ink: np.ndarray, rect_pt: tuple[float, float, float, float], scale: float) -> float:
    sub, _ = _interior_ink(ink, rect_pt, scale, pad_pt=1.0)
    return float((sub > 0).mean()) if sub.size else 1.0


def _dedupe(candidates: list[DetectedField], config: DetectorConfig) -> list[DetectedField]:
    def score(candidate: DetectedField) -> tuple[int, float]:
        return (SURFACE_PRIORITY.get(candidate.surface, 99), -(candidate.w * candidate.h))

    ordered = sorted(candidates, key=score)
    kept: list[DetectedField] = []
    for candidate in ordered:
        duplicate = False
        for other in kept:
            if _iou(candidate.as_tuple(), other.as_tuple()) >= config.dedupe_iou:
                duplicate = True
                break
        if not duplicate:
            kept.append(candidate)
    return sorted(kept, key=lambda c: (round(c.y, 2), round(c.x, 2), c.kind))


def _iou(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    ax, ay, aw, ah = a
    bx, by, bw, bh = b
    ix = max(0.0, min(ax + aw, bx + bw) - max(ax, bx))
    iy = max(0.0, min(ay + ah, by + bh) - max(ay, by))
    inter = ix * iy
    union = aw * ah + bw * bh - inter
    return inter / union if union > 0 else 0.0


def _covered_by_word(box: tuple[float, float, float, float], words: Sequence[Word], threshold: float = 0.5) -> bool:
    """Whether a printed word box covers most of ``box``.

    A drawn option square never sits inside a printed word; a glyph counter
    (the white inside an o/e/a) always does.
    """
    x, y, w, h = box
    area = max(1e-9, w * h)
    for word in words:
        ix = max(0.0, min(x + w, word.x1) - max(x, word.x0))
        iy = max(0.0, min(y + h, word.y1) - max(y, word.y0))
        if (ix * iy) / area >= threshold:
            return True
    return False


def detect_page_fields(
    gray: np.ndarray,
    width_pt: float,
    height_pt: float,
    page_index: int,
    words: Sequence[Word] = (),
    config: DetectorConfig | None = None,
) -> list[DetectedField]:
    """Detect prototype candidates on one rendered page."""
    config = config or DetectorConfig()
    scale = config.dpi / 72.0
    ink = binarize(gray)
    rules = detect_rules(ink, width_pt, height_pt, config.dpi, config)
    count, labels, stats = _background_components(ink)
    candidates: list[DetectedField] = []
    holes: list[tuple[int, tuple[float, float, float, float]]] = []

    for index in range(1, count):
        x, y, w, h, _area = stats[index]
        if x == 0 or y == 0 or x + w >= ink.shape[1] or y + h >= ink.shape[0]:
            continue  # page border / open margin
        rect = _hole_rect(stats, index, scale)
        holes.append((index, rect))
        is_checkbox, evidence, expansion = _is_checkbox_hole(labels, ink, stats, index, scale, config)
        if is_checkbox and _covered_by_word(
            (rect[0] - expansion, rect[1] - expansion, rect[2] + 2 * expansion, rect[3] + 2 * expansion),
            words,
        ):
            is_checkbox = False
        if is_checkbox:
            pad = expansion
            candidates.append(
                DetectedField(
                    page_index=page_index,
                    x=rect[0] - pad,
                    y=rect[1] - pad,
                    w=rect[2] + 2 * pad,
                    h=rect[3] + 2 * pad,
                    kind="checkbox",
                    surface="checkbox",
                    evidence=evidence,
                )
            )

    checkbox_indices = {
        index
        for index, _rect in holes
        if _is_checkbox_hole(labels, ink, stats, index, scale, config)[0]
    }
    cells: list[tuple[float, float, float, float]] = []
    child_squares: dict[int, int] = {}
    for index, rect in holes:
        x, y, w, h = rect
        if not (
            config.min_cell_width_pt <= w <= 560
            and config.min_cell_height_pt <= h <= config.max_cell_height_pt
            and w * h >= 100
        ):
            continue
        if y < config.print_margin_pt or y + h > height_pt - config.print_margin_pt:
            continue
        cells.append(rect)
        child_squares[index] = 0
        for other_index, other in holes:
            if other_index == index or other_index not in checkbox_indices:
                continue
            ox, oy, ow, oh = other
            if x <= ox and oy >= y and ox + ow <= x + w and oy + oh <= y + h:
                child_squares[index] += 1

    for index, rect in holes:
        if rect not in cells:
            continue
        x, y, w, h = rect
        if child_squares.get(index, 0) > 0:
            # An option row: the drawn squares are the fields, not the cell.
            continue
        band = _caption_split(ink, rect, scale, config)
        if band is not None and band[3] <= config.max_cell_height_pt:
            fraction = _band_ink_fraction(ink, band, scale)
            if fraction <= config.max_band_ink_fraction:
                surface = "multiline" if (h >= config.tall_cell_height_pt and w >= config.wide_cell_width_pt) else "table_cell"
                candidates.append(
                    DetectedField(
                        page_index=page_index,
                        x=band[0],
                        y=band[1],
                        w=band[2],
                        h=band[3],
                        kind="text",
                        surface=surface,
                        evidence={"cell_h": round(h, 2), "ink": round(fraction, 3)},
                    )
                )
                continue
        right = _right_band(ink, rect, scale, config)
        if right is not None:
            fraction = _band_ink_fraction(ink, right, scale)
            if fraction <= config.max_band_ink_fraction:
                candidates.append(
                    DetectedField(
                        page_index=page_index,
                        x=right[0],
                        y=right[1],
                        w=right[2],
                        h=right[3],
                        kind="text",
                        surface="table_cell",
                        evidence={"side": "right", "ink": round(fraction, 3)},
                    )
                )

    # Segmented writing boxes: three or more narrow cells (digit ticks) in one
    # row are one field. A full-height column divider stays a divider because
    # the resulting cells are wider and fewer.
    narrow = [
        rect
        for rect in cells
        if 8.0 <= rect[2] <= 32.0 and rect[3] >= 8.0
    ]
    narrow.sort(key=lambda rect: (round(rect[1], 1), rect[0]))
    used: set[int] = set()
    for index, seed in enumerate(narrow):
        if index in used:
            continue
        chain = [seed]
        usage = [index]
        for other_index in range(index + 1, len(narrow)):
            if other_index in used:
                continue
            other = narrow[other_index]
            last = chain[-1]
            same_row = abs(other[1] - last[1]) <= 2.0 and abs(other[3] - last[3]) <= 2.0
            gap = other[0] - (last[0] + last[2])
            if same_row and 0.0 <= gap <= 4.0:
                chain.append(other)
                usage.append(other_index)
            elif same_row and gap > 4.0:
                break
        if len(chain) < 3:
            continue
        union = (
            chain[0][0],
            min(item[1] for item in chain),
            (chain[-1][0] + chain[-1][2]) - chain[0][0],
            max(item[3] for item in chain),
        )
        if union[2] < 40.0:
            continue
        band = _blank_row_band(ink, union, scale, config)
        if band is None:
            continue
        candidates.append(
            DetectedField(
                page_index=page_index,
                x=band[0],
                y=band[1],
                w=band[2],
                h=band[3],
                kind="text",
                surface="table_cell",
                evidence={"segments": len(chain)},
            )
        )
        used.update(usage)

    # Photometric shaded writing bands: a long run of uniform light-grey
    # pixels is a printed input area on forms that mark inputs with shading
    # instead of a frame.
    grey = ((gray > 195) & (gray < 250)).astype(np.uint8)
    row_runs = np.zeros(grey.shape[0], dtype=np.int32)
    row_left = np.full(grey.shape[0], -1, dtype=np.int32)
    row_right = np.full(grey.shape[0], -1, dtype=np.int32)
    for row_index in range(grey.shape[0]):
        row = grey[row_index].astype(np.int8)
        padded = np.concatenate(([0], row, [0]))
        delta = np.diff(padded)
        starts = np.flatnonzero(delta == 1)
        ends = np.flatnonzero(delta == -1)
        if starts.size:
            lengths = ends - starts
            best_index = int(np.argmax(lengths))
            best = int(lengths[best_index])
            best_start = int(starts[best_index])
            row_runs[row_index] = best
            row_left[row_index] = best_start
            row_right[row_index] = best_start + best
    min_run_px = int(round(40.0 * scale))
    shaded_rows = row_runs >= min_run_px
    run_start = None
    shaded_runs: list[tuple[int, int]] = []
    for row_index, filled in enumerate(shaded_rows):
        if filled and run_start is None:
            run_start = row_index
        elif not filled and run_start is not None:
            shaded_runs.append((run_start, row_index - 1))
            run_start = None
    if run_start is not None:
        shaded_runs.append((run_start, len(shaded_rows) - 1))
    for begin, end in shaded_runs:
        height_pt = (end - begin + 1) / scale
        if not (config.shaded_min_height_pt <= height_pt <= config.max_cell_height_pt):
            continue
        left = int(row_left[begin : end + 1].min())
        right = int(row_right[begin : end + 1].max())
        if left < 0 or right <= left:
            continue
        rect = (left / scale, begin / scale, (right - left) / scale, height_pt)
        band = _caption_split(ink, rect, scale, config)
        if band is None:
            band = rect
        if band[3] < config.shaded_min_height_pt:
            continue
        if _band_ink_fraction(ink, band, scale) > config.max_band_ink_fraction:
            continue
        candidates.append(
            DetectedField(
                page_index=page_index,
                x=band[0],
                y=band[1],
                w=band[2],
                h=band[3],
                kind="text",
                surface="shaded_band",
                evidence={"band_h": round(height_pt, 2)},
            )
        )

    # Standalone writing rules that no cell already covers.
    for rule in rules:
        if rule.kind != "h" or rule.length_pt < 25:
            continue
        if any(
            rect[0] - 4 <= rule.x0
            and rule.x1 <= rect[0] + rect[2] + 4
            and rect[1] - 4 <= rule.y0 <= rect[1] + rect[3] + 4
            for rect in cells
        ):
            continue
        vertical_ends = sum(
            1
            for other in rules
            if other.kind == "v"
            and (abs(other.x0 - rule.x0) <= 2 or abs(other.x0 - rule.x1) <= 2)
            and other.y0 - 2 <= rule.y0 <= other.y1 + 2
        )
        if vertical_ends >= 2:
            continue  # a cell border, not an underline
        text_height = _nearby_text_height(words, rule)
        band_h = min(
            config.writing_band_max_height_pt,
            max(config.writing_band_min_height_pt, text_height * 1.6 if text_height else 14.0),
        )
        band = (
            rule.x0,
            rule.y0 - band_h,
            rule.length_pt,
            band_h,
        )
        if band[1] < config.print_margin_pt:
            continue
        if _band_ink_fraction(ink, band, scale) <= config.max_band_ink_fraction:
            candidates.append(
                DetectedField(
                    page_index=page_index,
                    x=band[0],
                    y=band[1],
                    w=band[2],
                    h=band[3],
                    kind="text",
                    surface="writing_line",
                    evidence={"rule_len_pt": round(rule.length_pt, 1)},
                )
            )

    # Borderless whitespace: a compact text run followed by a long blank band.
    for word in words:
        height = word.y1 - word.y0
        if height < 5.0 or height > 40.0:
            continue
        band_top = word.y0 - 1.0
        band_bottom = word.y1 + 1.0
        if band_bottom - band_top > config.whitespace_max_height_pt:
            continue
        left = word.x1 + config.whitespace_label_gap_pt
        right_limit = min(width_pt - config.print_margin_pt, left + 360.0)
        if right_limit - left < config.whitespace_min_width_pt:
            continue
        if band_bottom - band_top < config.whitespace_min_height_pt:
            continue
        if band_top < config.print_margin_pt or band_bottom > height_pt - config.print_margin_pt:
            continue
        x0 = int(round(left * scale))
        x1 = int(round(right_limit * scale))
        y0 = int(round(band_top * scale))
        y1 = int(round(band_bottom * scale))
        if x1 <= x0 or y1 <= y0:
            continue
        strip = ink[y0:y1, x0:x1]
        columns = strip.any(axis=0)
        if not columns.any():
            continue  # trailing margin, not a bounded writing band
        first_ink = int(np.argmax(columns))
        blank_width = first_ink / scale
        if blank_width < config.whitespace_min_width_pt:
            continue
        band = (left, band_top, blank_width, band_bottom - band_top)
        if _band_ink_fraction(ink, band, scale) <= config.max_band_ink_fraction:
            candidates.append(
                DetectedField(
                    page_index=page_index,
                    x=band[0],
                    y=band[1],
                    w=band[2],
                    h=band[3],
                    kind="text",
                    surface="whitespace",
                    evidence={"label_len_pt": round(word.x1 - word.x0, 1)},
                )
            )

    # Three-sided frame completion: a rectangle closed on three sides whose
    # interior is blank becomes a fourth-side candidate.
    for i, left in enumerate(rules):
        if left.kind != "v":
            continue
        for right in rules[i + 1 :]:
            if right.kind != "v":
                continue
            width = right.x0 - left.x0
            if not (config.min_cell_width_pt <= width <= 560):
                continue
            top = max(left.y0, right.y0)
            bottom = min(left.y1, right.y1)
            if bottom - top < config.min_cell_height_pt:
                continue
            if bottom - top > config.max_cell_height_pt:
                continue
            alignment = 6.0
            has_top = any(
                other.kind == "h"
                and abs(other.y0 - top) <= 2
                and abs(other.x0 - left.x0) <= alignment
                and abs(other.x1 - right.x0) <= alignment
                for other in rules
            )
            has_bottom = any(
                other.kind == "h"
                and abs(other.y0 - bottom) <= 2
                and abs(other.x0 - left.x0) <= alignment
                and abs(other.x1 - right.x0) <= alignment
                for other in rules
            )
            if has_top and has_bottom:
                continue
            if not (has_top or has_bottom):
                continue
            frame = (left.x0, top, width, bottom - top)
            if any(_iou(frame, cell) >= 0.8 for cell in cells):
                continue
            band = _caption_split(ink, frame, scale, config)
            if band is None:
                band = frame
            if band[3] < config.min_band_height_pt:
                continue
            if _band_ink_fraction(ink, band, scale) <= config.max_band_ink_fraction:
                candidates.append(
                    DetectedField(
                        page_index=page_index,
                        x=band[0],
                        y=band[1],
                        w=band[2],
                        h=band[3],
                        kind="text",
                        surface="open_frame",
                        evidence={"open_sides": 1},
                    )
                )

    return _dedupe(candidates, config)


def _nearby_text_height(words: Sequence[Word], rule: RuleSegment) -> float:
    best = 0.0
    for word in words:
        height = word.y1 - word.y0
        if height <= 0:
            continue
        if rule.x0 - 40 <= word.x0 <= rule.x1 + 40 and rule.y0 - 40 <= word.y1 <= rule.y0 + 4:
            best = max(best, height)
    return best


def detect_document_fields(
    pages: Sequence[tuple[np.ndarray, float, float, Sequence[Word]]],
    config: DetectorConfig | None = None,
) -> list[DetectedField]:
    """Detect candidates for a document from rendered pages and word boxes."""
    config = config or DetectorConfig()
    fields: list[DetectedField] = []
    for page_index, (gray, width_pt, height_pt, words) in enumerate(pages):
        fields.extend(detect_page_fields(gray, width_pt, height_pt, page_index, words, config))
    return fields

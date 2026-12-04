"""Inputs for the pre-processing lab: PDF rendering, text layer, GT boxes.

Everything here reads host-local files. Nothing is downloaded, no product
prediction is read, and no ground truth is modified. Rendered pages are
returned as RGB ``uint8`` arrays; boxes are converted from PDF points to pixels
with :class:`~recognition_optimizer.preprocess.transforms.PageScale`.
"""
from __future__ import annotations

import json
import math
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable, Sequence

import cv2
import numpy as np

from .evaluate import PageContext, PixelBox
from .transforms import PageScale

__all__ = [
    "PageRender",
    "render_page",
    "page_size_pt",
    "text_boxes_pt",
    "load_ground_truth",
    "load_context",
    "load_png",
    "save_png",
    "degrade_page",
    "degradation_kinds",
]

_PAGE_SIZE = re.compile(r"Page(?:\s+\d+)?\s+size:\s+([0-9.]+)\s+x\s+([0-9.]+)\s+pts")

# ``pdftotext -bbox-layout`` copies glyphs verbatim; a text layer may contain
# XML-1.0-invalid control characters (for example BEL) that make the document
# unparseable. They carry no geometry, so drop them before parsing.
_XML_INVALID = re.compile(r"[\x00-\x08\x0B\x0C\x0E-\x1F]")


@dataclass(frozen=True)
class PageRender:
    pdf: Path
    page_index: int  # zero-based
    dpi: float
    width_pt: float
    height_pt: float
    rgb: np.ndarray

    @property
    def scale(self) -> PageScale:
        return PageScale(self.dpi)


def page_size_pt(pdf: Path, page_index: int) -> tuple[float, float]:
    completed = subprocess.run(
        ["pdfinfo", "-f", str(page_index + 1), "-l", str(page_index + 1), str(pdf)],
        capture_output=True,
        text=True,
    )
    if completed.returncode != 0:
        raise RuntimeError(f"pdfinfo failed: {completed.stderr.strip()}")
    match = _PAGE_SIZE.search(completed.stdout)
    if match is None:
        raise RuntimeError(f"page size not found in pdfinfo output for {pdf.name}")
    return float(match.group(1)), float(match.group(2))


def render_page(pdf: str | Path, page_index: int, dpi: float) -> PageRender:
    pdf = Path(pdf)
    if not pdf.exists():
        raise FileNotFoundError(pdf)
    width_pt, height_pt = page_size_pt(pdf, page_index)
    with tempfile.TemporaryDirectory(prefix="rec-preprocess-") as directory:
        prefix = Path(directory) / "page"
        completed = subprocess.run(
            [
                "pdftoppm",
                "-r",
                str(dpi),
                "-png",
                "-f",
                str(page_index + 1),
                "-l",
                str(page_index + 1),
                "-singlefile",
                str(pdf),
                str(prefix),
            ],
            capture_output=True,
            text=True,
        )
        if completed.returncode != 0:
            raise RuntimeError(f"pdftoppm failed: {completed.stderr.strip()}")
        image = cv2.imread(str(prefix) + ".png", cv2.IMREAD_COLOR)
    if image is None:
        raise RuntimeError("rendered PNG could not be read")
    rgb = cv2.cvtColor(image, cv2.COLOR_BGR2RGB)
    return PageRender(pdf, page_index, float(dpi), width_pt, height_pt, rgb)


def text_boxes_pt(pdf: str | Path, page_index: int) -> list[PixelBox]:
    """Text-line boxes from the PDF text layer, in page points, top-left origin."""
    completed = subprocess.run(
        [
            "pdftotext",
            "-bbox-layout",
            "-f",
            str(page_index + 1),
            "-l",
            str(page_index + 1),
            "-enc",
            "UTF-8",
            str(pdf),
            "-",
        ],
        capture_output=True,
        text=True,
    )
    if completed.returncode != 0:
        raise RuntimeError(f"pdftotext failed: {completed.stderr.strip()}")
    if not completed.stdout.strip():
        return []
    root = ET.fromstring(_XML_INVALID.sub("", completed.stdout))
    namespace = "{http://www.w3.org/1999/xhtml}"
    pages = list(root.iter(namespace + "page"))
    if not pages:
        return []
    page = pages[0]
    boxes: list[PixelBox] = []
    for line in page.iter(namespace + "line"):
        x0 = float(line.get("xMin", "0"))
        y0 = float(line.get("yMin", "0"))
        x1 = float(line.get("xMax", "0"))
        y1 = float(line.get("yMax", "0"))
        if x1 > x0 and y1 > y0:
            boxes.append(PixelBox(x0, y0, x1, y1))
    return boxes


def _erode_box(box: PixelBox, fraction: float) -> PixelBox:
    dx = box.width * fraction
    dy = box.height * fraction
    if box.width - 2 * dx <= 0 or box.height - 2 * dy <= 0:
        return box
    return PixelBox(box.x0 + dx, box.y0 + dy, box.x1 - dx, box.y1 - dy)


def load_ground_truth(
    path: str | Path, page_index: int
) -> tuple[list[PixelBox], list[PixelBox], list[PixelBox]]:
    """Load independent GT boxes for one zero-based page.

    Supports the FEX-DE corpus GT 1.1.0 object (``fields`` with ``rect`` in
    page points) and the vector checkbox list (``[{page: 1-based, bbox: ...}]``).

    Returns ``(field_boxes, checkbox_boxes, blank_boxes)`` all in points. A
    *blank* box is the eroded interior of a text-like field, used to measure
    false ink; printed checkbox/radio glyphs are never treated as blank.
    """
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    field_boxes: list[PixelBox] = []
    checkbox_boxes: list[PixelBox] = []
    blank_boxes: list[PixelBox] = []
    if isinstance(data, list):
        for record in data:
            if int(record.get("page", 1)) - 1 != page_index:
                continue
            x0, y0, x1, y1 = (float(value) for value in record["bbox"])
            checkbox_boxes.append(PixelBox(x0, y0, x1, y1))
        return field_boxes, checkbox_boxes, blank_boxes
    for entry in data.get("fields", []):
        if int(entry.get("pageIndex", 0)) != page_index:
            continue
        raw = entry.get("rect") or {}
        if "xPt" in raw:
            box = PixelBox(
                float(raw["xPt"]),
                float(raw["yPt"]),
                float(raw["xPt"]) + float(raw["widthPt"]),
                float(raw["yPt"]) + float(raw["heightPt"]),
            )
        else:
            box = PixelBox(
                float(raw["x"]),
                float(raw["y"]),
                float(raw["x"]) + float(raw["width"]),
                float(raw["y"]) + float(raw["height"]),
            )
        field_boxes.append(box)
        field_type = str(entry.get("type", "text")).lower()
        if field_type in ("checkbox", "radio"):
            checkbox_boxes.append(box)
        elif field_type in ("text", "multiline", "date", "number", "choice"):
            blank_boxes.append(_erode_box(box, 0.2))
    return field_boxes, checkbox_boxes, blank_boxes


def _to_pixels(boxes: Iterable[PixelBox], scale: PageScale) -> tuple[PixelBox, ...]:
    return tuple(
        PixelBox(
            box.x0 * scale.dpi / 72.0,
            box.y0 * scale.dpi / 72.0,
            box.x1 * scale.dpi / 72.0,
            box.y1 * scale.dpi / 72.0,
        )
        for box in boxes
    )


def load_context(
    pdf: str | Path,
    page_index: int,
    dpi: float,
    *,
    gt_path: str | Path | None = None,
    with_text: bool = True,
) -> tuple[PageRender, PageContext]:
    render = render_page(pdf, page_index, dpi)
    scale = render.scale
    text: tuple[PixelBox, ...] = ()
    if with_text:
        text = _to_pixels(text_boxes_pt(pdf, page_index), scale)
    field_boxes: tuple[PixelBox, ...] = ()
    checkbox_boxes: tuple[PixelBox, ...] = ()
    blank_boxes: tuple[PixelBox, ...] = ()
    if gt_path is not None:
        fields, checkboxes, blanks = load_ground_truth(gt_path, page_index)
        field_boxes = _to_pixels(fields, scale)
        checkbox_boxes = _to_pixels(checkboxes, scale)
        blank_boxes = _to_pixels(blanks, scale)
    context = PageContext(
        image=render.rgb,
        page_width_pt=render.width_pt,
        page_height_pt=render.height_pt,
        dpi=render.dpi,
        text_boxes=text,
        field_boxes=field_boxes,
        checkbox_boxes=checkbox_boxes,
        blank_boxes=blank_boxes,
    )
    return render, context


def load_png(path: str | Path) -> np.ndarray:
    image = cv2.imread(str(path), cv2.IMREAD_COLOR)
    if image is None:
        raise FileNotFoundError(path)
    return cv2.cvtColor(image, cv2.COLOR_BGR2RGB)


def save_png(path: str | Path, image: np.ndarray) -> None:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    if image.ndim == 2:
        image = cv2.cvtColor(image, cv2.COLOR_GRAY2BGR)
    else:
        image = cv2.cvtColor(image, cv2.COLOR_RGB2BGR)
    if not cv2.imwrite(str(path), image):
        raise RuntimeError(f"could not write {path}")


def degradation_kinds() -> tuple[str, ...]:
    return ("shadow", "vignette", "rotation", "noise", "jpeg")


def degrade_page(
    rgb: np.ndarray,
    *,
    shadow_strength: float = 0.45,
    vignette_strength: float = 0.22,
    rotation_deg: float = 1.5,
    noise_sigma: float = 6.0,
    jpeg_quality: int = 70,
    seed: int = 20261204,
) -> np.ndarray:
    """Deterministic synthetic scan degradation (a stress case, not real data).

    The clean render is the ideal; this function creates a controlled degraded
    input so a correction can be measured against what it should restore.
    """
    if rgb.dtype != np.uint8 or rgb.ndim != 3:
        raise ValueError("rgb must be an RGB uint8 image")
    source = rgb.astype(np.float32)
    height, width = source.shape[:2]
    generator = np.random.default_rng(seed)

    # Smooth shadow from a horizon gradient plus one seeded soft blob.
    x = np.linspace(0.0, 1.0, width, dtype=np.float32)[None, :]
    y = np.linspace(0.0, 1.0, height, dtype=np.float32)[:, None]
    illumination = (
        1.0 - shadow_strength * np.power(np.clip(x, 0.0, 1.0), 1.6)
    ) * np.ones((height, 1), dtype=np.float32)
    cx = float(generator.uniform(0.35, 0.75))
    cy = float(generator.uniform(0.3, 0.75))
    radius = float(generator.uniform(0.35, 0.6))
    blob = np.exp(-(((x - cx) ** 2 + (y - cy) ** 2) / (2.0 * radius ** 2)))
    illumination *= 1.0 - shadow_strength * 0.8 * blob

    # Radial vignette.
    radial = np.sqrt((x - 0.5) ** 2 + (y - 0.5) ** 2) / math.sqrt(0.5)
    illumination *= 1.0 - vignette_strength * np.clip(radial, 0.0, 1.0) ** 2
    source *= illumination[:, :, None]

    if rotation_deg:
        centre = ((width - 1) / 2.0, (height - 1) / 2.0)
        matrix = cv2.getRotationMatrix2D(centre, rotation_deg, 1.0)
        source = cv2.warpAffine(
            source,
            matrix,
            (width, height),
            flags=cv2.INTER_LINEAR,
            borderMode=cv2.BORDER_REPLICATE,
        )
    if noise_sigma > 0:
        noise = generator.normal(0.0, noise_sigma, size=source.shape)
        source += noise
    degraded = np.clip(np.rint(source), 0, 255).astype(np.uint8)
    if jpeg_quality and jpeg_quality < 100:
        bgr = cv2.cvtColor(degraded, cv2.COLOR_RGB2BGR)
        success, encoded = cv2.imencode(
            ".jpg", bgr, [cv2.IMWRITE_JPEG_QUALITY, int(jpeg_quality)]
        )
        if not success:
            raise RuntimeError("JPEG degradation encoding failed")
        decoded = cv2.imdecode(encoded, cv2.IMREAD_COLOR)
        degraded = cv2.cvtColor(decoded, cv2.COLOR_BGR2RGB)
    return degraded

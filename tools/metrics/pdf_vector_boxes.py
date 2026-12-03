#!/usr/bin/env python3
"""Extract printed checkbox squares from a tagged, vector-drawn PDF.

The Wohngeld form draws every printed option checkbox as a closed, thin
stroked square. The square geometry is vector ground truth, independent of the
rendered pixels and of the production detector. A square is an option/answer
control when it sits in a row with credible printed text nearby; the label text
itself is free-form ("Rente", "Hauptmieter(in)", "Kosten für Heizung und
Warmwasser"), so this tool must not depend on a fixed option-word list.

Usage:
    python3 tools/metrics/pdf_vector_boxes.py \
        --pdf <Wohngeldantrag.pdf> --output <checkbox-gt.json>

The tool writes a JSON array of `{page, bbox}` records with a 1-based page
number and a `[x0, y0, x1, y1]` display-space bbox in PDF points (top-left
origin). It never prints document text.
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path


def _transform_to_points(element: ET.Element) -> list[tuple[float, float]]:
    transform = element.get("transform", "1 0 0 1 0 0").split()
    if len(transform) != 6:
        return []
    a, b, c, d, e, f = (float(value) for value in transform)
    points: list[tuple[float, float]] = []
    for child in element:
        if child.tag not in ("moveto", "lineto"):
            continue
        x = float(child.get("x", "0"))
        y = float(child.get("y", "0"))
        points.append((a * x + c * y + e, b * x + d * y + f))
    return points


# A printed option square is a thin, closed, near-square vector path. The form
# uses .72 pt (and .75 pt) strokes; decorative frames are thicker and larger.
_SQUARE_LINEWIDTHS = frozenset((".72", ".75", "0.72", "0.75"))
_MIN_SIDE_PT = 4.0
_MAX_SIDE_PT = 14.0
_MAX_SIDE_SKEW_PT = 0.25
# A checkbox row prints its label next to the square. 40 pt admits the form's
# table cells while still rejecting a shape without a nearby label.
_MAX_LABEL_DISTANCE_PT = 40.0
_MIN_LABEL_LETTERS = 2
# Two closed paths over the same square are one control (duplicate trace path).
_DUPLICATE_IOU = 0.5


def _text_lines_from_root(
    root: ET.Element,
) -> dict[int, list[tuple[str, float, float, float, float]]]:
    namespace = "{http://www.w3.org/1999/xhtml}"
    lines: dict[int, list[tuple[str, float, float, float, float]]] = {}
    for index, page in enumerate(root.iter(namespace + "page"), start=1):
        page_lines = []
        for line in page.iter(namespace + "line"):
            text = " ".join(
                (word.text or "") for word in line.iter(namespace + "word")
            ).strip()
            if not text:
                continue
            page_lines.append(
                (
                    text,
                    float(line.get("xMin", "0")),
                    float(line.get("yMin", "0")),
                    float(line.get("xMax", "0")),
                    float(line.get("yMax", "0")),
                )
            )
        lines[index] = page_lines
    return lines


def _text_lines(pdf: Path) -> dict[int, list[tuple[str, float, float, float, float]]]:
    completed = subprocess.run(
        ["pdftotext", "-bbox-layout", "-enc", "UTF-8", str(pdf), "-"],
        capture_output=True,
        text=True,
    )
    if completed.returncode != 0:
        raise SystemExit(f"pdftotext failed: {completed.stderr.strip()}")
    return _text_lines_from_root(ET.fromstring(completed.stdout))


def _nearest_text(
    lines: list[tuple[str, float, float, float, float]],
    x0: float,
    y0: float,
    x1: float,
    y1: float,
) -> tuple[float, str] | None:
    best: tuple[float, str] | None = None
    best_distance = float("inf")
    for text, lx0, ly0, lx1, ly1 in lines:
        dx = max(0.0, max(lx0 - x1, x0 - lx1))
        dy = max(0.0, max(ly0 - y1, y0 - ly1))
        distance = (dx * dx + dy * dy) ** 0.5
        if distance < best_distance:
            best_distance = distance
            best = (distance, text)
    return best


def _has_credible_label(text: str) -> bool:
    """Rejects punctuation or bare numbers, not free-form option labels."""
    return sum(1 for character in text if character.isalpha()) >= _MIN_LABEL_LETTERS


def _iou(
    first: list[float], second: list[float]
) -> float:
    x0 = max(first[0], second[0])
    y0 = max(first[1], second[1])
    x1 = min(first[2], second[2])
    y1 = min(first[3], second[3])
    intersection = max(0.0, x1 - x0) * max(0.0, y1 - y0)
    if intersection <= 0:
        return 0.0
    first_area = (first[2] - first[0]) * (first[3] - first[1])
    second_area = (second[2] - second[0]) * (second[3] - second[1])
    union = first_area + second_area - intersection
    return intersection / union if union > 0 else 0.0


def _without_duplicates(boxes: list[dict[str, object]]) -> list[dict[str, object]]:
    kept: list[dict[str, object]] = []
    for box in boxes:
        duplicate = any(
            box["page"] == other["page"]
            and _iou(box["bbox"], other["bbox"]) >= _DUPLICATE_IOU
            for other in kept
        )
        if not duplicate:
            kept.append(box)
    return kept


def _extract_from_trace(
    trace_root: ET.Element,
    lines: dict[int, list[tuple[str, float, float, float, float]]],
) -> list[dict[str, object]]:
    boxes: list[dict[str, object]] = []
    for page in trace_root.findall("page"):
        page_number = int(page.get("number", "0"))
        for element in page.iter("stroke_path"):
            if not any(child.tag == "closepath" for child in element):
                continue
            if element.get("linewidth") not in _SQUARE_LINEWIDTHS:
                continue
            points = _transform_to_points(element)
            if not points:
                continue
            xs = [point[0] for point in points]
            ys = [point[1] for point in points]
            x0, x1 = min(xs), max(xs)
            y0, y1 = min(ys), max(ys)
            width, height = x1 - x0, y1 - y0
            if not (_MIN_SIDE_PT <= width <= _MAX_SIDE_PT):
                continue
            if not (_MIN_SIDE_PT <= height <= _MAX_SIDE_PT):
                continue
            if abs(width - height) > _MAX_SIDE_SKEW_PT:
                continue
            nearest = _nearest_text(lines.get(page_number, []), x0, y0, x1, y1)
            if nearest is None or nearest[0] >= _MAX_LABEL_DISTANCE_PT:
                continue
            if not _has_credible_label(nearest[1]):
                continue
            boxes.append(
                {
                    "page": page_number,
                    "bbox": [round(x0, 2), round(y0, 2), round(x1, 2), round(y1, 2)],
                }
            )
    boxes.sort(key=lambda box: (box["page"], box["bbox"]))
    return _without_duplicates(boxes)


def extract(pdf: Path) -> list[dict[str, object]]:
    with tempfile.TemporaryDirectory(prefix="t403-vector-") as directory:
        trace = Path(directory) / "trace.xml"
        completed = subprocess.run(
            ["mutool", "draw", "-F", "trace", "-o", str(trace), str(pdf)],
            capture_output=True,
            text=True,
        )
        if completed.returncode != 0:
            raise SystemExit(
                f"mutool draw -F trace failed: {completed.stderr.strip()}"
            )
        root = ET.parse(trace).getroot()
        lines = _text_lines(pdf)

    return _extract_from_trace(root, lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pdf", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()

    boxes = extract(args.pdf)
    args.output.write_text(
        json.dumps(boxes, indent=1, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    print(f"T403 checkbox ground truth: {len(boxes)} squares", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

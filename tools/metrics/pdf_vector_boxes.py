#!/usr/bin/env python3
"""Extract printed checkbox squares from a tagged, vector-drawn PDF.

The Wohngeld form draws every checkbox option as a closed stroked square
(`linewidth` .72/.75, 7.5-14 pt side length). These squares are vector ground
truth, independent of the rendered pixels and of the production detector.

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


OPTION_WORDS = (
    "ja",
    "nein",
    "weiblich",
    "männlich",
    "divers",
    "k.a",
    "ledig",
    "verheiratet",
    "getrennt",
    "geschieden",
    "verwitwet",
    "erstantrag",
    "weiterleistungsantrag",
    "erhöhung",
    "verringerung",
    "arbeitnehmer",
    "selbständige",
    "beamter",
    "student",
    "rentner",
    "arbeitslos",
    "sonstige",
    "eingetragene",
    "nichteheliche",
    "erwerbstätig",
    "pensionär",
)


def _text_lines(pdf: Path) -> dict[int, list[tuple[str, float, float, float, float]]]:
    completed = subprocess.run(
        ["pdftotext", "-bbox-layout", "-enc", "UTF-8", str(pdf), "-"],
        capture_output=True,
        text=True,
    )
    if completed.returncode != 0:
        raise SystemExit(f"pdftotext failed: {completed.stderr.strip()}")
    root = ET.fromstring(completed.stdout)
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


def _nearest_option(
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
    if best is None:
        return None
    if not any(word in best[1].lower() for word in OPTION_WORDS):
        return None
    return best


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

    boxes: list[dict[str, object]] = []
    for page in root.findall("page"):
        page_number = int(page.get("number", "0"))
        for element in page.iter("stroke_path"):
            if not any(child.tag == "closepath" for child in element):
                continue
            if element.get("linewidth") not in (".72", ".75", "0.72", "0.75"):
                continue
            points = _transform_to_points(element)
            if not points:
                continue
            xs = [point[0] for point in points]
            ys = [point[1] for point in points]
            x0, x1 = min(xs), max(xs)
            y0, y1 = min(ys), max(ys)
            width, height = x1 - x0, y1 - y0
            if not (4.0 <= width <= 14 and 4.0 <= height <= 14):
                continue
            if abs(width - height) > 2:
                continue
            nearest = _nearest_option(lines.get(page_number, []), x0, y0, x1, y1)
            if nearest is None or nearest[0] >= 40.0:
                continue
            boxes.append(
                {
                    "page": page_number,
                    "bbox": [round(x0, 2), round(y0, 2), round(x1, 2), round(y1, 2)],
                }
            )
    boxes.sort(key=lambda box: (box["page"], box["bbox"]))
    return boxes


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

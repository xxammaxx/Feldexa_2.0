#!/usr/bin/env python3
"""Reproduce the printed-graphic filter on one PDF with the production detector.

The script rasterizes host-local pages, runs the existing production mask and
detector through the lab bridge (`tools/research/info_loss/bridge/mask_bridge.dart`),
applies the generic printed-graphic rule, and optionally compares the result with
an independent ground truth produced by
`tools/corpus/fex-de/extract_ground_truth.py`.

No PDF, GT or detected content is committed. The rule and the bridge are the
same code the product uses; this is a measurement driver, not a second detector.

Usage (from the repo root, lab venv):
  tools/research/recognition_optimizer/.venv/bin/python \
    tools/research/recognition_optimizer/tools/false_candidate_lab.py \
    --pdf /host/form.pdf --pages 1-8 --gt /tmp/form.gt.json --out /tmp/lab.json

T403 reproduction:
  .../false_candidate_lab.py \
    --pdf reports/t403/run-20261205-mask-textnorm/Wohngeldantrag.pdf \
    --pages 1-8 --gt /tmp/t403-v3-noncheckbox.json --out /tmp/t403-lab.json
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from recognition_optimizer.geometry.false_candidates import (  # noqa: E402
    CandidateEvidence,
    is_printed_graphic,
)

ROOT = Path(__file__).resolve().parents[4]
BRIDGE = ROOT / "tools/research/info_loss/bridge/mask_bridge.dart"
DART = os.environ.get("DART") or shutil.which("dart") or str(Path.home() / "flutter/bin/dart")


def parse_pages(value: str) -> list[int]:
    pages: list[int] = []
    for part in value.split(","):
        if "-" in part:
            first, last = part.split("-", 1)
            pages.extend(range(int(first), int(last) + 1))
        else:
            pages.append(int(part))
    return pages


def page_size(pdf: Path) -> tuple[float, float]:
    completed = subprocess.run(["pdfinfo", str(pdf)], capture_output=True, text=True)
    for line in completed.stdout.splitlines():
        if line.startswith("Page size:"):
            fields = line.split()
            return float(fields[2]), float(fields[4])
    raise SystemExit("pdfinfo did not report a page size")


def render_rgba(pdf: Path, page: int, dpi: int, directory: Path) -> tuple[Path, int, int]:
    from PIL import Image

    prefix = directory / f"p{page}"
    subprocess.run(
        ["pdftoppm", "-r", str(dpi), "-f", str(page), "-l", str(page), "-png", str(pdf), str(prefix)],
        check=True,
    )
    pngs = sorted(prefix.parent.glob(prefix.name + "-*.png"))
    if len(pngs) != 1:
        raise SystemExit(f"expected one raster for page {page}, got {pngs}")
    image = Image.open(pngs[0]).convert("RGBA")
    rgba = prefix.with_suffix(".rgba")
    rgba.write_bytes(image.tobytes())
    return rgba, image.width, image.height


def run_bridge(rgba: Path, width: int, height: int, page: int, width_pt: float, height_pt: float, directory: Path) -> dict:
    fields = directory / f"p{page}.fields.json"
    subprocess.run(
        [
            DART, "run", str(BRIDGE), str(rgba), str(width), str(height),
            str(width_pt), str(height_pt), str(page - 1),
            str(directory / f"p{page}.text.pgm"),
            str(directory / f"p{page}.field.pgm"),
            str(fields),
        ],
        cwd=str(ROOT),
        env={**os.environ, "MASK_BRIDGE_KEEP_PRINTED_GRAPHICS": "1"},
        check=True,
    )
    return json.loads(fields.read_text(encoding="utf-8"))


def iou(a: dict, b: dict) -> float:
    ax, ay, aw, ah = a["x"], a["y"], a["width"], a["height"]
    bx, by, bw, bh = b["x"], b["y"], b["width"], b["height"]
    ix = max(0.0, min(ax + aw, bx + bw) - max(ax, bx))
    iy = max(0.0, min(ay + ah, by + bh) - max(ay, by))
    intersection = ix * iy
    union = aw * ah + bw * bh - intersection
    return intersection / union if union else 0.0


def evaluate(fields: list[dict], gt: dict | None) -> dict:
    rejected = [
        f for f in fields
        if is_printed_graphic(CandidateEvidence(
            kind=f["kind"], width_pt=f["rect"]["width"],
            height_pt=f["rect"]["height"], fill_ratio=f["fillRatio"],
            ink_fraction=f["inkFraction"], surface=f["surface"],
            evidence=f["evidence"],
        ))
    ]
    result = {"candidates": len(fields), "rejected": len(rejected)}
    if gt is None:
        return result
    widgets = []
    for field in gt["fields"]:
        rect = field["rect"]
        widgets.append({
            "id": field["id"], "type": field["type"],
            "page": field["pageIndex"],
            "rect": {
                "x": rect.get("xPt", rect.get("x", 0.0)),
                "y": rect.get("yPt", rect.get("y", 0.0)),
                "width": rect.get("widthPt", rect.get("width", 0.0)),
                "height": rect.get("heightPt", rect.get("height", 0.0)),
            },
        })
    matched = genuine_rejected = 0
    for field in fields:
        best = None
        best_iou = 0.0
        for widget in widgets:
            if widget["page"] != field["pageIndex"]:
                continue
            score = iou(field["rect"], widget["rect"])
            if score > best_iou:
                best_iou, best = score, widget
        if best_iou >= 0.5:
            matched += 1
            if any(field is r for r in rejected):
                genuine_rejected += 1
    result.update({"matched_genuine": matched, "genuine_rejected": genuine_rejected})
    return result


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--pdf", required=True)
    parser.add_argument("--pages", default="1")
    parser.add_argument("--dpi", type=int, default=200)
    parser.add_argument("--gt")
    parser.add_argument("--out", required=True)
    args = parser.parse_args()
    pdf = Path(args.pdf)
    width_pt, height_pt = page_size(pdf)
    gt = json.loads(Path(args.gt).read_text(encoding="utf-8")) if args.gt else None
    all_fields: list[dict] = []
    with tempfile.TemporaryDirectory() as temp:
        directory = Path(temp)
        for page in parse_pages(args.pages):
            rgba, width, height = render_rgba(pdf, page, args.dpi, directory)
            payload = run_bridge(rgba, width, height, page, width_pt, height_pt, directory)
            all_fields.extend(payload["fields"])
    report = evaluate(all_fields, gt)
    report.update({"pdf": str(pdf), "pages": args.pages, "dpi": args.dpi})
    Path(args.out).write_text(json.dumps(report, indent=1), encoding="utf-8")
    print(json.dumps(report))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

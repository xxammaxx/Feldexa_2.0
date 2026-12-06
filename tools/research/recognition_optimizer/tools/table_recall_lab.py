#!/usr/bin/env python3
"""Reproduce the table-cell recall reconstruction experiment (lab only).

The production detector misses writing areas inside framed cells that carry an
in-cell caption: the printed label splits the white interior and the large-field
filter rejects the whole cell. The raster prototype reconstructs the blank
writing band below a printed caption. This driver measures a gated fusion of
production candidates and reconstructed bands against the v3 reference.

No product code, scorer, threshold or GT is modified. Host-local PDF/GT only.

Usage (from the repo root, lab venv):
  tools/research/recognition_optimizer/.venv/bin/python \
    tools/research/recognition_optimizer/tools/table_recall_lab.py \
    --pdf <Wohngeldantrag.pdf> --gt <field-gt-v3.json> \
    --run <wohngeld-analysis.json> --out /tmp/table-recall.json [--graph]

The GT file is the v3 field reference (rect x/y/width/height). The run file is
the production analysis JSON. `--graph` additionally runs the assignment lab on
the fused fields and reports canonical-primary label correctness as a separate
diagnostic (never mixed with the official metric).
"""
from __future__ import annotations

import argparse
import json
import sys
from collections import Counter
from pathlib import Path

import cv2

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from recognition_optimizer.geometry import pdf_geometry, raster  # noqa: E402
from recognition_optimizer.geometry.structure import Box  # noqa: E402

TABLE_BLANK_RATIO = 0.55
MULTILINE_BLANK_RATIO = 0.50


def iou(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    ax, ay, aw, ah = a
    bx, by, bw, bh = b
    ix = max(0.0, min(ax + aw, bx + bw) - max(ax, bx))
    iy = max(0.0, min(ay + ah, by + bh) - max(ay, by))
    inter = ix * iy
    union = aw * ah + bw * bh - inter
    return inter / union if union else 0.0


def gt_box(field: dict) -> tuple[float, float, float, float]:
    rect = field["rect"]
    return (
        rect.get("xPt", rect.get("x", 0.0)),
        rect.get("yPt", rect.get("y", 0.0)),
        rect.get("widthPt", rect.get("width", 0.0)),
        rect.get("heightPt", rect.get("height", 0.0)),
    )


def production_boxes(suggestions: list[dict]) -> dict[int, list[tuple[float, float, float, float]]]:
    boxes: dict[int, list[tuple[float, float, float, float]]] = {}
    for item in suggestions:
        rect = item["rect"]
        boxes.setdefault(item["pageIndex"], []).append(
            (rect["x"], rect["y"], rect["width"], rect["height"])
        )
    return boxes


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--pdf", required=True)
    parser.add_argument("--gt", required=True)
    parser.add_argument("--run", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--dpi", type=float, default=200.0)
    parser.add_argument("--graph", action="store_true")
    args = parser.parse_args()

    pdf = Path(args.pdf)
    gt = json.loads(Path(args.gt).read_text(encoding="utf-8"))
    fields = gt["fields"]
    run = json.loads(Path(args.run).read_text(encoding="utf-8"))
    suggestions = run["content"]["suggestions"]
    production = production_boxes(suggestions)

    geometry = pdf_geometry.extract_pdf_geometry(pdf)
    pngs = raster.render_pdf(pdf, Path(args.out).with_suffix(".pages"), dpi=args.dpi)
    pages = [
        (
            cv2.imread(str(png), cv2.IMREAD_GRAYSCALE),
            geometry.pages[index].width_pt,
            geometry.pages[index].height_pt,
            geometry.pages[index].words,
        )
        for index, png in enumerate(pngs)
    ]
    candidates = raster.detect_document_fields(pages, config=raster.DetectorConfig(dpi=args.dpi))

    additions = []
    for candidate in candidates:
        same = production.get(candidate.page_index, [])
        if any(iou(candidate.as_tuple(), box) >= 0.5 for box in same):
            continue
        cell_h = float(candidate.evidence.get("cell_h", 0.0))
        if cell_h <= 0:
            continue
        ratio = candidate.h / cell_h
        if candidate.surface == "table_cell" and ratio >= TABLE_BLANK_RATIO:
            additions.append(candidate)
        elif candidate.surface == "multiline" and ratio >= MULTILINE_BLANK_RATIO:
            additions.append(candidate)

    matched = 0
    recovered = set()
    false_additions = []
    for candidate in additions:
        best = None
        best_iou = 0.0
        for field in fields:
            if field["pageIndex"] != candidate.page_index:
                continue
            if candidate.kind == "checkbox" and field["type"] not in ("checkbox", "radio"):
                continue
            if candidate.kind == "text" and field["type"] in ("checkbox", "radio"):
                continue
            score = iou(candidate.as_tuple(), gt_box(field))
            if score > best_iou:
                best_iou, best = score, field
        if best_iou >= 0.5:
            matched += 1
            recovered.add(best["id"])
        else:
            false_additions.append(candidate)

    base_tp = sum(1 for field in fields if any(
        iou(gt_box(field), box) >= 0.5 for box in production.get(field["pageIndex"], [])
    ))
    base_pred = len(suggestions)
    fused_tp = base_tp + matched
    fused_pred = base_pred + len(additions)
    recall = fused_tp / len(fields) if fields else 0.0
    precision = fused_tp / fused_pred if fused_pred else 0.0
    f1 = 2 * precision * recall / (precision + recall) if precision + recall else 0.0
    report = {
        "fields": len(fields),
        "production": {"predictions": base_pred, "tp": base_tp},
        "reconstruction": {
            "additions": len(additions),
            "matched": matched,
            "false": len(false_additions),
            "recovered": len(recovered),
            "recoveredIds": sorted(recovered),
            "surfaces": dict(Counter(c.surface for c in additions)),
            "falseExamples": [
                {
                    "page": c.page_index,
                    "surface": c.surface,
                    "rect": {"x": round(c.x, 2), "y": round(c.y, 2),
                             "width": round(c.w, 2), "height": round(c.h, 2)},
                    "blankRatio": round(c.h / float(c.evidence.get("cell_h", 1.0)), 3),
                }
                for c in false_additions[:5]
            ],
        },
        "fused": {
            "predictions": fused_pred,
            "tp": fused_tp,
            "fp": fused_pred - fused_tp,
            "recall": round(recall, 6),
            "precision": round(precision, 6),
            "f1": round(f1, 6),
        },
    }
    if args.graph:
        from recognition_optimizer.assignment.global_solver import solve_document
        from recognition_optimizer.assignment.sources import extract_text_layer, production_fields
        from recognition_optimizer.assignment.text import canonical_text
        from recognition_optimizer.schema import Box as FieldBox, GtField, map_type

        base_fields = production_fields(run)
        fused_fields = list(base_fields)
        for index, candidate in enumerate(additions):
            fused_fields.append(GtField(
                id=f"rec_p{candidate.page_index}_{index:03d}",
                page_index=candidate.page_index,
                box=FieldBox(candidate.x, candidate.y, candidate.w, candidate.h),
                field_type=map_type("text"),
                label=None, label_required=True, label_verification="none",
                verification="unverified", group=None,
            ))
        observations = extract_text_layer(pdf)
        reference = {field["id"]: field for field in fields}

        def solve(assign_fields):
            result = solve_document("labe", "pdf-text-layer", assign_fields, observations, None).as_dict()
            return {row["fieldId"]: row for page in result["pages"] for row in page["assignments"]}

        def label_counts(assignments):
            assigned = correct = 0
            for field in fields:
                best = None
                best_iou = 0.0
                for row in assignments.values():
                    if row["pageIndex"] != field["pageIndex"]:
                        continue
                    rect = row["rect"]
                    score = iou(gt_box(field), (rect["x"], rect["y"], rect["width"], rect["height"]))
                    if score > best_iou:
                        best_iou, best = score, row
                if best_iou < 0.5 or not best.get("label"):
                    continue
                assigned += 1
                if canonical_text(best["label"]) == canonical_text(field.get("label")):
                    correct += 1
            return assigned, correct

        base_assigned, base_correct = label_counts(solve(base_fields))
        fused_assigned, fused_correct = label_counts(solve(fused_fields))
        report["graphDiagnostic"] = {
            "normalizer": "canonical_text (lab diagnostic, not the official metric)",
            "base": {"assigned": base_assigned, "correct": base_correct},
            "fused": {"assigned": fused_assigned, "correct": fused_correct},
        }

    Path(args.out).write_text(json.dumps(report, indent=1), encoding="utf-8")
    print(json.dumps(report, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
